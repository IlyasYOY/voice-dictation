package io.github.ilyasyoy.voicedictation.offline

import java.io.File
import org.json.JSONArray

internal object TinyNative {
    val available: Boolean = try {
        System.loadLibrary("voice_tiny")
        true
    } catch (_: LinkageError) { false }
    external fun open(folder: String): Long
    external fun decode(handle: Long, samples: FloatArray, context: ByteArray): ByteArray?
    external fun close(handle: Long)
}

internal suspend fun recognizeWithTiny(model: File, audio: File, words: List<String>): String {
    val hints = words.joinToString("\n").encodeToByteArray()
    val handle = TinyNative.open(model.absolutePath)
    if (handle == 0L) throw LocalRecognitionFailure()
    val text = StringBuilder()
    try {
        decodeAudio(audio) { pcm, rate ->
            val samples = mono16k(pcm, rate)
            if (samples.isEmpty()) return@decodeAudio
            val json = TinyNative.decode(handle, samples, hints) ?: throw LocalRecognitionFailure()
            val chunks = JSONArray(json.decodeToString())
            for (i in 0 until chunks.length()) {
                val chunk = chunks.getJSONArray(i)
                for (j in 0 until chunk.length()) {
                    val token = chunk.getJSONObject(j)
                    if (text.isNotEmpty() && !token.optBoolean("join")) text.append(' ')
                    text.append(token.getString("text"))
                }
            }
        }
    } finally { TinyNative.close(handle) }
    return text.toString().trim().ifEmpty { throw LocalRecognitionFailure() }
}

// Average over each output interval for downsampling. The recorder supplies 24 kHz mono AAC.
internal fun mono16k(pcm: FloatArray, rate: Int): FloatArray {
    require(rate in 8000..96000)
    if (rate == 16000) return pcm
    val step = rate / 16000.0
    return FloatArray((pcm.size / step).toInt()) { index ->
        val start = index * step
        val end = (index + 1) * step
        var value = 0.0
        var pos = start.toInt()
        while (pos < end && pos < pcm.size) {
            val overlap = minOf(end, pos + 1.0) - maxOf(start, pos.toDouble())
            value += overlap * pcm[pos++]
        }
        (value / step).toFloat()
    }
}
