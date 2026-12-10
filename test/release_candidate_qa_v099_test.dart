import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/screens/settings_screen.dart';
import 'package:termode/services/background_execution_service.dart';
import 'package:termode/services/command_catalog.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/hardening_service.dart';
import 'package:termode/services/native_command_service.dart';
import 'package:termode/services/release_qa_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/terminal_session_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';
import 'package:termode/termode_version.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v1.0.0: Standalone Public Release & Hardware QA', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v100_ga_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
      TerminalSessionService().clearMemoryStateForTesting();
    });

    tearDown(() async {
      ReleaseQaService().isAndroidOverrideForTesting = null;
      ReleaseQaService().abiOverrideForTesting = null;
      HardeningService().storageAuditOverrideForTesting = null;
      HardeningService().isAndroidOverrideForTesting = null;
      BackgroundExecutionService().isSupportedOverrideForTesting = null;
      TerminalSessionService().clearMemoryStateForTesting();
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'Version metadata, pubspec.yaml, ROADMAP.md, README.md, and release keystore setup align on v1.1.0',
      () {
        expect(TermodeVersion.milestone, equals('v1.1.0'));
        expect(TermodeVersion.versionName, equals('1.1.0'));
        expect(TermodeVersion.buildNumber, equals(101));
        expect(TermodeVersion.displayLabel, equals('Termode v1.1.0'));

        final pubspec = File('pubspec.yaml').readAsStringSync();
        expect(pubspec, contains('version: 1.1.0+101'));

        final roadmap = File('docs/ROADMAP.md').readAsStringSync();
        expect(roadmap, contains('Current milestone: **v1.1.0'));

        final readme = File('README.md').readAsStringSync();
        expect(readme, contains('v1.0.0 Standalone Public Release'));

        final buildGradle = File(
          'android/app/build.gradle.kts',
        ).readAsStringSync();
        expect(buildGradle, contains('isMinifyEnabled = true'));
        expect(buildGradle, contains('isShrinkResources = true'));
        expect(buildGradle, contains('key.properties'));
        expect(buildGradle, contains('TERMODE_KEYSTORE_PATH'));
        expect(buildGradle, contains('"proguard-rules.pro"'));

        final keyExample = File('android/key.properties.example').readAsStringSync();
        expect(keyExample, contains('storeFile='));
        expect(keyExample, contains('keyAlias='));

        final proguard = File(
          'android/app/proguard-rules.pro',
        ).readAsStringSync();
        expect(proguard, contains('-keep class com.termode.termode.**'));
        expect(proguard, contains('-keep class io.flutter.embedding.**'));
        expect(proguard, contains('-dontwarn com.google.android.play.core.**'));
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
        expect(json['milestone'], equals('v1.1.0'));
        expect(json['versionName'], equals('1.1.0'));
        expect(json['buildNumber'], equals(101));
        expect(json['overall'], equals('RC_READY'));

        final text = report.formatReport();
        expect(text, contains('=== Termode v1.0 Release Gate ==='));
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
      'CLI commands rc-gate, rc-qa, termode dispatcher, version, and TermodeEngine diagnostics expose v1.0.0',
      () async {
        expect(kTermodeCommands, containsAll(['rc-gate', 'rc-qa', 'termode']));

        final cmd = CommandService(VirtualFileSystem(), 'v100_ga_test');
        final rcGate = await cmd.execute('rc-gate');
        expect(rcGate.isError, isFalse);
        expect(rcGate.output, contains('=== Termode v1.0 Release Gate ==='));
        expect(rcGate.output, contains('Overall: RC_READY'));

        final termodeHelp = await cmd.execute('termode');
        expect(termodeHelp.isError, isFalse);
        expect(termodeHelp.output, contains('Termode v1.1.0'));
        expect(termodeHelp.output, contains('termode hardening-status'));

        final termodeDispatch = await cmd.execute('termode hardening-status');
        expect(termodeDispatch.isError, isFalse);
        expect(
          termodeDispatch.output,
          contains('=== Security, Storage & Performance Hardening ==='),
        );

        final termodeLoop = await cmd.execute('termode termode');
        expect(termodeLoop.isError, isTrue);

        final version = await cmd.execute('version');
        expect(version.output, contains('Termode v1.1.0'));
        expect(version.output, contains('Bash 5.3'));

        final notes = await cmd.execute('release-notes');
        expect(notes.output, contains('v1.0.0 Public Standalone Release'));

        final diag = await TermodeEngine().diagnostics();
        expect(diag['engineMilestone'], equals('v1.1.0'));
        expect(diag['versionName'], equals('1.1.0'));
        expect(diag['buildNumber'], equals(101));
        expect(diag['releaseQa'], isA<Map<String, dynamic>>());
        expect(
          (diag['releaseQa'] as Map<String, dynamic>)['overall'],
          equals('RC_READY'),
        );
      },
    );

    test(
      'REAL PTY host interception handles v0.95-v1.0.0 diagnostics and termode dispatcher in-process',
      () async {
        final sessionService = TerminalSessionService();
        final session = sessionService.activeSession;
        session.isRealPtyActive = true;
        session.isPtyInteractionActive = true;

        await sessionService.executeCommand('hardening-status');
        var transcript = session.lines.map((l) => l.text).join('\n');
        expect(
          transcript,
          contains('=== Security, Storage & Performance Hardening ==='),
        );

        await sessionService.executeCommand('termode rc-gate');
        transcript = session.lines.map((l) => l.text).join('\n');
        expect(transcript, contains('=== Termode v1.0 Release Gate ==='));
      },
    );

    test(
      'Git install cleans up managed native-lib symlink without rolling back',
      () async {
        const channel = MethodChannel('com.termode/native_shell');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'getDiagnostics') {
            return {'abi': 'arm64-v8a', 'pid': 9001};
          }
          return null;
        });
        RuntimeBinaryPackageService.gitExecutorForTesting =
            (args, {workingDirectory}) async => NativeCommandResult(
              stdout: 'git version 2.44.0\n',
              stderr: '',
              exitCode: 0,
            );
        addTearDown(() {
          RuntimeBinaryPackageService.gitExecutorForTesting = null;
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, null);
        });

        final paths = await RuntimeBootstrapService().getPaths();
        final binGit = File('${paths['usr']}/bin/git');
        await binGit.parent.create(recursive: true);
        final link = Link(binGit.path);
        var linkCreated = false;
        try {
          await link.create('/data/app/termode/lib/arm64/libtermode_git_exec.so');
          linkCreated = true;
        } catch (_) {
          // Windows host without symlink privilege: skip OS symlink creation cleanly.
        }
        if (linkCreated) {
          final res = await RuntimeBinaryPackageService().install('git');
          expect(res.isError, isFalse, reason: res.output);
          expect(await RuntimeBinaryPackageService().gitInstalled(), isTrue);
        }
      },
    );

    testWidgets(
      'SettingsScreen displays v1.0.0 version and launches Release Readiness Gate dialog',
      (tester) async {
        await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
        await tester.pumpAndSettle();

        final scroll = find.byType(Scrollable).first;
        await tester.scrollUntilVisible(
          find.text('Release Readiness Gate'),
          300,
          scrollable: scroll,
        );
        expect(find.text('Release Readiness Gate'), findsOneWidget);
        expect(find.text('v1.1.0 (Standalone + W^X Build Tools)'), findsOneWidget);

        await tester.ensureVisible(find.text('Release Readiness Gate'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Release Readiness Gate'));
        for (var i = 0; i < 40 && find.text('Close').evaluate().isEmpty; i++) {
          await tester.pump();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
        }
        await tester.pumpAndSettle();

        expect(
          find.textContaining('=== Termode v1.0 Release Gate ==='),
          findsOneWidget,
        );
        expect(find.text('Close'), findsOneWidget);
      },
    );
  });
}
