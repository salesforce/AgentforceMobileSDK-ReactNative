// App-owned sample adapter. Supply an engine; this example records no audio.
import Foundation
import AgentforceSDK
#if canImport(ReactNativeAgentforceSwift)
import ReactNativeAgentforceSwift
#else
import ReactNativeAgentforce
#endif

@MainActor
protocol AppSpeechEngine: AnyObject {
    // Implement permission checks and engine startup. All callbacks run on MainActor.
    func start(onText: @escaping @MainActor (String) -> Void,
               onEnd: @escaping @MainActor () -> Void,
               started: @escaping @MainActor (Error?) -> Void)
    func stop()
    func dispose()
}

final class AppSpeechAdapter: AgentforceSpeechTranscriber {
    weak var delegate: AgentforceSpeechTranscriberDelegate?
    private let engine: AppSpeechEngine
    private var generation = 0
    private var stopping = false

    @MainActor init(engine: AppSpeechEngine) { self.engine = engine }

    @MainActor func startTranscribing(completion: @escaping (Error?) -> Void) {
        generation += 1
        let token = generation
        // Capture this session's delegate, never look up a newer session's delegate.
        let target = delegate
        engine.start(onText: { [weak self, weak target] text in
            guard self?.generation == token else { return }
            target?.transcript = text
        }, onEnd: { [weak self, weak target] in
            guard self?.generation == token else { return }
            target?.isTranscribing = false
        }, started: { [weak self, weak target] error in
            guard self?.generation == token else { return }
            target?.isTranscribing = error == nil
            completion(error)
        })
    }

    @MainActor func stopTranscribing() {
        guard !stopping else { return }
        stopping = true
        engine.stop() // May publish a synchronous final full-utterance snapshot.
        generation += 1
        delegate?.isTranscribing = false
        stopping = false
    }
}

@MainActor
private final class AppProvider: SpeechToTextProvider {
    let engine: AppSpeechEngine
    private var disposed = false
    let adapter: AppSpeechAdapter
    var speechRecognizer: AgentforceSpeechTranscriber { adapter }
    init(engine: AppSpeechEngine) { self.engine = engine; adapter = AppSpeechAdapter(engine: engine) }
    func dispose() {
        guard !disposed else { return }
        disposed = true
        adapter.stopTranscribing()
        engine.dispose()
    }
}

@MainActor
private struct AppFactory: SpeechToTextProviderFactory {
    let makeEngine: ([String: Any]) throws -> AppSpeechEngine
    func makeProvider(options: [String: Any]) throws -> SpeechToTextProvider {
        AppProvider(engine: try makeEngine(options))
    }
}

// Call at app startup. The app validates options and creates its chosen engine here.
@MainActor
func registerAppSpeech(makeEngine: @escaping ([String: Any]) throws -> AppSpeechEngine) throws {
    try SpeechToTextProviders.shared.register(providerId: "app.dictation", factory: AppFactory(makeEngine: makeEngine))
}
