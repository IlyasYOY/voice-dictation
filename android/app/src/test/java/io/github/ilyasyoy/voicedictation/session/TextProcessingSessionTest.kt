package io.github.ilyasyoy.voicedictation.session

import io.github.ilyasyoy.voicedictation.data.*
import io.github.ilyasyoy.voicedictation.floating.*
import java.io.File
import java.io.IOException
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.test.*
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

@OptIn(ExperimentalCoroutinesApi::class)
class TextProcessingSessionTest {
    @get:Rule val temporary = TemporaryFolder()
    private fun repository() = RecordingRepository(File(temporary.root, "recordings"))
    private class Capture(val repository: RecordingRepository) : AudioRecorder {
        lateinit var audio: File
        override fun start(onLimit: () -> Unit) { audio = repository.allocate().apply { writeText("synthetic audio") } }
        override fun stop() = audio.also { repository.finalized(it, 2) }
        override fun cancel() = Unit
    }
    @Test fun rawIsDurableBeforeSecondRequestAndOnlyProcessedResultIsInsertionEligible() = runTest {
        val repository = repository(); val recorder = Capture(repository)
        val response = CompletableDeferred<String>(); var uploads = 0; var processes = 0
        val results = mutableListOf<String>()
        val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> uploads++; "Original words" },
            recordings = StoredRecordingRetention(repository, true),
            processingSettings = { TextProcessingSettings(true, reasoningByModel = mapOf(TextModels.LUNA to "low")) },
            textProcessor = TextProcessor { original, key, settings ->
                assertEquals("low", settings.reasoningEffort)
                processes++; assertEquals("Original words", original); assertEquals("synthetic", key)
                assertEquals("Original words", repository().records().single().transcript)
                assertTrue(repository().pending().isEmpty()); response.await()
            })
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            session.state.collect { if (it.phase == Phase.RESULT) results += it.text }
        }
        session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
        assertEquals(Phase.PROCESSING, session.state.value.phase); assertTrue(session.state.value.audioBusy)
        assertTrue(results.isEmpty()); assertEquals(1, uploads); assertEquals(1, processes)
        repeat(3) { session.stop(); session.retry() }; runCurrent()
        response.complete("Edited words"); runCurrent()
        assertEquals(listOf("Edited words"), results)
        val saved = repository().records().single()
        assertEquals("Original words", saved.transcript); assertEquals("Edited words", saved.processedText)
        assertEquals("Edited words", repository().savedText(RecordingTextSlot.MAIN))
        assertEquals(1, uploads); assertEquals(1, processes); assertTrue(recorder.audio.exists()); session.close()
    }
    @Test fun conservativeSkipPersistsOriginalAndManualProcessingStillWorks() = runTest {
        val repository = repository(); val recorder = Capture(repository)
        val decision = CompletableDeferred<Boolean>()
        val results = mutableListOf<String>()
        var checks = 0
        val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> "Keep this." },
            recordings = StoredRecordingRetention(repository, true),
            processingSettings = { TextProcessingSettings(true, onlyWhenNeeded = true) },
            textProcessor = TextProcessor { _, _, _ -> error("Skip must not edit") },
            textEditingDecision = TextEditingDecision { original, _, _ ->
                checks++
                assertEquals("Keep this.", original)
                assertEquals(original, repository().records().single().transcript)
                decision.await()
            })
        backgroundScope.launch(UnconfinedTestDispatcher(testScheduler)) {
            session.state.collect { if (it.phase == Phase.RESULT) results += it.text }
        }
        session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
        assertFalse(session.state.value.checkingEdit)
        advanceTimeBy(160); runCurrent()
        assertTrue(session.state.value.checkingEdit)
        assertTrue(session.state.value.audioBusy); assertTrue(results.isEmpty())
        decision.complete(true); runCurrent()
        assertEquals(1, checks)
        assertEquals(listOf("Keep this."), results)
        assertTrue(session.state.value.editingSkipped); assertFalse(session.state.value.checkingEdit)
        val saved = repository().records().single()
        assertTrue(saved.editingSkipped)
        assertEquals("", saved.processedText)
        assertEquals("Keep this.", repository().savedText(RecordingTextSlot.MAIN))
        val manual = TextProcessingSettings(true, onlyWhenNeeded = true, reasoningByModel = mapOf(TextModels.LUNA to "high"))
        val edited = processSavedText(repository, saved.id, manual,
            loadKey = { "synthetic" }, processor = TextProcessor { original, _, settings ->
                assertEquals("high", settings.reasoningEffort)
                "$original Edited."
            })
        assertEquals("Keep this. Edited.", edited)
        assertFalse(repository().records().single().editingSkipped)
        assertEquals(1, checks)
        session.close()
    }

    @Test fun gateFailureFallsBackOnceAndLocalRecognitionDoesNotCheckOrEdit() = runTest {
        var checks = 0
        var edits = 0
        var cloudCalls = 0
        for (mode in listOf("online", "offline", "fallback")) {
            val repository = RecordingRepository(File(temporary.root, "records-$mode"))
            val session = DictationSession(backgroundScope, Capture(repository), Transcriber { _, _ ->
                cloudCalls++
                if (mode == "fallback") throw ApiFailure(503)
                "Cloud transcript"
            },
                recordings = StoredRecordingRetention(repository),
                processingSettings = { TextProcessingSettings(true, onlyWhenNeeded = true) },
                textProcessor = TextProcessor { _, _, _ -> edits++; "Edited." },
                localTranscriber = { "Local transcript" }, localReady = { true }, localOnly = { mode == "offline" },
                textEditingDecision = TextEditingDecision { _, _, _ -> checks++; throw IOException("synthetic timeout") })
            session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
            assertEquals(Phase.RESULT, session.state.value.phase)
            assertEquals(if (mode == "online") "Edited." else "Local transcript", session.state.value.text)
            assertEquals(mode != "online", repository.records().single().onDevice)
            assertFalse(repository.records().single().editingSkipped)
            session.close()
        }
        assertEquals(1, checks); assertEquals(1, edits); assertEquals(2, cloudCalls)
    }

    @Test fun cancellingDuringCheckDoesNotLaunchEditOrPublishSkip() = runTest {
        val repository = repository(); val decision = CompletableDeferred<Boolean>()
        val session = DictationSession(backgroundScope, Capture(repository), Transcriber { _, _ -> "Original." },
            recordings = StoredRecordingRetention(repository),
            processingSettings = { TextProcessingSettings(true, onlyWhenNeeded = true) },
            textProcessor = TextProcessor { _, _, _ -> error("Cancelled check must not edit") },
            textEditingDecision = TextEditingDecision { _, _, _ -> withContext(NonCancellable) { decision.await() } })
        session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
        advanceTimeBy(160); runCurrent()
        assertTrue(session.state.value.checkingEdit)
        session.cancel(); decision.complete(false); runCurrent()
        val saved = repository.records().single()
        assertEquals(TextProcessingStatus.INTERRUPTED, saved.processingStatus)
        assertFalse(saved.editingSkipped); assertFalse(session.state.value.checkingEdit)
        session.close()
    }
    @Test fun secondRequestFailureNeverBecomesAudioRetryOrPublishesIntermediateResult() = runTest {
        val repository = repository(); val recorder = Capture(repository); var calls = 0
        val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> "Keep the original" },
            recordings = StoredRecordingRetention(repository), processingSettings = { TextProcessingSettings(true) },
            textProcessor = TextProcessor { _, _, _ -> calls++; throw IOException("synthetic failure") })
        session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
        assertEquals(Phase.ERROR, session.state.value.phase); assertTrue(session.state.value.processingFailed)
        assertEquals("Keep the original", session.state.value.text); assertFalse(session.state.value.canRetry)
        repeat(3) { session.retry(); runCurrent() }; assertEquals(1, calls)
        assertEquals(SavedRecordingStatus.COMPLETE, repository().records().single().status)
        assertEquals(TextProcessingStatus.FAILED, repository().records().single().processingStatus)
        assertTrue(repository().pending().isEmpty()); session.close()
    }
    @Test fun cancellationCloseAndNewRecordingInvalidateNonCooperativeLateResult() = runTest {
        for (close in listOf(false, true)) {
            val root = File(temporary.root, "records-$close"); val repository = RecordingRepository(root); val recorder = Capture(repository)
            val response = CompletableDeferred<String>()
            val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> "Original" },
                recordings = StoredRecordingRetention(repository), processingSettings = { TextProcessingSettings(true) },
                textProcessor = TextProcessor { _, _, _ -> withContext(NonCancellable) { response.await() } })
            session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
            val originalId = repository.records().single().id
            if (close) session.close() else session.cancel()
            assertEquals(TextProcessingStatus.INTERRUPTED, repository.records().single().processingStatus)
            if (!close) session.start(true)
            response.complete("Too late"); runCurrent()
            assertEquals("", repository.record(originalId)!!.processedText)
            assertEquals("Original", repository.record(originalId)!!.transcript)
            if (!close) { assertEquals(Phase.RECORDING, session.state.value.phase); session.close() }
        }
    }
    @Test fun disabledMeansNoSecondCallAndOptionsAreSnapshottedForTheAttempt() = runTest {
        val repository = repository(); val recorder = Capture(repository); var calls = 0
        var options = TextProcessingSettings()
        val raw = CompletableDeferred<String>()
        val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> raw.await() },
            recordings = StoredRecordingRetention(repository), processingSettings = { options },
            textProcessor = TextProcessor { _, _, _ -> calls++; "Unexpected" })
        session.setKey("synthetic"); session.start(true); session.stop(); runCurrent()
        options = options.copy(enabled = true); raw.complete("Unchanged"); runCurrent()
        assertEquals(Phase.RESULT, session.state.value.phase); assertEquals("Unchanged", session.state.value.text)
        assertEquals(0, calls); session.close()
    }
    @Test fun floatingLeaseCoversTranscriptionAndTextProcessingWithoutGapAndReleasesOnFailure() = runTest {
        val repository = repository(); val recorder = Capture(repository); val response = CompletableDeferred<String>()
        val session = DictationSession(backgroundScope, recorder, Transcriber { _, _ -> "Original" },
            recordings = StoredRecordingRetention(repository), processingSettings = { TextProcessingSettings(true) },
            textProcessor = TextProcessor { _, _, _ -> response.await() })
        session.setKey("synthetic")
        val editor = EditorToken("test.editor", 1, "body", 1, 7, 7, false, false, 0x20001, 0, -1, -1)
        val lease = mutableListOf<Boolean>()
        val capture = FloatingCapture(backgroundScope, session, editor,
            { FloatingEnvironment(editor, true, true, true, true, true) }, {}, {}, { lease += it })
        capture.start(); runCurrent(); session.stop(); runCurrent()
        assertEquals(Phase.PROCESSING, session.state.value.phase); assertEquals(listOf(true), lease)
        response.completeExceptionally(IOException()); runCurrent()
        assertEquals(listOf(true, false), lease); capture.close()
    }
}
