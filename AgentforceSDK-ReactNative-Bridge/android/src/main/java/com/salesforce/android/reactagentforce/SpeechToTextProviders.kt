package com.salesforce.android.reactagentforce

import android.os.Looper
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import java.util.UUID

/** App-owned adapter. All calls occur on the main thread. */
interface SpeechToTextProvider {
    val voiceManaging: AgentforceVoiceManaging
    /** Stop capture, invalidate callbacks, and release resources. Must be idempotent. */
    fun dispose()
}

/** Reserved asynchronous lifecycle; selecting it is disabled in the SDK 264.2.0 customer preview. */
interface AsyncSpeechToTextProvider : SpeechToTextProvider {
    val speechFinalizationTimeoutMillis: Long get() = 60_000L
    /** Release capture promptly; complete once on any thread with a full utterance or failure. */
    fun finishSpeech(completion: (String?, Throwable?) -> Unit)
    /** Invalidate capture and pending service work. Must be idempotent. */
    fun cancelSpeech()
}

fun interface SpeechToTextProviderFactory {
    /** Validate JSON options and create a fresh, inactive provider; do not start capture. */
    fun makeProvider(options: Map<String, Any?>): SpeechToTextProvider
}

class SpeechToTextProviderException(val code: String, message: String) : IllegalArgumentException(message)

/** Native registration only; selection also requires platform bridge support. */
object SpeechToTextProviders {
    private val factories = mutableMapOf<String, SpeechToTextProviderFactory>()
    private val acquired = mutableMapOf<String, MutableSet<UUID>>()

    fun register(providerId: String, factory: SpeechToTextProviderFactory) {
        checkMainThread()
        if (providerId.isBlank() || providerId != providerId.trim()) {
            throw SpeechToTextProviderException("STT_INVALID_CONFIGURATION", "Use a nonempty provider ID without surrounding whitespace.")
        }
        if (factories.containsKey(providerId)) {
            throw SpeechToTextProviderException("STT_INVALID_CONFIGURATION", "Provider ID is already registered; unregister it before replacing its factory.")
        }
        factories[providerId] = factory
    }

    fun unregister(providerId: String) {
        checkMainThread()
        if (providerId in acquired) {
            throw SpeechToTextProviderException("STT_PROVIDER_IN_USE", "Dismiss the conversation and configure without this provider before unregistering it.")
        }
        factories.remove(providerId)
    }

    internal fun validate(providerId: String) {
        checkMainThread()
        if (!factories.containsKey(providerId)) throw SpeechToTextProviderException("STT_UNKNOWN_PROVIDER", "Register the selected speech provider before configuring Agentforce.")
    }

    internal fun acquire(providerId: String, options: Map<String, Any?>, replacing: SpeechToTextProviderLease? = null): SpeechToTextProviderLease {
        checkMainThread()
        val reservations = acquired[providerId].orEmpty()
        val ownsPrevious = replacing?.let {
            it.providerId == providerId && reservations.size == 1 && it.identifier in reservations
        } ?: false
        if (reservations.isNotEmpty() && !ownsPrevious) {
            throw SpeechToTextProviderException("STT_PROVIDER_IN_USE", "Dispose the previous provider before acquiring another instance.")
        }
        val factory = factories[providerId] ?: throw SpeechToTextProviderException(
            "STT_UNKNOWN_PROVIDER", "Register the selected speech provider in the native app before configuring Agentforce."
        )
        val identifier = UUID.randomUUID()
        acquired.getOrPut(providerId) { mutableSetOf() }.add(identifier)
        val release = {
            acquired[providerId]?.remove(identifier)
            if (acquired[providerId]?.isEmpty() == true) acquired.remove(providerId)
            Unit
        }
        try {
            return SpeechToTextProviderLease(providerId, identifier, factory.makeProvider(options), release)
        } catch (error: Throwable) {
            release()
            throw error
        }
    }

    internal fun checkMainThread() {
        check(Looper.myLooper() == Looper.getMainLooper()) { "Speech provider operations must run on the main thread." }
    }
}

internal class SpeechToTextProviderLease(
    val providerId: String,
    val identifier: UUID,
    val provider: SpeechToTextProvider,
    private var release: (() -> Unit)?
) {
    fun dispose() {
        SpeechToTextProviders.checkMainThread()
        val callback = release ?: return
        release = null
        try {
            provider.dispose()
        } finally {
            callback()
        }
    }
}
