import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

val keystoreProperties = Properties()
val keystorePropertiesFile = rootProject.file("key.properties")
if (keystorePropertiesFile.exists()) {
    FileInputStream(keystorePropertiesFile).use { keystoreProperties.load(it) }
}

val releaseStoreFilePath: String? =
    keystoreProperties.getProperty("storeFile")
        ?: System.getenv("TERMODE_KEYSTORE_PATH")
val releaseStorePassword: String? =
    keystoreProperties.getProperty("storePassword")
        ?: System.getenv("TERMODE_KEYSTORE_PASSWORD")
val releaseKeyAlias: String? =
    keystoreProperties.getProperty("keyAlias")
        ?: System.getenv("TERMODE_KEY_ALIAS")
val releaseKeyPassword: String? =
    keystoreProperties.getProperty("keyPassword")
        ?: System.getenv("TERMODE_KEY_PASSWORD")
val hasReleaseSigning: Boolean =
    !releaseStoreFilePath.isNullOrBlank() &&
        rootProject.file(releaseStoreFilePath).exists() &&
        !releaseStorePassword.isNullOrBlank() &&
        !releaseKeyAlias.isNullOrBlank() &&
        !releaseKeyPassword.isNullOrBlank()

android {
    namespace = "com.termode.termode"
    compileSdk = flutter.compileSdkVersion
    ndkVersion = flutter.ndkVersion

    externalNativeBuild {
        cmake {
            path = file("src/main/cpp/CMakeLists.txt")
        }
    }

    compileOptions {
        sourceCompatibility = JavaVersion.VERSION_17
        targetCompatibility = JavaVersion.VERSION_17
    }

    defaultConfig {
        applicationId = "com.termode.termode"
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = rootProject.file(releaseStoreFilePath!!)
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            // Uses android/key.properties or TERMODE_KEYSTORE_* env vars when present;
            // falls back to debug keystore for unconfigured local verification builds.
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = true
            isShrinkResources = true
            proguardFiles(
                getDefaultProguardFile("proguard-android-optimize.txt"),
                "proguard-rules.pro",
            )
        }
    }

    packaging {
        jniLibs {
            // Binaries are packaged as immutable APK native payloads so Android
            // extracts them into applicationInfo.nativeLibraryDir, an executable
            // location. Keep the audited ELFs byte-for-byte intact.
            useLegacyPackaging = true
            keepDebugSymbols += "**/libtermode_git_exec.so"
            keepDebugSymbols += "**/libtermode_node_exec.so"
            keepDebugSymbols += "**/libtermode_python_exec.so"
            keepDebugSymbols += "**/libtermode_bash_exec.so"
            keepDebugSymbols += "**/libtermode_curl_exec.so"
            keepDebugSymbols += "**/libtermode_jq_exec.so"
            keepDebugSymbols += "**/libtermode_rg_exec.so"
            keepDebugSymbols += "**/libtermode_sqlite3_exec.so"
            keepDebugSymbols += "**/libtermode_ssh_exec.so"
            keepDebugSymbols += "**/libtermode_scp_exec.so"
            keepDebugSymbols += "**/libtermode_sftp_exec.so"
            keepDebugSymbols += "**/libtermode_ssh_keygen_exec.so"
            keepDebugSymbols += "**/libtermode_ssh_keyscan_exec.so"
            keepDebugSymbols += "**/libtermode_ssh_agent_exec.so"
            keepDebugSymbols += "**/libtermode_ssh_add_exec.so"
            keepDebugSymbols += "**/libtermode_nano_exec.so"
            keepDebugSymbols += "**/libtermode_vim_exec.so"
            keepDebugSymbols += "**/libtermode_tmux_exec.so"
        }
    }
}

kotlin {
    compilerOptions {
        jvmTarget = org.jetbrains.kotlin.gradle.dsl.JvmTarget.JVM_17
    }
}

flutter {
    source = "../.."
}
