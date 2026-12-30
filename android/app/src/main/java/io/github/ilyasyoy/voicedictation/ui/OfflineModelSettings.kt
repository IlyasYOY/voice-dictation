package io.github.ilyasyoy.voicedictation.ui

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import io.github.ilyasyoy.voicedictation.R
import io.github.ilyasyoy.voicedictation.offline.*
import java.util.Locale

@Composable
internal fun OfflineModelSettings(enabled: Boolean, localOnly: Boolean) {
    val library = LocalModels.get(LocalContext.current)
    val selected by library.selected.collectAsStateWithLifecycle()
    val words by library.useWords.collectAsStateWithLifecycle()
    val current by library.models.getValue(selected).state.collectAsStateWithLifecycle()
    var expanded by rememberSaveable { mutableStateOf(false) }
    SettingsGroup(Modifier.testTag("offline_model_settings")) {
        SettingsRow(selected.title, "local_models", summary(selected, current, localOnly),
            expanded = expanded, onClick = { expanded = !expanded })
        if (expanded) {
            for ((model, files) in library.models) {
                val state by files.state.collectAsStateWithLifecycle()
                if (state.status == ModelStatus.UNSUPPORTED && model != selected) continue
                SettingsDivider()
                ModelOption(model, state, selected == model, enabled,
                    onChoose = { library.choose(model) }, onDownload = files::download,
                    onCancel = files::cancel, onRemove = files::remove)
            }
            Text(stringResource(R.string.asr_wer_note), Modifier.padding(start = 16.dp, end = 16.dp, bottom = 10.dp),
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            SettingsDivider()
            Row(Modifier.fillMaxWidth().testTag("local_words")
                .toggleable(words, enabled, Role.Switch, onValueChange = library::setWords).padding(horizontal = 16.dp, vertical = 8.dp),
                verticalAlignment = Alignment.CenterVertically) {
                Text(stringResource(R.string.asr_words), Modifier.weight(1f), style = MaterialTheme.typography.bodyLarge)
                Switch(words, onCheckedChange = null, enabled = enabled)
            }
        }
    }
}

@Composable
private fun summary(model: SpeechModel, state: ModelState, localOnly: Boolean): String {
    val status = when (state.status) {
        ModelStatus.READY -> stringResource(if (localOnly) R.string.settings_model_downloaded else R.string.settings_model_reserve)
        ModelStatus.MISSING -> stringResource(R.string.asr_not_ready)
        ModelStatus.DOWNLOADING -> stringResource(R.string.offline_model_progress, state.percent)
        ModelStatus.FAILED -> stringResource(R.string.offline_model_failed)
        ModelStatus.NO_SPACE -> stringResource(R.string.offline_model_no_space)
        ModelStatus.UNSUPPORTED -> return stringResource(R.string.offline_model_unsupported)
    }
    val bytes = if (state.status == ModelStatus.READY) state.bytes else model.downloadBytes
    // Both engines scored 4 errors in 66 reference words on v1. See tools/asr.
    return String.format(Locale.getDefault(), "%.1f MiB · WER %.1f%%¹ · %s", bytes / 1048576.0, 400.0 / 66, status)
}

@Composable
internal fun ModelOption(model: SpeechModel, state: ModelState, chosen: Boolean, enabled: Boolean,
                         onChoose: () -> Unit, onDownload: () -> Unit, onCancel: () -> Unit, onRemove: () -> Unit) {
    var confirm by rememberSaveable { mutableStateOf(false) }
    var details by rememberSaveable { mutableStateOf(false) }
    var menu by remember { mutableStateOf(false) }
    val ready = state.status == ModelStatus.READY
    val downloading = state.status == ModelStatus.DOWNLOADING
    val ink = MaterialTheme.colorScheme.primary
    val label = stringResource(R.string.offline_model_remove)
    val choose = stringResource(R.string.asr_choose, model.title)
    Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 4.dp, top = 5.dp, bottom = 5.dp),
        verticalAlignment = Alignment.CenterVertically) {
        Column(Modifier.weight(1f).then(if (ready) Modifier.clickable(enabled = enabled, onClickLabel = choose,
            role = Role.RadioButton, onClick = onChoose).semantics { selected = chosen }
            .testTag("choose_" + model.name) else Modifier).heightIn(min = 48.dp), verticalArrangement = Arrangement.Center) {
            Text(model.title, style = MaterialTheme.typography.bodyLarge)
            Text(summary(model, state, true), style = MaterialTheme.typography.bodySmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (downloading) {
            val cancel = stringResource(android.R.string.cancel)
            IconButton(onCancel, Modifier.testTag("cancel_" + model.name).semantics { contentDescription = cancel }) {
                Text("×", Modifier.clearAndSetSemantics { }, style = MaterialTheme.typography.headlineSmall)
            }
        } else if (ready) {
            RadioButton(chosen, onClick = onChoose, enabled = enabled,
                modifier = Modifier.semantics { contentDescription = choose })
        } else if (state.status != ModelStatus.UNSUPPORTED) {
            val action = stringResource(if (state.status == ModelStatus.MISSING) R.string.offline_model_download else R.string.offline_model_retry)
            IconButton(onDownload, Modifier.testTag("download_" + model.name).semantics { contentDescription = "$action ${model.title}" }, enabled) {
                Canvas(Modifier.size(24.dp)) {
                    val u = size.width / 24
                    fun line(x: Int, y: Int, x2: Int, y2: Int) =
                        drawLine(ink, Offset(x*u, y*u), Offset(x2*u, y2*u), 2*u, StrokeCap.Round)
                    line(12, 3, 12, 15); line(7, 10, 12, 15); line(17, 10, 12, 15)
                    line(5, 18, 5, 20); line(5, 20, 19, 20); line(19, 18, 19, 20)
                }
            }
        }
        Box {
            val more = stringResource(R.string.asr_more, model.title)
            IconButton({ menu = true }, Modifier.testTag("more_" + model.name).semantics { contentDescription = more }) {
                val color = LocalContentColor.current
                Canvas(Modifier.size(24.dp)) {
                    for (i in -1..1) drawCircle(color, 2.dp.toPx(), center.copy(y = center.y + i * 6.dp.toPx()))
                }
            }
            DropdownMenu(menu, { menu = false }) {
                DropdownMenuItem({ Text(stringResource(R.string.asr_details)) }, { menu = false; details = !details })
                if (ready) DropdownMenuItem({ Text(label) }, { menu = false; confirm = true },
                    modifier = Modifier.testTag("remove_offline_model"), enabled = enabled, leadingIcon = { DeleteGlyph() })
            }
        }
    }
    if (downloading) LinearProgressIndicator(progress = { state.percent / 100f },
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp))
    if (details) Column(Modifier.padding(horizontal = 16.dp, vertical = 8.dp)) {
        Text(if (ready) stringResource(R.string.asr_disk, state.bytes)
            else stringResource(R.string.asr_transfer, model.downloadBytes), style = MaterialTheme.typography.bodySmall)
        Text(stringResource(R.string.asr_wer_groups), style = MaterialTheme.typography.bodySmall)
        Text(stringResource(R.string.asr_recall, if (model == SpeechModel.TINY) 2 else 4),
            style = MaterialTheme.typography.bodySmall)
        val tiny = model == SpeechModel.TINY
        Text(stringResource(R.string.asr_speed, if (tiny) 346 else 1028, if (tiny) 176 else 1152,
            String.format(Locale.getDefault(), "%.3f", if (tiny) 0.065 else 0.418)), style = MaterialTheme.typography.bodySmall)
        if (tiny) Text(stringResource(R.string.asr_tiny_locale), style = MaterialTheme.typography.bodySmall)
    }
    if (confirm && ready) AlertDialog(onDismissRequest = { confirm = false }, title = { Text(label) },
        text = { Text(stringResource(R.string.offline_model_remove_note, model.title)) },
        confirmButton = {
            TextButton({ confirm = false; onRemove() }, enabled = enabled, modifier = Modifier.testTag("confirm_remove_offline_model")) {
                Text(stringResource(R.string.offline_model_remove_confirm))
            }
        },
        dismissButton = { TextButton({ confirm = false }) { Text(stringResource(android.R.string.cancel)) } })
}
