import org.jetbrains.kotlin.gradle.dsl.JvmTarget
import java.net.URI
import java.security.DigestInputStream
import java.security.MessageDigest
import java.nio.file.Files
import java.nio.file.StandardCopyOption

plugins {
    alias(libs.plugins.android.application)
    alias(libs.plugins.kotlin.android)
    alias(libs.plugins.kotlin.compose)
}

android {
    namespace = "io.github.ilyasyoy.voicedictation"
    compileSdk = 36
    buildToolsVersion = "35.0.0"

    defaultConfig {
        applicationId = "io.github.ilyasyoy.voicedictation"
        minSdk = 26
        targetSdk = 36
        versionCode = 42
        versionName = "0.19.2"
        testInstrumentationRunner = "androidx.test.runner.AndroidJUnitRunner"
    }

    buildTypes {
        release {
            isMinifyEnabled = true
            proguardFiles(getDefaultProguardFile("proguard-android-optimize.txt"), "proguard-rules.pro")
        }
    }
    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }
    buildFeatures {
        compose = true
        buildConfig = true
    }
    lint {
        abortOnError = true
        warningsAsErrors = true
        // This scaffold deliberately pins a compatible baseline (docs/toolchain.md).
        // Keep update hints visible without treating "newer exists" as a code defect.
        informational += setOf("AndroidGradlePluginVersion", "GradleDependency", "NewerVersionAvailable")
    }
    packaging {
        resources.excludes += "/META-INF/{AL2.0,LGPL2.1}"
        jniLibs.excludes += "**/libsherpa-onnx-cxx-api.so"
    }
}

kotlin { compilerOptions { jvmTarget.set(JvmTarget.JVM_17) } }

// Fixed upstream Android runtime. Model weights are not part of the APK.
val sherpaVersion = "2.0.3"
val sherpaSha256 = "4c766e2e74c9d33d595338c21fe3b305c73ba45d47e96a235675c33142a2ec50"
val sherpaAar = layout.buildDirectory.file("offline-runtime/sherpa-onnx-$sherpaVersion.aar")
val fetchSherpa by tasks.registering {
    inputs.property("sha256", sherpaSha256)
    outputs.file(sherpaAar)
    doLast {
        val file = sherpaAar.get().asFile
        file.parentFile.mkdirs()
        val tmp = file.resolveSibling("${file.name}.download")
        try {
            val connection = URI("https://github.com/k2-fsa/sherpa-onnx/releases/download/v$sherpaVersion/${file.name}").toURL().openConnection()
            connection.connectTimeout = 20000
            connection.readTimeout = 60000
            val digest = MessageDigest.getInstance("SHA-256")
            DigestInputStream(connection.getInputStream(), digest).use { input -> tmp.outputStream().use { input.copyTo(it) } }
            val actual = digest.digest().joinToString("") { "%02x".format(it) }
            check(actual == sherpaSha256) { "Offline runtime checksum mismatch" }
            Files.move(tmp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
        } finally { tmp.delete() }
    }
}

dependencies {
    implementation(files(sherpaAar).builtBy(fetchSherpa))
    implementation(libs.okhttp)
    implementation(libs.androidx.core.ktx)
    implementation(libs.androidx.window)
    implementation(libs.androidx.activity.compose)
    implementation(libs.androidx.lifecycle.runtime.compose)
    implementation(libs.androidx.lifecycle.viewmodel.compose)
    implementation(libs.androidx.lifecycle.viewmodel.savedstate)
    implementation(platform(libs.androidx.compose.bom))
    implementation(libs.androidx.compose.ui)
    implementation(libs.androidx.compose.ui.tooling.preview)
    implementation(libs.androidx.compose.material3)
    debugImplementation(libs.androidx.compose.ui.tooling)
    debugImplementation(libs.androidx.compose.ui.test.manifest)
    testImplementation(libs.junit)
    testImplementation(libs.coroutines.test)
    testImplementation(libs.mockwebserver)
    testImplementation(libs.json)
    androidTestImplementation(platform(libs.androidx.compose.bom))
    androidTestImplementation(libs.androidx.compose.ui.test.junit4)
    androidTestImplementation(libs.androidx.test.ext.junit)
    androidTestImplementation(libs.androidx.test.runner)
    androidTestImplementation(libs.mockwebserver)
    androidTestImplementation(libs.uiautomator)
    androidTestImplementation(libs.androidx.test.espresso.core)
}

val tinyRuntime by tasks.registering(Exec::class) {
    workingDir(rootProject.projectDir.parentFile)
    commandLine("bash", "android/native/build.sh", "android")
    // Recheck the pinned sources and compiler on every build. Cargo is incremental.
    outputs.upToDateWhen { false }
    outputs.file(layout.buildDirectory.file("tiny/arm64-v8a/libvoice_tiny.so"))
}
android.sourceSets["main"].jniLibs.srcDir(layout.buildDirectory.dir("tiny"))
tasks.named("preBuild") { dependsOn(tinyRuntime) }
