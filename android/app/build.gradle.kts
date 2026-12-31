import java.util.Properties

plugins {
    id("com.android.application")
    id("kotlin-android")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    keystorePropertiesFile.inputStream().use { keystoreProperties.load(it) }
}

fun signingValue(envKey: String, propKey: String): String? {
    val envVal = System.getenv(envKey)?.trim()
    if (!envVal.isNullOrEmpty()) return envVal
    val propVal = keystoreProperties.getProperty(propKey)?.trim()
    return if (propVal.isNullOrEmpty()) null else propVal
}

val releaseStoreFile = signingValue("ANDROID_KEYSTORE_FILE", "storeFile")
val releaseStorePassword = signingValue("ANDROID_KEYSTORE_PASSWORD", "storePassword")
val releaseKeyAlias = signingValue("ANDROID_KEY_ALIAS", "keyAlias")
val releaseKeyPassword = signingValue("ANDROID_KEY_PASSWORD", "keyPassword")
val hasCompleteReleaseSigning =
    releaseStoreFile != null &&
        releaseStorePassword != null &&
        releaseKeyAlias != null &&
        releaseKeyPassword != null

val splitPerAbi = project.findProperty("split-per-abi")?.toString()?.toBoolean() == true
val disableAbiFiltering = project.hasProperty("disable-abi-filtering")
val platformAbiMap = mapOf(
    "android-arm" to "armeabi-v7a",
    "android-arm64" to "arm64-v8a",
    "android-x64" to "x86_64",
)
// Work around Flutter Gradle Plugin populating DEFAULT_PLATFORMS into ndk.abiFilters
// even when `flutter run` passes `-Ptarget-platform=android-arm64`, which otherwise
// packs ~84 MB of unused x86_64/armeabi-v7a native libs (TDLib/mpv/sqlite3) into debug APKs.
val requestedTargetAbis: List<String>? = if (!splitPerAbi && !disableAbiFiltering) {
    val rawPlatforms = project.findProperty("target-platform")?.toString()?.trim()
    if (!rawPlatforms.isNullOrEmpty()) {
        val tokens = rawPlatforms.split(",").map { it.trim() }.filter { it.isNotEmpty() }
        val mapped = tokens.map { platformAbiMap[it] }
        if (mapped.isNotEmpty() && mapped.all { it != null }) {
            mapped.filterNotNull().distinct()
        } else {
            null
        }
    } else {
        null
    }
} else {
    null
}

val appIdSuffix = (System.getenv("TELEVAULT_APP_ID_SUFFIX")
    ?: project.findProperty("appIdSuffix")?.toString()
    ?: "").trim()
val appLabel = (System.getenv("TELEVAULT_APP_LABEL")
    ?: project.findProperty("appLabel")?.toString()
    ?: "Televault").trim()

android {
    namespace = "com.televault.televault"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    kotlinOptions {
        jvmTarget = JavaVersion.VERSION_17.toString()
    }

    defaultConfig {
        applicationId = "com.televault.televault$appIdSuffix"
        manifestPlaceholders["appLabel"] = appLabel
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasCompleteReleaseSigning) {
            create("release") {
                storeFile = file(releaseStoreFile!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (signingConfigs.findByName("release") != null) {
                signingConfigs.getByName("release")
            } else {
                // Fallback to debug keys only when no release signing config is provided.
                signingConfigs.getByName("debug")
            }
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
        if (requestedTargetAbis != null) {
            configureEach {
                ndk.abiFilters.clear()
                ndk.abiFilters.addAll(requestedTargetAbis)
            }
        }
    }
}

androidComponents {
    // youtubedl-android requires native library extraction so libpython.zip.so
    // and libffmpeg.zip.so are unpacked into nativeLibraryDir.
    onVariants { variant ->
        variant.packaging.jniLibs.useLegacyPackaging.set(true)
    }
}

flutter {
    source = "../.."
}

dependencies {
    implementation("androidx.biometric:biometric:1.1.0")
    implementation("io.github.junkfood02.youtubedl-android:library:0.18.1")
    implementation("io.github.junkfood02.youtubedl-android:ffmpeg:0.18.1")
}
