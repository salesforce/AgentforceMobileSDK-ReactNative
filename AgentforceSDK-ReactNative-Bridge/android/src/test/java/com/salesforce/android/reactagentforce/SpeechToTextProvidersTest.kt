package com.salesforce.android.reactagentforce

import android.os.Looper
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import io.mockk.every
import io.mockk.mockk
import io.mockk.mockkStatic
import io.mockk.unmockkStatic
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

class SpeechToTextProvidersTest {
    private val id = "test.dictation"
    private var disposals = 0
    private val provider = object : SpeechToTextProvider {
        override val voiceManaging = mockk<AgentforceVoiceManaging>()
        override fun dispose() { disposals++ }
    }

    @Before fun setup() {
        mockkStatic(Looper::class)
        val main = mockk<Looper>()
        every { Looper.getMainLooper() } returns main
        every { Looper.myLooper() } returns main
    }

    @After fun cleanup() {
        SpeechToTextProviders.unregister(id)
        unmockkStatic(Looper::class)
    }

    private fun assertCode(code: String, action: () -> Unit) {
        try { action(); fail("Expected $code") }
        catch (error: SpeechToTextProviderException) { assertEquals(code, error.code) }
    }

    @Test fun `unregistered and invalid IDs fail`() {
        assertCode("STT_UNKNOWN_PROVIDER") { SpeechToTextProviders.acquire(id, emptyMap()) }
        assertCode("STT_INVALID_CONFIGURATION") { SpeechToTextProviders.register(" ") { provider } }
    }

    @Test fun `lease protects registration and disposes once before reuse`() {
        var received: Map<String, Any?>? = null
        SpeechToTextProviders.register(id) { options -> received = options; provider }
        assertCode("STT_INVALID_CONFIGURATION") { SpeechToTextProviders.register(id) { provider } }
        val lease = SpeechToTextProviders.acquire(id, mapOf("locale" to "en-US", "extra" to null))
        assertEquals(mapOf("locale" to "en-US", "extra" to null), received)
        try {
            assertCode("STT_PROVIDER_IN_USE") { SpeechToTextProviders.unregister(id) }
            assertCode("STT_PROVIDER_IN_USE") { SpeechToTextProviders.acquire(id, emptyMap()) }
        } finally { lease.dispose(); lease.dispose() }
        assertEquals(1, disposals)
        SpeechToTextProviders.acquire(id, emptyMap()).dispose()
        assertEquals(2, disposals)
    }

    @Test fun `factory failure releases reservation for retry`() {
        var fail = true
        SpeechToTextProviders.register(id) {
            if (fail) throw IllegalArgumentException("Engine unavailable")
            provider
        }
        assertThrows(IllegalArgumentException::class.java) { SpeechToTextProviders.acquire(id, emptyMap()) }
        fail = false
        SpeechToTextProviders.acquire(id, emptyMap()).dispose()
        assertEquals(1, disposals)
    }
    @Test fun `binding rejects active changes and releases its provider for reconfiguration`() {
        var created = 0
        SpeechToTextProviders.register(id) { created++; provider }
        val binding = BridgeSpeechToText()
        val first = SpeechToTextSelection(id, mapOf("locale" to "en-US"))
        binding.validate(first, false)
        binding.bind(first)
        assertNotNull(binding.manager)
        assertEquals(1, created)
        binding.validate(first, true)
        assertCode("STT_PROVIDER_IN_USE") { binding.validate(first.copy(options = emptyMap()), true) }
        binding.bind(first.copy(options = emptyMap()))
        assertEquals(2, created)
        assertEquals(1, disposals)
        binding.bind(null)
        assertNull(binding.manager)
        assertEquals(2, disposals)
        SpeechToTextProviders.unregister(id)
    }

    @Test fun `customer preview rejects async provider before tearing down the existing client`() {
        val binding = BridgeSpeechToText { throw ClassNotFoundException(it) }
        var async = false
        var unsupportedDisposed = 0
        SpeechToTextProviders.register(id) {
            if (!async) provider else object : AsyncSpeechToTextProvider {
                override val voiceManaging = mockk<AgentforceVoiceManaging>(relaxed = true)
                override fun finishSpeech(completion: (String?, Throwable?) -> Unit) {}
                override fun cancelSpeech() {}
                override fun dispose() { unsupportedDisposed++ }
            }
        }
        val original = SpeechToTextSelection(id, emptyMap())
        binding.bind(original)
        val oldManager = binding.manager
        async = true
        var teardown = false
        assertCode("STT_UNAVAILABLE") { binding.bind(original.copy(options = mapOf("async" to true))) { teardown = true } }
        assertFalse(teardown)
        assertSame(oldManager, binding.manager)
        assertEquals(original, binding.selection)
        assertEquals(0, disposals)
        assertEquals(1, unsupportedDisposed)
        binding.dispose()
    }

}
