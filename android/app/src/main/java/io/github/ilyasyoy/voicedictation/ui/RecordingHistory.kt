package io.github.ilyasyoy.voicedictation.ui

import androidx.compose.animation.animateContentSize
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.selection.selectableGroup
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.SolidColor
import androidx.activity.compose.LocalActivity
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.ilyasyoy.voicedictation.R
import io.github.ilyasyoy.voicedictation.HistoryWidgetSelection
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import io.github.ilyasyoy.voicedictation.data.*
import io.github.ilyasyoy.voicedictation.playback.*
import io.github.ilyasyoy.voicedictation.session.*
import java.text.DateFormat
import java.util.Date
import java.io.File

internal data class HistoryDraft(val text: String, val sourceId: String?, val visible: Boolean = text.isNotBlank()) {
    override fun toString() = "HistoryDraft(textLength=${text.length}, sourceId=$sourceId, visible=$visible)"
}

// Repository IDs are UUIDs; this reserved presentation ID only confirms deletion of old unlinked text.
private const val SAVED_TEXT_DELETE_ID = "unlinked-text"

@Composable
internal fun HistoryPlaybackLifecycle(controller: HistoryViewModel) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val activity = LocalActivity.current
    DisposableEffect(lifecycle, controller, activity) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_STOP && activity?.isChangingConfigurations != true) controller.background()
        }
        lifecycle.addObserver(observer)
        onDispose { lifecycle.removeObserver(observer) }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HistoryPresentation(wide: Boolean, open: Boolean, onDismiss: () -> Unit,
    recovery: RecordingRecoveryState, controller: HistoryViewModel, ui: HistoryUiState,
    onRecordsChanged: () -> Unit = {}, draft: HistoryDraft? = null, draftProblem: Boolean = false,
    onDraftEdit: ((String) -> Unit)? = null, onDraftClear: (() -> Unit)? = null,
    sheetRegion: HistoryRegion? = null, windowWidth: Float = 0f, windowHeight: Float = 0f,
    onOpenForDialog: () -> Unit = {}, embedded: Boolean = false, onOfflineSettings: (() -> Unit)? = null,
    selection: HistoryWidgetSelection? = null, onSelectionShown: (HistoryWidgetSelection) -> Unit = {},
    vocabularyFileActions: VocabularyFileActions? = null) {
    val pendingDialog = recovery.records.any { it.id == ui.deleteId } || ui.deleteId == SAVED_TEXT_DELETE_ID || ui.limitOpen
    val visible = wide || LocalHistoryContentVisible.current || pendingDialog
    LaunchedEffect(wide, pendingDialog, open) { if (!wide && pendingDialog && !open) onOpenForDialog() }
    val playing by controller.playback.state.collectAsStateWithLifecycle()
    val repository = controller.repository
    val processingFailure by controller.processingFailure.collectAsStateWithLifecycle()
    val replayFailure by controller.replayFailure.collectAsStateWithLifecycle()
    val localOnly by controller.localOnly.collectAsStateWithLifecycle()
    val modelState by controller.offlineModel.collectAsStateWithLifecycle()
    val downloadNeeded = modelState.status in setOf(
        io.github.ilyasyoy.voicedictation.offline.ModelStatus.MISSING,
        io.github.ilyasyoy.voicedictation.offline.ModelStatus.FAILED,
        io.github.ilyasyoy.voicedictation.offline.ModelStatus.NO_SPACE)

    val cancellableProcessing by controller.cancellableProcessing.collectAsStateWithLifecycle()
    var storedDraft by remember { mutableStateOf<HistoryDraft?>(null) }
    LaunchedEffect(recovery.records, draft == null) {
        if (draft == null) storedDraft = runCatching {
            repository?.savedDraft(RecordingTextSlot.MAIN)?.let { HistoryDraft(it.text, it.sourceId) }
        }.getOrNull()
    }
    val dismiss = { controller.background(); ui.closeTransient(); onDismiss() }
    val content: @Composable () -> Unit = {
        if (visible) {
        HistoryPanel(ui, onWordsSelected = { controller.background() },
            modifier = Modifier.fillMaxHeight(),
            words = { VocabularyPanel(ui, it, fileActions = vocabularyFileActions) }, history = { modifier -> Box(modifier) {
        RecordingHistory(recovery, playing,
            audioAvailable = { id -> repository?.audio(id)?.let { it.isFile && it.length() > 0 } == true },
            onPlay = controller::play, onRetry = controller::retry,
            onDelete = { id -> controller.delete(id); onRecordsChanged() }, onCopy = controller::copy,
            onClose = dismiss, draft = draft ?: storedDraft, draftProblem = draftProblem,
            onDraftEdit = onDraftEdit, onDraftClear = onDraftClear, onHistoryLimit = { ui.limitOpen = true },
            ui = ui, dismissible = !wide,
            onProcess = if (localOnly) null else controller::process, onCancelProcessing = controller::cancelProcessing,
            cancellableProcessing = cancellableProcessing,
            processingFailure = processingFailure,
            onSeek = controller::seek,
            onCloudReplay = if (localOnly) null else ({ id -> controller.replayThroughOpenAi(id, onRecordsChanged) }),
            replayFailure = replayFailure, onOfflineSettings = onOfflineSettings, downloadNeeded = downloadNeeded,
            selection = selection, onSelectionShown = onSelectionShown,
            waveform = { id, position, trackModifier -> LoadedAudioTrack(id, repository?.audio(id), position, trackModifier) })
        } })
        } else Box(Modifier.fillMaxSize()) // Keep sheet geometry, without decoding hidden history waveforms.
    }
    if (embedded) {
        if (wide) HistoryPanelHost(true, true, dismiss, content = content) else content()
    } else HistoryPanelHost(wide, open || pendingDialog, dismiss, savedCount = recovery.savedCount, content = content)
    if ((wide || open || pendingDialog) && ui.limitOpen) HistoryLimitDialog(recovery.capacity,
        onSave = { limit -> runCatching { checkNotNull(repository).setHistoryLimit(limit) }.isSuccess },
        onDismiss = { ui.limitOpen = false })
}

/** Stateless host shared with headless component verification; identical bounds/IME policy for both tabs. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
internal fun HistoryPanelHost(wide: Boolean, open: Boolean, onDismiss: () -> Unit,
    savedCount: Int = 0, content: @Composable () -> Unit) {
    if (wide) Surface(Modifier.fillMaxSize().testTag("history_pane"), color = MaterialTheme.colorScheme.surfaceContainerLow,
        shape = RoundedCornerShape(28.dp)) { content() }
    else {
        val state = rememberStandardBottomSheetState(initialValue = if (open) SheetValue.Expanded else SheetValue.PartiallyExpanded)
        HistoryDrawer(state, open, true, savedCount, {}, {}, onDismiss, Modifier.fillMaxSize().safeDrawingPadding().imePadding(),
            main = { Box(Modifier.fillMaxSize()) }, content = content)
    }
}

@Composable
internal fun RecordingHistory(state: RecordingRecoveryState, playback: PlaybackState,
    audioAvailable: (String) -> Boolean, onPlay: (String) -> Unit, onRetry: (String) -> Unit,
    onDelete: (String) -> Unit, onCopy: (String) -> Unit, onClose: () -> Unit,
    draft: HistoryDraft? = null, draftProblem: Boolean = false, onDraftEdit: ((String) -> Unit)? = null, onDraftClear: (() -> Unit)? = null,
    onHistoryLimit: () -> Unit = {},
    ui: HistoryUiState = rememberHistoryUiState(), dismissible: Boolean = true,
    waveform: @Composable (String, Float, Modifier) -> Unit = { id, position, modifier ->
        AudioTrack(null, position, modifier.testTag("history_waveform_pending_$id"))
    }, onProcess: ((String) -> Unit)? = null, onCancelProcessing: (String) -> Unit = {}, processingFailure: String? = null,
    cancellableProcessing: Set<String> = emptySet(), onSeek: ((String, Float) -> Unit)? = null,
    onCloudReplay: ((String) -> Unit)? = null, replayFailure: String? = null,
    onOfflineSettings: (() -> Unit)? = null, downloadNeeded: Boolean = false, selection: HistoryWidgetSelection? = null, onSelectionShown: (HistoryWidgetSelection) -> Unit = {}) {
    val currentDraft = draft?.takeIf { it.visible }
    var highlighted by remember { mutableStateOf<HistoryWidgetSelection?>(null) }
    val leadingItems = (if (state.capacity.full) 1 else 0) +
        (if (state.storageProblem || draftProblem) 1 else 0) +
        (if (currentDraft != null && currentDraft.sourceId == null) 1 else 0)
    LaunchedEffect(selection, state.records, leadingItems) {
        val request = selection ?: return@LaunchedEffect
        var itemIndex = leadingItems
        val format = DateFormat.getDateInstance(DateFormat.MEDIUM)
        var previousDay: String? = null
        for (record in state.records) {
            val day = format.format(Date(record.createdAt))
            if (previousDay != day) itemIndex++
            if (record.id == request.id) {
                val hasText = record.transcript.isNotBlank() || !state.receivedTexts[record.id].isNullOrBlank() ||
                    currentDraft?.sourceId == record.id
                if (hasText && record.id !in ui.expanded) ui.expanded.add(record.id)
                ui.list.scrollToItem(itemIndex)
                snapshotFlow { ui.list.layoutInfo.visibleItemsInfo.any { it.key == request.id } }.first { it }
                highlighted = request
                onSelectionShown(request)
                break
            }
            previousDay = day
            itemIndex++
        }
    }
    LaunchedEffect(highlighted) {
        if (highlighted != null) {
            withFrameNanos { }
            delay(3_000)
            highlighted = null
        }
    }
    val deleteId = ui.deleteId
    val deleteRecord = state.records.firstOrNull { it.id == deleteId }
    if (deleteRecord != null) HistorySafeDialog(onDismiss = { ui.deleteId = null },
        content = { Text(stringResource(R.string.saved_delete_confirm)) }, buttons = {
            TextButton({ ui.deleteId = null }) { Text(stringResource(android.R.string.cancel)) }
            TextButton({ onDelete(deleteRecord.id); ui.deleteId = null },
                enabled = !state.retrying && deleteRecord.id !in state.ownedIds,
                modifier = Modifier.testTag("history_confirm_delete")) { Text(stringResource(R.string.saved_delete)) }
        })
    if (deleteId == SAVED_TEXT_DELETE_ID && currentDraft?.sourceId == null && currentDraft != null && onDraftClear != null)
        HistorySafeDialog(onDismiss = { ui.deleteId = null },
            content = { Text(stringResource(R.string.history_delete_text_confirm)) }, buttons = {
                TextButton({ ui.deleteId = null }) { Text(stringResource(android.R.string.cancel)) }
                TextButton({ onDraftClear(); ui.deleteId = null }, Modifier.testTag("history_confirm_delete_text")) {
                    Text(stringResource(R.string.history_delete))
                }
            })
    val dismissLabel = stringResource(R.string.history_close)
    val historyLabel = stringResource(R.string.history_title)
    Column(Modifier.widthIn(max = 640.dp).fillMaxWidth().padding(horizontal = 12.dp)
        .testTag("history_content").semantics {
            paneTitle = historyLabel
            if (dismissible) dismiss(dismissLabel) { onClose(); true }
        }) {
        LazyColumn(Modifier.fillMaxWidth().testTag("history_list"), state = ui.list,
            contentPadding = PaddingValues(top = 8.dp, bottom = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            if (state.capacity.full) item("capacity") {
                HistoryCapacityNotice(state.capacity, onLimit = onHistoryLimit)
            }
            if (state.storageProblem || draftProblem) item("storage") {
                Text(stringResource(R.string.error), color = MaterialTheme.colorScheme.error,
                    modifier = Modifier.padding(8.dp).testTag("history_problem").semantics { liveRegion = LiveRegionMode.Polite })
            }
            if (currentDraft != null && currentDraft.sourceId == null) item("retained-text") {
                SavedTextMessage(currentDraft, onDraftEdit,
                    if (onDraftClear != null) ({ ui.deleteId = SAVED_TEXT_DELETE_ID }) else null, onCopy, ui)
            }
            if (state.records.isEmpty() && (currentDraft == null || currentDraft.sourceId != null)) item("empty") {
                Column(Modifier.padding(horizontal = 12.dp, vertical = 24.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Text(stringResource(R.string.saved_empty), style = MaterialTheme.typography.titleMedium)
                    Text(stringResource(R.string.history_empty_hint), style = MaterialTheme.typography.bodyMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            state.records.forEachIndexed { index, record ->
                val day = DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(record.createdAt))
                val previousDay = state.records.getOrNull(index - 1)?.let { DateFormat.getDateInstance(DateFormat.MEDIUM).format(Date(it.createdAt)) }
                if (day != previousDay) item("day-${record.id}") {
                    Box(Modifier.fillMaxWidth().padding(vertical = 8.dp), contentAlignment = Alignment.Center) {
                        Text(day, style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                item(record.id) {
                    val rowDraft = currentDraft?.takeIf { it.sourceId == record.id }
                    val available = audioAvailable(record.id)
                    HistoryMessage(record, state, playback, available,
                        rowDraft, if (rowDraft != null) onDraftEdit else null,
                        onPlay, onRetry, { ui.deleteId = record.id }, onCopy, waveform, ui,
                        onProcess, onCancelProcessing, processingFailure == record.id, record.id in cancellableProcessing, onSeek,
                        onCloudReplay, replayFailure == record.id, onOfflineSettings, downloadNeeded, highlighted?.id == record.id)
                }
            }
        }
    }
}

@Composable
private fun HistoryMessage(record: SavedRecording, state: RecordingRecoveryState, playback: PlaybackState,
    available: Boolean, draft: HistoryDraft?, onEdit: ((String) -> Unit)?,
    onPlay: (String) -> Unit, onRetry: (String) -> Unit, onDelete: () -> Unit, onCopy: (String) -> Unit,
    waveform: @Composable (String, Float, Modifier) -> Unit, ui: HistoryUiState,
    onProcess: ((String) -> Unit)?, onCancelProcessing: (String) -> Unit, processingFailure: Boolean, canCancelProcessing: Boolean,
    onSeek: ((String, Float) -> Unit)?, onCloudReplay: ((String) -> Unit)?, replayFailed: Boolean,
    onOfflineSettings: (() -> Unit)?, downloadNeeded: Boolean, highlighted: Boolean) {
    val expanded = record.id in ui.expanded
    val text = draft?.text ?: state.receivedTexts[record.id] ?: record.transcript
    val owned = record.id in state.ownedIds
    val active = playback.id == record.id
    var seekPreview by remember(record.id, playback.id) { mutableStateOf<Float?>(null) }
    val duration = if (active && playback.duration > 0) playback.duration else record.durationSeconds.coerceAtLeast(0) * 1000
    val busy = record.status in setOf(SavedRecordingStatus.CAPTURING, SavedRecordingStatus.UPLOADING)
    val timestamp = DateFormat.getDateTimeInstance(DateFormat.MEDIUM, DateFormat.SHORT).format(Date(record.createdAt))
    val time = DateFormat.getTimeInstance(DateFormat.SHORT).format(Date(record.createdAt))
    val canRetry = record.kind == SavedRecordingKind.RECORD && available && record.status in
        setOf(SavedRecordingStatus.PENDING, SavedRecordingStatus.FAILED, SavedRecordingStatus.INTERRUPTED)
    val playLabel = stringResource(if (active && playback.loading) R.string.history_loading else if (active && playback.playing) R.string.history_pause else R.string.history_play)
    val status = when (record.status) {
        SavedRecordingStatus.COMPLETE -> if (record.partial) R.string.partial_text else null
        SavedRecordingStatus.CAPTURING -> R.string.recording
        SavedRecordingStatus.UPLOADING -> R.string.transcribing
        SavedRecordingStatus.FAILED -> null
        SavedRecordingStatus.INTERRUPTED -> R.string.saved_interrupted
        SavedRecordingStatus.UNAVAILABLE, SavedRecordingStatus.DELETING -> R.string.saved_unavailable
        SavedRecordingStatus.PENDING -> R.string.saved_pending
    }
    val busyLabel = stringResource(if (record.status == SavedRecordingStatus.CAPTURING) R.string.recording else R.string.transcribing)
    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
        Surface(shape = RoundedCornerShape(topStart = 24.dp, topEnd = 24.dp, bottomStart = 24.dp, bottomEnd = 8.dp),
            color = if (highlighted) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surface,
            border = if (highlighted) BorderStroke(2.dp, MaterialTheme.colorScheme.primary) else null,
            modifier = Modifier.widthIn(max = 560.dp).fillMaxWidth(.96f).testTag("history_card_${record.id}").animateContentSize()) {
            Column(Modifier.padding(horizontal = 12.dp, vertical = 8.dp)) {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    if (record.kind == SavedRecordingKind.RECORD) {
                        FilledIconButton({ onPlay(record.id) },
                            enabled = available && !busy && state.records.none { it.status == SavedRecordingStatus.CAPTURING },
                            modifier = Modifier.size(48.dp).testTag("history_play_${record.id}")
                                .semantics { contentDescription = "$playLabel, $timestamp" }) {
                            TransportMark(active && playback.playing, active && playback.loading)
                        }
                        val position = seekPreview ?: if (active) playback.fraction else 0f
                        WaveformScrubber(record.id, playback.id, position, duration, timestamp,
                            enabled = onSeek != null && available && !busy && state.records.none { it.status == SavedRecordingStatus.CAPTURING },
                            onPreview = { seekPreview = it }, onSeek = { onSeek?.invoke(record.id, it) },
                            modifier = Modifier.weight(1f).padding(horizontal = 8.dp).height(48.dp)) { modifier ->
                            if (available && record.status != SavedRecordingStatus.CAPTURING) waveform(record.id, position, modifier)
                            else AudioTrack(null, position, modifier)
                        }
                    } else Text(stringResource(R.string.saved_text_only), Modifier.weight(1f).padding(8.dp),
                        style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    val hasText = text.isNotBlank() || draft != null
                    when {
                        canRetry -> RetryControl(record.id, record.status == SavedRecordingStatus.PENDING,
                            record.id in state.receivedTexts, enabled = !state.retrying && !owned,
                            onRetry = { onRetry(record.id) })
                        busy && record.kind == SavedRecordingKind.RECORD -> IconButton({}, enabled = false,
                            modifier = Modifier.size(48.dp).testTag("history_busy_${record.id}")
                                .semantics { contentDescription = busyLabel }) {
                            CircularProgressIndicator(Modifier.size(20.dp), strokeWidth = 2.dp)
                        }
                        hasText -> TranscriptToggle(expanded, { ui.toggle(record.id) }, "history_expand_${record.id}")
                        record.kind == SavedRecordingKind.RECORD -> Spacer(Modifier.size(48.dp))
                    }
                }
                if (record.kind == SavedRecordingKind.RECORD) {
                    Text(
                        if (!available) stringResource(R.string.history_missing_audio)
                        else if (seekPreview != null) "${clock(((seekPreview ?: 0f) * duration / 1000).toInt())} / ${clock(duration / 1000)}"
                        else if (active) "${clock(playback.position / 1000)} / ${clock(playback.duration / 1000)}" else clock(record.durationSeconds),
                        modifier = Modifier.padding(start = 56.dp, end = 56.dp).testTag("history_duration_${record.id}"),
                        style = MaterialTheme.typography.labelSmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                if (canRetry && record.failure in setOf(SavedRecordingFailure.NETWORK, SavedRecordingFailure.OFFLINE_MODEL) && downloadNeeded) {
                    MessageNote(R.string.offline_history_missing_model)
                    if (onOfflineSettings != null) TextButton(onOfflineSettings) { Text(stringResource(R.string.current_settings)) }
                }
                if (expanded || (canRetry && text.isNotBlank())) {
                    val process = if (record.transcript.isNotBlank() && record.status == SavedRecordingStatus.COMPLETE && onProcess != null)
                        ({ onProcess(record.id) }) else null
                    val actions: @Composable (String, String) -> Unit = { value, label ->
                        TranscriptActions(value, label, { onCopy(value) }, "history_copy_${record.id}", process,
                            "process_text_${record.id}", !owned && !state.retrying, processTextLabel = record.editingSkipped)
                    }
                    if (record.editingSkipped) {
                        Surface(shape = MaterialTheme.shapes.small, color = MaterialTheme.colorScheme.surfaceContainerHighest) {
                            Text(stringResource(R.string.text_processing_skipped),
                                Modifier.padding(horizontal = 10.dp, vertical = 4.dp).testTag("history_editing_skipped_${record.id}"),
                                style = MaterialTheme.typography.labelMedium)
                        }
                    }
                    if (record.processingStatus == TextProcessingStatus.NONE)
                        TranscriptBody(text, onEdit, { onCopy(text) }, "history_text_${record.id}", "history_copy_${record.id}",
                            actions = { actions(text, stringResource(R.string.copy)) })
                    else if (record.transcript.isNotBlank()) ProcessedTranscriptBody(record, draft, onEdit, actions)
                    else TranscriptBody(text, onEdit, { onCopy(text) }, "history_text_${record.id}", "history_copy_${record.id}",
                        actions = { actions(text, stringResource(R.string.copy)) })
                    if (process != null) {
                        if (record.processingStatus == TextProcessingStatus.PROCESSING) {
                            LinearProgressIndicator(Modifier.fillMaxWidth().testTag("history_processing_${record.id}"))
                            MessageNote(R.string.text_processing)
                            if (canCancelProcessing) TextButton({ onCancelProcessing(record.id) }, Modifier.testTag("cancel_processing_${record.id}")) {
                                Text(stringResource(android.R.string.cancel))
                            }
                        }
                    }
                }
                if (record.onDevice && available && onCloudReplay != null) {
                    if (owned && canCancelProcessing) {
                        LinearProgressIndicator(Modifier.fillMaxWidth())
                        TextButton({ onCancelProcessing(record.id) }) { Text(stringResource(android.R.string.cancel)) }
                    } else TextButton({ onCloudReplay(record.id) }, enabled = !owned && !state.retrying,
                        modifier = Modifier.testTag("history_cloud_replay_${record.id}")) {
                        Text(stringResource(R.string.offline_cloud_replay))
                    }
                    if (replayFailed) MessageNote(R.string.offline_cloud_failed, error = true)
                }
                if (record.processingStatus in setOf(TextProcessingStatus.FAILED, TextProcessingStatus.INTERRUPTED) || processingFailure)
                    MessageNote(R.string.text_processing_failed, error = true)
                if (playback.failedId == record.id) MessageNote(R.string.history_playback_error, error = true)
                if (record.status == SavedRecordingStatus.INTERRUPTED && record.kind == SavedRecordingKind.RECORD) MessageNote(R.string.history_interrupted_audio)
                if (record.id in state.receivedTexts) MessageNote(R.string.saved_unsaved_text, error = true)
                Column(Modifier.fillMaxWidth().padding(start = 8.dp, top = 12.dp, bottom = 4.dp),
                    verticalArrangement = Arrangement.spacedBy(4.dp)) {
                    if (status != null) MessageStatus(status, false)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Text(time, Modifier.weight(1f).testTag("history_time_${record.id}"), style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (record.onDevice) OnDeviceHistoryMark()
                        DeleteControl(onDelete, !state.retrying && !owned && !busy, "history_delete_${record.id}",
                            timestamp + ", " + stringResource(R.string.history_delete))
                    }
                }
            }
        }
    }
}

@Composable
private fun ProcessedTranscriptBody(record: SavedRecording, draft: HistoryDraft?, onEdit: ((String) -> Unit)?,
    actions: @Composable (String, String) -> Unit) {
    val distinctEdits = draft != null && draft.text != record.transcript &&
        (record.processedText.isBlank() || draft.text != record.processedText)
    var processed by rememberSaveable(record.id, record.processedText) { mutableStateOf(record.processedText.isNotBlank()) }
    // A newly completed attempt opens its new result; retained edits remain independently selectable.
    var editsSelected by rememberSaveable(record.id, record.processedText) { mutableStateOf(false) }
    // Keep the editor while typing back to an identical value; never drop its focus mid-edit.
    val showEdits = onEdit != null || distinctEdits || (editsSelected && draft != null)
    val selectedVersion = if (editsSelected && showEdits) 2 else if (processed) 1 else 0
    Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
        val options = listOf(0 to R.string.text_recognized, 1 to R.string.text_processed) +
            if (showEdits) listOf(2 to R.string.text_edits) else emptyList()
        val option: @Composable (Int, Int, Modifier) -> Unit = { value, label, modifier ->
            FilterChip(selectedVersion == value, { editsSelected = value == 2; if (value != 2) processed = value == 1 },
                label = { Text(stringResource(label)) },
                enabled = value != 1 || record.processedText.isNotBlank(), modifier = modifier
                    .testTag("text_version_${when(value) { 0 -> "original"; 1 -> "processed"; else -> "edits" }}_${record.id}"))
        }
        if (showEdits || LocalDensity.current.fontScale > 1.3f) Column(Modifier.fillMaxWidth().selectableGroup()) {
            options.forEach { (value, label) -> option(value, label, Modifier.fillMaxWidth()) }
        } else Row(Modifier.fillMaxWidth().selectableGroup()) {
            options.forEach { (value, label) -> option(value, label, Modifier.weight(1f)) }
        }
        val text = when(selectedVersion) { 1 -> record.processedText; 2 -> draft?.text.orEmpty(); else -> record.transcript }
        if (selectedVersion == 2 && onEdit != null) BasicTextField(text, onEdit, Modifier.fillMaxWidth().testTag("transcript"),
            textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary))
        else SelectionContainer { Text(text, Modifier.testTag("history_text_${record.id}"), style = MaterialTheme.typography.bodyLarge) }
        actions(text, stringResource(when(selectedVersion) { 1 -> R.string.text_processing_copy_processed;
            2 -> R.string.text_copy_edits; else -> R.string.text_processing_copy_original }))
        if (selectedVersion == 1 && record.processingStatus != TextProcessingStatus.COMPLETE) Text(
            stringResource(R.string.text_processing_previous), style = MaterialTheme.typography.bodySmall,
            color = MaterialTheme.colorScheme.onSurfaceVariant)
    }
}

@Composable
private fun SavedTextMessage(draft: HistoryDraft, onEdit: ((String) -> Unit)?, onDelete: (() -> Unit)?, onCopy: (String) -> Unit, ui: HistoryUiState) {
    val expanded = ui.draftExpanded
    Surface(shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surface,
        modifier = Modifier.fillMaxWidth(.96f).testTag("history_draft").animateContentSize()) {
        Column(Modifier.padding(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.saved_text_only), Modifier.weight(1f), style = MaterialTheme.typography.labelLarge)
                TranscriptToggle(expanded, { ui.draftExpanded = !expanded }, "history_expand_draft")
            }
            if (expanded) TranscriptBody(draft.text, onEdit, { onCopy(draft.text) }, "history_text_draft", "copy")
            if (onDelete != null) Box(Modifier.fillMaxWidth().padding(top = 12.dp, bottom = 4.dp), contentAlignment = Alignment.CenterEnd) {
                DeleteControl(onDelete, true, "history_delete_draft", stringResource(R.string.history_delete))
            }
        }
    }
}

@Composable
private fun DeleteControl(onDelete: () -> Unit, enabled: Boolean, tag: String, label: String) {
    IconButton(onDelete, enabled = enabled,
        colors = IconButtonDefaults.iconButtonColors(contentColor = MaterialTheme.colorScheme.onSurfaceVariant),
        modifier = Modifier.size(48.dp).testTag(tag).semantics { contentDescription = label }) { DeleteGlyph() }
}

@Composable
private fun TranscriptToggle(expanded: Boolean, onToggle: () -> Unit, tag: String) {
    val label = stringResource(if (expanded) R.string.history_less else R.string.history_full_text)
    FilledTonalIconButton(onToggle, Modifier.size(48.dp).testTag(tag).semantics { contentDescription = label }) {
        DisclosureChevron(expanded)
    }
}

@Composable
private fun TranscriptActions(text: String, copyLabel: String, onCopy: () -> Unit, copyTag: String,
    onProcess: (() -> Unit)? = null, processTag: String = "process_text", processEnabled: Boolean = true,
    processTextLabel: Boolean = false) {
    Row(Modifier.fillMaxWidth().padding(vertical = 8.dp), horizontalArrangement = Arrangement.spacedBy(12.dp),
        verticalAlignment = Alignment.CenterVertically) {
        FilledTonalIconButton(onCopy, enabled = text.isNotBlank(), modifier = Modifier.size(48.dp).testTag(copyTag)
            .semantics { contentDescription = copyLabel }) {
            val color = LocalContentColor.current
            Canvas(Modifier.size(20.dp)) {
                drawRoundRect(color, Offset(size.width * .32f, size.height * .32f), Size(size.width * .58f, size.height * .58f),
                    CornerRadius(2.dp.toPx()), style = Stroke(2.dp.toPx()))
                drawPath(Path().apply {
                    moveTo(size.width * .65f, size.height * .12f); lineTo(size.width * .12f, size.height * .12f)
                    lineTo(size.width * .12f, size.height * .65f)
                }, color, style = Stroke(2.dp.toPx()))
            }
        }
        onProcess?.let { process ->
            if (processTextLabel) {
                FilledTonalButton(process, enabled = processEnabled, modifier = Modifier.testTag(processTag)) {
                    Text(stringResource(R.string.text_processing_apply))
                }
                return@let
            }
            val label = stringResource(R.string.text_processing_repeat)
            FilledIconButton(process, enabled = processEnabled,
                colors = IconButtonDefaults.filledIconButtonColors(containerColor = MaterialTheme.colorScheme.secondaryContainer,
                    contentColor = MaterialTheme.colorScheme.onSecondaryContainer),
                modifier = Modifier.size(48.dp).testTag(processTag).semantics { contentDescription = label }) { RetryGlyph() }
        }
    }
}

@Composable
internal fun DeleteGlyph() {
    val color = LocalContentColor.current
    Canvas(Modifier.size(20.dp)) {
        val stroke = Stroke(2.dp.toPx())
        drawRoundRect(color, Offset(size.width * .25f, size.height * .3f), Size(size.width * .5f, size.height * .6f), CornerRadius(1.dp.toPx()), style = stroke)
        drawLine(color, Offset(size.width * .12f, size.height * .25f), Offset(size.width * .88f, size.height * .25f), stroke.width)
        drawLine(color, Offset(size.width * .38f, size.height * .1f), Offset(size.width * .62f, size.height * .1f), stroke.width)
    }
}

@Composable
private fun RetryGlyph() {
    val color = LocalContentColor.current
    Canvas(Modifier.size(20.dp)) {
        drawArc(color, -40f, 280f, false, Offset(size.width * .15f, size.height * .15f),
            Size(size.width * .7f, size.height * .7f), style = Stroke(2.dp.toPx()))
        drawPath(Path().apply {
            moveTo(size.width * .8f, size.height * .05f)
            lineTo(size.width * .8f, size.height * .3f)
            lineTo(size.width * .55f, size.height * .3f)
        }, color, style = Stroke(2.dp.toPx()))
    }
}

@Composable
private fun RetryControl(id: String, pending: Boolean, saveReceived: Boolean, enabled: Boolean, onRetry: () -> Unit) {
    val label = stringResource(if (saveReceived) R.string.saved_save_received
        else if (pending) R.string.history_transcribe else R.string.history_retry)
    val colors = if (pending || saveReceived) IconButtonDefaults.filledIconButtonColors(
        containerColor = MaterialTheme.colorScheme.secondaryContainer, contentColor = MaterialTheme.colorScheme.onSecondaryContainer)
        else IconButtonDefaults.filledIconButtonColors(containerColor = MaterialTheme.colorScheme.errorContainer,
            contentColor = MaterialTheme.colorScheme.error)
    FilledIconButton(onRetry, enabled = enabled, colors = colors,
        modifier = Modifier.size(48.dp).testTag("history_retry_$id").semantics { contentDescription = label }) {
        RetryGlyph()
    }
}

@Composable
private fun TranscriptBody(text: String, onEdit: ((String) -> Unit)?, onCopy: () -> Unit, textTag: String, copyTag: String,
    actions: (@Composable () -> Unit)? = null) {
    Column(Modifier.fillMaxWidth().padding(horizontal = 8.dp)) {
        if (onEdit != null) BasicTextField(text, onEdit, Modifier.fillMaxWidth().testTag("transcript"),
            textStyle = MaterialTheme.typography.bodyLarge.copy(color = MaterialTheme.colorScheme.onSurface),
            cursorBrush = SolidColor(MaterialTheme.colorScheme.primary))
        else SelectionContainer { Text(text, Modifier.testTag(textTag), style = MaterialTheme.typography.bodyLarge) }
        if (actions != null) actions()
        else TranscriptActions(text, stringResource(R.string.copy), onCopy, copyTag)
    }
}

@Composable
private fun MessageNote(message: Int, error: Boolean = false) {
    Text(stringResource(message), Modifier.padding(horizontal = 8.dp, vertical = 4.dp).semantics { liveRegion = LiveRegionMode.Polite },
        style = MaterialTheme.typography.bodySmall, color = if (error) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun MessageStatus(message: Int, failed: Boolean) {
    Text(stringResource(message), Modifier.semantics { liveRegion = LiveRegionMode.Polite },
        style = MaterialTheme.typography.labelSmall,
        color = if (failed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant)
}

@Composable
private fun TransportMark(showPause: Boolean, loading: Boolean) {
    val color = MaterialTheme.colorScheme.onPrimary
    Canvas(Modifier.size(20.dp)) {
        if (loading) drawLine(color, Offset(size.width * .2f, center.y), Offset(size.width * .8f, center.y), 2.dp.toPx())
        else if (showPause) {
            drawRoundRect(color, Offset(size.width * .18f, 0f), Size(size.width * .22f, size.height), CornerRadius(1.dp.toPx()))
            drawRoundRect(color, Offset(size.width * .6f, 0f), Size(size.width * .22f, size.height), CornerRadius(1.dp.toPx()))
        } else drawPath(Path().apply { moveTo(size.width * .18f, 0f); lineTo(size.width, center.y); lineTo(size.width * .18f, size.height); close() }, color)
    }
}

@Composable
private fun LoadedAudioTrack(id: String, file: File?, position: Float, modifier: Modifier) {
    val peaks by produceState<List<Float>?>(null, id, file?.length(), file?.lastModified()) {
        if (file != null) value = AndroidAudioWaveform.read(file)
    }
    AudioTrack(peaks, position, modifier.testTag(if (peaks != null) "history_waveform_$id" else "history_waveform_pending_$id"))
}

@Composable
private fun AudioTrack(peaks: List<Float>?, position: Float, modifier: Modifier) {
    val progress by animateFloatAsState(position.coerceIn(0f, 1f), tween(200), label = "Audio progress")
    val color = MaterialTheme.colorScheme.primary
    Canvas(modifier.semantics { progressBarRangeInfo = ProgressBarRangeInfo(progress, 0f..1f) }) {
        val values = peaks ?: List(40) { 0f }
        val step = size.width / values.size.coerceAtLeast(1)
        values.forEachIndexed { index, amplitude ->
            val height = maxOf(2.dp.toPx(), amplitude * size.height)
            val width = minOf(2.dp.toPx(), step * .65f)
            drawRoundRect(color.copy(alpha = if ((index + .5f) / values.size <= progress) 1f else .38f),
                Offset(index * step, (size.height - height) / 2), Size(width, height), CornerRadius(width / 2))
        }
    }
}

private fun clock(seconds: Int) = "%02d:%02d".format(seconds / 60, seconds % 60)

@Composable
private fun OnDeviceHistoryMark() {
    val description = stringResource(R.string.offline_source_description)
    val tint = if (androidx.compose.foundation.isSystemInDarkTheme())
        androidx.compose.ui.graphics.Color(0xFF89E0CB) else androidx.compose.ui.graphics.Color(0xFF246F60)
    androidx.compose.foundation.Canvas(Modifier.size(22.dp).semantics { contentDescription = description }) {
        val stroke = 1.8.dp.toPx()
        val w = size.width
        val h = size.height
        drawRoundRect(tint, topLeft = androidx.compose.ui.geometry.Offset(w*.22f, h*.09f),
            size = androidx.compose.ui.geometry.Size(w*.56f, h*.82f),
            cornerRadius = androidx.compose.ui.geometry.CornerRadius(w*.11f),
            style = androidx.compose.ui.graphics.drawscope.Stroke(stroke))
        drawLine(tint, androidx.compose.ui.geometry.Offset(w*.43f, h*.72f),
            androidx.compose.ui.geometry.Offset(w*.57f, h*.72f), stroke)
    }
}
