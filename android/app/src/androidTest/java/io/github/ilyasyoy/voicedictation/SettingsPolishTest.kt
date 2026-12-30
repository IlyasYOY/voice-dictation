package io.github.ilyasyoy.voicedictation

import android.graphics.Bitmap
import android.view.View
import androidx.activity.compose.setContent
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.platform.app.InstrumentationRegistry
import io.github.ilyasyoy.voicedictation.data.HistoryCapacity
import io.github.ilyasyoy.voicedictation.floating.FloatingSetupActivity
import io.github.ilyasyoy.voicedictation.onboarding.SetupGrants
import io.github.ilyasyoy.voicedictation.onboarding.SetupProgress
import io.github.ilyasyoy.voicedictation.onboarding.SetupStore
import io.github.ilyasyoy.voicedictation.session.DictationState
import io.github.ilyasyoy.voicedictation.session.RecordingRecovery
import io.github.ilyasyoy.voicedictation.ui.DictationScreen
import io.github.ilyasyoy.voicedictation.ui.ModelOption
import io.github.ilyasyoy.voicedictation.offline.*
import io.github.ilyasyoy.voicedictation.ui.SettingsGroup
import io.github.ilyasyoy.voicedictation.ui.SettingsSection
import io.github.ilyasyoy.voicedictation.ui.theme.VoiceDictationTheme
import java.io.File
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test

class SettingsPolishTest {
    @get:Rule val existingFeatureSetup: org.junit.rules.TestRule = ExistingFeatureSetupRule()
    @get:Rule val compose = createEmptyComposeRule()
    private val instrumentation get() = InstrumentationRegistry.getInstrumentation()
    private val context get() = instrumentation.targetContext

    @Test fun settingsShowInstalledVersion() {
        @Suppress("DEPRECATION")
        val version = checkNotNull(context.packageManager.getPackageInfo(context.packageName, 0).versionName)
        val label = context.getString(R.string.settings_version, version)
        ActivityScenario.launch(MainActivity::class.java).use {
            compose.onNodeWithText(label).assertDoesNotExist()
            compose.onNodeWithTag("open_settings").performClick()
            compose.onNodeWithText(label).performScrollTo().assertIsDisplayed().assertHasNoClickAction()
            capture("settings-version")
        }
    }

    @Test fun installedModelHasMenuRemovalWithConfirmation() {
        var removes = 0
        ActivityScenario.launch(MainActivity::class.java).use { scenario ->
            scenario.onActivity { activity -> activity.setContent {
                VoiceDictationTheme {
                    DictationScreen(DictationState(), {}, {}, {}, {}, {}, {}, {}, {}, {}, {},
                        historyCapacity = HistoryCapacity(stored = 7),
                        localOnly = true, onLocalOnlyChanged = { true },
                        localModelContent = {
                            SettingsSection(stringResource(R.string.settings_local_model)) {
                                SettingsGroup {
                                    ModelOption(SpeechModel.PARAKEET, ModelState(ModelStatus.READY), true, true, {}, {}, {},
                                        onRemove = { removes++ })
                                }
                            }
                        })
                }
            } }
            compose.onNodeWithTag("open_settings").performClick()
            compose.onNodeWithTag("expand_history_limit").performScrollTo().performClick()
            compose.onNodeWithTag("more_PARAKEET").performScrollTo().assertIsDisplayed()
            capture("settings-offline")
            compose.onNodeWithText(context.getString(R.string.settings_version, BuildConfig.VERSION_NAME))
                .performScrollTo().assertIsDisplayed()
            capture("settings-version-offline")
            compose.onNodeWithTag("more_PARAKEET").performScrollTo()
            compose.onNodeWithTag("more_PARAKEET").performClick()
            compose.onNodeWithTag("remove_offline_model").performClick()
            assertEquals(0, removes)
            compose.onNodeWithText(context.getString(android.R.string.cancel)).performClick()
            assertEquals(0, removes)
            compose.onNodeWithTag("more_PARAKEET").performScrollTo().performClick()
            compose.onNodeWithTag("remove_offline_model").performClick()
            compose.onNodeWithTag("confirm_remove_offline_model").performClick()
            assertEquals(1, removes)
        }
    }

    @Test fun floatingButtonShowsOneRecoveryRowAndNamedHelp() {
        val recovery = RecordingRecovery.processOwned
        FloatingSetupActivity.testGrants = { SetupGrants(true, true, true, true) }
        FloatingSetupActivity.testStore = object : SetupStore {
            override fun load() = SetupProgress(true, true, true)
            override fun save(progress: SetupProgress) = true
        }
        val files = (1..3).map { File.createTempFile("ui-proof-", ".m4a", context.cacheDir).apply { writeText("synthetic") } }
        try {
            instrumentation.runOnMainSync { recovery.discard(); files.forEach { recovery.retain(it) } }
            ActivityScenario.launch(FloatingSetupActivity::class.java).use { scenario ->
                val prefix = context.packageName + ":id/"
                compose.onNodeWithTag(prefix + "floating_more").assertDoesNotExist()
                compose.onNodeWithTag(prefix + "floating_about").assertIsDisplayed()
                compose.onNodeWithTag(prefix + "floating_disable").assertIsDisplayed()
                compose.onNodeWithTag(prefix + "floating_recovery").assertIsDisplayed()
                scenario.onActivity { assertNull(it.findViewById<View>(R.id.floating_retry_audio)) }
                capture("floating-button")
                compose.onNodeWithTag(prefix + "floating_recovery").performClick()
                compose.waitForIdle()
                scenario.onActivity { assertNotNull(it.findViewById<View>(R.id.floating_retry_audio)) }
            }
        } finally {
            instrumentation.runOnMainSync { recovery.discard() }
            files.forEach { it.delete() }
            FloatingSetupActivity.testGrants = null
            FloatingSetupActivity.testStore = null
        }
    }

    private fun capture(name: String) {
        if (InstrumentationRegistry.getArguments().getString("uiEvidence") != "true") return
        compose.waitForIdle()
        val bitmap = checkNotNull(instrumentation.uiAutomation.takeScreenshot())
        try {
            File(context.filesDir, "$name.png").outputStream().use { check(bitmap.compress(Bitmap.CompressFormat.PNG, 100, it)) }
        } finally { bitmap.recycle() }
    }
}
