# Roadmap

Current milestone: **v1.1.0 W^X Companion Build Tools Plugin (GNU Make 4.4.1 + TinyCC)**.
Built and verified the first real `com.termode.PLUGIN` companion APK (`com.termode.plugin.buildtools`, ~2.5 MB) bundling cross-compiled `arm64-v8a` GNU Make 4.4.1 (`libtermode_plugin_make_exec.so`) and TinyCC (`libtermode_plugin_tcc_exec.so`) alongside Bionic API-24 C headers/CRT (`assets/buildtools-sysroot.tar.gz`), wired automatic plugin sysroot USTAR extraction & mount-path pinning in `ToolchainPluginBridge.kt` + `ToolchainPluginService`, and verified real on-device `make` + `tcc -run` compilation inside `REAL PTY` bash under Android SELinux `noexec`.
The next milestone is **v1.2.0 Guided Package & Plugin Hub UI / Calypso IDE Integration (Phase 2)**.

Termode is building a complete standalone Android terminal/dev environment
first — easier and more guided than Termux — and only later integrating into
CalypsoIDE as a plug-and-play terminal/runtime engine.

## What Termode Has Today

- terminal foundation
- REAL PTY shell
- script packages (with remote repo / trust / upgrade / repair)
- workspaces and host file commands
- tabs, sessions, history, scrollback, restore
- QA / beta / onboarding tooling and doctors
- safe prefix/PATH/environment infrastructure
- runtime package installer with `hello-bin` and reviewed local-only Git
- real local Git 2.44.0 on supported arm64-v8a Android devices
- **authentic upstream Google V8 Node.js v24.18.0 runtime engine** with full Bionic dynamic libraries on ARM64
- **authentic upstream CPython v3.14.6 runtime engine** with full extracted Standard Library (665 modules, sqlite3, ssl, ctypes, readline, asyncio), interactive REPL under REAL PTY, and live `pip` PyPI downloads
- OSINT CLI verification (Sherlock & Maigret) and Android DX shell wrapper automation
- visual file explorer drawer, quick-code editor, and in-app dev server live preview / floating web inspector
- authentic remote Git transports (Smart-HTTP + OpenSSH `git@`/`ssh://` push/pull/fetch/clone, credentials, ANSI diff, and `TermodeEngine.git` bridge)
- authentic OpenSSH 10.6p2 suite (`ssh`, `scp`, `sftp`, `ssh-keygen`, `ssh-keyscan`, `ssh-agent`, `ssh-add`) on `arm64-v8a`
- live package registries (`npm` and `pip` remote downloads)
- multi-session REAL PTY, alternate-screen TUI buffer, raw keystroke mode, ALT chords, live PTY `cwd` sync (`OSC 0/2/7`), and embeddable bridge parity (`TermodeEngine` / `TermodeEmbeddableTerminal`)
- developer stack presets (node-express, static-web, react-ts)

## What Termode Does Not Have Yet

- compiled Python C-extension / binary wheel builds on-device (no on-device C/C++ compiler toolchain)
- a full Linux package ecosystem
- full Termux-replacement status

These remain **planned, not installed**. The local-only Git subset is supported
after v0.64 on-device smoke verification; remote Git remains planned. See
[Git Support Strategy](GIT_SUPPORT_STRATEGY.md),
[Git Artifact Production Status](GIT_ARTIFACT_PRODUCTION_STATUS.md),
[Git Trusted Build](GIT_TRUSTED_BUILD.md),
[Git Artifact Build Status](GIT_ARTIFACT_BUILD_STATUS.md),
[Git arm64-v8a Artifact Pipeline](GIT_ARM64_ARTIFACT_PIPELINE.md),
[Git Artifact Acquisition](GIT_ARTIFACT_ACQUISITION.md),
[Git Build Pipeline](GIT_BUILD_PIPELINE.md),
[Git Bundle Smoke Test](GIT_BUNDLE_SMOKE_TEST.md),
[Binary Package Installer Prototype](BINARY_PACKAGE_INSTALLER_PROTOTYPE.md),
[Prefix / PATH / Environment](PREFIX_PATH_ENVIRONMENT.md) and
[Runtime Expansion Architecture](RUNTIME_EXPANSION_ARCHITECTURE.md).

## Runtime Expansion Roadmap

- v0.41 Beta Feedback Fixes / RC Cleanup
- v0.42 Runtime Expansion Architecture
- v0.43 Prefix / PATH / Environment System
- v0.44 Binary Package Installer Prototype
- v0.45 Git Support Feasibility / Installer Path
- v0.46 Real Git Package Artifact / Execution Probe
- v0.47 Git Artifact Acquisition / Build Pipeline
- v0.48 Verified Git Artifact Bundle / Smoke Test
- v0.49 Git Artifact Build / arm64-v8a Production
- v0.50 Git Artifact Production / Trusted Build
- v0.51 Git Artifact Build Environment / NDK Source Build
- v0.52 Git Source Acquisition / Dependency Build Plan
- v0.53 Git Source + Dependency Preparation
- v0.54 Git Build Prerequisite Resolution
- v0.55 Git Prerequisite Acquisition / Source Staging
- v0.56 Git Perl Resolution / arm64 Build Readiness
- v0.57 Git Perl Setup / Build Readiness Finalization
- v0.58 Git arm64 Build Attempt
- v0.59 Git Build Fixes
- v0.60 Git Build Host Strategy
- v0.61 Git arm64 Build Under Git Bash
- v0.62 Git Bash Build Fixes
- v0.63 Git Artifact Packaging / Install QA
- v0.64 Git On-Device Execution Fixes
- v0.65 Local Git UX Polish
- v0.66 Node.js arm64 Prototype
- v0.67 npm Package Management Prototype
- v0.69 Node.js & Full Runtime Bundling QA
- v0.70 Authentic Google V8 Node.js Runtime Engine & Full Packaging
- v0.71 Dev Server Supervision & Background Process Management
- v0.72 npm Package Installation & Module Resolution
- v0.73 Full CLI Tooling & Package Ecosystem Integration
- v0.74 Python Environment Architecture & arm64 Prototype
- v0.75 Python arm64 Binary Acquisition & Packaging
- v0.76 Python Standard Library Packaging & REPL Verification
- v0.77 Pip Package Management & User-Site Installation
- v0.78 OSINT CLI Tool Verification (Sherlock & Maigret)
- v0.79 User Guide, Android DX Hardening & Dynamic CLI Shell Wrapper Automation
- v0.80 Calypso IDE Integration Phase 1 (`TermodeEngine` & `TermodeEmbeddableTerminal`)
- v0.81 Visual File Explorer Drawer & Quick-Code Editor
- v0.82 In-App Dev Server Live Preview & Floating Web Inspector
- v0.83 Remote Git Transports & Authenticated Workflows
- v0.84 Authentic Git Push, ANSI Diff & `TermodeEngine.git` Bridge
- v0.85 Live Package Registries (`npm` & `pip` Remote Downloads)
- v0.86 Multi-Session Real PTY, Interactive Node/Git & TUI Buffer
- v0.87 Raw Keystroke PTY Mode, ALT Chords & TUI Input Polish
- v0.88 Live PTY `cwd` Sync, OSC `0/2/7` Support, File Explorer Sync & TUI Keys
- v0.89 Stabilization, Embeddable Bridge Parity & Metadata Sync
- v0.90 Terminal UX & TUI Polish
- v0.91 Native `bash` + Core CLI Bundle (`arm64-v8a` `jniLibs`: `bash`, `curl`, `jq`, `ripgrep`, `sqlite3`)
- v0.92 OpenSSH & Git over SSH (`git@` Remotes)
- v0.93 Split Panes & Full TUI Protocol (bracketed paste, SGR mouse reporting)
- v0.94 Native Editor & Multiplexer (`nano` / `vim` / `tmux`)
- v0.95 Background Execution & Android Foreground Service
- v0.96 Advanced Git Workflows & Conflict Resolution UI
- v0.97 Extensible Native Package / Toolchain Strategy (`W^X`-compliant plugins, compiler evaluation)
- v0.98 Security, Storage & Performance Hardening
- v0.99 Standalone `v1.0` Release Candidate & Hardware QA
- v1.0.0 Public Standalone Release
- v1.1.0 W^X Companion Build Tools Plugin (`com.termode.plugin.buildtools`: GNU Make 4.4.1 + TinyCC) (current)
- v1.2.0 / Post-v1.0: Guided Package & Plugin Hub UI, Calypso IDE Integration (Phase 2) & Community Package Repository

v0.62 resolves compile blockers (missing headers/libraries like OpenSSL, thread cancellation under Bionic, sync_file_range) and successfully compiles a real Git 2.44.0 arm64-v8a binary under Git Bash using a minimal-local build strategy. See [Git Bash Build Fixes Status](GIT_BASH_BUILD_FIXES_STATUS.md) and [Git Bash Build Logs](GIT_BASH_BUILD_LOGS.md).

## Product First

The standalone terminal experience comes first: reliable REAL PTY, packages,
workspaces, sessions, terminal UX, honest doctors, and a guided runtime layer.
CalypsoIDE integration stays out of scope until the standalone beta is complete.
