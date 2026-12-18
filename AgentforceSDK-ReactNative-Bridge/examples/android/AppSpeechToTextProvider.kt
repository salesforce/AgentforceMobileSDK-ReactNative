// App-owned sample adapter. Supply an engine; this example records no audio.
package example.dictation

import android.content.Context
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import com.salesforce.android.reactagentforce.SpeechToTextProvider
import com.salesforce.android.reactagentforce.SpeechToTextProviders

interface AppSpeechEngine {
    val isCloud: Boolean
    fun isSupported(context: Context): Boolean
    fun requestPermission(context: Context, approved: () -> Unit)
    fun checkLocalModel(result: (Boolean) -> Unit)
    // The engine checks permissions and delivers full snapshots/end on the main thread.
    fun start(onText: (String) -> Unit, onEnd: () -> Unit)
    fun stop()
    fun dispose()
}

private class AppVoiceManager(private val engine: AppSpeechEngine) : AgentforceVoiceManaging {
    private var generation = 0
    private var stopping = false
    override fun isVoiceSupported(context: Context) = engine.isSupported(context)
    override fun checkVoiceApproval(enabledCallback: () -> Unit, context: Context, warningTitle: String, warningMessage: String) {
        engine.requestPermission(context, enabledCallback) // Call only after approval.
    }
    override fun checkOnDeviceModelAvailable(onResult: (Boolean) -> Unit) {
        if (engine.isCloud) onResult(true) else engine.checkLocalModel(onResult)
    }
    override fun requestVoiceInput(updateResults: (String?) -> Unit, endSpeech: () -> Unit) {
        val token = ++generation
        engine.start({ if (generation == token) updateResults(it) }, { if (generation == token) endSpeech() })
    }
    override fun stopVoiceInput() {
        if (stopping) return
        stopping = true
        try { engine.stop() } finally { generation++; stopping = false }
    }
}

private class AppProvider(private val engine: AppSpeechEngine) : SpeechToTextProvider {
    private var disposed = false
    override val voiceManaging: AgentforceVoiceManaging = AppVoiceManager(engine)
    override fun dispose() {
        if (disposed) return
        disposed = true
        voiceManaging.stopVoiceInput()
        engine.dispose()
    }
}

// Call on the main thread at startup. The app validates options and chooses an engine.
fun registerAppSpeech(makeEngine: (Map<String, Any?>) -> AppSpeechEngine) {
    SpeechToTextProviders.register("app.dictation") { options -> AppProvider(makeEngine(options)) }
}
