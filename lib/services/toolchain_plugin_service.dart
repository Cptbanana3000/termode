import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'runtime_binary_package_service.dart';
import 'runtime_bootstrap_service.dart';

/// Executable payload declared inside a `W^X`-compliant Termode Plugin APK.
class ToolchainPluginExecutable {
  final String command;
  final String libraryName;
  final String absolutePath;
  final bool exists;
  final bool canExecute;
  final int bytes;

  const ToolchainPluginExecutable({
    required this.command,
    required this.libraryName,
    required this.absolutePath,
    this.exists = false,
    this.canExecute = false,
    this.bytes = 0,
  });

  factory ToolchainPluginExecutable.fromMap(Map<dynamic, dynamic> map) {
    return ToolchainPluginExecutable(
      command: map['command']?.toString() ?? '',
      libraryName: map['libraryName']?.toString() ?? '',
      absolutePath: map['absolutePath']?.toString() ?? '',
      exists: map['exists'] == true,
      canExecute: map['canExecute'] == true,
      bytes: (map['bytes'] as num?)?.toInt() ?? 0,
    );
  }

  Map<String, dynamic> toJson() => {
        'command': command,
        'libraryName': libraryName,
        'absolutePath': absolutePath,
        'exists': exists,
        'canExecute': canExecute,
        'bytes': bytes,
      };
}

/// Discovered `com.termode.PLUGIN` Android companion package.
class ToolchainPluginDescriptor {
  final String packageName;
  final String pluginId;
  final String displayName;
  final String version;
  final String nativeLibraryDir;
  final String signerSha256;
  final bool trustedBySelfSignature;
  final bool trustedByUser;
  final bool enabled;
  final String sysrootAsset;
  final List<ToolchainPluginExecutable> executables;

  const ToolchainPluginDescriptor({
    required this.packageName,
    required this.pluginId,
    required this.displayName,
    required this.version,
    required this.nativeLibraryDir,
    required this.signerSha256,
    required this.trustedBySelfSignature,
    this.trustedByUser = false,
    this.enabled = false,
    this.sysrootAsset = '',
    this.executables = const [],
  });

  bool get isTrusted => trustedBySelfSignature || trustedByUser;

  ToolchainPluginDescriptor copyWith({
    bool? trustedByUser,
    bool? enabled,
  }) {
    return ToolchainPluginDescriptor(
      packageName: packageName,
      pluginId: pluginId,
      displayName: displayName,
      version: version,
      nativeLibraryDir: nativeLibraryDir,
      signerSha256: signerSha256,
      trustedBySelfSignature: trustedBySelfSignature,
      trustedByUser: trustedByUser ?? this.trustedByUser,
      enabled: enabled ?? this.enabled,
      sysrootAsset: sysrootAsset,
      executables: executables,
    );
  }

  factory ToolchainPluginDescriptor.fromMap(
    Map<dynamic, dynamic> map, {
    bool trustedByUser = false,
    bool? enabledOverride,
  }) {
    final rawExecs = map['executables'] as List<dynamic>? ?? const [];
    final trustedSelf = map['trustedBySelfSignature'] == true;
    final trusted = trustedSelf || trustedByUser;
    return ToolchainPluginDescriptor(
      packageName: map['packageName']?.toString() ?? '',
      pluginId: map['pluginId']?.toString() ?? '',
      displayName: map['displayName']?.toString() ?? '',
      version: map['version']?.toString() ?? '1.0.0',
      nativeLibraryDir: map['nativeLibraryDir']?.toString() ?? '',
      signerSha256: map['signerSha256']?.toString() ?? '',
      trustedBySelfSignature: trustedSelf,
      trustedByUser: trustedByUser,
      enabled: enabledOverride ?? trusted,
      sysrootAsset: map['sysrootAsset']?.toString() ?? '',
      executables: rawExecs
          .whereType<Map>()
          .map(ToolchainPluginExecutable.fromMap)
          .toList(),
    );
  }

  Map<String, dynamic> toJson() => {
        'packageName': packageName,
        'pluginId': pluginId,
        'displayName': displayName,
        'version': version,
        'nativeLibraryDir': nativeLibraryDir,
        'signerSha256': signerSha256,
        'trustedBySelfSignature': trustedBySelfSignature,
        'trustedByUser': trustedByUser,
        'enabled': enabled,
        'sysrootAsset': sysrootAsset,
        'executables': executables.map((e) => e.toJson()).toList(),
      };
}

/// Result of probing Android SELinux `noexec` vs `nativeLibraryDir` execution.
class WxExecutionProbeResult {
  final String abi;
  final int targetSdk;
  final int androidSdkInt;
  final String nativeLibraryDir;
  final String writableStoragePath;
  final bool writableStorageExecBlocked;
  final String writableStorageProbeError;
  final bool dataMountNoExec;
  final String trustedSignerSha256;
  final int verifiedNativeBinaries;
  final int expectedNativeBinaries;
  final int discoveredPluginCount;
  final List<String> detectedCompilers;
  final bool compilerInstalled;

  const WxExecutionProbeResult({
    required this.abi,
    required this.targetSdk,
    required this.androidSdkInt,
    required this.nativeLibraryDir,
    required this.writableStoragePath,
    required this.writableStorageExecBlocked,
    required this.writableStorageProbeError,
    required this.dataMountNoExec,
    required this.trustedSignerSha256,
    required this.verifiedNativeBinaries,
    required this.expectedNativeBinaries,
    required this.discoveredPluginCount,
    this.detectedCompilers = const [],
    this.compilerInstalled = false,
  });

  factory WxExecutionProbeResult.fromMap(Map<dynamic, dynamic> map) {
    final rawCompilers = map['detectedCompilers'] as List<dynamic>? ?? const [];
    return WxExecutionProbeResult(
      abi: map['abi']?.toString() ?? 'unknown',
      targetSdk: (map['targetSdk'] as num?)?.toInt() ?? 0,
      androidSdkInt: (map['androidSdkInt'] as num?)?.toInt() ?? 0,
      nativeLibraryDir: map['nativeLibraryDir']?.toString() ?? '',
      writableStoragePath: map['writableStoragePath']?.toString() ?? '',
      writableStorageExecBlocked: map['writableStorageExecBlocked'] == true,
      writableStorageProbeError:
          map['writableStorageProbeError']?.toString() ?? '',
      dataMountNoExec: map['dataMountNoExec'] == true,
      trustedSignerSha256: map['trustedSignerSha256']?.toString() ?? '',
      verifiedNativeBinaries:
          (map['verifiedNativeBinaries'] as num?)?.toInt() ?? 0,
      expectedNativeBinaries:
          (map['expectedNativeBinaries'] as num?)?.toInt() ?? 0,
      discoveredPluginCount:
          (map['discoveredPluginCount'] as num?)?.toInt() ?? 0,
      detectedCompilers: rawCompilers.map((e) => e.toString()).toList(),
      compilerInstalled: map['compilerInstalled'] == true,
    );
  }

  Map<String, dynamic> toJson() => {
        'abi': abi,
        'targetSdk': targetSdk,
        'androidSdkInt': androidSdkInt,
        'nativeLibraryDir': nativeLibraryDir,
        'writableStoragePath': writableStoragePath,
        'writableStorageExecBlocked': writableStorageExecBlocked,
        'writableStorageProbeError': writableStorageProbeError,
        'dataMountNoExec': dataMountNoExec,
        'trustedSignerSha256': trustedSignerSha256,
        'verifiedNativeBinaries': verifiedNativeBinaries,
        'expectedNativeBinaries': expectedNativeBinaries,
        'discoveredPluginCount': discoveredPluginCount,
        'detectedCompilers': detectedCompilers,
        'compilerInstalled': compilerInstalled,
      };
}

class CompilerStrategyRow {
  final String name;
  final String status;
  final String summary;

  const CompilerStrategyRow({
    required this.name,
    required this.status,
    required this.summary,
  });

  Map<String, dynamic> toJson() => {
        'name': name,
        'status': status,
        'summary': summary,
      };
}

class ToolchainEvalReport {
  final WxExecutionProbeResult probe;
  final Map<String, bool> builtInRuntimes;
  final List<ToolchainPluginDescriptor> plugins;
  final List<String> mountedPluginCommands;
  final List<CompilerStrategyRow> strategies;

  const ToolchainEvalReport({
    required this.probe,
    required this.builtInRuntimes,
    required this.plugins,
    required this.mountedPluginCommands,
    required this.strategies,
  });

  Map<String, dynamic> toJson() => {
        'probe': probe.toJson(),
        'builtInRuntimes': builtInRuntimes,
        'plugins': plugins.map((p) => p.toJson()).toList(),
        'mountedPluginCommands': mountedPluginCommands,
        'strategies': strategies.map((s) => s.toJson()).toList(),
      };
}

/// Manages `W^X`-compliant Termode companion Plugin APKs (`com.termode.PLUGIN`),
/// plugin signer trust configuration, and on-device compiler/W^X evaluation.
class ToolchainPluginService extends ChangeNotifier {
  static final ToolchainPluginService _instance =
      ToolchainPluginService._internal();
  factory ToolchainPluginService() => _instance;
  ToolchainPluginService._internal();

  static const MethodChannel _channel = MethodChannel('com.termode/native_shell');

  /// Optional test overrides for deterministic host unit tests.
  Future<List<Map<String, dynamic>>> Function()? discoverOverrideForTesting;
  Future<Map<String, dynamic>> Function()? probeOverrideForTesting;
  bool? isAndroidOverrideForTesting;

  bool get _isAndroid => isAndroidOverrideForTesting ?? Platform.isAndroid;

  List<ToolchainPluginDescriptor> _plugins = const [];
  List<ToolchainPluginDescriptor> get plugins => _plugins;

  List<String> _mountedCommands = const [];
  List<String> get mountedCommands => _mountedCommands;

  WxExecutionProbeResult? _lastProbe;
  WxExecutionProbeResult? get lastProbe => _lastProbe;

  Future<File> _configFile() async {
    try {
      final paths = await RuntimeBootstrapService().getPaths();
      final usr = paths['usr'] ?? '';
      if (usr.isNotEmpty) {
        return File('$usr/etc/termode-plugins.json');
      }
    } catch (_) {}
    return File('${Directory.systemTemp.path}/termode-plugins.json');
  }

  Future<Map<String, dynamic>> _readConfig() async {
    final file = await _configFile();
    if (!file.existsSync()) {
      return {
        'trustedSigners': <String>[],
        'disabledPlugins': <String>[],
      };
    }
    try {
      final parsed = jsonDecode(file.readAsStringSync());
      if (parsed is Map) {
        return {
          'trustedSigners':
              (parsed['trustedSigners'] as List?)?.map((e) => e.toString()).toList() ??
                  <String>[],
          'disabledPlugins':
              (parsed['disabledPlugins'] as List?)?.map((e) => e.toString()).toList() ??
                  <String>[],
        };
      }
    } catch (_) {}
    return {
      'trustedSigners': <String>[],
      'disabledPlugins': <String>[],
    };
  }

  Future<void> _writeConfig(Map<String, dynamic> config) async {
    final file = await _configFile();
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert(config),
      flush: true,
    );
  }

  /// Discovers installed `com.termode.PLUGIN` APKs and merges local trust prefs.
  Future<List<ToolchainPluginDescriptor>> discoverPlugins() async {
    final config = await _readConfig();
    final trustedSigners =
        (config['trustedSigners'] as List<String>).toSet();
    final disabledPlugins =
        (config['disabledPlugins'] as List<String>).toSet();

    List<dynamic> rawList = const [];
    if (discoverOverrideForTesting != null) {
      rawList = await discoverOverrideForTesting!();
    } else if (_isAndroid) {
      try {
        final res = await _channel.invokeMethod<dynamic>('discoverToolchainPlugins');
        if (res is List) rawList = res;
      } catch (e) {
        debugPrint('Error discovering toolchain plugins: $e');
      }
    }

    _plugins = rawList.whereType<Map>().map((item) {
      final pkgName = item['packageName']?.toString() ?? '';
      final signer = item['signerSha256']?.toString() ?? '';
      final trustedByUser = signer.isNotEmpty && trustedSigners.contains(signer);
      final trustedSelf = item['trustedBySelfSignature'] == true;
      final isDisabled = disabledPlugins.contains(pkgName);
      return ToolchainPluginDescriptor.fromMap(
        item,
        trustedByUser: trustedByUser,
        enabledOverride: !isDisabled && (trustedSelf || trustedByUser),
      );
    }).toList();

    notifyListeners();
    return _plugins;
  }

  /// Syncs enabled, trusted plugin binaries as symlinks in `$TERMODE_BIN`
  /// and records their `nativeLibraryDir`s for PTY `LD_LIBRARY_PATH`.
  Future<List<String>> syncPlugins() async {
    final plugins = await discoverPlugins();
    final mounts = <String, String>{};
    final libDirs = <String>[];
    final sysroots = <Map<String, String>>[];

    for (final plugin in plugins) {
      if (!plugin.isTrusted || !plugin.enabled) continue;
      if (plugin.nativeLibraryDir.isNotEmpty) {
        libDirs.add(plugin.nativeLibraryDir);
      }
      if (plugin.sysrootAsset.isNotEmpty && plugin.pluginId.isNotEmpty) {
        sysroots.add({
          'pluginId': plugin.pluginId,
          'packageName': plugin.packageName,
          'asset': plugin.sysrootAsset,
          'version': plugin.version,
        });
      }
      for (final exec in plugin.executables) {
        if (exec.command.isNotEmpty &&
            exec.absolutePath.isNotEmpty &&
            (exec.exists || discoverOverrideForTesting != null)) {
          mounts.putIfAbsent(exec.command, () => exec.absolutePath);
        }
      }
    }

    if (_isAndroid && discoverOverrideForTesting == null) {
      try {
        final res = await _channel.invokeMethod<dynamic>('syncPluginSymlinks', {
          'mounts': mounts,
          'libDirs': libDirs,
          'sysroots': sysroots,
        });
        if (res is Map) {
          final rawMounted = res['mountedCommands'] as List<dynamic>? ?? const [];
          _mountedCommands = rawMounted.map((e) => e.toString()).toList();
          notifyListeners();
          return _mountedCommands;
        }
      } catch (e) {
        debugPrint('Error syncing plugin symlinks: $e');
      }
    }

    _mountedCommands = mounts.keys.toList();
    notifyListeners();
    return _mountedCommands;
  }

  /// Explicitly pins a third-party plugin APK's signing SHA-256 fingerprint.
  Future<void> trustSigner(String signerSha256) async {
    if (signerSha256.trim().isEmpty) return;
    final config = await _readConfig();
    final signers = (config['trustedSigners'] as List<String>).toSet();
    signers.add(signerSha256.trim());
    config['trustedSigners'] = signers.toList()..sort();
    await _writeConfig(config);
    await syncPlugins();
  }

  /// Enables or disables a discovered plugin package without uninstalling it.
  Future<void> setPluginEnabled(String packageName, bool enabled) async {
    final config = await _readConfig();
    final disabled = (config['disabledPlugins'] as List<String>).toSet();
    if (enabled) {
      disabled.remove(packageName);
    } else {
      disabled.add(packageName);
    }
    config['disabledPlugins'] = disabled.toList()..sort();
    await _writeConfig(config);
    await syncPlugins();
  }

  /// Executes the live Android W^X & `nativeLibraryDir` kernel probe.
  Future<WxExecutionProbeResult> evaluateWxEnvironment() async {
    if (probeOverrideForTesting != null) {
      final raw = await probeOverrideForTesting!();
      _lastProbe = WxExecutionProbeResult.fromMap(raw);
      notifyListeners();
      return _lastProbe!;
    }
    if (_isAndroid) {
      try {
        final res = await _channel.invokeMethod<dynamic>(
          'evaluateWxExecutionEnvironment',
        );
        if (res is Map) {
          _lastProbe = WxExecutionProbeResult.fromMap(res);
          notifyListeners();
          return _lastProbe!;
        }
      } catch (e) {
        debugPrint('Error probing W^X environment: $e');
      }
    }

    _lastProbe = const WxExecutionProbeResult(
      abi: 'host-desktop',
      targetSdk: 0,
      androidSdkInt: 0,
      nativeLibraryDir: 'host',
      writableStoragePath: '',
      writableStorageExecBlocked: false,
      writableStorageProbeError: 'Desktop host runner (Android W^X inactive)',
      dataMountNoExec: false,
      trustedSignerSha256: '',
      verifiedNativeBinaries: 0,
      expectedNativeBinaries: 8,
      discoveredPluginCount: 0,
    );
    notifyListeners();
    return _lastProbe!;
  }

  /// Runs a full evaluation of built-in runtimes, live W^X constraints,
  /// companion plugins, and viable C/C++/WASI compiler strategies.
  Future<ToolchainEvalReport> runFullEvaluation() async {
    final mounted = await syncPlugins();
    final probe = await evaluateWxEnvironment();
    final pkg = RuntimeBinaryPackageService();

    final builtInRuntimes = <String, bool>{
      'core-cli (bash/curl/jq/rg/sqlite3)': await pkg.coreCliInstalled(),
      'openssh (ssh/scp/sftp/agent)': await pkg.openSshInstalled(),
      'editor-mux (nano/vim/tmux)': await pkg.editorMuxInstalled(),
      'git (2.44.0)': await pkg.gitInstalled(),
      'node + npm': await pkg.nodeInstalled(),
      'python3 (3.14) + pip': await pkg.pythonInstalled(),
    };

    final strategies = <CompilerStrategyRow>[
      CompilerStrategyRow(
        name: 'Bundled Immutable jniLibs (nativeLibraryDir)',
        status: 'ACTIVE',
        summary:
            '${probe.verifiedNativeBinaries}/${probe.expectedNativeBinaries} core ELF payloads verified executable directly out of signed APK storage.',
      ),
      CompilerStrategyRow(
        name: 'Writable Storage ELF / ./a.out (app files/home)',
        status: probe.writableStorageExecBlocked ? 'BLOCKED (W^X)' : 'HOST/UNRESTRICTED',
        summary: probe.writableStorageExecBlocked
            ? 'Kernel enforces SELinux noexec on targetSdk ${probe.targetSdk}: ${probe.writableStorageProbeError}'
            : probe.writableStorageProbeError,
      ),
      CompilerStrategyRow(
        name: 'Companion Plugin APKs (com.termode.PLUGIN)',
        status: _plugins.isNotEmpty ? 'ACTIVE (${_plugins.length} found)' : 'READY (0 installed)',
        summary:
            'Heavy native toolchains (clang, make, cmake, ffmpeg, go) package cleanly as signed companion APKs and mount into \$TERMODE_BIN.',
      ),
      const CompilerStrategyRow(
        name: 'Ecosystem Registries (npm & PyPI)',
        status: 'ACTIVE',
        summary:
            'Pure JS/TS/Python packages download and execute dynamically under signed node & python3; C-extension pip wheels require prebuilt plugins.',
      ),
      CompilerStrategyRow(
        name: 'On-Device C/C++ Compiler (clang/tcc)',
        status: probe.compilerInstalled ? 'PLUGIN INSTALLED' : 'PLUGIN RECOMMENDED',
        summary: probe.compilerInstalled
            ? 'Detected build tools: ${probe.detectedCompilers.join(", ")}.'
            : 'Deferred from base APK (~200+ MB footprint) to optional companion Plugin APK / wasm32-wasi target.',
      ),
    ];

    return ToolchainEvalReport(
      probe: probe,
      builtInRuntimes: builtInRuntimes,
      plugins: _plugins,
      mountedPluginCommands: mounted,
      strategies: strategies,
    );
  }

  /// Generates a clean CLI report for `toolchain-eval`.
  Future<String> formatCompilerEvalReport() async {
    final report = await runFullEvaluation();
    final p = report.probe;
    final sb = StringBuffer('=== Termode W^X & Compiler Evaluation ===\n');
    sb.writeln('ABI / Target SDK: ${p.abi} / API ${p.targetSdk}');
    sb.writeln('nativeLibraryDir: ${p.nativeLibraryDir}');
    sb.writeln(
      'Writable Storage execve(): ${p.writableStorageExecBlocked ? "BLOCKED (W^X / SELinux)" : "PERMITTED (${p.writableStorageProbeError})"}',
    );
    if (p.writableStorageExecBlocked && p.writableStorageProbeError.isNotEmpty) {
      sb.writeln('Kernel Probe Detail: ${p.writableStorageProbeError}');
    }
    sb.writeln('Data Mount noexec: ${p.dataMountNoExec ? "YES" : "NO/UNLISTED"}');
    sb.writeln(
      'Verified Core ELFs: ${p.verifiedNativeBinaries}/${p.expectedNativeBinaries}',
    );
    sb.writeln(
      'Plugin APKs Discovered: ${report.plugins.length} '
      '(Mounted commands: ${report.mountedPluginCommands.isEmpty ? "none" : report.mountedPluginCommands.join(", ")})',
    );
    sb.writeln('\n--- Built-in Runtimes ---');
    report.builtInRuntimes.forEach((k, v) {
      sb.writeln('* $k: ${v ? "INSTALLED" : "AVAILABLE"}');
    });
    sb.writeln('\n--- Evaluation Matrix ---');
    for (final s in report.strategies) {
      sb.writeln('* ${s.name} [${s.status}]\n  ${s.summary}');
    }
    return sb.toString().trimRight();
  }

  /// Generates a clean CLI report for `plugin-list` / `plugin-scan`.
  Future<String> formatPluginListReport() async {
    final plugins = await discoverPlugins();
    if (plugins.isEmpty) {
      return '=== Termode W^X Toolchain Plugins ===\n'
          'No companion plugins (com.termode.PLUGIN) installed.\n'
          'Template: tools/plugin-template/ (build & install any companion APK signed with your key).';
    }
    final sb = StringBuffer('=== Termode W^X Toolchain Plugins ===\n');
    for (final plugin in plugins) {
      final trust = plugin.trustedBySelfSignature
          ? 'TRUSTED (same signature)'
          : (plugin.trustedByUser ? 'TRUSTED (pinned)' : 'UNTRUSTED');
      sb.writeln(
        '* ${plugin.displayName} (${plugin.packageName} v${plugin.version}) [$trust, ${plugin.enabled ? "ENABLED" : "DISABLED"}]',
      );
      sb.writeln('  LibDir: ${plugin.nativeLibraryDir}');
      if (plugin.signerSha256.isNotEmpty) {
        sb.writeln('  Signer SHA-256: ${plugin.signerSha256}');
      }
      final cmds = plugin.executables.isEmpty
          ? 'none'
          : plugin.executables
              .map((e) => '${e.command}${e.canExecute ? "" : " (missing)"}')
              .join(', ');
      sb.writeln('  Commands: $cmds');
    }
    return sb.toString().trimRight();
  }
}
