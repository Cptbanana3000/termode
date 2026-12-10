import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/screens/settings_screen.dart';
import 'package:termode/services/background_execution_service.dart';
import 'package:termode/services/command_catalog.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/hardening_service.dart';
import 'package:termode/services/release_qa_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';
import 'package:termode/termode_version.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.99: Standalone v1.0 Release Candidate & Hardware QA', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v099_rc_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
    });

    tearDown(() async {
      ReleaseQaService().isAndroidOverrideForTesting = null;
      ReleaseQaService().abiOverrideForTesting = null;
      HardeningService().storageAuditOverrideForTesting = null;
      HardeningService().isAndroidOverrideForTesting = null;
      BackgroundExecutionService().isSupportedOverrideForTesting = null;
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'Version metadata, pubspec.yaml, ROADMAP.md, and ProGuard R8 config align on v0.99',
      () {
        expect(TermodeVersion.milestone, equals('v0.99'));
        expect(TermodeVersion.versionName, equals('1.0.0-rc.1'));
        expect(TermodeVersion.buildNumber, equals(99));
        expect(
          TermodeVersion.displayLabel,
          equals('Termode v0.99 (v1.0.0-rc.1)'),
        );

        final pubspec = File('pubspec.yaml').readAsStringSync();
        expect(pubspec, contains('version: 0.99.0+99'));

        final roadmap = File('docs/ROADMAP.md').readAsStringSync();
        expect(roadmap, contains('Current milestone: **v0.99'));

        final buildGradle = File(
          'android/app/build.gradle.kts',
        ).readAsStringSync();
        expect(buildGradle, contains('isMinifyEnabled = true'));
        expect(buildGradle, contains('isShrinkResources = true'));
        expect(buildGradle, contains('"proguard-rules.pro"'));

        final proguard = File(
          'android/app/proguard-rules.pro',
        ).readAsStringSync();
        expect(proguard, contains('-keep class com.termode.termode.**'));
        expect(proguard, contains('-keep class io.flutter.embedding.**'));
      },
    );

    test(
      'ReleaseQaService runs live workspace roundtrip, hardening, and runtime checks cleanly',
      () async {
        final report = await ReleaseQaService().runReleaseGate();
        expect(report.failCount, equals(0));
        expect(report.overallStatus, equals('RC_READY'));
        expect(report.versionLabel, equals(TermodeVersion.displayLabel));
        expect(
          report.checks.map((c) => c.id),
          containsAll([
            'workspace_io',
            'bundled_runtimes',
            'security_hardening',
            'storage_headroom',
            'background_power',
            'wx_plugins',
            'build_posture',
          ]),
        );

        // Probe file must be cleaned up after UTF-8 write/read verification.
        final paths = await RuntimeBootstrapService().getPaths();
        final probe = File(
          '${paths['home']}/workspaces/.termode_rc_probe.tmp',
        );
        expect(probe.existsSync(), isFalse);

        final json = report.toJson();
        expect(json['milestone'], equals('v0.99'));
        expect(json['versionName'], equals('1.0.0-rc.1'));
        expect(json['overall'], equals('RC_READY'));

        final text = report.formatReport();
        expect(text, contains('=== Termode v1.0 Release Candidate Gate ==='));
        expect(text, contains('[PASS] Prefix & File I/O'));
        expect(text, contains('Overall: RC_READY'));
      },
    );

    test(
      'ReleaseQaService surfaces warnings for low disk headroom and blocks on security failures',
      () async {
        HardeningService().isAndroidOverrideForTesting = true;
        HardeningService().storageAuditOverrideForTesting = () async => {
          'supported': true,
          'filesystemTotalBytes': 1024 * 1024 * 1024,
          'filesystemAvailableBytes': 20 * 1024 * 1024,
          'appStorageUsedBytes': 512 * 1024 * 1024,
          'allowBackupDisabled': false,
          'loopbackOnlyCleartext': true,
          'ptyReadBufferBytes': 16384,
        };

        final blockedReport = await ReleaseQaService().runReleaseGate();
        expect(blockedReport.overallStatus, equals('RC_BLOCKED'));
        expect(blockedReport.failCount, greaterThan(0));
        expect(blockedReport.warnCount, greaterThan(0));
        final secItem = blockedReport.checks.firstWhere(
          (c) => c.id == 'security_hardening',
        );
        expect(secItem.status, equals(ReleaseQaCheckStatus.fail));
        final storageItem = blockedReport.checks.firstWhere(
          (c) => c.id == 'storage_headroom',
        );
        expect(storageItem.status, equals(ReleaseQaCheckStatus.warn));
      },
    );

    test(
      'CLI commands rc-gate, rc-qa, version, release-notes, and TermodeEngine diagnostics expose v0.99 RC',
      () async {
        expect(kTermodeCommands, containsAll(['rc-gate', 'rc-qa']));

        final cmd = CommandService(VirtualFileSystem(), 'rc_v099_test');
        final rcGate = await cmd.execute('rc-gate');
        expect(rcGate.isError, isFalse);
        expect(
          rcGate.output,
          contains('=== Termode v1.0 Release Candidate Gate ==='),
        );
        expect(rcGate.output, contains('Overall: RC_READY'));

        final rcQa = await cmd.execute('rc-qa');
        expect(rcQa.isError, isFalse);
        expect(rcQa.output, contains('Summary:'));

        final version = await cmd.execute('version');
        expect(version.output, contains('Termode v0.99 (v1.0.0-rc.1)'));
        expect(version.output, contains('Bash 5.2'));

        final notes = await cmd.execute('release-notes');
        expect(
          notes.output,
          contains('v0.99 Standalone v1.0 Release Candidate & Hardware QA'),
        );

        final diag = await TermodeEngine().diagnostics();
        expect(diag['engineMilestone'], equals('v0.99'));
        expect(diag['versionName'], equals('1.0.0-rc.1'));
        expect(diag['buildNumber'], equals(99));
        expect(diag['releaseQa'], isA<Map<String, dynamic>>());
        expect(
          (diag['releaseQa'] as Map<String, dynamic>)['overall'],
          equals('RC_READY'),
        );
      },
    );

    testWidgets(
      'SettingsScreen displays v0.99 version and launches Release Candidate Gate dialog',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
        await tester.pumpAndSettle();

        final scroll = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('Release Candidate Gate'),
          300,
          scrollable: scroll,
        );
        expect(find.text('Release Candidate Gate'), findsOneWidget);
        expect(
          find.text('v0.99 (v1.0.0-rc.1 Release Candidate)'),
          findsOneWidget,
        );

        await tester.ensureVisible(find.text('Release Candidate Gate'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Release Candidate Gate'));
        for (var i = 0; i < 40 && find.text('Close').evaluate().isEmpty; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
        }
        await tester.pumpAndSettle();

        expect(
          find.textContaining('=== Termode v1.0 Release Candidate Gate ==='),
          findsOneWidget,
        );
        expect(find.text('Close'), findsOneWidget);
      },
    );
  });
}
