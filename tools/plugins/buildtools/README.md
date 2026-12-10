# Termode Build Tools W^X Plugin (`com.termode.plugin.buildtools`)

Ships authentic, cross-compiled `arm64-v8a` GNU Make (`4.4.1`) and TinyCC
(`tcc`) C compiler executables inside `jniLibs/arm64-v8a/` (`W^X` compliant)
plus C headers/CRT (`buildtools-sysroot.tar.gz`) in APK assets.

## Rebuild Native Payloads

Run from Git Bash on Windows with Android NDK `28.2.13676358` installed:

```bash
bash tools/plugins/buildtools/build-binaries.sh
```

## Build & Install Plugin APK

```powershell
android\gradlew.bat -p tools\plugins\buildtools :app:assembleRelease
adb install -r tools\plugins\buildtools\app\build\outputs\apk\release\app-release.apk
```
