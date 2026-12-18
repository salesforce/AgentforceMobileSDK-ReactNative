import XCTest
import AgentforceSDK
@testable import ReactNativeAgentforceSwift

private final class TestTranscriber: AgentforceSpeechTranscriber {
    weak var delegate: AgentforceSpeechTranscriberDelegate?
    @MainActor func startTranscribing(completion: @escaping (Error?) -> Void) { completion(nil) }
    @MainActor func stopTranscribing() {}
}

@MainActor
private final class TestProvider: SpeechToTextProvider {
    let speechRecognizer: AgentforceSpeechTranscriber = TestTranscriber()
    var disposals = 0
    func dispose() { disposals += 1 }
}

@MainActor
private struct TestFactory: SpeechToTextProviderFactory {
    let create: ([String: Any]) throws -> SpeechToTextProvider
    func makeProvider(options: [String: Any]) throws -> SpeechToTextProvider { try create(options) }
}

final class SpeechToTextProvidersTests: XCTestCase {
    func testLeaseProtectsRegistrationAndDisposesOnceBeforeReuse() async throws {
        try await MainActor.run {
            let registry = SpeechToTextProviders.shared
            let id = UUID().uuidString
            let provider = TestProvider()
            try registry.register(providerId: id, factory: TestFactory { options in
                XCTAssertEqual(options["locale"] as? String, "en-US")
                return provider
            })
            defer { try? registry.unregister(providerId: id) }
            XCTAssertThrowsError(try registry.register(providerId: id, factory: TestFactory { _ in provider }))
            let lease = try registry.acquire(providerId: id, options: ["locale": "en-US"])
            XCTAssertThrowsError(try registry.unregister(providerId: id)) { error in
                XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_PROVIDER_IN_USE")
            }
            XCTAssertThrowsError(try registry.acquire(providerId: id, options: [:]))
            lease.dispose()
            lease.dispose()
            XCTAssertEqual(provider.disposals, 1)
            try registry.acquire(providerId: id, options: ["locale": "en-US"]).dispose()
            XCTAssertEqual(provider.disposals, 2)
        }
    }

    func testFactoryFailureReleasesReservationAndUnknownProviderFails() async throws {
        try await MainActor.run {
            let registry = SpeechToTextProviders.shared
            let id = UUID().uuidString
            XCTAssertThrowsError(try registry.acquire(providerId: id, options: [:])) { error in
                XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNKNOWN_PROVIDER")
            }
            let provider = TestProvider()
            var shouldFail = true
            try registry.register(providerId: id, factory: TestFactory { _ in
                if shouldFail { throw NSError(domain: "TestEngine", code: 1) }
                return provider
            })
            defer { try? registry.unregister(providerId: id) }
            XCTAssertThrowsError(try registry.acquire(providerId: id, options: [:]))
            shouldFail = false
            try registry.acquire(providerId: id, options: [:]).dispose()
            XCTAssertEqual(provider.disposals, 1)
            XCTAssertThrowsError(try registry.register(providerId: " ", factory: TestFactory { _ in provider }))
        }
    }
}
