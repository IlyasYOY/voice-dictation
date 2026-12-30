package io.github.ilyasyoy.voicedictation.session

import io.github.ilyasyoy.voicedictation.diagnostics.*

import android.content.Context
import android.net.ConnectivityManager
import io.github.ilyasyoy.voicedictation.offline.LocalModels
import java.io.File
import io.github.ilyasyoy.voicedictation.data.*
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Application composition root. Shared transports/storage; fresh audio and lifecycle per owner. */
internal object DictationSessions {
    private var sharedFileTranscription: Transcriber? = null
    @Synchronized private fun fileTranscription(context: Context): Transcriber {
        sharedFileTranscription?.let { return it }
        val app = context.applicationContext
        val provider = OpenAiTranscriber(keywords = { AndroidVocabularyStorage.repository(app).snapshot() })
        val mode = OpenAiMode.get(app)
        return object : Transcriber {
            override suspend fun transcribe(audio: File, key: String): String = transcribe(audio, key, null)
            override suspend fun transcribe(audio: File, key: String, contextPrompt: String?): String =
                mode.request { withContext(Dispatchers.IO) { provider.transcribe(audio, key, contextPrompt) } }
        }
            .also { sharedFileTranscription = it }
    }
    private fun textProcessing(context: Context): TextProcessor {
        val mode = OpenAiMode.get(context)
        val provider = OpenAiTextProcessor()
        return TextProcessor { input, key, settings -> mode.request { provider.process(input, key, settings) } }
    }
    private var keys: ApiKeyStore? = null
    @Synchronized private fun keys(context: Context): ApiKeyStore =
        keys ?: AndroidApiKeyStore(context.applicationContext).also { keys = it }

    fun prepare(context: Context) {
        runCatching {AndroidRecordingStorage.repository(context)}
            .onSuccess {RecordingRecovery.processOwned.attach(it)}
            .onFailure {Diagnostics.failure(DiagnosticArea.RECOVERY, DiagnosticAction.STORAGE, it);RecordingRecovery.processOwned.storageUnavailable()}
    }

    fun create(context: Context, scope: CoroutineScope, keyStore: ApiKeyStore? = null,
               fileTranscriber: Transcriber? = null, mainDraft:Boolean=false,
               editorContext: suspend () -> String? = { null }): DictationSession {
        val app = context.applicationContext
        prepare(app)
        val offline = LocalModels.get(app)
        return DictationSession(scope, DeferredAudioRecorder {prepare(app);AndroidAudioRecorder(app)}, fileTranscriber ?: fileTranscription(app),
            keyStore ?: keys(app),
            StoredRecordingRetention({AndroidRecordingStorage.repository(app)},mainDraft),
            processingSettings = { TextProcessingPreferences(app).read() },
            localTranscriber = if (fileTranscriber == null) ({ audio ->
                offline.transcribe(audio) { AndroidVocabularyStorage.repository(app).snapshot() }
            }) else null,
            localReady = { fileTranscriber == null && offline.ready },
            textProcessor = textProcessing(app),
            hasNetwork = { hasNetwork(app) },
            localOnly = { OpenAiMode.get(app).localOnly.value },
            editorContext = editorContext,
            textEditingDecision = OpenAiTextEditingDecision().let { provider ->
                TextEditingDecision { text, key, settings ->
                    OpenAiMode.get(app).request { provider.canLeaveUnchanged(text, key, settings) }
                }
            })
    }

    private fun hasNetwork(context: Context) =
        context.getSystemService(ConnectivityManager::class.java)?.activeNetwork != null

    suspend fun transcribeRetainedWithFallback(context: Context, audio: File): RoutedTranscript {
        val offline = LocalModels.get(context)
        val localOnly = OpenAiMode.get(context).localOnly.value
        val key = if (localOnly) null else keys(context).load()
        return routeTranscription(key != null && hasNetwork(context), offline.ready, cloudDeadlineMillis(audio),
            cloud = {
                if (!hasNetwork(context)) throw java.net.NoRouteToHostException()
                fileTranscription(context).transcribe(audio, key ?: throw MissingSavedKey())
            },
            local = { offline.transcribe(audio) { AndroidVocabularyStorage.repository(context).snapshot() } }, localOnly = localOnly)
    }

    suspend fun transcribeRetained(context: Context, audio: File): String {
        if (OpenAiMode.get(context).localOnly.value) throw CloudDisabled()
        val key=keys(context).load() ?: throw MissingSavedKey()
        return fileTranscription(context).transcribe(audio,key)
    }
    suspend fun processRetained(context: Context, id: String, settings: TextProcessingSettings): String? =
        OpenAiMode.get(context).request {
            processSavedText(AndroidRecordingStorage.repository(context), id, settings,
                loadKey = { keys(context).load() ?: throw MissingSavedKey() },
                processor = OpenAiTextProcessor())
        }
    suspend fun textModels(context: Context): List<String> = OpenAiMode.get(context).request {
        val key = keys(context).load() ?: throw MissingSavedKey()
        OpenAiTextModels().list(key)
    }
}

internal class MissingSavedKey : java.io.IOException("Saved key unavailable")
