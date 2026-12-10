import java.io.FileInputStream
import java.util.Properties

plugins {
    id("com.android.application")
}

val termodeAndroidDir = rootProject.file("../../../android")
val keystoreProperties = Properties()
val keystorePropertiesFile = File(termodeAndroidDir, "key.properties")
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
val resolvedStoreFile = releaseStoreFilePath?.let { path ->
    val f = File(path)
    if (f.isAbsolute) f else File(termodeAndroidDir, path)
}
val hasReleaseSigning: Boolean =
    resolvedStoreFile != null &&
        resolvedStoreFile.exists() &&
        !releaseStorePassword.isNullOrBlank() &&
        !releaseKeyAlias.isNullOrBlank() &&
        !releaseKeyPassword.isNullOrBlank()

android {
    namespace = "com.termode.plugin.buildtools"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.termode.plugin.buildtools"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    signingConfigs {
        if (hasReleaseSigning) {
            create("release") {
                storeFile = resolvedStoreFile
                storePassword = releaseStorePassword
                keyAlias = releaseKeyAlias
                keyPassword = releaseKeyPassword
            }
        }
    }

    buildTypes {
        release {
            signingConfig = if (hasReleaseSigning) {
                signingConfigs.getByName("release")
            } else {
                signingConfigs.getByName("debug")
            }
            isMinifyEnabled = false
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += "**/libtermode_plugin_*_exec.so"
        }
    }
}
