package com.salesforce.android.reactagentforce

import android.content.Context
import com.salesforce.android.agentforcesdkimpl.voice.AgentforceVoiceManaging
import io.mockk.mockk
import org.junit.Assert.*
import org.junit.Test

private class TestSpeechEngine : AgentforceVoiceManaging {
    var results: ((String?) -> Unit)? = null
    var end: (() -> Unit)? = null
    var approve: (() -> Unit)? = null
    var model: ((Boolean) -> Unit)? = null
    var failQuery = false
    var failStart = false
    var stops = 0
    var starts = 0
    var onStop: (() -> Unit)? = null
    override fun requestVoiceInput(updateResults: (String?) -> Unit, endSpeech: () -> Unit) {
        starts++
        results = updateResults; end = endSpeech
        if (failStart) error("Engine unavailable")
    }
    override fun stopVoiceInput() { stops++; onStop?.invoke() }
    override fun isVoiceSupported(context: Context) = true
    override fun checkVoiceApproval(enabledCallback: () -> Unit, context: Context, warningTitle: String, warningMessage: String) { approve = enabledCallback }
    override fun checkOnDeviceModelAvailable(onResult: (Boolean) -> Unit) { if (failQuery) error("Query failed"); model = onResult }
}

class BridgeSpeechToTextTest {
    @Test fun `selection is order independent and JSON only`() {
        assertEquals(SpeechToTextSelection.from(mapOf("providerId" to "app", "options" to mapOf("a" to 1, "b" to true))),
            SpeechToTextSelection.from(mapOf("providerId" to "app", "options" to mapOf("b" to true, "a" to 1.0))))
        for (value in listOf(null, true, mapOf("providerId" to " "), mapOf("providerId" to "app", "options" to emptyList<Any>()), mapOf("providerId" to "app", "options" to mapOf("bad" to Double.NaN)))) {
            assertThrows(SpeechToTextProviderException::class.java) { SpeechToTextSelection.from(value) }
        }
    }

    @Test fun `denial cannot enter approved path and later permission allows a new attempt`() {
        val engine = TestSpeechEngine(); var permission = false; var approved = 0
        val adapter = ManagedSpeechVoiceManager(engine, { permission }, { it() })
        adapter.checkVoiceApproval({ approved++ }, mockk(), "", "")
        engine.approve?.invoke()
        assertEquals(0, approved)
        permission = true
        adapter.checkVoiceApproval({ approved++ }, mockk(), "", "")
        engine.approve?.invoke(); engine.approve?.invoke()
        assertEquals(1, approved)
    }

    @Test fun `snapshots precede completion and old sessions cannot overwrite text`() {
        val engine = TestSpeechEngine(); val events = mutableListOf<String>()
        val adapter = ManagedSpeechVoiceManager(engine, { true }, { it() })
        adapter.requestVoiceInput({ events.add(it ?: "") }, { events.add("end") })
        val oldResult = engine.results!!; val oldEnd = engine.end!!
        oldResult("Book"); oldResult("Book a flight"); oldEnd()
        assertEquals(listOf("Book", "Book a flight", "end"), events)
        adapter.requestVoiceInput({ events.add(it ?: "") }, { events.add("end2") })
        oldResult("stale"); oldEnd()
        engine.results?.invoke("Next request")
        adapter.stopVoiceInput(); adapter.stopVoiceInput()
        engine.results?.invoke("late")
        assertEquals(listOf("Book", "Book a flight", "end", "Next request", "end2"), events)
        assertEquals(2, engine.stops)
    }

    @Test fun `legacy Stop preserves either final callback order rejects late results and allows retry`() {
        for (endsBeforeSnapshot in listOf(false, true)) {
            val engine = TestSpeechEngine()
            val events = mutableListOf<String>()
            val adapter = ManagedSpeechVoiceManager(engine, { true }, { it() })
            adapter.requestVoiceInput({ events += it ?: "" }, { events += "end" })
            val oldResult = engine.results!!
            val oldEnd = engine.end!!
            oldResult("Partial")
            engine.onStop = {
                if (endsBeforeSnapshot) oldEnd()
                oldResult("Full final snapshot")
                if (!endsBeforeSnapshot) oldEnd()
            }

            adapter.stopVoiceInput()
            adapter.stopVoiceInput()

            assertEquals(listOf("Partial", "Full final snapshot", "end"), events)
            assertEquals(1, engine.stops)
            oldResult("Late snapshot")
            oldEnd()
            assertEquals(listOf("Partial", "Full final snapshot", "end"), events)

            engine.onStop = null
            adapter.requestVoiceInput({ events += it ?: "" }, { events += "retry-end" })
            oldResult("Old snapshot during retry")
            oldEnd()
            engine.results!!("Fresh capture")
            assertEquals(listOf("Partial", "Full final snapshot", "end", "Fresh capture"), events)
            adapter.stopVoiceInput()
            assertEquals("retry-end", events.last())
            assertEquals(2, engine.starts)
            assertEquals(2, engine.stops)
            adapter.dispose()
        }
    }

    @Test fun `missing models query failures and cancelled queries complete without starting capture`() {
        val engine = TestSpeechEngine(); val results = mutableListOf<Boolean>()
        val adapter = ManagedSpeechVoiceManager(engine, { true }, { it() })
        adapter.checkOnDeviceModelAvailable { results.add(it) }; engine.model?.invoke(false)
        assertEquals(listOf(false), results)
        engine.failQuery = true
        adapter.checkOnDeviceModelAvailable { results.add(it) }
        assertEquals(listOf(false, true), results)
        engine.failQuery = false
        adapter.checkOnDeviceModelAvailable {
            results.add(it)
            if (it) adapter.requestVoiceInput({}, {})
        }
        adapter.stopVoiceInput()
        engine.model?.invoke(true)
        assertEquals(0, engine.starts)
        assertEquals(listOf(false, true, true), results)
    }

    @Test fun `callbacks are dispatched and disposal revokes queued updates`() {
        val queue = mutableListOf<() -> Unit>(); val values = mutableListOf<String?>(); var ends = 0
        val engine = TestSpeechEngine()
        val adapter = ManagedSpeechVoiceManager(engine, { true }, { queue.add(it); Unit })
        adapter.requestVoiceInput({ values.add(it) }, { ends++ })
        engine.results?.invoke("queued")
        adapter.dispose(); queue.forEach { it() }
        assertTrue(values.isEmpty()); assertEquals(1, ends)
        adapter.dispose(); assertEquals(1, engine.stops)
    }

    @Test fun `runtime startup failure ends once and next session can start`() {
        val engine = TestSpeechEngine(); var ends = 0
        val adapter = ManagedSpeechVoiceManager(engine, { true }, { it() })
        engine.failStart = true
        adapter.requestVoiceInput({}, { ends++ })
        assertEquals(1, ends)
        engine.failStart = false
        adapter.requestVoiceInput({}, { ends++ })
        engine.end?.invoke(); engine.end?.invoke()
        assertEquals(2, ends)
    }
}


private class AsyncTestProvider : AsyncSpeechToTextProvider {
    val engine = TestSpeechEngine()
    override val voiceManaging: AgentforceVoiceManaging get() = engine
    var callback: ((String?, Throwable?) -> Unit)? = null
    var cancels = 0
    override fun finishSpeech(completion: (String?, Throwable?) -> Unit) { callback = completion }
    override fun cancelSpeech() { cancels++ }
    override fun dispose() {}
}

class AsyncSpeechVoiceManagerTest {
    @Test fun `finish waits through capture end and delivers only one full result`() {
        val provider = AsyncTestProvider()
        val adapter = ManagedSpeechVoiceManager(provider.engine, { true }, { it() }, provider)
        val values = mutableListOf<String?>()
        var ends = 0
        adapter.requestVoiceInput({ fail("Legacy result accepted while finishing") }, { ends++ })
        val oldResult = provider.engine.results!!
        val oldEnd = provider.engine.end!!
        adapter.finishSpeech { text, failure -> assertNull(failure); values += text }
        oldEnd(); oldResult("Legacy")
        assertEquals(0, ends)
        provider.callback!!("Final full utterance", null)
        provider.callback!!("Duplicate", null)
        assertEquals(listOf("Final full utterance"), values)
        assertEquals(1, ends)
        adapter.requestVoiceInput({}, {})
        oldResult("Old"); oldEnd()
        provider.callback!!("Old final", null)
        assertEquals(listOf("Final full utterance"), values)
        adapter.dispose()
    }

    @Test fun `cancellation revokes queued final result before disposal`() {
        val queue = mutableListOf<() -> Unit>()
        val provider = AsyncTestProvider()
        val adapter = ManagedSpeechVoiceManager(provider.engine, { true }, { queue += it }, provider)
        adapter.requestVoiceInput({}, {})
        var completions = 0
        adapter.finishSpeech { text, error -> assertNull(text); assertTrue(error is java.util.concurrent.CancellationException); completions++ }
        provider.callback!!("Queued", null)
        adapter.dispose()
        queue.forEach { it() }
        provider.callback!!("Late", null)
        assertEquals(1, completions)
        assertEquals(1, provider.cancels)
    }
}
