package com.salesforce.android.reactagentforce

import android.content.Context
import android.Manifest
import android.content.pm.PackageManager
import androidx.core.content.ContextCompat
import android.os.Handler
import android.os.Looper
import com.facebook.react.bridge.ReadableMap
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import java.lang.reflect.Proxy
import java.util.concurrent.CancellationException

internal data class SpeechToTextSelection(val providerId: String, val options: Map<String, Any?>) {
    companion object {
        fun parse(config: ReadableMap): SpeechToTextSelection? {
            if (!config.hasKey("speechToText")) return null
            return from(config.toHashMap()["speechToText"])
        }

        fun from(value: Any?): SpeechToTextSelection {
            val raw = value as? Map<*, *> ?: invalid()
            val id = raw["providerId"] as? String ?: invalid()
            if (id.isBlank() || id != id.trim() || raw.keys.any { it != "providerId" && it != "options" }) invalid()
            val options = if (raw["options"] != null) raw["options"] as? Map<*, *> ?: invalid() else emptyMap<String, Any?>()
            @Suppress("UNCHECKED_CAST")
            return SpeechToTextSelection(id, jsonValue(options) as Map<String, Any?>)
        }

        private fun jsonValue(value: Any?): Any? = when (value) {
            null, is String, is Boolean -> value
            is Number -> value.toDouble().takeIf { it.isFinite() } ?: invalid()
            is List<*> -> value.map(::jsonValue)
            is Map<*, *> -> value.entries.associate { (key, child) -> (key as? String ?: invalid()) to jsonValue(child) }
            else -> invalid()
        }
        private fun invalid(): Nothing = throw SpeechToTextProviderException("STT_INVALID_CONFIGURATION", "speechToText requires a nonempty providerId and finite JSON object options.")
    }
}

internal class BridgeSpeechToText(
    private val classLookup: (String) -> Class<*> = { Class.forName(it) }
) {
    var selection: SpeechToTextSelection? = null; private set
    var manager: AgentforceVoiceManaging? = null; private set
    private var managed: ManagedSpeechVoiceManager? = null
    private var lease: SpeechToTextProviderLease? = null

    fun validate(next: SpeechToTextSelection?, presented: Boolean) {
        if (next != selection && presented) throw SpeechToTextProviderException("STT_PROVIDER_IN_USE", "Dismiss the conversation before changing speechToText.")
        next?.let { SpeechToTextProviders.validate(it.providerId) }
    }

    /** Stage an inactive provider before tearing down a working client. */
    fun bind(next: SpeechToTextSelection?, replacingClient: () -> Unit = {}) {
        var prepared: SpeechToTextProviderLease? = null
        var adapter: ManagedSpeechVoiceManager? = null
        var exposed: AgentforceVoiceManaging? = null
        try {
            if (next != null) {
                prepared = SpeechToTextProviders.acquire(next.providerId, next.options, lease)
                val async = prepared.provider as? AsyncSpeechToTextProvider
                if (async != null) throw SpeechToTextProviderException(
                    "STT_UNAVAILABLE", "Asynchronous finalization is disabled in the SDK 264.2.0 customer preview."
                )
                adapter = ManagedSpeechVoiceManager(prepared.provider.voiceManaging, asyncProvider = async)
                exposed = if (async == null) adapter else exposeFinalization(adapter)
            }
            replacingClient()
            dispose()
            lease = prepared; managed = adapter; manager = exposed; selection = next
        } catch (error: Exception) {
            adapter?.dispose()
            prepared?.dispose()
            throw if (error is SpeechToTextProviderException) error else SpeechToTextProviderException("STT_UNAVAILABLE", "Speech provider could not be created: ${error.message}")
        }
    }

    private fun exposeFinalization(adapter: ManagedSpeechVoiceManager): AgentforceVoiceManaging {
        val prefix = "com.salesforce.android.agentforcesdkimpl.voice."
        val capability = try {
            classLookup(prefix + "AgentforceSpeechFinalizationSupportV1")
            classLookup(prefix + "AgentforceSpeechFinalizing")
        } catch (_: ClassNotFoundException) {
            throw SpeechToTextProviderException("STT_UNAVAILABLE", "This provider requires a native SDK with asynchronous speech finalization support.")
        }
        // Only the public optional provider interface is reflected. No SDK UI internals.
        return Proxy.newProxyInstance(capability.classLoader, arrayOf(capability)) { proxy, method, args ->
            when (method.name) {
                "getSupportsSpeechFinalization" -> true
                "getSpeechFinalizationTimeoutMillis" -> adapter.finalizationTimeoutMillis
                "finishSpeech" -> {
                    @Suppress("UNCHECKED_CAST")
                    adapter.finishSpeech(args!![0] as (String?, Throwable?) -> Unit)
                    Unit
                }
                "cancelSpeech" -> { adapter.stopVoiceInput(); Unit }
                "equals" -> proxy === args?.get(0)
                "hashCode" -> System.identityHashCode(proxy)
                "toString" -> "ManagedSpeechVoiceManager(async)"
                else -> method.invoke(adapter, *(args ?: emptyArray()))
            }
        } as AgentforceVoiceManaging
    }

    fun stop() { managed?.stopVoiceInput() }
    fun dispose() {
        managed?.dispose(); managed = null; manager = null
        try { lease?.dispose() } finally { lease = null; selection = null }
    }
}

/** Revocable callbacks isolate a native provider session from the SDK's next session. */
internal class ManagedSpeechVoiceManager(
    private val engine: AgentforceVoiceManaging,
    private val permissionGranted: (Context) -> Boolean = { ContextCompat.checkSelfPermission(it, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED },
    private val dispatch: ((() -> Unit) -> Unit) = { action ->
        if (Looper.myLooper() == Looper.getMainLooper()) action() else Handler(Looper.getMainLooper()).post(action)
    },
    private val asyncProvider: AsyncSpeechToTextProvider? = null
) : AgentforceVoiceManaging {
    private var generation = 0L
    private var disposed = false
    private var stopInProgress = false
    private var active = false
    private var cancelledModelCompletion = false
    private var end: (() -> Unit)? = null
    private var finalCompletion: ((String?, Throwable?) -> Unit)? = null
    val finalizationTimeoutMillis: Long get() = asyncProvider?.speechFinalizationTimeoutMillis ?: 60_000L

    fun finishSpeech(completion: (String?, Throwable?) -> Unit) {
        val provider = asyncProvider
        if (provider == null || !active || finalCompletion != null) {
            completion(null, IllegalStateException("No active speech capture to finish.")); return
        }
        val token = generation
        finalCompletion = completion
        try {
            provider.finishSpeech { text, failure -> dispatch {
                if (active && !disposed && generation == token) {
                    val callback = finalCompletion ?: return@dispatch
                    finalCompletion = null
                    active = false; generation++
                    val ended = end; end = null
                    ended?.invoke()
                    if (failure != null) runCatching { asyncProvider?.cancelSpeech() }
                    callback(text, failure)
                }
            } }
        } catch (failure: Exception) {
            val callback = finalCompletion
            finalCompletion = null
            cancelAsync()
            callback?.invoke(null, failure)
        }
    }

    private fun cancelAsync() {
        generation++
        val hadSession = active || finalCompletion != null
        active = false
        val callback = finalCompletion; finalCompletion = null
        val ended = end; end = null
        if (hadSession) runCatching { asyncProvider?.cancelSpeech() }
        ended?.invoke()
        callback?.invoke(null, CancellationException("Speech cancelled"))
    }

    override fun isVoiceSupported(context: Context): Boolean = !disposed && runCatching { engine.isVoiceSupported(context) }.getOrDefault(false)

    override fun checkVoiceApproval(enabledCallback: () -> Unit, context: Context, warningTitle: String, warningMessage: String) {
        if (disposed || active) return
        val token = ++generation
        var delivered = false
        engine.checkVoiceApproval({ dispatch {
            if (!disposed && token == generation && !delivered && permissionGranted(context)) {
                delivered = true
                enabledCallback()
            }
        } }, context, warningTitle, warningMessage)
    }

    override fun checkOnDeviceModelAvailable(onResult: (Boolean) -> Unit) {
        val token = generation
        var delivered = false
        try {
            engine.checkOnDeviceModelAvailable { available -> dispatch {
                if (!delivered) {
                    delivered = true
                    // A cancelled query must complete without presenting a missing-model
                    // dialog or permitting the SDK's synchronous start callback to record.
                    cancelledModelCompletion = disposed || token != generation
                    try { onResult(if (cancelledModelCompletion) true else available) }
                    finally { cancelledModelCompletion = false }
                }
            } }
        } catch (_: Exception) {
            // Query failures must not be represented as a confirmed missing local model.
            dispatch { if (!delivered) {
                delivered = true
                cancelledModelCompletion = disposed || token != generation
                try { onResult(true) } finally { cancelledModelCompletion = false }
            } }
        }
    }

    override fun requestVoiceInput(updateResults: (String?) -> Unit, endSpeech: () -> Unit) {
        if (disposed || active || cancelledModelCompletion) { endSpeech(); return }
        val token = ++generation
        active = true
        end = endSpeech
        try {
            engine.requestVoiceInput({ text -> dispatch {
                if (active && finalCompletion == null && !disposed && generation == token) updateResults(text)
            } }, { dispatch {
                // A legacy Stop may report end before its final synchronous snapshot.
                // stopVoiceInput retires the capture after the engine call returns.
                if (active && finalCompletion == null && generation == token && !stopInProgress) finish()
            } })
        } catch (_: Exception) { finish() }
    }

    override fun stopVoiceInput() {
        if (asyncProvider != null) { cancelAsync(); return }
        // The SDK invokes this on main before clearing listening state. Preserve a
        // synchronous final snapshot, then revoke any asynchronous late results.
        if (stopInProgress) return
        if (!active) { generation++; return }
        stopInProgress = true
        try { runCatching { engine.stopVoiceInput() } } finally {
            finish()
            stopInProgress = false
        }
    }

    private fun finish() {
        generation++
        active = false
        val callback = end; end = null
        if (!stopInProgress) {
            stopInProgress = true
            try { runCatching { engine.stopVoiceInput() } } finally { stopInProgress = false }
        }
        callback?.invoke()
    }

    fun dispose() {
        if (disposed) return
        disposed = true
        stopVoiceInput()
    }
}
