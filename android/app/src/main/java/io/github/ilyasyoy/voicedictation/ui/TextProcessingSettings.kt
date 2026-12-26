package io.github.ilyasyoy.voicedictation.ui

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.onSizeChanged
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import io.github.ilyasyoy.voicedictation.R
import io.github.ilyasyoy.voicedictation.data.*
import io.github.ilyasyoy.voicedictation.session.DictationSessions
import io.github.ilyasyoy.voicedictation.diagnostics.*
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.asStateFlow

internal class TextProcessingSettingsViewModel(application: Application) : AndroidViewModel(application) {
    companion object {
        // In-process local transport only, never configurable through intents or settings.
        internal var testModelList: (suspend () -> List<String>)? = null
    }
    private val preferences = TextProcessingPreferences(application)
    private val mutable = MutableStateFlow(runCatching { preferences.read() }.getOrNull())
    val state = mutable.asStateFlow()
    private val catalog = TextModelList(viewModelScope) {
        try {
            val local = testModelList
            if (local != null) local() else DictationSessions.textModels(application)
        } catch (cancel: CancellationException) { throw cancel }
        catch (error: Exception) { Diagnostics.failure(DiagnosticArea.MODELS, DiagnosticAction.CONNECT, error); throw error }
    }
    val models = catalog.state
    fun refreshModels() = catalog.refresh()
    fun save(settings: TextProcessingSettings): Boolean = runCatching {
        preferences.save(settings); mutable.value = settings
    }.isSuccess
}

@Composable
internal fun TextProcessingSettingsCard(settings: TextProcessingSettings?, enabled: Boolean,
    onSave: (TextProcessingSettings) -> Boolean, catalog: TextModelListState = TextModelListState(),
    onRefresh: (() -> Unit)? = null) {
    Surface(shape = MaterialTheme.shapes.extraLarge, color = MaterialTheme.colorScheme.surfaceContainer) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Text(stringResource(R.string.text_processing_notice), style = MaterialTheme.typography.bodySmall)
            if (settings == null) Text(stringResource(R.string.text_processing_settings_error), color = MaterialTheme.colorScheme.error)
            var active by rememberSaveable(settings) { mutableStateOf(settings?.enabled ?: false) }
            var model by rememberSaveable(settings) { mutableStateOf(settings?.model ?: TextModels.DEFAULT) }
            var prompt by rememberSaveable(settings) { mutableStateOf(settings?.prompt ?: TextProcessingSettings.DEFAULT_PROMPT) }
            var lunaFastMode by rememberSaveable(settings) { mutableStateOf(settings?.lunaFastMode ?: false) }
            var onlyWhenNeeded by rememberSaveable(settings) { mutableStateOf(settings?.onlyWhenNeeded ?: false) }
            var efforts by rememberSaveable(settings) { mutableStateOf(settings?.reasoningByModel.orEmpty()) }
            var failed by remember { mutableStateOf(false) }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Text(stringResource(R.string.text_processing_enable), Modifier.weight(1f))
                val label = stringResource(R.string.text_processing_title)
                Switch(active, { active = it; failed = false }, enabled = enabled,
                    modifier = Modifier.testTag("processing_enabled").semantics { contentDescription = label })
            }
            ProcessingDropdown(stringResource(R.string.text_processing_model), "processing_model",
                model, (listOf(model) + catalog.models).distinct(), enabled, { TextModels.label(it) }) {
                model = it; failed = false
            }
            val levels = TextModels.reasoningLevels(model)
            if (levels.isNotEmpty()) {
                ProcessingDropdown(stringResource(R.string.reasoning_effort), "processing_reasoning",
                    efforts[model].orEmpty(), listOf("") + levels, enabled, { reasoningLabel(it) }) {
                    efforts = if (it.isEmpty()) efforts - model else efforts + (model to it)
                    failed = false
                }
            }
            onRefresh?.let { refresh ->
                OutlinedButton(refresh, enabled = enabled && !catalog.loading,
                    modifier = Modifier.fillMaxWidth().testTag("refresh_processing_models")) {
                    Text(stringResource(R.string.text_models_refresh))
                }
                if (catalog.loading) LinearProgressIndicator(Modifier.fillMaxWidth().testTag("models_progress"))
                if (catalog.failed) Text(stringResource(R.string.text_models_failed),
                    Modifier.testTag("models_problem").semantics { liveRegion = LiveRegionMode.Polite },
                    color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                else if (catalog.updated) Text(stringResource(if (model in catalog.models) R.string.text_models_updated else R.string.text_models_missing),
                    Modifier.testTag("models_status").semantics { liveRegion = LiveRegionMode.Polite },
                    style = MaterialTheme.typography.bodySmall)
                Text(stringResource(R.string.text_models_notice), style = MaterialTheme.typography.bodySmall)
            }
            if (model == TextModels.LUNA) {
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).testTag("processing_luna_fast")
                    .toggleable(value = lunaFastMode, enabled = enabled, role = Role.Checkbox,
                        onValueChange = { lunaFastMode = it; failed = false }),
                    verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    Checkbox(lunaFastMode, onCheckedChange = null, enabled = enabled)
                    Spacer(Modifier.width(12.dp))
                    Column {
                        Text(stringResource(R.string.text_processing_luna_fast))
                        Text(stringResource(R.string.text_processing_luna_fast_hint),
                            style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
            if (active) {
                Row(Modifier.fillMaxWidth().heightIn(min = 48.dp)
                    .testTag("processing_only_when_needed")
                    .toggleable(value = onlyWhenNeeded, enabled = enabled, role = Role.Switch,
                        onValueChange = { onlyWhenNeeded = it; failed = false }),
                    verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(stringResource(R.string.text_processing_only_when_needed))
                        Text(stringResource(R.string.text_processing_only_when_needed_hint),
                            style = MaterialTheme.typography.bodySmall)
                    }
                    Spacer(Modifier.width(12.dp))
                    Switch(onlyWhenNeeded, onCheckedChange = null, enabled = enabled)
                }
            }
            OutlinedTextField(prompt, { prompt = it; failed = false }, Modifier.fillMaxWidth().testTag("processing_prompt"),
                label = { Text(stringResource(R.string.text_processing_prompt)) }, minLines = 3, maxLines = 7, enabled = enabled,
                supportingText = { Text(stringResource(R.string.text_processing_prompt_hint)) }, isError = prompt.length > 8000)
            val candidate = TextProcessingSettings(active, model, prompt, lunaFastMode = lunaFastMode,
                onlyWhenNeeded = onlyWhenNeeded, reasoningByModel = efforts)
            Button({ failed = !onSave(candidate) }, enabled = enabled && candidate.valid && candidate != settings,
                modifier = Modifier.fillMaxWidth().testTag("save_processing_settings")) {
                Text(stringResource(R.string.text_processing_save))
            }
            if (failed) Text(stringResource(R.string.text_processing_settings_error),
                Modifier.semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error)
        }
    }
}

@Composable
private fun reasoningLabel(value: String) = stringResource(when (value) {
    "none" -> R.string.reasoning_none
    "low" -> R.string.reasoning_low
    "medium" -> R.string.reasoning_medium
    "high" -> R.string.reasoning_high
    "xhigh" -> R.string.reasoning_xhigh
    "max" -> R.string.reasoning_max
    else -> R.string.reasoning_default
})

@Composable
private fun ProcessingDropdown(label: String, tag: String, value: String, options: List<String>, enabled: Boolean,
    display: @Composable (String) -> String, onSelect: (String) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    var menuWidth by remember { mutableIntStateOf(0) }
    val density = LocalDensity.current
    val selectedLabel = display(value)
    val expandedLabel = stringResource(if (expanded) R.string.history_drawer_expanded else R.string.history_drawer_collapsed)
    Column(verticalArrangement = Arrangement.spacedBy(4.dp)) {
        Text(label, style = MaterialTheme.typography.labelMedium)
        Box(Modifier.onSizeChanged { menuWidth = it.width }) {
            OutlinedButton({ expanded = !expanded }, enabled = enabled,
                modifier = Modifier.fillMaxWidth().heightIn(min = 56.dp).testTag(tag).semantics {
                    contentDescription = "$label: $selectedLabel"
                    stateDescription = expandedLabel
                }) {
                Text(selectedLabel, Modifier.weight(1f))
                Text("⌄", Modifier.clearAndSetSemantics { })
            }
            DropdownMenu(expanded, { expanded = false }, Modifier.width(with(density) { menuWidth.toDp() }).heightIn(max = 360.dp)) {
                options.forEach { id ->
                    DropdownMenuItem(text = { Text(display(id)) },
                        onClick = { onSelect(id); expanded = false },
                        modifier = Modifier.testTag("${tag}_option_${id.ifEmpty { "default" }}").semantics { selected = id == value })
                }
            }
        }
    }
}
