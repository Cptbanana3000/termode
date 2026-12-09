# Termode W^X Plugin APK Template

This directory defines the companion APK contract (`com.termode.PLUGIN`) for shipping heavy native `arm64-v8a` toolchains (`clang`, `make`, `cmake`, `ffmpeg`, `go`) outside the base Termode APK while complying with Android 10+ SELinux W^X rules (`targetSdk >= 29`).

## How It Works
1. Build an Android APK with `useLegacyPackaging = true` and `keepDebugSymbols += "**/libtermode_plugin_*_exec.so"`.
2. Name each executable ELF binary `libtermode_plugin_<command>_exec.so` inside `src/main/jniLibs/arm64-v8a/`.
3. Declare `<intent-filter><action android:name="com.termode.PLUGIN"/></intent-filter>` and `com.termode.plugin.commands` CSV metadata in `AndroidManifest.xml`.
4. Sign the plugin APK with the Termode developer key (auto-trusted) or pin its SHA-256 signer certificate via `plugin-trust <sha256>` / **Toolchains & W^X Plugins -> Plugins**.
5. Termode's `ToolchainPluginBridge` reads `applicationInfo.nativeLibraryDir`, symlinks each verified command into `$TERMODE_BIN`, and appends the plugin's `nativeLibraryDir` to `LD_LIBRARY_PATH`.
