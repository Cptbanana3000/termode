plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}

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
        // TODO: Specify your own unique Application ID (https://developer.android.com/studio/build/application-id.html).
        applicationId = "com.termode.termode"
        // You can update the following values to match your application needs.
        // For more information, see: https://flutter.dev/to/review-gradle-config.
        minSdk = flutter.minSdkVersion
        targetSdk = flutter.targetSdkVersion
        versionCode = flutter.versionCode
        versionName = flutter.versionName
    }

    buildTypes {
        release {
            // TODO: Add your own signing config for the release build.
            // Signing with the debug keys for now, so `flutter run --release` works.
            signingConfig = signingConfigs.getByName("debug")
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
            // Git is packaged as an immutable APK native payload so Android
            // extracts it into applicationInfo.nativeLibraryDir, an executable
            // location. Keep the audited ELF byte-for-byte intact.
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
