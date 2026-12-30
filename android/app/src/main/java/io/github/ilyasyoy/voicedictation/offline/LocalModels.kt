package io.github.ilyasyoy.voicedictation.offline

import android.content.Context
import android.os.Build
import android.os.storage.StorageManager
import androidx.core.content.edit
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.DigestInputStream
import java.security.MessageDigest
import java.util.concurrent.TimeUnit
import java.util.zip.GZIPInputStream
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.stateIn
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import okhttp3.OkHttpClient
import okhttp3.Request

internal enum class ModelStatus { MISSING, DOWNLOADING, READY, FAILED, NO_SPACE, UNSUPPORTED }
internal data class ModelState(val status: ModelStatus, val percent: Int = 0, val bytes: Long = 0)
internal class LocalRecognitionFailure : IOException()

internal data class Asset(val name: String, val bytes: Long, val sha: String,
                          val transferBytes: Long = bytes, val gzipHash: String? = null) {
    init { require(Regex("[a-zA-Z0-9][a-zA-Z0-9._-]*").matches(name)) }
    val remoteName get() = if (gzipHash == null) name else "$name.gz"

    suspend fun unpack(source: InputStream, output: File, report: (Long) -> Unit) {
        val compressed = MessageDigest.getInstance("SHA-256")
        val raw = MessageDigest.getInstance("SHA-256")
        var received = 0L
        val limited = object : DigestInputStream(source, compressed) {
            fun count(n: Int) {
                if (n <= 0) return
                received += n
                check(received <= transferBytes)
                report(received)
            }
            override fun read(): Int = super.read().also { if (it >= 0) count(1) }
            override fun read(b: ByteArray, off: Int, len: Int): Int = super.read(b, off, len).also { count(it) }
        }
        val payload = if (gzipHash != null) GZIPInputStream(limited, 65536) else limited
        var written = 0L
        payload.use { input ->
            output.outputStream().use { sink ->
                val buffer = ByteArray(128 * 1024)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val n = input.read(buffer)
                    if (n < 0) break
                    written += n
                    check(written <= bytes)
                    if (gzipHash != null) raw.update(buffer, 0, n)
                    sink.write(buffer, 0, n)
                }
                sink.fd.sync()
            }
        }
        fun MessageDigest.hex() = digest().joinToString("") { "%02x".format(it) }
        check(written == bytes && received == transferBytes && compressed.hex() == (gzipHash ?: sha))
        if (gzipHash != null) check(raw.hex() == sha)
    }
}

internal enum class SpeechModel(val title: String, val folder: String, val repo: String,
                                val revision: String, val files: List<Asset>) {
    PARAKEET("Parakeet Ultra", "parakeet-ultra", "Alexqwqw/parakeet-ultra-sherpa-onnx-int8",
        "3e585661a664da28ff5d9293c5baaca22f930b8e", listOf(
            Asset("tokens.txt", 93939, "d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d"),
            Asset("bpe.vocab", 117408, "41d5e71b3591642eff088151efd7acd4e750124cc0054c8ba9fa3245187a4804"),
            Asset("encoder.int8.onnx", 652282395, "4ef28650a81a38bc05124745dcfe776ff2bca7ac1d6009893a0f87d64bdf8b43"),
            Asset("decoder.int8.onnx", 11845275, "94373c6405c8149d1c9d1e9862514e0e3e88dab1c7de18fac9d5df9c6ba5efdd"),
            Asset("joiner.int8.onnx", 6355277, "8a71aaccfdba3d451775507a889afd2257d2e754463fd81095a8c8f290f924c2"),
        )),
    TINY("Telegram TinyASR", "tinyasr", "TelegramMessenger/TinyASR",
        "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239", listOf(
            Asset("en-ru-uk.tzf", 38257705, "78ab8bfdf294829dcc804ec9403283bb9ce4e69483ea59812c49ea5934b7ee69",
                33400935, "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
            Asset("tinylid.bin", 4443098, "fd4535843d26625a3267b5ca269e145007c62188da718672930bb409653e64bc",
                3877996, "40237963d6012b31ac8a62a3efe887f0a1a1a07ed6dd99bf0b3e48b739029876"),
            Asset("silero_vad.onnx", 2204103, "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
                1936861, "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13"),
        ));

    val downloadBytes = files.sumOf { it.transferBytes }
    val diskBytes = files.sumOf { it.bytes }
    val url get() = "https://huggingface.co/$repo/resolve/$revision/" + if (this == TINY) "models/" else ""
}

internal fun localHints(enabled: Boolean, read: () -> List<String>) =
    if (enabled) read() else emptyList()

internal class LocalModels private constructor(context: Context) {
    private val prefs = context.getSharedPreferences("speechModels", Context.MODE_PRIVATE)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val selected = MutableStateFlow(SpeechModel.entries.firstOrNull {
        it.folder == prefs.getString("selected", null)
    } ?: SpeechModel.PARAKEET)
    val useWords = MutableStateFlow(prefs.getBoolean("words", true))
    val models: Map<SpeechModel, ModelFiles> = SpeechModel.entries.associateWith { model ->
        ModelFiles(context, model) { installed ->
            if (!ready) {
                if (installed.ready) choose(installed.model)
                else selectOther(installed.model)
            }
        }
    }
    private val current: ModelFiles get() = models.getValue(selected.value)
    val ready: Boolean get() = current.ready
    val state = combine(selected, models.getValue(SpeechModel.PARAKEET).state, models.getValue(SpeechModel.TINY).state) {
        selection, parakeet, tiny -> if (selection == SpeechModel.TINY) tiny else parakeet
    }.stateIn(scope, SharingStarted.Eagerly, current.state.value)

    @Synchronized private fun selectOther(removed: SpeechModel) {
        if (selected.value == removed) models.values.firstOrNull { it.ready }?.let { choose(it.model) }
    }
    @Synchronized fun choose(model: SpeechModel) {
        if (!models.getValue(model).ready) return
        prefs.edit { putString("selected", model.folder) }
        selected.value = model
    }
    fun setWords(value: Boolean) {
        prefs.edit { putBoolean("words", value) }
        useWords.value = value
    }
    suspend fun transcribe(audio: File, words: () -> List<String>) =
        current.transcribe(audio, localHints(useWords.value, words))

    companion object {
        private var instance: LocalModels? = null
        @Synchronized fun get(context: Context) =
            instance ?: LocalModels(context.applicationContext).also { instance = it }
    }
}

internal class ModelFiles(context: Context, val model: SpeechModel, private val changed: (ModelFiles) -> Unit) {
    private val root = File(context.noBackupFilesDir, model.folder)
    private val active = File(root, model.revision)
    private val staging = File(root, "download")
    private val storage = checkNotNull(context.getSystemService(StorageManager::class.java))
    private fun allocatableSpace() = storage.getAllocatableBytes(storage.getUuidForPath(root))
    private val mutex = Mutex()
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val client = OkHttpClient.Builder().connectTimeout(15, TimeUnit.SECONDS)
        .followSslRedirects(false).readTimeout(45, TimeUnit.SECONDS).build()
    private var downloadJob: Job? = null
    private val supported = when (model) {
        SpeechModel.TINY -> "arm64-v8a" in Build.SUPPORTED_ABIS && TinyNative.available
        SpeechModel.PARAKEET -> Build.SUPPORTED_ABIS.any { it == "arm64-v8a" || it == "x86_64" }
    }
    private val mutable = MutableStateFlow(initial())
    val state = mutable.asStateFlow()
    val ready: Boolean get() = state.value.status == ModelStatus.READY

    private fun initial(): ModelState {
        if (!supported) return ModelState(ModelStatus.UNSUPPORTED)
        if (Files.isSymbolicLink(root.toPath()) || Files.isSymbolicLink(active.toPath())) return ModelState(ModelStatus.FAILED)
        var total = 0L
        for (asset in model.files) {
            val file = File(active, asset.name)
            if (!file.isFile || Files.isSymbolicLink(file.toPath()) || file.length() != asset.bytes)
                return ModelState(ModelStatus.MISSING)
            total += file.length()
        }
        return ModelState(ModelStatus.READY, bytes = total)
    }

    // Do not follow links or recursively delete unknown contents.
    private fun clear(dir: File) {
        check(!Files.isSymbolicLink(root.toPath()) && !Files.isSymbolicLink(dir.toPath()))
        if (!dir.exists()) return
        for (item in model.files) Files.deleteIfExists(File(dir, item.name).toPath())
        Files.delete(dir.toPath())
    }

    @OptIn(ExperimentalCoroutinesApi::class)
    @Synchronized fun download() {
        if (!supported || ready || downloadJob?.isCompleted == false) return
        mutable.value = ModelState(ModelStatus.DOWNLOADING)
        downloadJob = scope.launch(start = CoroutineStart.ATOMIC) {
            try {
                mutex.withLock {
                    ensureActive()
                    check(root.isDirectory || root.mkdirs())
                    clear(staging)
                    check(staging.mkdir())
                    if (allocatableSpace() < model.diskBytes + 32_000_000L) {
                        mutable.value = ModelState(ModelStatus.NO_SPACE)
                        return@withLock
                    }
                    var completed = 0L
                    for (item in model.files) {
                        transfer(item, completed)
                        completed += item.transferBytes
                    }
                    ensureActive()
                    clear(active)
                    Files.move(staging.toPath(), active.toPath(), StandardCopyOption.ATOMIC_MOVE)
                    mutable.value = initial()
                    changed(this@ModelFiles)
                }
            } catch (_: CancellationException) {
                mutable.value = initial()
            } catch (_: Exception) {
                mutable.value = ModelState(if (runCatching { allocatableSpace() < 32_000_000L }.getOrDefault(false))
                    ModelStatus.NO_SPACE else ModelStatus.FAILED)
            } finally { runCatching { clear(staging) } }
        }
    }

    private suspend fun transfer(item: Asset, completed: Long) = coroutineScope {
        val call = client.newCall(Request.Builder().url(model.url + item.remoteName).build())
        val guard = launch(start = CoroutineStart.UNDISPATCHED) {
            try { awaitCancellation() } finally { call.cancel() }
        }
        try {
            call.execute().use { response ->
                check(response.isSuccessful)
                checkNotNull(response.body).byteStream().use { source ->
                    item.unpack(source, File(staging, item.name)) { read ->
                        val percent = ((completed + read) * 100 / model.downloadBytes).toInt().coerceAtMost(99)
                        if (mutable.value.percent != percent) mutable.value = ModelState(ModelStatus.DOWNLOADING, percent)
                    }
                }
            }
        } catch (error: IOException) {
            ensureActive()
            throw error
        } finally { guard.cancel() }
    }

    @Synchronized fun cancel() { if (!ready) downloadJob?.cancel() }

    fun remove() {
        if (!ready) return
        scope.launch {
            mutex.withLock {
                if (!ready) return@withLock
                mutable.value = try { clear(active); initial() }
                catch (_: IOException) { ModelState(ModelStatus.FAILED) }
                changed(this@ModelFiles)
            }
        }
    }
    suspend fun transcribe(audio: File, words: List<String>): String = withContext(Dispatchers.IO) {
        mutex.withLock {
            if (!ready || initial().status != ModelStatus.READY) throw LocalRecognitionFailure()
            try {
                when (model) {
                    SpeechModel.PARAKEET -> recognizeWithParakeet(active, audio, words)
                    SpeechModel.TINY -> recognizeWithTiny(active, audio, words)
                }
            } catch (e: CancellationException) { throw e }
            catch (_: Exception) { throw LocalRecognitionFailure() }
            catch (_: LinkageError) { throw LocalRecognitionFailure() }
        }
    }
}
