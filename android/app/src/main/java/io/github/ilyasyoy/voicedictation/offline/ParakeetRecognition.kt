package io.github.ilyasyoy.voicedictation.offline

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import com.k2fsa.sherpa.onnx.FeatureConfig
import com.k2fsa.sherpa.onnx.OfflineModelConfig
import com.k2fsa.sherpa.onnx.OfflineRecognizer
import com.k2fsa.sherpa.onnx.OfflineRecognizerConfig
import com.k2fsa.sherpa.onnx.OfflineTransducerModelConfig
import java.io.File
import java.nio.ByteOrder
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

internal suspend fun recognizeWithParakeet(model: File, audio: File, words: List<String>): String {
    fun modelFile(name: String) = File(model, name).absolutePath
    val hints = words.map { it.replace('/', ' ').replace(':', ' ').trim() }.filter(String::isNotEmpty).joinToString("/")
    val config = OfflineRecognizerConfig(
        featConfig = FeatureConfig(sampleRate = 16000, featureDim = 128),
        modelConfig = OfflineModelConfig(
            transducer = OfflineTransducerModelConfig(modelFile("encoder.int8.onnx"), modelFile("decoder.int8.onnx"), modelFile("joiner.int8.onnx")),
            tokens = modelFile("tokens.txt"), modelingUnit = "bpe", bpeVocab = modelFile("bpe.vocab"),
            modelType = "nemo_transducer", numThreads = 2,
        ),
        decodingMethod = if (hints.isEmpty()) "greedy_search" else "modified_beam_search",
        hotwordsScore = 1.5f,
    )
    val recognizer = OfflineRecognizer(config = config)
    try {
        val texts = mutableListOf<String>()
        decodeAudio(audio) { pcm, rate ->
            if (pcm.any { kotlin.math.abs(it) > 0.008f }) {
                val stream = if (hints.isEmpty()) recognizer.createStream() else recognizer.createStream(hints)
                try {
                    stream.acceptWaveform(pcm, rate)
                    recognizer.decode(stream)
                    recognizer.getResult(stream).text.trim().takeIf { it.isNotEmpty() }?.let(texts::add)
                } finally { stream.release() }
            }
        }
        return texts.joinToString(" ").ifBlank { throw LocalRecognitionFailure() }
    } finally { recognizer.release() }
}

/** Decode the retained AAC file directly. Keep at most about twenty seconds of PCM in memory. */
internal suspend fun decodeAudio(audio: File, consume: (FloatArray, Int) -> Unit) {
    val extractor = MediaExtractor()
    try {
        extractor.setDataSource(audio.absolutePath)
        val track = (0 until extractor.trackCount).first {
            extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
        }
        val inputFormat = extractor.getTrackFormat(track)
        extractor.selectTrack(track)
        val codec = MediaCodec.createDecoderByType(checkNotNull(inputFormat.getString(MediaFormat.KEY_MIME)))
        try {
            codec.configure(inputFormat, null, null, 0)
            codec.start()
            var inputDone = false
            var outputDone = false
            var rate = inputFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            var channels = inputFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            require(rate in 8000..96000 && channels in 1..8)
            var samples = FloatArray(rate * 20)
            var used = 0
            val info = MediaCodec.BufferInfo()
            var idle = 0
            while (!outputDone) {
                currentCoroutineContext().ensureActive()
                if (!inputDone) {
                    val index = codec.dequeueInputBuffer(5000)
                    if (index >= 0) {
                        val buf = checkNotNull(codec.getInputBuffer(index))
                        val length = extractor.readSampleData(buf, 0)
                        if (length < 0) {
                            codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            inputDone = true
                        } else {
                            codec.queueInputBuffer(index, 0, length, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                when (val out = codec.dequeueOutputBuffer(info, 10000)) {
                    MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val format = codec.outputFormat
                        val newRate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        val newChannels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        require(newRate in 8000..96000 && newChannels in 1..8)
                        require(!format.containsKey(MediaFormat.KEY_PCM_ENCODING) ||
                            format.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_16BIT)
                        if (newRate != rate && used > 0) { consume(samples.copyOf(used), rate); used = 0 }
                        if (newRate != rate) samples = FloatArray(newRate * 20)
                        rate = newRate
                        channels = newChannels
                    }
                    MediaCodec.INFO_TRY_AGAIN_LATER -> check(++idle < 500)
                    else -> if (out >= 0) {
                        idle = 0
                        if (info.size > 0) {
                            val buf = checkNotNull(codec.getOutputBuffer(out)).order(ByteOrder.LITTLE_ENDIAN)
                            buf.position(info.offset)
                            buf.limit(info.offset + info.size)
                            while (buf.remaining() >= channels * 2) {
                                var value = 0
                                repeat(channels) { value += buf.short.toInt() }
                                samples[used++] = value / (channels * 32768f)
                                if (used == samples.size) {
                                    // Choose the quietest 40 ms near the end rather than always cutting mid-word.
                                    val interval = rate / 25
                                    var cut = used
                                    var best = Float.MAX_VALUE
                                    for (start in used - rate until used - interval step interval) {
                                        var energy = 0f
                                        for (i in start until start + interval) energy += kotlin.math.abs(samples[i])
                                        if (energy < best) { best = energy; cut = start + interval / 2 }
                                    }
                                    consume(samples.copyOf(cut), rate)
                                    samples.copyInto(samples, 0, cut, used)
                                    used -= cut
                                }
                            }
                        }
                        outputDone = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                        codec.releaseOutputBuffer(out, false)
                    }
                }
            }
            if (used > 0) consume(samples.copyOf(used), rate)
        } finally { codec.release() }
    } finally { extractor.release() }
}
