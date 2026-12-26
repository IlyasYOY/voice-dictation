package io.github.ilyasyoy.voicedictation.data

import java.io.File
import java.util.Properties

/** A failed save must not enable paid work through an in-memory preferences cache. */
internal class TextProcessingSettingsStore(private val file: File, private val commit: RecordingCommit = AtomicRecordingCommit) {
    fun read(): TextProcessingSettings {
        if (!file.exists()) return TextProcessingSettings()
        val values = Properties().apply { file.inputStream().use { load(it) } }
        check(values.getProperty("format") == "1")
        return TextProcessingSettings(values.getProperty("enabled").toBooleanStrict(),
            checkNotNull(values.getProperty("model")), checkNotNull(values.getProperty("prompt")),
            lunaFastMode = values.getProperty("lunaFastMode") == "true",
            onlyWhenNeeded = values.getProperty("onlyWhenNeeded") == "true",
            reasoningByModel = buildMap {
                for (model in TextModels.predefined) {
                    val effort = values.getProperty("reasoning.$model") ?: continue
                    if (effort in TextModels.reasoningLevels(model)) put(model, effort)
                }
            }).also { check(it.valid) }
    }
    fun save(settings: TextProcessingSettings) {
        require(settings.valid)
        val values = Properties().apply {
            setProperty("format", "1"); setProperty("enabled", settings.enabled.toString())
            setProperty("model", settings.model); setProperty("prompt", settings.prompt)
            setProperty("lunaFastMode", settings.lunaFastMode.toString())
            setProperty("onlyWhenNeeded", settings.onlyWhenNeeded.toString())
            for ((model, effort) in settings.reasoningByModel) {
                if (effort in TextModels.reasoningLevels(model)) setProperty("reasoning.$model", effort)
            }
        }
        commit.write(file, values)
    }
}
