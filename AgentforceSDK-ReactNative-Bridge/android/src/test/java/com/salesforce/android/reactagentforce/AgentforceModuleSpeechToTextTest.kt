package com.salesforce.android.reactagentforce

import android.app.Application
import android.content.SharedPreferences
import android.os.Looper
import androidx.compose.runtime.mutableStateOf
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.JavaOnlyMap
import com.facebook.react.bridge.Promise
import com.facebook.react.bridge.ReactApplicationContext
import com.facebook.react.bridge.ReadableMap
import com.salesforce.android.agentforcesdkimpl.AgentforceClient
import com.salesforce.android.agentforcesdkimpl.AgentforceConversation
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import com.salesforce.android.agentforceservice.AgentforceAuthCredentials
import com.salesforce.android.reactagentforce.models.AgentMode
import com.salesforce.android.reactagentforce.models.EmployeeAgentModeConfig
import com.salesforce.android.reactagentforce.models.EmployeeAuthentication
import com.salesforce.android.reactagentforce.models.VoiceOptionsSnapshot
import com.salesforce.android.reactagentforce.providers.UnifiedCredentialProvider
import io.mockk.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class AgentforceModuleSpeechToTextTest {
    private val dispatcher = StandardTestDispatcher()
    @Before fun setup() {
        Dispatchers.setMain(dispatcher)
        mockkStatic(Looper::class)
        val main = mockk<Looper>()
        every { Looper.getMainLooper() } returns main
        every { Looper.myLooper() } returns main
    }
    @After fun cleanup() {
        AgentforceClientHolder.clear()
        unmockkAll()
        Dispatchers.resetMain()
    }
    @Test fun `service factory failure preserves working provider`() = runTest(dispatcher) { checkFailure("service", factoryFails = true) }
    @Test fun `employee factory failure preserves working provider`() = runTest(dispatcher) { checkFailure("employee", factoryFails = true) }
    @Test fun `service disabled async provider preserves working provider`() = runTest(dispatcher) { checkFailure("service") }
    @Test fun `employee disabled async provider preserves working provider`() = runTest(dispatcher) { checkFailure("employee") }
    @Test fun `service teardown failure disposes abandoned bindings`() = runTest(dispatcher) { checkFailure("service", teardownFails = true) }
    @Test fun `employee teardown failure disposes abandoned bindings`() = runTest(dispatcher) { checkFailure("employee", teardownFails = true) }

    @Test fun `employee token rotation reuses client conversation and speech binding`() = runTest(dispatcher) {
        val (context, _) = makeContext()
        mockkStatic(Arguments::class)
        every { Arguments.createMap() } answers { JavaOnlyMap() }
        mockkObject(AgentforceConversationOverlay)
        every { AgentforceConversationOverlay.isVisible } returns mutableStateOf(true)
        every { AgentforceConversationOverlay.destroy() } just Runs
        val module = AgentforceModule(context)
        val credentials = AgentforceModule::class.java.getDeclaredField("credentialProvider").run {
            isAccessible = true
            get(module) as UnifiedCredentialProvider
        }
        val originalConfig = EmployeeAgentModeConfig(
            instanceUrl = "https://example.my.salesforce.com", organizationId = "test-org",
            userId = "test-user", agentId = "test-agent", accessToken = "",
            authentication = EmployeeAuthentication.DirectOAuth("original-token")
        )
        credentials.configure(originalConfig)
        val modeField = AgentforceModule::class.java.getDeclaredField("currentMode").apply { isAccessible = true }
        val mode = AgentMode.Employee(originalConfig)
        modeField.set(module, mode)
        // Seed an installed client's creation-time settings; rotate its token through the module.
        val applied = originalConfig.clientConfigurationPlan(
            requestedEnableMultiAgent = false, enableMultiModalInput = false, enablePDFUpload = false,
            enableVoice = false, voiceOptions = VoiceOptionsSnapshot(null, false, false), internalFlags = emptyMap()
        )
        AgentforceModule::class.java.getDeclaredField("appliedEmployeeConfiguration").apply {
            isAccessible = true
            set(module, applied)
        }
        val binding = BridgeSpeechToText()
        AgentforceModule::class.java.getDeclaredField("speechToText").apply { isAccessible = true; set(module, binding) }
        val providerId = "test.employee.token-rotation"
        val engine = mockk<AgentforceVoiceManaging>(relaxed = true)
        var publish: ((String?) -> Unit)? = null
        every { engine.requestVoiceInput(any(), any()) } answers { publish = firstArg() }
        var creations = 0
        var disposals = 0
        SpeechToTextProviders.register(providerId) {
            creations++
            object : SpeechToTextProvider {
                override val voiceManaging = engine
                override fun dispose() { disposals++ }
            }
        }
        try {
            val selection = SpeechToTextSelection(providerId, emptyMap())
            binding.bind(selection)
            val manager = binding.manager!!
            var transcript: String? = null
            manager.requestVoiceInput({ transcript = it }, {})
            val client = mockk<AgentforceClient>(relaxed = true)
            val conversation = mockk<AgentforceConversation>(relaxed = true)
            AgentforceClientHolder.setClient(client)
            AgentforceClientHolder.setMode(mode)
            AgentforceClientHolder.setConversation(conversation)
            val config = JavaOnlyMap.of(
                "type", "employee", "instanceUrl", originalConfig.instanceUrl,
                "organizationId", originalConfig.organizationId, "userId", originalConfig.userId,
                "agentId", originalConfig.agentId, "featureFlags", JavaOnlyMap(),
                "authentication", JavaOnlyMap.of("source", "direct", "type", "oauth", "accessToken", "rotated-token"),
                "speechToText", hashMapOf<String, Any?>("providerId" to providerId)
            )
            val promise = mockk<Promise>(relaxed = true)

            module.configure(config, promise)
            dispatcher.scheduler.runCurrent()

            val response = slot<Any>()
            verify(exactly = 1) { promise.resolve(capture(response)) }
            val result = response.captured as ReadableMap
            assertTrue(result.getBoolean("success"))
            assertEquals("employee", result.getString("mode"))
            assertEquals(AgentforceAuthCredentials.OAuth("rotated-token", "test-org", "test-user"), credentials.getAuthCredentials())
            val updatedMode = AgentMode.Employee(EmployeeAgentModeConfig.fromReadableMap(config)!!)
            assertEquals(updatedMode, credentials.mode)
            assertEquals(updatedMode, modeField.get(module))
            assertEquals(updatedMode, AgentforceClientHolder.currentMode)
            assertSame(client, AgentforceClientHolder.agentforceClient)
            assertSame(conversation, AgentforceClientHolder.currentConversation)
            assertSame(manager, binding.manager)
            assertEquals(selection, binding.selection)
            assertEquals(1, creations)
            assertEquals(0, disposals)
            verify(exactly = 0) { AgentforceConversationOverlay.destroy() }
            publish!!("Still capturing after token rotation")
            assertEquals("Still capturing after token rotation", transcript)
        } finally {
            binding.dispose()
            module.invalidate()
            SpeechToTextProviders.unregister(providerId)
        }
    }

    private fun makeContext(): Pair<ReactApplicationContext, SharedPreferences.Editor> {
        val context = mockk<ReactApplicationContext>(relaxed = true)
        val application = mockk<Application>(relaxed = true)
        val preferences = mockk<SharedPreferences>(relaxed = true)
        val editor = mockk<SharedPreferences.Editor>(relaxed = true)
        every { context.applicationContext } returns application
        every { context.currentActivity } returns null
        every { context.getSharedPreferences(any(), any()) } returns preferences
        every { preferences.edit() } returns editor
        every { editor.putString(any(), any()) } returns editor
        every { editor.putBoolean(any(), any()) } returns editor
        every { preferences.getBoolean(any(), any()) } answers { secondArg() }
        every { preferences.all } returns emptyMap()
        return context to editor
    }

    private fun checkFailure(type: String, factoryFails: Boolean = false, teardownFails: Boolean = false) {
        val (context, editor) = makeContext()
        val module = AgentforceModule(context)
        val credentials = AgentforceModule::class.java.getDeclaredField("credentialProvider").run {
            isAccessible = true
            get(module) as UnifiedCredentialProvider
        }
        val originalConfig = EmployeeAgentModeConfig(
            instanceUrl = "https://original.my.salesforce.com", organizationId = "original-org",
            userId = "original-user", agentId = "original-agent", accessToken = "original-token",
            authentication = EmployeeAuthentication.DirectOAuth("original-token")
        )
        credentials.configure(originalConfig)
        val originalMode = AgentMode.Employee(originalConfig)
        val modeField = AgentforceModule::class.java.getDeclaredField("currentMode").apply { isAccessible = true }
        modeField.set(module, originalMode)
        val originalCredentials = credentials.getAuthCredentials()
        val binding = BridgeSpeechToText { throw ClassNotFoundException(it) }
        // Exercise the real configure callers with a binding that models an older SDK.
        AgentforceModule::class.java.getDeclaredField("speechToText").apply { isAccessible = true; set(module, binding) }
        val oldId = "test.working.$type"
        val nextId = "test.replacement.$type"
        val engine = mockk<AgentforceVoiceManaging>(relaxed = true)
        var publish: ((String?) -> Unit)? = null
        every { engine.requestVoiceInput(any(), any()) } answers { publish = firstArg() }
        var oldDisposals = 0
        var newDisposals = 0
        var created = 0
        SpeechToTextProviders.register(oldId) {
            object : SpeechToTextProvider {
                override val voiceManaging = engine
                override fun dispose() { oldDisposals++ }
            }
        }
        SpeechToTextProviders.register(nextId) {
            created++
            if (factoryFails) throw IllegalArgumentException("Replacement unavailable")
            if (teardownFails) object : SpeechToTextProvider {
                override val voiceManaging = mockk<AgentforceVoiceManaging>(relaxed = true)
                override fun dispose() { newDisposals++ }
            } else object : AsyncSpeechToTextProvider {
                override val voiceManaging = mockk<AgentforceVoiceManaging>(relaxed = true)
                override fun finishSpeech(completion: (String?, Throwable?) -> Unit) {}
                override fun cancelSpeech() {}
                override fun dispose() { newDisposals++ }
            }
        }
        try {
            val original = SpeechToTextSelection(oldId, emptyMap())
            binding.bind(original)
            val manager = binding.manager!!
            var text: String? = null
            manager.requestVoiceInput({ text = it }, {})
            val client = mockk<AgentforceClient>(relaxed = true)
            AgentforceClientHolder.setClient(client)
            if (teardownFails) {
                mockkObject(AgentforceConversationOverlay)
                every { AgentforceConversationOverlay.destroy() } throws IllegalStateException("Teardown failed")
            }
            val config = JavaOnlyMap.of(
                "type", type, "serviceApiURL", "https://example.my.salesforce-scrt.com",
                "esDeveloperName", "Support", "instanceUrl", "https://example.my.salesforce.com",
                "organizationId", "test-org", "userId", "test-user", "accessToken", "test-token",
                "speechToText", hashMapOf<String, Any?>("providerId" to nextId)
            )
            val promise = mockk<Promise>(relaxed = true)
            module.configure(config, promise)
            dispatcher.scheduler.runCurrent()
            assertEquals("Replacement factory reached", 1, created)
            verify(exactly = 1) { promise.reject("STT_UNAVAILABLE", any<String>(), any<Throwable>()) }
            verify(exactly = 0) { promise.resolve(any()) }
            if (teardownFails) {
                assertNull(binding.manager)
                assertEquals(1, oldDisposals)
                assertEquals(1, newDisposals)
            } else {
                assertSame(originalMode, modeField.get(module))
                assertEquals(originalMode, credentials.mode)
                assertEquals(originalCredentials, credentials.getAuthCredentials())
                verify(exactly = 0) { editor.putString(any(), any()) }
                verify(exactly = 0) { editor.putBoolean(any(), any()) }
                assertSame(client, AgentforceClientHolder.agentforceClient)
                assertSame(manager, binding.manager)
                assertEquals(original, binding.selection)
                assertEquals(0, oldDisposals)
                assertEquals(if (factoryFails) 0 else 1, newDisposals)
                publish!!("Still working")
                assertEquals("Still working", text)
            }
        } finally {
            binding.dispose()
            module.invalidate()
            SpeechToTextProviders.unregister(oldId)
            SpeechToTextProviders.unregister(nextId)
        }
    }
}
