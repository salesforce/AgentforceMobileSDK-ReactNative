import Foundation
import ObjectiveC
import AgentforceSDK
#if canImport(UIKit)
import UIKit
import AVFAudio
#endif

struct SpeechToTextSelection: Equatable {
    let providerId: String
    let optionsData: Data
    var options: [String: Any] { (try? JSONSerialization.jsonObject(with: optionsData)) as? [String: Any] ?? [:] }

    static func parse(_ config: [String: Any]) throws -> Self? {
        guard let value = config["speechToText"] else { return nil }
        guard let raw = value as? [String: Any],
              Set(raw.keys).isSubset(of: ["providerId", "options"]),
              let id = raw["providerId"] as? String, !id.isEmpty,
              id == id.trimmingCharacters(in: .whitespacesAndNewlines),
              raw["options"] == nil || raw["options"] is NSNull || raw["options"] is [String: Any] else {
            throw speechError("STT_INVALID_CONFIGURATION", "speechToText requires a providerId and optional JSON object options.")
        }
        let options = raw["options"] as? [String: Any] ?? [:]
        guard JSONSerialization.isValidJSONObject(options) else {
            throw speechError("STT_INVALID_CONFIGURATION", "speechToText.options must contain finite JSON values.")
        }
        return try Self(providerId: id, optionsData: JSONSerialization.data(withJSONObject: options, options: [.sortedKeys]))
    }
}

func speechError(_ code: String, _ message: String) -> NSError {
    NSError(domain: "SpeechToText", code: 1, userInfo: ["code": code, NSLocalizedDescriptionKey: message])
}

struct SpeechToTextContract: Sendable {
    let version: Int
    let supportsFinalization: Bool

    // Customer preview for published SDK 264.2.0. This enables bridge registration,
    // not the newer native composer's snapshot guarantees. See docs/speech-to-text.md.
    static var customerPreview: SpeechToTextContract { SpeechToTextContract(allowLegacySnapshotPreview: true) }

    init(classLookup: (String) -> AnyClass? = NSClassFromString, allowLegacySnapshotPreview: Bool = false) {
        version = allowLegacySnapshotPreview || classLookup("SFAgentforceComposerSpeechSnapshotSupportV1") != nil ? 1 : 0
        // Deliberately disabled throughout this customer branch, including with newer SDKs.
        supportsFinalization = false
    }

    func validate(_ selection: SpeechToTextSelection?) throws {
        guard selection == nil || version == 1 else {
            throw speechError("STT_UNAVAILABLE", "The loaded AgentforceSDK does not support composer speech snapshots. Use a native SDK release containing this capability.")
        }
    }
}

/// A client binding owns the provider lease. The app owns recognition and capture.
@MainActor
final class BridgeSpeechToText {
    private(set) var selection: SpeechToTextSelection?
    private(set) var transcriber: ManagedSpeechTranscriber?
    private var lease: SpeechToTextProviderLease?
    private let contract: SpeechToTextContract

    nonisolated init(contract: SpeechToTextContract = SpeechToTextContract()) {
        self.contract = contract
    }

    func validate(_ next: SpeechToTextSelection?, isPresented: Bool) throws {
        try contract.validate(next)
        if next != selection && isPresented {
            throw speechError("STT_PROVIDER_IN_USE", "Dismiss the conversation before changing speechToText.")
        }
        if let next { try SpeechToTextProviders.shared.validate(providerId: next.providerId) }
    }

    /// Create an inactive replacement before the caller tears down its live client.
    /// A failed factory leaves the existing binding and client untouched.
    func bind(_ next: SpeechToTextSelection?, replacingClient: () async throws -> Void = {}) async throws {
        try contract.validate(next)
        let prepared = BridgeSpeechToText(contract: contract)
        defer { prepared.dispose() }
        if let next {
            do {
                let lease = try SpeechToTextProviders.shared.acquire(
                    providerId: next.providerId, options: next.options, replacing: self.lease
                )
                prepared.lease = lease
                let asyncProvider = lease.provider as? AsyncSpeechToTextProvider
                if asyncProvider != nil && !contract.supportsFinalization {
                    throw speechError("STT_UNAVAILABLE", "Asynchronous finalization is disabled in the SDK 264.2.0 customer preview.")
                }
                prepared.transcriber = ManagedSpeechTranscriber(lease.provider.speechRecognizer, asyncProvider: asyncProvider)
                prepared.selection = next
            } catch {
                throw (error as NSError).userInfo["code"] == nil
                    ? speechError("STT_UNAVAILABLE", "Speech provider could not be created: \(error.localizedDescription)") : error
            }
        }

        try await replacingClient()
        dispose()
        lease = prepared.lease
        transcriber = prepared.transcriber
        selection = prepared.selection
        prepared.lease = nil
        prepared.transcriber = nil
        prepared.selection = nil
    }

    func stop() { transcriber?.stopTranscribing() }

    func dispose() {
        transcriber?.dispose()
        transcriber = nil
        lease?.dispose()
        lease = nil
        selection = nil
    }
}

/// Relays a session through a weak, revocable delegate. No engine or recording is supplied.
// SDK delegate assignment and mutable session access are confined to MainActor.
// Notification callbacks are scheduled on the main queue before accessing that state.
final class ManagedSpeechTranscriber: NSObject, AgentforceSpeechTranscriber, @unchecked Sendable {
    weak var delegate: AgentforceSpeechTranscriberDelegate?
    private let engine: AgentforceSpeechTranscriber
    private let asyncProvider: AsyncSpeechToTextProvider?
    private var finalCompletion: ((String?, NSError?) -> Void)?
    private var session: SpeechSessionDelegate?
    private var completion: ((Error?) -> Void)?
    private var disposed = false
    private var stopping = false
    private var observers: [NSObjectProtocol] = []

    @MainActor
    init(_ engine: AgentforceSpeechTranscriber, asyncProvider: AsyncSpeechToTextProvider? = nil) {
        self.engine = engine
        self.asyncProvider = asyncProvider
        super.init()
        // Adopt only the public optional SDK protocol at runtime. No reference to
        // new SDK symbols is emitted, keeping older standalone binaries loadable.
        if let capability = NSProtocolFromString("SFAgentforceSpeechFinalizingV1") {
            class_addProtocol(ManagedSpeechTranscriber.self, capability)
        }
        #if canImport(UIKit)
        for name in [UIApplication.didEnterBackgroundNotification, AVAudioSession.interruptionNotification] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                if name == AVAudioSession.interruptionNotification,
                   let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                   type != AVAudioSession.InterruptionType.began.rawValue { return }
                MainActor.assumeIsolated { self?.stopTranscribing() }
            })
        }
        #endif
    }

    @MainActor
    func startTranscribing(completion: @escaping (Error?) -> Void) {
        guard !disposed, session == nil else {
            completion(speechError("STT_UNAVAILABLE", "Speech provider is disposed or already transcribing."))
            return
        }
        let proxy = SpeechSessionDelegate(owner: self)
        session = proxy
        self.completion = completion
        engine.delegate = proxy
        engine.startTranscribing { [weak self, weak proxy] error in
            // Preserve ordering with final snapshots and stopping state on MainActor.
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self, let proxy else { return }
                    self.completeStartup(error, from: proxy)
                }
            } else {
                Task { @MainActor in
                    guard let self, let proxy else { return }
                    self.completeStartup(error, from: proxy)
                }
            }
        }
    }

    @MainActor
    private func completeStartup(_ error: Error?, from proxy: SpeechSessionDelegate) {
        guard !disposed, session === proxy, let callback = completion else { return }
        if let error {
            finish(proxy, error: error)
        } else {
            completion = nil
            if proxy.hasEnded {
                finish(proxy, error: CancellationError())
            } else {
                delegate?.isTranscribing = true
            }
            callback(nil)
        }
    }

    @MainActor
    func stopTranscribing() {
        if asyncProvider != nil { cancelSpeech(); return }
        guard let proxy = session, !stopping else { return }
        stopping = true
        // Stop owns pending startup so an engine callback cannot report success reentrantly.
        let startup = completion; completion = nil
        // Accept a synchronous final snapshot from stop, then revoke all later callbacks.
        engine.stopTranscribing()
        finish(proxy, error: CancellationError())
        stopping = false
        startup?(CancellationError())
    }

    @MainActor @objc var supportsSpeechFinalization: Bool { asyncProvider != nil }
    @MainActor @objc var speechFinalizationTimeoutSeconds: Double {
        asyncProvider?.speechFinalizationTimeoutSeconds ?? 60
    }

    @MainActor @objc(finishSpeechWithCompletion:)
    func finishSpeech(completion: @escaping (String?, NSError?) -> Void) {
        guard let provider = asyncProvider, let proxy = session, finalCompletion == nil else {
            completion(nil, speechError("STT_UNAVAILABLE", "No active speech capture to finish."))
            return
        }
        finalCompletion = completion
        let startup = self.completion; self.completion = nil
        delegate?.isTranscribing = false
        startup?(nil)
        guard !disposed, session === proxy, finalCompletion != nil else { return }
        provider.finishSpeech { [weak self, weak proxy] text, error in
            let receive: @MainActor () -> Void = {
                guard let self, let proxy, self.session === proxy,
                      let callback = self.finalCompletion else { return }
                self.finalCompletion = nil
                self.session = nil
                self.engine.delegate = nil
                self.completion = nil
                if error != nil { self.asyncProvider?.cancelSpeech() }
                callback(text, error)
            }
            if Thread.isMainThread { MainActor.assumeIsolated { receive() } }
            else { Task { @MainActor in receive() } }
        }
    }

    @MainActor @objc(cancelSpeech)
    func cancelSpeech() {
        guard let provider = asyncProvider else { stopTranscribing(); return }
        guard session != nil || finalCompletion != nil else { return }
        session = nil
        engine.delegate = nil
        let startup = completion; completion = nil
        let callback = finalCompletion; finalCompletion = nil
        delegate?.isTranscribing = false
        provider.cancelSpeech()
        startup?(CancellationError())
        callback?(nil, NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
    }

    @MainActor
    func receive(_ text: String, from proxy: SpeechSessionDelegate) {
        guard !disposed, session === proxy, finalCompletion == nil, !proxy.hasEnded else { return }
        delegate?.transcript = text
    }

    @MainActor
    func receive(_ active: Bool, from proxy: SpeechSessionDelegate) {
        guard !disposed, session === proxy, finalCompletion == nil, !proxy.hasEnded else { return }
        if active {
            delegate?.isTranscribing = true
        } else if !stopping {
            // During legacy Stop, keep the delegate and snapshot window until the
            // engine returns, even when it reports idle before its final text.
            proxy.hasEnded = true
            if completion == nil { finish(proxy, error: CancellationError()) }
            else { delegate?.isTranscribing = false }
        }
    }

    @MainActor
    private func finish(_ proxy: SpeechSessionDelegate, error: Error) {
        guard session === proxy else { return }
        session = nil
        engine.delegate = nil
        delegate?.isTranscribing = false
        let callback = completion
        completion = nil
        // Revoke the delegate before stopping so reentrant completion is harmless.
        if !stopping {
            stopping = true
            engine.stopTranscribing()
            stopping = false
        }
        callback?(error)
    }

    @MainActor
    func dispose() {
        guard !disposed else { return }
        disposed = true
        stopTranscribing()
        engine.delegate = nil
        delegate = nil
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }
}

@MainActor
final class SpeechSessionDelegate: AgentforceSpeechTranscriberDelegate {
    private weak var owner: ManagedSpeechTranscriber?
    var hasEnded = false
    init(owner: ManagedSpeechTranscriber) { self.owner = owner }
    var transcript = "" { didSet { owner?.receive(transcript, from: self) } }
    var isTranscribing = false { didSet { owner?.receive(isTranscribing, from: self) } }
}
