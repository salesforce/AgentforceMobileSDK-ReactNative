import Foundation
import AgentforceSDK

/// An app-owned adapter. The bridge owns the SDK delegate and the provider lifetime.
@MainActor
public protocol SpeechToTextProvider: AnyObject {
    var speechRecognizer: AgentforceSpeechTranscriber { get }
    /// Stop capture, invalidate pending callbacks, and release resources. Must be idempotent.
    func dispose()
}

/// Reserved batch-transcription lifecycle; selecting it is disabled in the SDK 264.2.0 customer preview.
@MainActor
public protocol AsyncSpeechToTextProvider: SpeechToTextProvider {
    var speechFinalizationTimeoutSeconds: Double { get }
    /// Release capture promptly, then complete once with the final full utterance or error.
    func finishSpeech(completion: @escaping @Sendable (String?, NSError?) -> Void)
    /// Invalidate capture and pending work. Late service results must be discarded.
    func cancelSpeech()
}

public extension AsyncSpeechToTextProvider {
    var speechFinalizationTimeoutSeconds: Double { 60 }
}

@MainActor
public protocol SpeechToTextProviderFactory {
    /// Validate options and create a fresh, inactive provider. Never start recording here.
    func makeProvider(options: [String: Any]) throws -> SpeechToTextProvider
}

/// Native registration only; selecting a provider also requires platform bridge support.
@MainActor
public final class SpeechToTextProviders {
    public static let shared = SpeechToTextProviders()
    private var factories: [String: SpeechToTextProviderFactory] = [:]
    private var acquired: [String: Set<UUID>] = [:]
    private init() {}

    public func register(providerId: String, factory: SpeechToTextProviderFactory) throws {
        guard !providerId.isEmpty,
              providerId == providerId.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw Self.error("STT_INVALID_CONFIGURATION", "Use a nonempty provider ID without surrounding whitespace.")
        }
        guard factories[providerId] == nil else {
            throw Self.error("STT_INVALID_CONFIGURATION", "Provider ID is already registered; unregister it before replacing its factory.")
        }
        factories[providerId] = factory
    }

    public func unregister(providerId: String) throws {
        guard acquired[providerId] == nil else {
            throw Self.error("STT_PROVIDER_IN_USE", "Dismiss the conversation and configure without this provider before unregistering it.")
        }
        factories.removeValue(forKey: providerId)
    }

    func validate(providerId: String) throws {
        guard factories[providerId] != nil else {
            throw Self.error("STT_UNKNOWN_PROVIDER", "Register the selected speech provider before configuring Agentforce.")
        }
    }

    // Used by the platform integration when constructing a client, never by JavaScript.
    func acquire(
        providerId: String, options: [String: Any], replacing previous: SpeechToTextProviderLease? = nil
    ) throws -> SpeechToTextProviderLease {
        let reservations = acquired[providerId] ?? []
        // Only the owner of the current lease may stage one inactive replacement.
        // Keep both reservations until commit or cancellation releases one of them.
        let ownsPrevious = previous.map {
            $0.providerId == providerId && reservations.count == 1 && reservations.contains($0.identifier)
        } ?? false
        guard reservations.isEmpty || ownsPrevious else {
            throw Self.error("STT_PROVIDER_IN_USE", "Dispose the previous provider before acquiring another instance.")
        }
        guard let factory = factories[providerId] else {
            throw Self.error("STT_UNKNOWN_PROVIDER", "Register the selected speech provider in the native app before configuring Agentforce.")
        }
        let identifier = UUID()
        acquired[providerId, default: []].insert(identifier)
        do {
            let provider = try factory.makeProvider(options: options)
            return SpeechToTextProviderLease(providerId: providerId, identifier: identifier, provider: provider) { [weak self] in
                self?.release(providerId: providerId, identifier: identifier)
            }
        } catch {
            release(providerId: providerId, identifier: identifier)
            throw error
        }
    }

    private func release(providerId: String, identifier: UUID) {
        acquired[providerId]?.remove(identifier)
        if acquired[providerId]?.isEmpty == true { acquired.removeValue(forKey: providerId) }
    }

    private static func error(_ code: String, _ message: String) -> NSError {
        NSError(domain: "SpeechToText", code: 1,
                userInfo: [NSLocalizedDescriptionKey: message, "code": code])
    }
}

/// Explicitly disposed by the bridge on client replacement or teardown.
@MainActor
final class SpeechToTextProviderLease {
    fileprivate let providerId: String
    fileprivate let identifier: UUID
    let provider: SpeechToTextProvider
    private var release: (() -> Void)?

    init(providerId: String, identifier: UUID, provider: SpeechToTextProvider, release: @escaping () -> Void) {
        self.providerId = providerId
        self.identifier = identifier
        self.provider = provider
        self.release = release
    }

    func dispose() {
        guard let release else { return }
        self.release = nil
        defer { release() }
        provider.dispose()
    }
}
