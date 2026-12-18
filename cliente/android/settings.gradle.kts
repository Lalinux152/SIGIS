pluginManagement {
    val flutterSdkPath =
        run {
            val properties = java.util.Properties()
            file("local.properties").inputStream().use { properties.load(it) }
            val flutterSdkPath = properties.getProperty("flutter.sdk")
            require(flutterSdkPath != null) { "flutter.sdk not set in local.properties" }
            flutterSdkPath
        }

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id("dev.flutter.flutter-plugin-loader") version "1.0.0"
    id("com.android.application") version "9.1.1" apply false
    id("org.jetbrains.kotlin.android") version "2.4.0" apply false
}

include(":app")

// flutter_tts 4.2.5 aplica el plugin kotlin-android de forma incondicional.
// Con AGP 9 y android.builtInKotlin=true Gradle aborta al evaluar ese módulo.
// El reemplazo vive en patches/ y solo se usa si el build.gradle publicado
// sigue aplicando KGP sin guardia. No modifica el archivo original del pub-cache.
findProject(":flutter_tts")?.let { tts ->
    val original = tts.projectDir.resolve("build.gradle")
    val appliesKgpUnconditionally = original.isFile &&
        original.readLines().any { line ->
            line == "apply plugin: 'kotlin-android'"
        }
    if (appliesKgpUnconditionally) {
        val patched = file("patches/flutter_tts.build.gradle")
        val dest = tts.projectDir.resolve("build.sigis.gradle")
        val patchedText = patched.readText()
        if (!dest.isFile || dest.readText() != patchedText) {
            dest.writeText(patchedText)
        }
        tts.buildFileName = dest.name
    }
}
