package io.github.ilyasyoy.voicedictation

import android.appwidget.AppWidgetManager
import android.content.Context
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createEmptyComposeRule
import androidx.test.core.app.ActivityScenario
import androidx.test.core.app.ApplicationProvider
import io.github.ilyasyoy.voicedictation.data.AndroidVocabularyStorage
import io.github.ilyasyoy.voicedictation.widget.RecordingsWidgetProvider
import io.github.ilyasyoy.voicedictation.widget.StatsWidgetProvider
import io.github.ilyasyoy.voicedictation.widget.WidgetActivity
import io.github.ilyasyoy.voicedictation.widget.WordsWidgetProvider
import org.junit.Assert.*
import org.junit.Rule
import org.junit.Test
import java.util.UUID

class LauncherWidgetTest {
    @get:Rule val setup: org.junit.rules.TestRule = ExistingFeatureSetupRule()
    @get:Rule val compose = createEmptyComposeRule()
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test fun launcherListsThreeIndependentProvidersAndBothReadOnlyDestinationsOpen() {
        val providers = AppWidgetManager.getInstance(context).installedProviders
            .filter { it.provider.packageName == context.packageName }.map { it.provider.className }.toSet()
        assertEquals(setOf(
            StatsWidgetProvider::class.java.name, RecordingsWidgetProvider::class.java.name,
            WordsWidgetProvider::class.java.name), providers)
        ActivityScenario.launch<WidgetActivity>(WidgetActivity.intent(context, WidgetActivity.STATS)).use {
            compose.onNodeWithTag("statistics_screen").assertIsDisplayed()
        }
        ActivityScenario.launch<MainActivity>(HistoryNavigation.intent(context)).use {
            compose.onNodeWithTag("history_content").assertExists()
        }
    }

    @Test fun wordEntryIsFocusedAndDeletionRequiresConfirmation() {
        val word = "Widget fixture " + UUID.randomUUID().toString().take(8)
        val other = word + " second"
        val store = AndroidVocabularyStorage.repository(context)
        store.add(other)
        try {
            ActivityScenario.launch<WidgetActivity>(WidgetActivity.intent(context, WidgetActivity.ADD)).use {
                compose.waitUntil(5_000) {
                    compose.onAllNodes(hasTestTag("words_add_input") and isFocused()).fetchSemanticsNodes().isNotEmpty()
                }
                compose.onNodeWithTag("words_add_input").performTextInput(word)
                compose.onNodeWithTag("words_add").performClick()
                compose.waitUntil(5_000) { word in store.snapshot() }
            }
            val delete = WidgetActivity.intent(context, WidgetActivity.DELETE).putExtra(WidgetActivity.EXTRA_WORD, word)
            ActivityScenario.launch<WidgetActivity>(delete).use {
                compose.onNodeWithTag("widget_word_delete_confirm").assertIsDisplayed()
                assertTrue(word in store.snapshot())
            }
            assertTrue(word in store.snapshot())
            val deleteOther = WidgetActivity.intent(context, WidgetActivity.DELETE)
                .putExtra(WidgetActivity.EXTRA_WORD, other)
            ActivityScenario.launch<WidgetActivity>(deleteOther).use {
                compose.waitUntil(5_000) {
                    compose.onAllNodes(hasTestTag("widget_word_delete_confirm") and isEnabled()).fetchSemanticsNodes().isNotEmpty()
                }
                compose.onNodeWithTag("widget_word_delete_confirm").performClick()
                compose.waitUntil(5_000) { other !in store.snapshot() }
            }
            store.refresh()
            assertTrue(word in store.snapshot())
            assertFalse(other in store.snapshot())
        } finally {
            if (word in store.snapshot()) store.delete(word)
            if (other in store.snapshot()) store.delete(other)
        }
    }
}
