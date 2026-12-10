import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/screens/settings_screen.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/git_credential_service.dart';
import 'package:termode/services/hardening_service.dart';
import 'package:termode/services/persistence_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.98: Security, Storage & Performance Hardening', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v098_hardening_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
    });

    tearDown(() async {
      HardeningService().storageAuditOverrideForTesting = null;
      HardeningService().cacheCleanOverrideForTesting = null;
      HardeningService().isAndroidOverrideForTesting = null;
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'AndroidManifest.xml, network_security_config.xml, and MainActivity.kt enforce v0.98 security & 16KB UTF-8 PTY streaming',
      () {
        final manifest =
            File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
        expect(manifest, contains('android:allowBackup="false"'));
        expect(
          manifest,
          contains('android:networkSecurityConfig="@xml/network_security_config"'),
        );
        expect(manifest, isNot(contains('android:usesCleartextTraffic="true"')));

        final netSec = File(
          'android/app/src/main/res/xml/network_security_config.xml',
        ).readAsStringSync();
        expect(netSec, contains('cleartextTrafficPermitted="false"'));
        expect(netSec, contains('>localhost<'));
        expect(netSec, contains('>127.0.0.1<'));

        final mainKt = File(
          'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
        ).readAsStringSync();
        expect(mainKt, contains('ByteArray(16384)'));
        expect(mainKt, contains('Charsets.UTF_8.newDecoder()'));
        expect(mainKt, contains('FLAG_ALLOW_BACKUP'));
        expect(mainKt, contains('"getStorageAudit"'));
        expect(mainKt, contains('"cleanStorageCaches"'));
        expect(mainKt, contains('StatFs('));
        expect(mainKt, contains('tmux-'));
      },
    );

    test(
      'PersistenceService uses atomic .tmp write + .bak fallback recovery on corrupt primary JSON',
      () async {
        final stateFile = File('${tempDir.path}/termode_state.json');
        final persistence = PersistenceService(overrideFile: stateFile);

        await persistence.saveState({'step': 1, 'theme': 'Green'});
        expect(stateFile.existsSync(), isTrue);
        expect(File('${stateFile.path}.tmp').existsSync(), isFalse);

        await persistence.saveState({'step': 2, 'theme': 'Amber'});
        final backupFile = File('${stateFile.path}.bak');
        expect(backupFile.existsSync(), isTrue);
        expect(
          (jsonDecode(backupFile.readAsStringSync()) as Map)['step'],
          equals(1),
        );

        // Corrupt the primary file and confirm clean recovery from .bak
        stateFile.writeAsStringSync('{corrupted_json');
        final recovered = await persistence.loadState();
        expect(recovered, isNotNull);
        expect(recovered!['step'], equals(1));
        expect(recovered['theme'], equals('Green'));
      },
    );

    test(
      'GitCredentialService.redactSecrets scrubs embedded tokens, PATs, Bearer headers, and PEM keys',
      () {
        const raw = 'push failed on https://alice:ghp_SuperSecretToken12345@github.com/org/repo.git\n'
            'Authorization: Bearer my-jwt-secret-value\n'
            'github_pat_11ABCDEFGH12345678\n'
            '-----BEGIN OPENSSH PRIVATE KEY-----\n'
            'b3BlbnNzaC1rZXktdjE=\n'
            '-----END OPENSSH PRIVATE KEY-----';

        final scrubbed = GitCredentialService.redactSecrets(raw);
        expect(scrubbed, isNot(contains('ghp_SuperSecretToken12345')));
        expect(scrubbed, isNot(contains('my-jwt-secret-value')));
        expect(scrubbed, isNot(contains('github_pat_11ABCDEFGH12345678')));
        expect(scrubbed, isNot(contains('b3BlbnNzaC1rZXktdjE=')));
        expect(scrubbed, contains('***REDACTED***'));
      },
    );

    test(
      'HardeningService audits sandbox storage, preserves tmux sockets while cleaning stale caches, and reports doctor OK',
      () async {
        final paths = await RuntimeBootstrapService().getPaths();
        final home = paths['home']!;
        final usrTmp = Directory('${paths['usr']}/tmp')..createSync(recursive: true);
        final activeSocket = File('${usrTmp.path}/tmux-1000-socket')
          ..writeAsStringSync('socket');
        final staleFile = File('${usrTmp.path}/old_build.log')
          ..writeAsStringSync('0123456789' * 20);
        final pipCacheDir = Directory('$home/.cache/pip')
          ..createSync(recursive: true);
        final pipWheel = File('${pipCacheDir.path}/pkg.whl')
          ..writeAsStringSync('wheeldata');

        final auditBefore = await HardeningService().getStorageAudit();
        expect(auditBefore.tmpBytes, greaterThan(0));
        expect(auditBefore.packageCacheBytes, greaterThan(0));

        final cleanRes = await HardeningService().cleanCaches(
          staleAgeOverride: Duration.zero,
        );
        expect(cleanRes.deletedEntries, greaterThanOrEqualTo(2));
        expect(cleanRes.freedBytes, greaterThan(0));
        expect(activeSocket.existsSync(), isTrue);
        expect(staleFile.existsSync(), isFalse);
        expect(pipWheel.existsSync(), isFalse);

        final cmd = CommandService(VirtualFileSystem(), 'v098_session');
        final doctorRes = await cmd.execute('hardening-doctor');
        expect(doctorRes.isError, isFalse);
        expect(doctorRes.output, contains('Overall: HEALTHY'));

        final auditCmd = await cmd.execute('storage-audit');
        expect(auditCmd.isError, isFalse);
        expect(auditCmd.output, contains('=== Termode Storage Audit ==='));

        final diag = await TermodeEngine().diagnostics();
        expect(
          diag['engineMilestone'],
          anyOf([equals('v0.98'), equals('v0.99'), equals('v1.0'), equals('v1.0.0'), equals('v1.1.0')]),
        );
        expect(diag['hardening'], isA<Map<String, dynamic>>());
      },
    );

    testWidgets(
      'SettingsScreen displays Security, Storage & Hardening section',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: SettingsScreen()),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable);
        await tester.scrollUntilVisible(
          find.text('Security, Storage & Hardening'),
          300,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();

        expect(find.text('Security, Storage & Hardening'), findsOneWidget);
        expect(find.text('Security & Hardening Audit'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Clean Runtime Caches'),
          200,
          scrollable: scrollable,
        );
        expect(find.text('Clean Runtime Caches'), findsOneWidget);
      },
    );
  });
}
