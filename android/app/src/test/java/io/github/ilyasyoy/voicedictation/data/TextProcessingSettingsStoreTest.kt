package io.github.ilyasyoy.voicedictation.data

import java.io.File
import java.io.IOException
import org.junit.*
import org.junit.Assert.*
import org.junit.rules.TemporaryFolder

class TextProcessingSettingsStoreTest {
    @get:Rule val temporary = TemporaryFolder()
    @Test fun absentSettingsAreDisabledAndExplicitSaveRestoresAsOneSnapshot() {
        val file = File(temporary.root, "processing.properties")
        assertFalse(TextProcessingSettingsStore(file).read().enabled)
        assertEquals("gpt-6-luna", TextProcessingSettingsStore(file).read().model)
        val desired = TextProcessingSettings(true, "gpt-4.1-nano", "Исправь пунктуацию")
        TextProcessingSettingsStore(file).save(desired)
        assertEquals(desired, TextProcessingSettingsStore(file).read())
    }
    @Test fun legacySettingsUseStandardAndFastPreferenceSurvivesReopening() {
        val file = File(temporary.root, "processing.properties")
        file.writeText("format=1\nenabled=true\nmodel=gpt-6-luna\nprompt=Keep punctuation\n")
        val store = TextProcessingSettingsStore(file)
        val legacy = store.read()
        assertTrue(legacy.enabled)
        assertFalse(legacy.lunaFastMode)
        assertFalse(legacy.onlyWhenNeeded)
        assertTrue(legacy.reasoningByModel.isEmpty())
        store.save(legacy.copy(lunaFastMode = true, onlyWhenNeeded = true))
        assertEquals(legacy.copy(lunaFastMode = true, onlyWhenNeeded = true), TextProcessingSettingsStore(file).read())
        store.save(legacy)
        assertEquals(legacy, TextProcessingSettingsStore(file).read())
    }
    @Test fun reasoningIsIndependentPerModelAndCanReturnToModelDefault() {
        val file = File(temporary.root, "processing.properties")
        val store = TextProcessingSettingsStore(file)
        val choices = mapOf(TextModels.LUNA to "none", "gpt-6-astra" to "high")
        val saved = TextProcessingSettings(true, prompt = "Keep it", lunaFastMode = true, reasoningByModel = choices)
        store.save(saved)
        file.appendText("\nreasoning.gpt-6.1-sol=none\nreasoning.gpt-6-sol=bogus\nreasoning.unknown=high\n")
        val loaded = TextProcessingSettingsStore(file).read()
        assertEquals(saved, loaded)
        assertEquals("none", loaded.reasoningEffort)
        assertEquals("high", loaded.copy(model = "gpt-6-astra").reasoningEffort)
        store.save(loaded.copy(reasoningByModel = choices - TextModels.LUNA))
        assertNull(store.read().reasoningEffort)
        assertEquals("high", store.read().copy(model = "gpt-6-astra").reasoningEffort)
    }

    @Test fun failedSaveDoesNotEnableAndUnreadableSettingsDoNotBecomeAnImplicitDefault() {
        val file = File(temporary.root, "processing.properties")
        val store = TextProcessingSettingsStore(file, RecordingCommit { _, _ -> throw IOException() })
        try { store.save(TextProcessingSettings(true)); fail() } catch (_: IOException) { }
        assertFalse(store.read().enabled)
        file.writeText("format=99\nenabled=true\n")
        try { store.read(); fail() } catch (_: IllegalStateException) { }
    }
}
