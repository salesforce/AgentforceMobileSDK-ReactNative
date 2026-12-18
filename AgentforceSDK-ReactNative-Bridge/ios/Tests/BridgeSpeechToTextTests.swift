import XCTest
import AgentforceSDK
@testable import ReactNativeAgentforceSwift

private final class Engine: AgentforceSpeechTranscriber {
    weak var delegate: AgentforceSpeechTranscriberDelegate?
    var completions: [(Error?) -> Void] = []
    var stops = 0
    var onStop: (@MainActor () -> Void)?
    @MainActor func startTranscribing(completion: @escaping (Error?) -> Void) { completions.append(completion) }
    @MainActor func stopTranscribing() { stops += 1; onStop?() }
}

@MainActor
private final class Composer: AgentforceSpeechTranscriberDelegate {
    var transcript = ""
    var listeningStates: [Bool] = []
    var isTranscribing = false { didSet { listeningStates.append(isTranscribing) } }
}

@MainActor
private final class Provider: SpeechToTextProvider {
    let engine = Engine()
    var speechRecognizer: AgentforceSpeechTranscriber { engine }
    var disposed = 0
    func dispose() { disposed += 1 }
}

@MainActor
private struct Factory: SpeechToTextProviderFactory {
    let provider: Provider
    func makeProvider(options: [String: Any]) throws -> SpeechToTextProvider { provider }
}

@MainActor
private struct OptionsFactory: SpeechToTextProviderFactory {
    let create: @MainActor ([String: Any]) throws -> SpeechToTextProvider
    func makeProvider(options: [String: Any]) throws -> SpeechToTextProvider { try create(options) }
}

@MainActor
private func compatibleBinding() -> BridgeSpeechToText {
    BridgeSpeechToText(contract: SpeechToTextContract(classLookup: { _ in NSObject.self }))
}

final class BridgeSpeechToTextTests: XCTestCase {
    func testSelectionUsesCanonicalJSONAndRejectsInvalidValues() throws {
        let a = try SpeechToTextSelection.parse(["speechToText": ["providerId": "app", "options": ["b": ["x": 1, "y": 2], "a": true]]])
        let b = try SpeechToTextSelection.parse(["speechToText": ["providerId": "app", "options": ["a": true, "b": ["y": 2, "x": 1]]]])
        XCTAssertEqual(a, b)
        XCTAssertNil(try SpeechToTextSelection.parse([:]))
        for value: Any in [NSNull(), ["providerId": " "], ["providerId": "app", "options": []], ["providerId": "app", "options": ["bad": Double.infinity]]] {
            XCTAssertThrowsError(try SpeechToTextSelection.parse(["speechToText": value]))
        }
    }

    @MainActor
    func testCompatibleSDKAllowsOmissionAndRegisteredProviderSelection() async throws {
        XCTAssertEqual(SpeechToTextContract(classLookup: { _ in NSObject.self }).version, 1)
        let binding = compatibleBinding()
        let id = UUID().uuidString
        let provider = Provider()
        var creations = 0
        try SpeechToTextProviders.shared.register(providerId: id, factory: OptionsFactory { _ in
            creations += 1
            return provider
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        try binding.validate(nil, isPresented: false)
        try await binding.bind(nil)
        XCTAssertEqual(creations, 0)
        XCTAssertNil(binding.transcriber)
        let selection = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try binding.validate(selection, isPresented: false)
        try await binding.bind(selection)
        XCTAssertEqual(creations, 1)
        XCTAssertEqual(binding.selection, selection)
        XCTAssertNotNil(binding.transcriber)
        XCTAssertTrue(provider.engine.completions.isEmpty, "Selecting a provider must not start capture")
    }

    @MainActor
    func testSDKWithoutMarkerRejectsSelectionBeforeFactoryOrClientTeardown() async throws {
        var names: [String] = []
        let contract = SpeechToTextContract(classLookup: { name in
            names.append(name)
            return nil
        })
        XCTAssertEqual(names, ["SFAgentforceComposerSpeechSnapshotSupportV1"])
        XCTAssertEqual(contract.version, 0)
        let binding = BridgeSpeechToText(contract: contract)
        let id = UUID().uuidString
        var creations = 0
        try SpeechToTextProviders.shared.register(providerId: id, factory: OptionsFactory { _ in
            creations += 1
            return Provider()
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        let selection = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        XCTAssertThrowsError(try binding.validate(selection, isPresented: false)) { error in
            XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNAVAILABLE")
        }
        var clientTornDown = false
        do {
            try await binding.bind(selection) { clientTornDown = true }
            XCTFail("An SDK without the marker must reject provider selection")
        } catch {
            XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNAVAILABLE")
        }
        XCTAssertEqual(creations, 0)
        XCTAssertFalse(clientTornDown)
        XCTAssertNil(binding.selection)
        XCTAssertNil(binding.transcriber)
        XCTAssertNoThrow(try SpeechToTextProviders.shared.unregister(providerId: id))

        // Normal configuration remains available with an older SDK.
        XCTAssertNoThrow(try binding.validate(nil, isPresented: false))
        try await binding.bind(nil) { clientTornDown = true }
        XCTAssertTrue(clientTornDown)
        XCTAssertEqual(creations, 0)
    }

    @MainActor
    func testBindingOptInActiveChangeAndDisposal() async throws {
        let binding = compatibleBinding()
        XCTAssertNil(binding.transcriber)
        let id = UUID().uuidString
        let provider = Provider()
        try SpeechToTextProviders.shared.register(providerId: id, factory: Factory(provider: provider))
        defer { try? SpeechToTextProviders.shared.unregister(providerId: id) }
        let selection = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try binding.validate(selection, isPresented: false)
        try await binding.bind(selection)
        XCTAssertNotNil(binding.transcriber)
        XCTAssertNoThrow(try binding.validate(selection, isPresented: true))
        XCTAssertThrowsError(try binding.validate(nil, isPresented: true))
        XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: id))
        binding.dispose(); binding.dispose()
        XCTAssertEqual(provider.disposed, 1)
        XCTAssertNil(binding.selection)
    }

    @MainActor
    func testFailedSameProviderRebindPreservesLiveBinding() async throws {
        let binding = compatibleBinding()
        let id = UUID().uuidString
        let provider = Provider()
        try SpeechToTextProviders.shared.register(providerId: id, factory: OptionsFactory { options in
            if options["reject"] as? Bool == true { throw NSError(domain: "InvalidOptions", code: 1) }
            return provider
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        let original = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try await binding.bind(original)
        let transcriber = try XCTUnwrap(binding.transcriber)
        let composer = Composer()
        transcriber.delegate = composer
        transcriber.startTranscribing { XCTAssertNil($0) }
        provider.engine.completions[0](nil)
        let rejected = try SpeechToTextSelection.parse(["speechToText": ["providerId": id, "options": ["reject": true]]])
        var clientTornDown = false
        do {
            try await binding.bind(rejected) { clientTornDown = true }
            XCTFail("Expected provider-specific options to be rejected")
        } catch {
            XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNAVAILABLE")
        }
        XCTAssertFalse(clientTornDown)
        XCTAssertTrue(binding.transcriber === transcriber)
        XCTAssertEqual(binding.selection, original)
        XCTAssertEqual(provider.disposed, 0)
        provider.engine.delegate?.transcript = "The original provider still works"
        XCTAssertEqual(composer.transcript, "The original provider still works")
        XCTAssertTrue(composer.isTranscribing)
        XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: id))
    }

    @MainActor
    func testFailedDifferentProviderReplacementPreservesLiveClient() async throws {
        let binding = compatibleBinding()
        let oldId = UUID().uuidString, newId = UUID().uuidString
        let provider = Provider()
        var factoryCalled = false
        try SpeechToTextProviders.shared.register(providerId: oldId, factory: Factory(provider: provider))
        try SpeechToTextProviders.shared.register(providerId: newId, factory: OptionsFactory { _ in
            factoryCalled = true
            throw NSError(domain: "UnavailableEngine", code: 1)
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: oldId)
            try? SpeechToTextProviders.shared.unregister(providerId: newId)
        }
        let original = try SpeechToTextSelection.parse(["speechToText": ["providerId": oldId]])
        try await binding.bind(original)
        let transcriber = try XCTUnwrap(binding.transcriber)
        var clientTornDown = false
        let replacement = try SpeechToTextSelection.parse(["speechToText": ["providerId": newId]])
        do {
            try await binding.bind(replacement) { clientTornDown = true }
            XCTFail("Expected the replacement engine to be unavailable")
        } catch {
            XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNAVAILABLE")
        }
        XCTAssertTrue(factoryCalled)
        XCTAssertFalse(clientTornDown)
        XCTAssertTrue(binding.transcriber === transcriber)
        XCTAssertEqual(binding.selection, original)
        XCTAssertEqual(provider.disposed, 0)
        XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: oldId))
        XCTAssertNoThrow(try SpeechToTextProviders.shared.unregister(providerId: newId))
    }

    @MainActor
    func testSameProviderReplacementIsPreparedBeforeClientTeardown() async throws {
        let binding = compatibleBinding()
        let id = UUID().uuidString
        var providers: [Provider] = []
        try SpeechToTextProviders.shared.register(providerId: id, factory: OptionsFactory { _ in
            let provider = Provider()
            providers.append(provider)
            return provider
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        let original = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try await binding.bind(original)
        let transcriber = try XCTUnwrap(binding.transcriber)
        let replacement = try SpeechToTextSelection.parse(["speechToText": ["providerId": id, "options": ["locale": "fr-FR"]]])
        var clientTornDown = false
        try await binding.bind(replacement) {
            XCTAssertEqual(providers.count, 2, "The new factory must finish before client teardown")
            XCTAssertTrue(binding.transcriber === transcriber)
            XCTAssertEqual(providers[0].disposed, 0)
            XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: id))
            XCTAssertThrowsError(try SpeechToTextProviders.shared.acquire(providerId: id, options: [:]))
            clientTornDown = true
            binding.dispose() // Both agent paths dispose the old binding in cleanupClient.
        }
        XCTAssertTrue(clientTornDown)
        XCTAssertFalse(binding.transcriber === transcriber)
        XCTAssertEqual(binding.selection, replacement)
        XCTAssertEqual(providers[0].disposed, 1)
        XCTAssertEqual(providers[1].disposed, 0)
        XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: id))
        binding.dispose()
        XCTAssertEqual(providers[1].disposed, 1)
        XCTAssertNoThrow(try SpeechToTextProviders.shared.unregister(providerId: id))
    }

    @MainActor
    func testAbortedTeardownReleasesPreparedProviderAndRetainsOldBinding() async throws {
        let binding = compatibleBinding()
        let id = UUID().uuidString
        var providers: [Provider] = []
        try SpeechToTextProviders.shared.register(providerId: id, factory: OptionsFactory { _ in
            let provider = Provider()
            providers.append(provider)
            return provider
        })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        let selection = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try await binding.bind(selection)
        let transcriber = try XCTUnwrap(binding.transcriber)
        do {
            try await binding.bind(selection) { throw CancellationError() }
            XCTFail("Expected teardown cancellation")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        XCTAssertTrue(binding.transcriber === transcriber)
        XCTAssertEqual(binding.selection, selection)
        XCTAssertEqual(providers[0].disposed, 0)
        XCTAssertEqual(providers[1].disposed, 1)
        XCTAssertThrowsError(try SpeechToTextProviders.shared.unregister(providerId: id))
        XCTAssertThrowsError(try SpeechToTextProviders.shared.acquire(providerId: id, options: [:]))
        try await binding.bind(selection)
        XCTAssertEqual(providers.count, 3, "Abandoning a prepared replacement must permit retry")
        XCTAssertEqual(providers[0].disposed, 1)
        XCTAssertEqual(providers[2].disposed, 0)
    }

    @MainActor
    func testRemovingProviderTearsDownClientBeforeDisposal() async throws {
        let binding = compatibleBinding()
        let id = UUID().uuidString
        let provider = Provider()
        try SpeechToTextProviders.shared.register(providerId: id, factory: Factory(provider: provider))
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: id)
        }
        let selection = try SpeechToTextSelection.parse(["speechToText": ["providerId": id]])
        try await binding.bind(selection)
        var clientTornDown = false
        try await binding.bind(nil) {
            XCTAssertNotNil(binding.transcriber)
            XCTAssertEqual(provider.disposed, 0)
            clientTornDown = true
            binding.dispose()
        }
        XCTAssertTrue(clientTornDown)
        XCTAssertNil(binding.transcriber)
        XCTAssertNil(binding.selection)
        XCTAssertEqual(provider.disposed, 1)
        XCTAssertNoThrow(try SpeechToTextProviders.shared.unregister(providerId: id))
    }

    @MainActor
    func testConsecutiveSessionsRejectOldCallbacksAndStartupCompletesOnce() async {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var completions = 0
        adapter.startTranscribing { error in XCTAssertNil(error); completions += 1 }
        let oldDelegate = engine.delegate!
        engine.completions[0](nil)
        engine.completions[0](nil)
        await Task.yield()
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(composer.isTranscribing)
        oldDelegate.transcript = "First utterance"
        XCTAssertEqual(composer.transcript, "First utterance")
        adapter.stopTranscribing(); adapter.stopTranscribing()
        XCTAssertFalse(composer.isTranscribing)
        adapter.startTranscribing { _ in completions += 1 }
        engine.completions[1](nil)
        await Task.yield()
        engine.delegate?.transcript = "Second utterance"
        oldDelegate.transcript = "Stale first result"
        oldDelegate.isTranscribing = false
        XCTAssertEqual(composer.transcript, "Second utterance")
        XCTAssertTrue(composer.isTranscribing)
        adapter.dispose()
        XCTAssertFalse(composer.isTranscribing)
        XCTAssertEqual(completions, 2)
    }

    @MainActor
    func testLegacyStopPreservesBothCallbackOrdersRejectsLateResultsAndAllowsRetry() throws {
        for endsBeforeSnapshot in [false, true] {
            let engine = Engine(), composer = Composer()
            let adapter = ManagedSpeechTranscriber(engine)
            adapter.delegate = composer
            var completions = 0
            adapter.startTranscribing { error in
                XCTAssertNil(error)
                completions += 1
            }
            engine.completions[0](nil)
            let old = try XCTUnwrap(engine.delegate)
            old.transcript = "Partial"
            engine.onStop = {
                if endsBeforeSnapshot { old.isTranscribing = false }
                old.transcript = "Full final snapshot"
                if !endsBeforeSnapshot { old.isTranscribing = false }
            }

            adapter.stopTranscribing()
            adapter.stopTranscribing()

            XCTAssertEqual(composer.transcript, "Full final snapshot")
            XCTAssertFalse(composer.isTranscribing)
            XCTAssertNil(engine.delegate)
            XCTAssertEqual(engine.stops, 1)
            old.transcript = "Late snapshot"
            old.isTranscribing = true
            engine.completions[0](nil)
            XCTAssertEqual(composer.transcript, "Full final snapshot")
            XCTAssertFalse(composer.isTranscribing)
            XCTAssertEqual(completions, 1)

            engine.onStop = nil
            adapter.startTranscribing { error in
                XCTAssertNil(error)
                completions += 1
            }
            engine.completions[1](nil)
            old.transcript = "Old snapshot during retry"
            old.isTranscribing = false
            engine.delegate?.transcript = "Fresh capture"
            XCTAssertEqual(composer.transcript, "Fresh capture")
            XCTAssertTrue(composer.isTranscribing)
            XCTAssertEqual(completions, 2)
            adapter.stopTranscribing()
            XCTAssertFalse(composer.isTranscribing)
            XCTAssertEqual(engine.stops, 2)
            adapter.dispose()
        }
    }

    @MainActor
    func testStopDuringStartupCancelsReentrantCompletionWithoutReactivatingListening() throws {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var startups: [Error?] = []
        adapter.startTranscribing { startups.append($0) }
        let old = try XCTUnwrap(engine.delegate)
        old.isTranscribing = true
        old.transcript = "Partial"
        composer.listeningStates = []
        engine.onStop = {
            old.isTranscribing = false
            engine.completions[0](nil)
            old.transcript = "Final synchronous snapshot"
            XCTAssertTrue(startups.isEmpty, "Stop must own the pending startup completion")
        }
        defer { engine.onStop = nil }

        adapter.stopTranscribing()

        XCTAssertEqual(startups.count, 1)
        XCTAssertTrue(startups.first! is CancellationError)
        XCTAssertFalse(composer.listeningStates.contains(true), "Startup must not reactivate listening inside Stop")
        XCTAssertFalse(composer.isTranscribing)
        XCTAssertEqual(composer.transcript, "Final synchronous snapshot")
        XCTAssertNil(engine.delegate)
        engine.completions[0](nil)
        old.isTranscribing = true
        old.transcript = "Late snapshot"
        XCTAssertEqual(startups.count, 1)
        XCTAssertFalse(composer.listeningStates.contains(true))
        XCTAssertEqual(composer.transcript, "Final synchronous snapshot")

        engine.onStop = nil
        adapter.startTranscribing { startups.append($0) }
        engine.completions[1](nil)
        engine.delegate?.transcript = "Fresh capture"
        XCTAssertEqual(startups.count, 2)
        XCTAssertNil(startups[1])
        XCTAssertTrue(composer.isTranscribing)
        XCTAssertEqual(composer.transcript, "Fresh capture")
        adapter.dispose()
    }

    @MainActor
    func testDisposalRevokesStopSnapshotsAndReentrantStartup() throws {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var startups: [Error?] = []
        adapter.startTranscribing { startups.append($0) }
        let old = try XCTUnwrap(engine.delegate)
        engine.onStop = {
            old.isTranscribing = false
            old.transcript = "Snapshot during disposal"
            engine.completions[0](nil)
            old.isTranscribing = true
        }
        defer { engine.onStop = nil }

        adapter.dispose()

        XCTAssertEqual(composer.transcript, "")
        XCTAssertFalse(composer.isTranscribing)
        XCTAssertNil(engine.delegate)
        XCTAssertEqual(startups.count, 1)
        XCTAssertTrue(startups.first! is CancellationError)
        old.transcript = "Late snapshot"
        engine.completions[0](nil)
        adapter.dispose()
        XCTAssertEqual(composer.transcript, "")
        XCTAssertEqual(startups.count, 1)
        XCTAssertEqual(engine.stops, 1)
        XCTAssertFalse(composer.listeningStates.contains(true), "Disposal must never publish a transient active state")
    }

    @MainActor
    func testPermissionFailureAndStopDuringStartupAllowRetry() async {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var errors: [Error?] = []
        adapter.startTranscribing { errors.append($0) }
        engine.delegate?.isTranscribing = false
        engine.completions[0](NSError(domain: "PermissionDenied", code: 7))
        await Task.yield()
        XCTAssertEqual(errors.count, 1)
        XCTAssertEqual((errors[0] as NSError?)?.domain, "PermissionDenied")
        XCTAssertEqual((errors[0] as NSError?)?.code, 7)
        XCTAssertFalse(composer.isTranscribing)
        adapter.startTranscribing { errors.append($0) }
        let abandoned = engine.delegate!
        adapter.stopTranscribing()
        engine.completions[1](nil)
        abandoned.transcript = "late permission result"
        await Task.yield()
        XCTAssertEqual(errors.count, 2)
        XCTAssertEqual(composer.transcript, "")
        adapter.dispose()
    }

    @MainActor
    func testStartupSuccessThenImmediateFinalCannotReactivateEndedSession() async {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var completions = 0
        adapter.startTranscribing { error in XCTAssertNil(error); completions += 1 }
        let relay = engine.delegate!
        engine.completions[0](nil)
        XCTAssertEqual(completions, 1, "MainActor startup must complete before later engine events")
        relay.transcript = "Immediate final utterance"
        relay.isTranscribing = false
        XCTAssertFalse(composer.isTranscribing)
        await Task.yield()
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(composer.transcript, "Immediate final utterance")
        XCTAssertFalse(composer.isTranscribing)
        adapter.startTranscribing { error in XCTAssertNil(error); completions += 1 }
        XCTAssertEqual(engine.completions.count, 2)
        if engine.completions.count == 2 { engine.completions[1](nil) }
        await Task.yield()
        XCTAssertEqual(completions, 2)
        adapter.dispose()
    }

    @MainActor
    func testTerminalStateBeforeStartupCallbackRemainsTerminal() async {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var completions = 0
        adapter.startTranscribing { error in XCTAssertNil(error); completions += 1 }
        let relay = engine.delegate!
        relay.isTranscribing = true
        relay.transcript = "Completed before startup delivery"
        relay.isTranscribing = false
        engine.completions[0](nil)
        await Task.yield()
        XCTAssertEqual(completions, 1)
        XCTAssertFalse(composer.isTranscribing)
        relay.transcript = "late result"
        relay.isTranscribing = true
        XCTAssertEqual(composer.transcript, "Completed before startup delivery")
        XCTAssertFalse(composer.isTranscribing)
        adapter.dispose()
    }

    @MainActor
    func testDuplicateStartupFailureAfterSuccessDoesNotEndRunningSession() async {
        let engine = Engine(), composer = Composer()
        let adapter = ManagedSpeechTranscriber(engine)
        adapter.delegate = composer
        var completions = 0
        adapter.startTranscribing { error in XCTAssertNil(error); completions += 1 }
        engine.completions[0](nil)
        await Task.yield()
        engine.completions[0](NSError(domain: "DuplicateStartup", code: 1))
        await Task.yield()
        XCTAssertEqual(completions, 1)
        XCTAssertTrue(composer.isTranscribing)
        adapter.dispose()
    }
}

@MainActor
private final class PreviewAsyncProvider: AsyncSpeechToTextProvider {
    let engine = Engine()
    var speechRecognizer: AgentforceSpeechTranscriber { engine }
    var disposed = 0
    func dispose() { disposed += 1 }
    func finishSpeech(completion: @escaping @Sendable (String?, NSError?) -> Void) {}
    func cancelSpeech() {}
}

extension BridgeSpeechToTextTests {
    @MainActor
    func testCustomerPreviewAllowsLegacySDKButKeepsAsyncDisabled() async throws {
        let contract = SpeechToTextContract(classLookup: { _ in nil }, allowLegacySnapshotPreview: true)
        XCTAssertEqual(contract.version, 1)
        XCTAssertFalse(contract.supportsFinalization)
        let binding = BridgeSpeechToText(contract: contract)
        let oldID = UUID().uuidString, nextID = UUID().uuidString
        let old = Provider(), unsupported = PreviewAsyncProvider()
        try SpeechToTextProviders.shared.register(providerId: oldID, factory: Factory(provider: old))
        try SpeechToTextProviders.shared.register(providerId: nextID, factory: OptionsFactory { _ in unsupported })
        defer {
            binding.dispose()
            try? SpeechToTextProviders.shared.unregister(providerId: oldID)
            try? SpeechToTextProviders.shared.unregister(providerId: nextID)
        }
        let selection = try XCTUnwrap(SpeechToTextSelection.parse(["speechToText": ["providerId": oldID]]))
        try binding.validate(selection, isPresented: false)
        try await binding.bind(selection)
        let transcriber = binding.transcriber
        var replaced = false
        do {
            try await binding.bind(try XCTUnwrap(SpeechToTextSelection.parse(["speechToText": ["providerId": nextID]]))) { replaced = true }
            XCTFail("Async providers must be rejected in the customer preview")
        } catch {
            XCTAssertEqual((error as NSError).userInfo["code"] as? String, "STT_UNAVAILABLE")
        }
        XCTAssertFalse(replaced)
        XCTAssertTrue(binding.transcriber === transcriber)
        XCTAssertEqual(binding.selection, selection)
        XCTAssertEqual(old.disposed, 0)
        XCTAssertEqual(unsupported.disposed, 1)
        XCTAssertFalse(SpeechToTextContract(classLookup: { _ in NSObject.self }, allowLegacySnapshotPreview: true).supportsFinalization)
    }
}
