import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/runtime_artifact_registry_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.91: Native Bash & Core CLI Bundle (arm64-v8a)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v091_core_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.termode/native_shell'),
        (call) async {
          if (call.method == 'getPaths') {
            return {
              'home': '${tempDir.path}/files/home',
              'usr': '${tempDir.path}/files/usr',
              'bin': '${tempDir.path}/files/usr/bin',
              'tmp': '${tempDir.path}/files/tmp',
            };
          }
          if (call.method == 'getDiagnostics') {
            return {'abi': 'arm64-v8a'};
          }
          return null;
        },
      );
    });

    tearDown(() async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.termode/native_shell'),
        null,
      );
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test('All 5 arm64-v8a core CLI ELF binaries exist in jniLibs with AArch64 headers', () {
      const expectedExecs = [
        'libtermode_bash_exec.so',
        'libtermode_curl_exec.so',
        'libtermode_jq_exec.so',
        'libtermode_rg_exec.so',
        'libtermode_sqlite3_exec.so',
      ];
      for (final fileName in expectedExecs) {
        final file = File('android/app/src/main/jniLibs/arm64-v8a/$fileName');
        expect(file.existsSync(), isTrue, reason: '$fileName must exist');
        final bytes = file.readAsBytesSync();
        expect(bytes.length, greaterThan(10000), reason: fileName);
        expect(bytes.sublist(0, 4), equals([0x7f, 0x45, 0x4c, 0x46]), reason: fileName);
        expect(bytes[18], equals(0xb7), reason: '$fileName must target AArch64');
      }
    });

    test('core-cli manifest and archive pass RuntimeArtifactRegistryService validation', () async {
      final registry = RuntimeArtifactRegistryService();
      final manifest = registry.readProjectCoreManifest();
      expect(manifest, isNotNull);
      expect(registry.validateCoreManifest(manifest!), isEmpty);

      final archiveBytes = await registry.readBundledCoreArchive();
      expect(archiveBytes, isNotNull);
      expect(archiveBytes!.length, equals(manifest['archive_bytes']));

      final status = await registry.coreArtifactStatus();
      expect(status.available, isTrue);
      expect(status.abi, equals('arm64-v8a'));
      expect(status.installable, isTrue);
      expect(status.status, equals('AVAILABLE'));
    });

    test('ensureCoreCliInstalled extracts shared libs, terminfo, CA certs, and bashrc idempotently', () async {
      final binpkg = RuntimeBinaryPackageService();
      expect(await binpkg.coreCliInstalled(), isFalse);

      final first = await binpkg.ensureCoreCliInstalled();
      expect(first.isError, isFalse, reason: first.output);
      expect(await binpkg.coreCliInstalled(), isTrue);

      final usr = '${tempDir.path}/files/usr';
      expect(File('$usr/lib/libreadline.so.8').existsSync(), isTrue);
      expect(File('$usr/lib/libncursesw.so.6').existsSync(), isTrue);
      expect(File('$usr/lib/libiconv.so').existsSync(), isTrue);
      expect(File('$usr/lib/libcurl.so').existsSync(), isTrue);
      expect(File('$usr/lib/libjq.so').existsSync(), isTrue);
      expect(File('$usr/lib/libonig.so').existsSync(), isTrue);
      expect(File('$usr/lib/libpcre2-8.so').existsSync(), isTrue);
      expect(File('$usr/etc/tls/cert.pem').existsSync(), isTrue);
      expect(File('$usr/etc/inputrc').existsSync(), isTrue);
      expect(File('$usr/etc/termode-bashrc').existsSync(), isTrue);
      expect(File('$usr/share/terminfo/x/xterm-256color').existsSync(), isTrue);

      final bashrc = File('$usr/etc/termode-bashrc').readAsStringSync();
      expect(bashrc, contains('__termode_osc7'));
      expect(bashrc, contains('__termode_prompt_dir'));
      expect(bashrc, contains('__TERMODE_REAL_HOME'));
      expect(bashrc, contains('termode-shell-helpers.sh'));

      final second = await binpkg.ensureCoreCliInstalled();
      expect(second.isError, isFalse);
      expect(second.output, contains('already installed'));

      final verify = await binpkg.verify('core-cli');
      expect(verify.isError, isFalse);
      expect(verify.output, contains('HEALTHY'));

      final avail = await binpkg.available();
      expect(avail, contains('core-cli'));
      final info = await binpkg.info('core-cli');
      expect(info, contains('bash, curl, jq, rg, sqlite3'));
    });

    test('MainActivity.kt and termode_pty.cpp launch bash with rcfile and clean env', () {
      final kt = File('android/app/src/main/kotlin/com/termode/termode/MainActivity.kt').readAsStringSync();
      expect(kt, contains('libtermode_bash_exec.so'));
      expect(kt, contains('termode-bashrc'));
      expect(kt, contains('TERMINFO'));
      expect(kt, contains('CURL_CA_BUNDLE'));
      expect(kt, contains('INPUTRC'));

      final cpp = File('android/app/src/main/cpp/termode_pty.cpp').readAsStringSync();
      expect(cpp, contains('--rcfile'));
      expect(cpp, contains('/system/bin/sh'));
    });
  });
}
