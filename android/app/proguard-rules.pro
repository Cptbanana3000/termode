# Preserve Termode Kotlin/JNI entry points, foreground service, and companion plugin bridge under R8.
-keep class com.termode.termode.** { *; }
-keepclassmembers class com.termode.termode.** {
    native <methods>;
}

# Preserve Flutter embedding and plugin channels.
-keep class io.flutter.embedding.** { *; }
-keep class io.flutter.plugin.** { *; }

# Flutter deferred-component stubs reference optional Play Core classes not bundled in standalone APK.
-dontwarn com.google.android.play.core.**
