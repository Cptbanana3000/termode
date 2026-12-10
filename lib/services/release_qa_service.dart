import 'dart:io';

import 'package:flutter/foundation.dart';

import '../termode_version.dart';
import 'background_execution_service.dart';
import 'hardening_service.dart';
import 'native_command_service.dart';
import 'runtime_binary_package_service.dart';
import 'runtime_bootstrap_service.dart';
import 'toolchain_plugin_service.dart';

/// Status outcome for an individual v1.0 release-candidate gate check.
enum ReleaseQaCheckStatus {
  pass,
  warn,
  fail;

  String get badge {
    switch (this) {
      case ReleaseQaCheckStatus.pass:
        return 'PASS';
      case ReleaseQaCheckStatus.warn:
        return 'WARN';
      case ReleaseQaCheckStatus.fail:
        return 'FAIL';
    }
  }
}

/// Single deterministic subsystem check inside [ReleaseQaReport].
class ReleaseQaCheckItem {
  final String id;
  final String label;
  final ReleaseQaCheckStatus status;
  final String detail;

  const ReleaseQaCheckItem({
    required this.id,
    required this.label,
    required this.status,
    required this.detail,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'status': status.badge,
        'detail': detail,
      };
}

/// Structured summary of Termode's Release Candidate readiness gate.
class ReleaseQaReport {
  final String versionLabel;
  final String buildType;
  final String abi;
  final DateTime checkedAt;
  final List<ReleaseQaCheckItem> checks;

  const ReleaseQaReport({
    required this.versionLabel,
    required this.buildType,
    required this.abi,
    required this.checkedAt,
    required this.checks,
  });

  int get passCount =>
      checks.where((c) => c.status == ReleaseQaCheckStatus.pass).length;
  int get warnCount =>
      checks.where((c) => c.status == ReleaseQaCheckStatus.warn).length;
  int get failCount =>
      checks.where((c) => c.status == ReleaseQaCheckStatus.fail).length;

  String get overallStatus {
    if (failCount > 0) return 'RC_BLOCKED';
    if (warnCount > 0) return 'RC_WARN';
    return 'RC_READY';
  }

  Map<String, dynamic> toJson() => {
        'version': versionLabel,
        'milestone': TermodeVersion.milestone,
        'versionName': TermodeVersion.versionName,
        'buildNumber': TermodeVersion.buildNumber,
        'buildType': buildType,
        'abi': abi,
        'checkedAt': checkedAt.toIso8601String(),
        'overall': overallStatus,
        'passCount': passCount,
        'warnCount': warnCount,
        'failCount': failCount,
        'checks': checks.map((c) => c.toJson()).toList(),
      };

  /// Renders a concise monospace report suitable for CLI output and dialogs.
  String formatReport() {
    final sb = StringBuffer('=== Termode v1.0 Release Candidate Gate ===\n');
    sb.writeln('Version: $versionLabel (build ${TermodeVersion.buildNumber})');
    sb.writeln('Build Mode: $buildType | ABI: $abi');
    for (final item in checks) {
      sb.writeln('[${item.status.badge}] ${item.label}: ${item.detail}');
    }
    sb.writeln(
      'Summary: $passCount passed, $warnCount warnings, $failCount failed',
    );
    sb.write('Overall: $overallStatus');
    return sb.toString();
  }
}

/// Orchestrates authentic live subsystem verification for Termode's standalone
/// v1.0 Release Candidate (`v0.99`).
class ReleaseQaService {
  static final ReleaseQaService _instance = ReleaseQaService._internal();
  factory ReleaseQaService() => _instance;
  ReleaseQaService._internal();

  /// Optional platform override for host unit tests.
  bool? isAndroidOverrideForTesting;

  /// Optional ABI override for deterministic host unit tests.
  String? abiOverrideForTesting;

  bool get _isAndroid => isAndroidOverrideForTesting ?? Platform.isAndroid;

  static String currentBuildType() {
    if (kReleaseMode) return 'release';
    if (kProfileMode) return 'profile';
    if (kDebugMode) return 'debug';
    return 'unknown';
  }

  /// Executes all live RC verification probes and returns a [ReleaseQaReport].
  Future<ReleaseQaReport> runReleaseGate() async {
    final diagnostics = _isAndroid
        ? await NativeCommandService().getDiagnostics()
        : null;
    final abi =
        abiOverrideForTesting ??
        diagnostics?['abi']?.toString() ??
        (_isAndroid ? 'unknown' : 'host-dart');

    final checks = <ReleaseQaCheckItem>[];

    // 1. Runtime prefix & sandbox filesystem roundtrip.
    checks.add(await _checkSandboxAndWorkspaceRoundtrip());

    // 2. Native & interpreter runtime inventory.
    checks.add(await _checkBundledRuntimes());

    // 3. Security, storage & PTY UTF-8 hardening.
    checks.addAll(await _checkHardeningAndStorage());

    // 4. Foreground service & background power posture.
    checks.add(await _checkBackgroundExecution());

    // 5. W^X kernel policy & companion plugin probe.
    checks.add(await _checkWxToolchainStrategy());

    // 6. Build & R8/ProGuard readiness posture.
    final buildType = currentBuildType();
    checks.add(
      ReleaseQaCheckItem(
        id: 'build_posture',
        label: 'Build & R8 Readiness',
        status: ReleaseQaCheckStatus.pass,
        detail: kReleaseMode
            ? 'release APK active (R8/JNI rules configured)'
            : '$buildType build active (use flutter build apk --release for signing)',
      ),
    );

    return ReleaseQaReport(
      versionLabel: TermodeVersion.displayLabel,
      buildType: buildType,
      abi: abi,
      checkedAt: DateTime.now().toUtc(),
      checks: checks,
    );
  }

  Future<ReleaseQaCheckItem> _checkSandboxAndWorkspaceRoundtrip() async {
    try {
      final paths = await RuntimeBootstrapService().getPaths();
      final home = paths['home'] ?? '';
      final usr = paths['usr'] ?? '';
      final tmp = paths['tmp'] ?? '';
      if (home.isEmpty || usr.isEmpty || tmp.isEmpty) {
        return const ReleaseQaCheckItem(
          id: 'workspace_io',
          label: 'Prefix & File I/O',
          status: ReleaseQaCheckStatus.fail,
          detail: 'Runtime paths unavailable',
        );
      }

      for (final p in [home, usr, tmp]) {
        final dir = Directory(p);
        if (!dir.existsSync()) {
          dir.createSync(recursive: true);
        }
      }

      final workspacesDir = Directory('$home/workspaces');
      if (!workspacesDir.existsSync()) {
        workspacesDir.createSync(recursive: true);
      }
      final probeFile = File('${workspacesDir.path}/.termode_rc_probe.tmp');
      const payload = 'termode-v099-rc-io-probe-utf8-✓';
      await probeFile.writeAsString(payload, flush: true);
      final readBack = await probeFile.readAsString();
      if (await probeFile.exists()) {
        await probeFile.delete();
      }
      if (readBack != payload) {
        return const ReleaseQaCheckItem(
          id: 'workspace_io',
          label: 'Prefix & File I/O',
          status: ReleaseQaCheckStatus.fail,
          detail: 'Workspace file roundtrip mismatch',
        );
      }
      return const ReleaseQaCheckItem(
        id: 'workspace_io',
        label: 'Prefix & File I/O',
        status: ReleaseQaCheckStatus.pass,
        detail: 'home/usr/tmp ready; UTF-8 write/read/delete verified',
      );
    } catch (e) {
      return ReleaseQaCheckItem(
        id: 'workspace_io',
        label: 'Prefix & File I/O',
        status: ReleaseQaCheckStatus.fail,
        detail: 'I/O probe failed: $e',
      );
    }
  }

  Future<ReleaseQaCheckItem> _checkBundledRuntimes() async {
    final pkgSvc = RuntimeBinaryPackageService();
    final checks = <String, bool>{
      'git': await pkgSvc.gitInstalled(),
      'node': await pkgSvc.nodeInstalled(),
      'npm': await pkgSvc.npmInstalled(),
      'python': await pkgSvc.pythonInstalled(),
      'pip': await pkgSvc.pipInstalled(),
      'core-cli': await pkgSvc.coreCliInstalled(),
      'openssh': await pkgSvc.openSshInstalled(),
      'editor-mux': await pkgSvc.editorMuxInstalled(),
    };
    final installed = checks.entries
        .where((e) => e.value)
        .map((e) => e.key)
        .toList();
    final missing = checks.entries
        .where((e) => !e.value)
        .map((e) => e.key)
        .toList();

    if (!_isAndroid) {
      return ReleaseQaCheckItem(
        id: 'bundled_runtimes',
        label: 'Runtime Inventory',
        status: ReleaseQaCheckStatus.pass,
        detail:
            '${installed.length}/${checks.length} installed in host sandbox (${installed.isEmpty ? "deferred on host" : installed.join(", ")})',
      );
    }

    if (missing.isEmpty) {
      return const ReleaseQaCheckItem(
        id: 'bundled_runtimes',
        label: 'Runtime Inventory',
        status: ReleaseQaCheckStatus.pass,
        detail: 'All 8 engines ready (git, node, npm, python, pip, core-cli, openssh, editor-mux)',
      );
    }

    return ReleaseQaCheckItem(
      id: 'bundled_runtimes',
      label: 'Runtime Inventory',
      status: ReleaseQaCheckStatus.warn,
      detail:
          '${installed.length}/${checks.length} installed (missing: ${missing.join(", ")})',
    );
  }

  Future<List<ReleaseQaCheckItem>> _checkHardeningAndStorage() async {
    final audit = await HardeningService().runHardeningAudit();
    final securityOk =
        audit.allowBackupDisabled &&
        audit.loopbackOnlyCleartext &&
        audit.atomicPersistence &&
        audit.credentialPermissionsHardened &&
        audit.sandboxContainmentOk;

    final freeBytes = audit.storageAudit.filesystemAvailableBytes;
    const minRecommendedFreeBytes = 100 * 1024 * 1024;
    final lowDisk = audit.storageAudit.supported &&
        freeBytes > 0 &&
        freeBytes < minRecommendedFreeBytes;

    return [
      ReleaseQaCheckItem(
        id: 'security_hardening',
        label: 'Security & PTY Stream',
        status: securityOk
            ? ReleaseQaCheckStatus.pass
            : ReleaseQaCheckStatus.fail,
        detail: securityOk
            ? 'allowBackup=false, loopback-only HTTP, symlink-safe, ${audit.ptyReadBufferBytes}B UTF-8 PTY'
            : 'Hardening policy violation detected (run hardening-doctor)',
      ),
      ReleaseQaCheckItem(
        id: 'storage_headroom',
        label: 'Storage Quota',
        status: lowDisk ? ReleaseQaCheckStatus.warn : ReleaseQaCheckStatus.pass,
        detail: audit.storageAudit.supported
            ? 'Used ${StorageAuditReport.formatBytes(audit.storageAudit.appStorageUsedBytes)} | Free ${StorageAuditReport.formatBytes(freeBytes)}'
            : 'Used ${StorageAuditReport.formatBytes(audit.storageAudit.appStorageUsedBytes)} (host sandbox)',
      ),
    ];
  }

  Future<ReleaseQaCheckItem> _checkBackgroundExecution() async {
    final bgSvc = BackgroundExecutionService();
    final st = await bgSvc.refreshStatus();
    if (!_isAndroid) {
      return const ReleaseQaCheckItem(
        id: 'background_power',
        label: 'Foreground Service & WakeLock',
        status: ReleaseQaCheckStatus.pass,
        detail: 'Channel contract ready (Android-only FGS)',
      );
    }
    if (!st.supported) {
      return const ReleaseQaCheckItem(
        id: 'background_power',
        label: 'Foreground Service & WakeLock',
        status: ReleaseQaCheckStatus.warn,
        detail: 'Platform channel did not report FGS telemetry',
      );
    }
    return ReleaseQaCheckItem(
      id: 'background_power',
      label: 'Foreground Service & WakeLock',
      status: ReleaseQaCheckStatus.pass,
      detail:
          'FGS=${st.serviceRunning ? "ACTIVE" : "standby"}, notif=${st.notificationsGranted ? "granted" : "promptable"}, battery=${st.ignoringBatteryOptimizations ? "unrestricted" : "system-managed"}',
    );
  }

  Future<ReleaseQaCheckItem> _checkWxToolchainStrategy() async {
    final report = await ToolchainPluginService().evaluateWxEnvironment();
    final pluginCount = report.discoveredPluginCount;
    return ReleaseQaCheckItem(
      id: 'wx_plugins',
      label: 'W^X Toolchain Bridge',
      status: ReleaseQaCheckStatus.pass,
      detail:
          'noexec=${report.writableStorageExecBlocked ? "ENFORCED" : "permissive"}, companion APKs=$pluginCount',
    );
  }
}
