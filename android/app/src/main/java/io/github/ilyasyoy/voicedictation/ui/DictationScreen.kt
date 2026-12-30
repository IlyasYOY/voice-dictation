package io.github.ilyasyoy.voicedictation.ui

import io.github.ilyasyoy.voicedictation.session.*
import io.github.ilyasyoy.voicedictation.diagnostics.ExportState
import io.github.ilyasyoy.voicedictation.data.HistoryCapacity
import io.github.ilyasyoy.voicedictation.ui.design.*
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.platform.LocalSoftwareKeyboardController
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.unit.dp
import io.github.ilyasyoy.voicedictation.BuildConfig
import io.github.ilyasyoy.voicedictation.R

internal val MainPaneWidth = 640.dp
internal val MainPaneHeaderPadding = PaddingValues(start = 24.dp, top = 16.dp, end = 24.dp)

@Composable
internal fun PaneBackHeader(title: String, backTag: String, modifier: Modifier = Modifier, onBack: () -> Unit) {
    val back = stringResource(R.string.current_back)
    Row(modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
        IconButton(onBack, Modifier.testTag(backTag).semantics { contentDescription = back }) { BackGlyph() }
        Text(title, Modifier.weight(1f).testTag("pane_title"),
            style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.SemiBold)
    }
}

@Composable
fun DictationScreen(
    state: DictationState, onKey: (String) -> Unit, onRecord: () -> Unit, onStop: () -> Unit,
    onCancel: () -> Unit, onRetry: () -> Unit, onEdit: (String) -> Unit, onCopy: () -> Unit,
    onClear: () -> Unit, onForget: () -> Unit,
    onSave: () -> Unit, onFloatingSetup: () -> Unit = {}, evidenceNotice: String? = null,
    onSavedRecordings: () -> Unit = onFloatingSetup,
    historyCapacity: HistoryCapacity? = null, onHistoryLimit: (Int) -> Boolean = { false },
    onSetup: (() -> Unit)? = null, onPasteKey: (() -> Unit)? = null, pasteProblem: Boolean = false,
    onSettingsVisibilityChanged: (Boolean) -> Unit = {},
    onExportLogs: () -> Unit = {}, logExportState: ExportState = ExportState.IDLE,
    textProcessingSettings: io.github.ilyasyoy.voicedictation.data.TextProcessingSettings? = null,
    onSaveTextProcessing: ((io.github.ilyasyoy.voicedictation.data.TextProcessingSettings) -> Boolean)? = null,
    textModelList: io.github.ilyasyoy.voicedictation.data.TextModelListState = io.github.ilyasyoy.voicedictation.data.TextModelListState(),
    onRefreshTextModels: (() -> Unit)? = null,
    onOpenBilling: () -> Boolean = { false },
    offlineSettingsRequest: Int = 0,
    historyNavigationRequest: String? = null,
    offlineModelReady: Boolean = false,
    localOnly: Boolean = false,
    onLocalOnlyChanged: ((Boolean) -> Boolean)? = null,
    localModelContent: (@Composable () -> Unit)? = null,
    cursorContextEnabled: Boolean = true,
    onCursorContextChanged: ((Boolean) -> Boolean)? = null,
    onStatistics: (() -> Unit)? = null,
) {
    val capacityFull = state.capacityBlocked
    val focus = LocalFocusManager.current
    val keyboard = LocalSoftwareKeyboardController.current
    var settingsOpen by rememberSaveable { mutableStateOf(false) }
    var billingFailed by rememberSaveable { mutableStateOf(false) }
    var keyExpanded by rememberSaveable { mutableStateOf(false) }
    var processingExpanded by rememberSaveable { mutableStateOf(false) }
    var historyExpanded by rememberSaveable { mutableStateOf(false) }
    val processingState = rememberSaveableStateHolder()
    var modeSaveFailed by rememberSaveable { mutableStateOf(false) }
    var contextSaveFailed by rememberSaveable { mutableStateOf(false) }
    // As on the overlay, hold reveals Cancel without stopping or uploading. A finished
    // session must never leave an old control panel open for the next recording.
    var controlsOpen by remember(state.audioBusy) { mutableStateOf(false) }
    val scroll = rememberScrollState()
    LaunchedEffect(offlineSettingsRequest) { if (offlineSettingsRequest > 0) settingsOpen = true }
    // Do not close settings just because a handled history request survived recreation.
    var closedForRequest by rememberSaveable { mutableStateOf<String?>(null) }
    LaunchedEffect(historyNavigationRequest) {
        if (historyNavigationRequest != null && historyNavigationRequest != closedForRequest) {
            focus.clearFocus()
            keyboard?.hide()
            settingsOpen = false
            closedForRequest = historyNavigationRequest
        }
    }
    LaunchedEffect(settingsOpen) { scroll.scrollTo(0); onSettingsVisibilityChanged(settingsOpen) }
    DisposableEffect(Unit) { onDispose { onSettingsVisibilityChanged(false) } }
    BackHandler(settingsOpen) { settingsOpen = false }
    Scaffold(modifier = Modifier.safeDrawingPadding(), contentWindowInsets = WindowInsets(0), topBar = {
        Column {
            if (evidenceNotice != null) Surface(color = MaterialTheme.colorScheme.errorContainer) {
                Text(evidenceNotice, Modifier.fillMaxWidth().padding(8.dp),
                    color = MaterialTheme.colorScheme.onErrorContainer, style = MaterialTheme.typography.labelSmall)
            }
            // Save/Forget happen in Settings: failures must stay visible even while its form is scrolled.
            if (settingsOpen && state.problem == Problem.STORAGE) Surface(color = MaterialTheme.colorScheme.errorContainer) {
                Text(stringResource(R.string.storage_error), Modifier.fillMaxWidth()
                    .padding(16.dp).testTag("problem").semantics { liveRegion = LiveRegionMode.Polite },
                    color = MaterialTheme.colorScheme.onErrorContainer)
            }
        }
    }) { insets ->
        BoxWithConstraints(Modifier.fillMaxSize().padding(insets).imePadding(), contentAlignment = Alignment.TopCenter) {
            val controlSize = minOf(228.dp, maxWidth - 48.dp, maxHeight * .40f).coerceAtLeast(112.dp)
            Column(Modifier.widthIn(max = MainPaneWidth).fillMaxWidth().verticalScroll(scroll)
                .padding(MainPaneHeaderPadding).padding(bottom = 16.dp), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(16.dp)) {
                val settingsLabel = stringResource(R.string.current_settings)
                if (settingsOpen) {
                    PaneBackHeader(settingsLabel, "close_settings") { settingsOpen = false }
                } else Row(Modifier.fillMaxWidth().heightIn(min = 48.dp), verticalAlignment = Alignment.CenterVertically) {
                    if (onStatistics != null) StatisticsButton(!state.audioBusy) {
                        focus.clearFocus(); keyboard?.hide(); onStatistics()
                    }
                    Spacer(Modifier.weight(1f))
                    IconButton({ settingsOpen = true }, Modifier.testTag("open_settings").semantics { contentDescription = settingsLabel }, enabled = !state.audioBusy) {
                        val color = MaterialTheme.colorScheme.onSurface
                        Canvas(Modifier.size(24.dp)) {
                            drawCircle(color, size.minDimension*.29f, style = Stroke(2.dp.toPx()))
                            drawCircle(color, size.minDimension*.09f, style = Stroke(2.dp.toPx()))
                            for (i in 0..7) {
                                val a = i * Math.PI / 4
                                drawLine(color, Offset(center.x+(kotlin.math.cos(a)*size.width*.34).toFloat(), center.y+(kotlin.math.sin(a)*size.height*.34).toFloat()),
                                    Offset(center.x+(kotlin.math.cos(a)*size.width*.45).toFloat(), center.y+(kotlin.math.sin(a)*size.height*.45).toFloat()), strokeWidth = 2.dp.toPx())
                            }
                        }
                    }
                }
                if (settingsOpen) {
                    onLocalOnlyChanged?.let { change ->
                        RecognitionModePicker(localOnly, !state.audioBusy, modeSaveFailed) { value ->
                            focus.clearFocus()
                            keyboard?.hide()
                            modeSaveFailed = !change(value)
                        }
                    }
                    if (localModelContent != null) localModelContent()
                    else OfflineModelSettings(!state.audioBusy, localOnly)
                    SettingsSection(stringResource(R.string.settings_general)) {
                        SettingsGroup {
                            SettingsRow(stringResource(R.string.settings_floating), "floating_setup",
                                enabled = !state.audioBusy, onClick = onFloatingSetup)
                            historyCapacity?.let { capacity ->
                                SettingsDivider()
                                SettingsRow(stringResource(R.string.history_limit_title), "expand_history_limit",
                                    value = capacity.limit.toString().takeIf { capacity.readable },
                                    expanded = historyExpanded, onClick = {
                                        if (historyExpanded) { focus.clearFocus(); keyboard?.hide() }
                                        historyExpanded = !historyExpanded
                                    })
                                if (historyExpanded) Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
                                    HistoryLimitEditor(capacity, onHistoryLimit)
                                }
                            }
                        }
                    }
                    if (!localOnly) SettingsSection(stringResource(R.string.settings_openai)) {
                        SettingsGroup(Modifier.testTag("openai_settings")) {
                            SettingsRow(stringResource(R.string.api_key), "expand_api_key",
                                value = stringResource(if (state.hasSavedKey || state.keySaved) R.string.settings_key_present else R.string.settings_key_missing),
                                expanded = keyExpanded, onClick = {
                                    if (keyExpanded) { focus.clearFocus(); keyboard?.hide() }
                                    keyExpanded = !keyExpanded
                                })
                            if (keyExpanded) Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 8.dp),
                                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                                    Text(stringResource(R.string.settings_cloud_notice), style = MaterialTheme.typography.bodySmall)
                                    OutlinedTextField(state.key, onKey, Modifier.fillMaxWidth().testTag("api_key"),
                                        label = { Text(stringResource(R.string.api_key)) }, singleLine = true,
                                        visualTransformation = PasswordVisualTransformation(),
                                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Password),
                                        enabled = !state.busy)
                                    if (state.keyBusy) LinearProgressIndicator(Modifier.fillMaxWidth().testTag("key_progress"))
                                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                        Button({ focus.clearFocus(); keyboard?.hide(); onSave() }, Modifier.testTag("save_key"), enabled = state.validKey && !state.keySaved && !state.busy) {
                                            Text(stringResource(R.string.save_key))
                                        }
                                        onPasteKey?.let { paste -> TextButton(paste, Modifier.testTag("paste_key"), enabled = state.keyStoreKnown && state.key.isEmpty() && !state.hasSavedKey && !state.busy) {
                                            Text(stringResource(R.string.setup_paste))
                                        } }
                                    }
                                    if (pasteProblem) Text(stringResource(R.string.setup_paste_empty), color = MaterialTheme.colorScheme.error)
                                    if (state.keySaved) Text(stringResource(R.string.key_saved), Modifier.testTag("key_saved"), style = MaterialTheme.typography.bodySmall)
                                    else if (state.hasSavedKey) Text(stringResource(R.string.key_changed), style = MaterialTheme.typography.bodySmall)
                                    if (state.key.isNotEmpty() || state.hasSavedKey || !state.keyStoreKnown || state.problem == Problem.STORAGE) TextButton({ focus.clearFocus(); keyboard?.hide(); onForget() }, Modifier.testTag("forget"), enabled = !state.busy) {
                                        Text(stringResource(R.string.forget))
                                    }
                            }
                            onCursorContextChanged?.let { change ->
                                SettingsDivider()
                                Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp),
                                    horizontalArrangement = Arrangement.spacedBy(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text(stringResource(R.string.cursor_context_title), style = MaterialTheme.typography.bodyLarge)
                                        Text(stringResource(R.string.cursor_context_detail), style = MaterialTheme.typography.bodySmall,
                                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                                        if (contextSaveFailed) Text(stringResource(R.string.storage_error),
                                            color = MaterialTheme.colorScheme.error)
                                    }
                                    val label = stringResource(R.string.cursor_context_title)
                                    Switch(cursorContextEnabled, { contextSaveFailed = !change(it) },
                                        Modifier.testTag("cursor_context").semantics { contentDescription = label },
                                        enabled = !state.audioBusy)
                                }
                            }
                            onSaveTextProcessing?.let { save ->
                                SettingsDivider()
                                SettingsRow(stringResource(R.string.text_processing_title), "expand_text_processing",
                                    expanded = processingExpanded, onClick = {
                                        if (processingExpanded) { focus.clearFocus(); keyboard?.hide() }
                                        processingExpanded = !processingExpanded
                                    })
                                if (processingExpanded) processingState.SaveableStateProvider("text_processing") {
                                    TextProcessingSettingsCard(textProcessingSettings, !state.busy, save, textModelList,
                                        onRefreshTextModels)
                                }
                            }
                            SettingsDivider()
                            SettingsRow(stringResource(R.string.openai_billing), "open_billing", external = true) {
                                focus.clearFocus(); keyboard?.hide()
                                billingFailed = !onOpenBilling()
                            }
                            if (billingFailed) Text(stringResource(R.string.openai_billing_unavailable),
                                Modifier.padding(horizontal = 16.dp, vertical = 8.dp).testTag("billing_error")
                                    .semantics { liveRegion = LiveRegionMode.Polite },
                                color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                        }
                    }
                    SettingsSection(stringResource(R.string.settings_support)) {
                        SettingsGroup {
                            SettingsRow(stringResource(if (logExportState.busy) R.string.diagnostics_saving else R.string.diagnostics_export),
                                "export_logs", enabled = !logExportState.busy, onClick = onExportLogs)
                            if (logExportState == ExportState.SAVED || logExportState == ExportState.FAILED) Text(
                                stringResource(if (logExportState == ExportState.SAVED) R.string.diagnostics_saved else R.string.diagnostics_failed),
                                Modifier.padding(horizontal = 16.dp, vertical = 8.dp).testTag("export_status")
                                    .semantics { liveRegion = LiveRegionMode.Polite },
                                color = if (logExportState == ExportState.FAILED) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant,
                                style = MaterialTheme.typography.bodySmall)
                            onSetup?.let { guide ->
                                SettingsDivider()
                                SettingsRow(stringResource(R.string.setup_guide), "setup_guide", enabled = !state.audioBusy, onClick = guide)
                            }
                        }
                    }
                    Text(stringResource(R.string.settings_version, BuildConfig.VERSION_NAME),
                        style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    return@Column
                }
                if (capacityFull && !state.audioBusy) HistoryCapacityNotice(historyCapacity,
                    onHistory = onSavedRecordings, onLimit = { historyExpanded = true; settingsOpen = true })
                val recording = state.phase == Phase.RECORDING
                val processing = state.phase in setOf(Phase.TRANSCRIBING, Phase.PROCESSING)
                val controlsLabel = stringResource(R.string.current_controls)
                val cancelLabel = stringResource(R.string.floating_cancel)
                val cancelDescription = stringResource(if (state.phase == Phase.PROCESSING) R.string.text_processing_cancel else R.string.cancel)
                val cancel: () -> Unit = { controlsOpen = false; onCancel() }
                CurrentControl(stringResource(if (recording) R.string.stop else if (processing && state.onDevice) R.string.offline_source_description else if (state.checkingEdit) R.string.text_processing_checking else if (processing) R.string.current_processing else R.string.record),
                    if (recording) "stop" else if (processing) "processing" else "record",
                    when { recording -> CurrentVisual.RECORDING; state.keyBusy -> CurrentVisual.CONNECTING; state.checkingEdit -> CurrentVisual.CHECKING; state.phase == Phase.PROCESSING -> CurrentVisual.EDITING; processing && state.onDevice -> CurrentVisual.ON_DEVICE; processing -> CurrentVisual.PROCESSING; state.problem != null -> CurrentVisual.ERROR; capacityFull -> CurrentVisual.ATTENTION; else -> CurrentVisual.IDLE },
                    state.audioBusy || !capacityFull,
                    { controlsOpen = false; if (recording) onStop() else if (!processing) onRecord() },
                    size = controlSize, levels = state.voiceLevels,
                    modifier = Modifier.semantics {
                        if (state.audioBusy) customActions = listOf(CustomAccessibilityAction(cancelLabel) { cancel(); true })
                    },
                    onLongClick = if (state.audioBusy) ({ controlsOpen = !controlsOpen }) else null,
                    onLongClickLabel = if (state.audioBusy) controlsLabel else null)
                Column(Modifier.fillMaxWidth().heightIn(min = if (capacityFull) 0.dp else 104.dp), horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp)) {
                if (state.audioBusy) Text(stringResource(if (recording) R.string.current_bubble_hint else R.string.current_hold_hint),
                    Modifier.testTag("controls_hint"), style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (state.problem != null) {
                    Text(stringResource(when {
                        state.processingFailed -> R.string.text_processing_failed
                        state.problem == Problem.OFFLINE_MODEL -> R.string.offline_model_needed
                        else -> R.string.error
                    }), Modifier.testTag("problem")
                        .semantics { liveRegion = LiveRegionMode.Polite }, color = MaterialTheme.colorScheme.error)
                    if (state.problem == Problem.OFFLINE_MODEL && !offlineModelReady)
                        TextButton({ settingsOpen = true }) { Text(stringResource(R.string.current_settings)) }
                }
                if (state.phase !in setOf(Phase.IDLE, Phase.RESULT, Phase.ERROR)) Text(stringResource(when (state.phase) {
                    Phase.RECORDING -> R.string.recording
                    Phase.TRANSCRIBING -> if (state.checkingEdit) R.string.text_processing_checking else R.string.transcribing
                    Phase.PROCESSING -> R.string.text_processing
                    else -> R.string.error
                }), Modifier.testTag("status"), style = MaterialTheme.typography.titleMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                if (recording) Text(state.elapsed, Modifier.testTag("timer"), style = MaterialTheme.typography.titleLarge)
                if (state.audioBusy && controlsOpen) Surface(shape = RoundedCornerShape(28.dp),
                    color = MaterialTheme.colorScheme.surfaceContainer, modifier = Modifier.testTag("recording_controls")) {
                    Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                        Text(controlsLabel, style = MaterialTheme.typography.labelLarge)
                        TextButton(cancel, Modifier.testTag("cancel").semantics { contentDescription = cancelDescription }) { Text(cancelLabel) }
                    }
                }
                }
                if (state.safetyStopped && state.problem == null) Text(stringResource(R.string.safety_stopped), Modifier.testTag("safety_stopped"))
                if (state.canRetry) Button(onRetry, Modifier.testTag("retry"), enabled = (offlineModelReady || (!localOnly && state.validKey)) && (!state.keyBusy || localOnly)) { Text(stringResource(R.string.retry)) }
                if (state.processingFailed) {
                    OutlinedButton(onSavedRecordings, Modifier.testTag("processing_recovery")) { Text(stringResource(R.string.text_processing_retry_history)) }
                    TextButton(onCopy, Modifier.testTag("copy_original"), enabled = state.originalText.isNotBlank()) { Text(stringResource(R.string.text_processing_copy_original)) }
                }

            }
        }
    }
}
