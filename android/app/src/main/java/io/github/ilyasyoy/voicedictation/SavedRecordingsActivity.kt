package io.github.ilyasyoy.voicedictation

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import androidx.activity.ComponentActivity
import java.util.UUID

internal data class HistoryWidgetSelection(val id: String, val play: Boolean, val delivery: Int)

/** Explicit internal requests are consumed once. MainActivity is exported for the launcher,
 * so extras alone must never be able to start playback of a private recording. */
internal object HistoryNavigation {
    data class Request(val token: String, val recordingId: String? = null, val play: Boolean = false)
    private const val ACTION = "io.github.ilyasyoy.voicedictation.OPEN_HISTORY"
    private const val EXTRA_TOKEN = "history_request_token"
    private val pending = mutableMapOf<String, Request>()

    @Synchronized
    fun intent(context: Context, recordingId: String? = null, play: Boolean = false): Intent {
        val request = Request(UUID.randomUUID().toString(), recordingId, play)
        // Requests are only retained until the Activity receives them; bound the queue if
        // Android declines an activity launch while the app is in the background.
        if (pending.size >= 16) pending.remove(pending.keys.first())
        pending[request.token] = request
        return Intent(context, MainActivity::class.java)
            .setAction(ACTION).putExtra(EXTRA_TOKEN, request.token)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
    }

    @Synchronized
    fun consume(intent: Intent): Request? =
        if (intent.action == ACTION) intent.getStringExtra(EXTRA_TOKEN)?.let { pending.remove(it) } else null
}

/** Compatibility destination for existing launcher PendingIntents. It never draws history:
 * the shared, adaptive main screen owns UI, playback and selection on all form factors. */
class SavedRecordingsActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        forward(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        forward(intent)
    }

    private fun forward(intent: Intent) {
        val id = intent.data?.takeIf {
            intent.action == WIDGET_HISTORY && it.scheme == WIDGET_SCHEME && it.authority == "recording"
        }?.lastPathSegment
        startActivity(HistoryNavigation.intent(this, id, id != null && intent.getBooleanExtra(EXTRA_PLAY, false)))
        finish()
    }

    internal companion object {
        private const val WIDGET_HISTORY = "io.github.ilyasyoy.voicedictation.widget.HISTORY"
        private const val EXTRA_PLAY = "widget_play_recording"
        private const val WIDGET_SCHEME = "voice-dictation-widget"

        fun widgetSelection(recordId: String, play: Boolean = false) = Intent()
            .setData(Uri.Builder().scheme(WIDGET_SCHEME).authority("recording").appendPath(recordId).build())
            .putExtra(EXTRA_PLAY, play)

        fun widgetIntent(context: Context, recordId: String? = null) =
            Intent(context, SavedRecordingsActivity::class.java).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                action = WIDGET_HISTORY
                if (recordId != null) data = Uri.Builder().scheme(WIDGET_SCHEME).authority("recording")
                    .appendPath(recordId).build()
            }
    }
}
