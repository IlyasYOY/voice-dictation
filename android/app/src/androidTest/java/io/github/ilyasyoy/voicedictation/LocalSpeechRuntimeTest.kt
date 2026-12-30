package io.github.ilyasyoy.voicedictation

import android.graphics.Bitmap
import android.os.Build
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import io.github.ilyasyoy.voicedictation.data.AndroidVocabularyStorage
import io.github.ilyasyoy.voicedictation.offline.*
import io.github.ilyasyoy.voicedictation.session.DictationSessions
import io.github.ilyasyoy.voicedictation.session.OpenAiMode
import java.io.File
import kotlinx.coroutines.runBlocking
import org.junit.*
import org.junit.Assume.assumeTrue

/** Opt in only on a disposable emulator. Requires the twelve frozen clips under files/asr. */
class LocalSpeechRuntimeTest {
    @get:Rule val existingFeatureSetup: org.junit.rules.TestRule = ExistingFeatureSetupRule()
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext

    private fun click(tag: String) = compose.onNodeWithTag(tag).performScrollTo().performClick()
    private fun capture(name: String) {
        compose.waitForIdle()
        Thread.sleep(480)
        val bitmap = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
        try {
            File(context.filesDir, "$name.png").outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        } finally { bitmap.recycle() }
    }

    @Test fun settingsAndRetainedAudio() {
        val mode = InstrumentationRegistry.getArguments().getString("asr")
        assumeTrue(mode != null && Build.HARDWARE in setOf("ranchu", "goldfish"))
        if (Build.VERSION.SDK_INT >= 31) {
            val dark = InstrumentationRegistry.getArguments().getString("night") == "yes"
            context.getSystemService(android.app.UiModeManager::class.java)?.setApplicationNightMode(
                if (dark) android.app.UiModeManager.MODE_NIGHT_YES else android.app.UiModeManager.MODE_NIGHT_NO)
        }
        val clips = File(context.filesDir, "asr").listFiles().orEmpty().filter { it.extension == "m4a" }.sortedBy { it.name }
        check(clips.size == 12)
        val library = LocalModels.get(context)
        val dictionary = AndroidVocabularyStorage.repository(context)
        dictionary.mergeWords(listOf("Захарова","Kubernetes","Linnea","Docker","GitHub","Сосновка","Dockyard"))
        ActivityScenario.launch(MainActivity::class.java).use {
            click("open_settings")
            click("online_mode")
            capture("$mode-online")
            click("offline_only")
            capture("$mode-closed")
            click("local_models")
            capture("$mode-expanded")
            if (mode == "delete") {
                click("choose_TINY")
                capture("before-delete")
                click("more_TINY")
                compose.onNodeWithTag("remove_offline_model").performClick()
                capture("confirm")
                compose.onNodeWithTag("confirm_remove_offline_model").performClick()
                compose.waitUntil(5000) { library.selected.value == SpeechModel.PARAKEET }
                check(library.ready && OpenAiMode.get(context).localOnly.value && dictionary.snapshot().size == 7)
                capture("after-delete")
                return@use
            }
            val model = SpeechModel.valueOf(checkNotNull(mode))
            val files = library.models.getValue(model)
            if (!files.ready) {
                click("download_$mode")
                if (model == SpeechModel.TINY) {
                    click("cancel_$mode")
                    compose.waitUntil(5000) { files.state.value.status == ModelStatus.MISSING }
                    click("download_$mode")
                }
                compose.waitUntil(120000) { files.state.value.percent > 0 || files.state.value.status != ModelStatus.DOWNLOADING }
                capture("$mode-loading")
                compose.waitUntil(600000) { files.state.value.status != ModelStatus.DOWNLOADING }
                check(files.ready) { files.state.value.toString() }
            }
            click("choose_$mode")
            check(OpenAiMode.get(context).localOnly.value && library.selected.value == model)
            capture("$mode-selected")
            click("local_models")
            capture("$mode-active")
            click("local_models")
            click("more_$mode")
            compose.onNodeWithText(context.getString(R.string.asr_details)).performClick()
            capture("$mode-details")
            val startBytes = android.net.TrafficStats.getUidTxBytes(android.os.Process.myUid())
            val out = File(context.filesDir, "$mode.tsv")
            out.writeText("")
            for (words in listOf(false, true)) {
                if (library.useWords.value != words) click("local_words")
                check(library.useWords.value == words)
                for (clip in clips) {
                    val start = System.nanoTime()
                    val result = runBlocking { DictationSessions.transcribeRetainedWithFallback(context, clip) }
                    val ms = (System.nanoTime() - start) / 1_000_000
                    check(result.onDevice && !result.afterCloudAttempt)
                    out.appendText("ASR\t${model.name.lowercase()}\t$words\t${clip.nameWithoutExtension}\t$ms\t${result.text}\n")
                }
            }
            val peak = File("/proc/self/status").readLines().first { it.startsWith("VmHWM:") }
            val sent = android.net.TrafficStats.getUidTxBytes(android.os.Process.myUid()) - startBytes
            out.appendText("$peak\n")
            if (startBytes >= 0) out.appendText("Process UID bytes sent during local runs = $sent\n")
        }
    }
}
