package io.github.ilyasyoy.voicedictation.offline

import java.io.ByteArrayOutputStream
import java.io.File
import java.security.MessageDigest
import java.util.zip.GZIPOutputStream
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Test

class LocalModelsTest {
    private fun hash(bytes: ByteArray) = MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it) }

    @Test fun disabledHintsDoNotRequireReadableVocabulary() {
        assertTrue(localHints(false) { error("unavailable") }.isEmpty())
        assertEquals(listOf("example"), localHints(true) { listOf("example") })
    }

    @Test fun rejectPaths() {
        for (path in listOf("../x", "a/b", "..", "/data", "a\\b", "%2F", "", ".hidden")) {
            assertThrows(IllegalArgumentException::class.java) { Asset(path, 1, "unused") }
        }
    }

    @Test fun verifyBothHashesAndLengthsBeforeActivation() {
        val bytes = ByteArray(160000) { (it % 123).toByte() }
        val compressed = ByteArrayOutputStream().apply { GZIPOutputStream(this).use { it.write(bytes) } }.toByteArray()
        val pin = Asset("model.tzf", bytes.size.toLong(), hash(bytes), compressed.size.toLong(), hash(compressed))
        val file = File.createTempFile("model", ".partial")
        try {
            var received = 0L
            runBlocking { pin.unpack(compressed.inputStream(), file) { received = it } }
            assertEquals(pin.transferBytes, received)
            assertArrayEquals(bytes, file.readBytes())
            for (invalid in listOf(pin.copy(sha = "bad"), pin.copy(gzipHash = "bad"), pin.copy(bytes = 2),
                pin.copy(bytes = pin.bytes + 1), pin.copy(transferBytes = 12), pin.copy(transferBytes = pin.transferBytes + 1))) {
                assertThrows(IllegalStateException::class.java) {
                    runBlocking { invalid.unpack(compressed.inputStream(), file) {} }
                }
            }
            val plain = Asset("tokens.txt", bytes.size.toLong(), hash(bytes))
            runBlocking { plain.unpack(bytes.inputStream(), file) {} }
            assertArrayEquals(bytes, file.readBytes())
            assertThrows(IllegalStateException::class.java) {
                runBlocking { plain.unpack(bytes.copyOf(200).inputStream(), file) {} }
            }
        } finally { file.delete() }
    }

    @Test fun separatePackagesAndRateConversion() {
        assertEquals("parakeet-ultra", SpeechModel.PARAKEET.folder)
        assertEquals(670694294L, SpeechModel.PARAKEET.diskBytes)
        assertEquals(44904906L, SpeechModel.TINY.diskBytes)
        assertEquals(39215792L, SpeechModel.TINY.downloadBytes)
        assertEquals(16000, mono16k(FloatArray(24000), 24000).size)
        assertArrayEquals(floatArrayOf(1f/3, -1f/3), mono16k(floatArrayOf(.5f, 0f, -.5f), 24000), .0001f)
    }
}
