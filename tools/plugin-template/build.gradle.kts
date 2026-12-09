plugins {
    id("com.android.application")
}

android {
    namespace = "com.termode.plugin.toolchain"
    compileSdk = 35

    defaultConfig {
        applicationId = "com.termode.plugin.toolchain"
        minSdk = 26
        targetSdk = 35
        versionCode = 1
        versionName = "1.0.0"
        ndk {
            abiFilters += listOf("arm64-v8a")
        }
    }

    packaging {
        jniLibs {
            useLegacyPackaging = true
            keepDebugSymbols += "**/libtermode_plugin_*_exec.so"
        }
    }
}
