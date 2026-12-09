import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/runtime_artifact_registry_service.dart';
import 'package:termode/services/runtime_binary_package_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.94: Native Editor & Multiplexer (nano / vim / tmux)', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v094_edmux_');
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

    test(
      'All 3 arm64-v8a editor/tmux ELF binaries exist in jniLibs with AArch64 headers',
      () {
        const expectedExecs = [
          'libtermode_nano_exec.so',
          'libtermode_vim_exec.so',
          'libtermode_tmux_exec.so',
        ];
        for (final fileName in expectedExecs) {
          final file = File('android/app/src/main/jniLibs/arm64-v8a/$fileName');
          expect(file.existsSync(), isTrue, reason: '$fileName must exist');
          final bytes = file.readAsBytesSync();
          expect(bytes.length, greaterThan(10000), reason: fileName);
          expect(
            bytes.sublist(0, 4),
            equals([0x7f, 0x45, 0x4c, 0x46]),
            reason: '$fileName must have ELF magic',
          );
          expect(
            bytes[18],
            equals(0xb7),
            reason: '$fileName must target AArch64 (0xb7)',
          );
        }
      },
    );

    test(
      'editor-mux manifest and archive pass RuntimeArtifactRegistryService validation',
      () async {
        final registry = RuntimeArtifactRegistryService();
        final manifest = registry.readProjectEditorMuxManifest();
        expect(manifest, isNotNull);
        expect(registry.validateEditorMuxManifest(manifest!), isEmpty);

        final archiveBytes = await registry.readBundledEditorMuxArchive();
        expect(archiveBytes, isNotNull);
        expect(archiveBytes!.length, equals(manifest['archive_bytes']));

        final status = await registry.editorMuxArtifactStatus();
        expect(status.available, isTrue);
        expect(status.abi, equals('arm64-v8a'));
        expect(status.installable, isTrue);
        expect(status.status, equals('AVAILABLE'));
      },
    );

    test(
      'ensureEditorMuxInstalled extracts shared libs, runtime files, nanorc, bashrc wrappers idempotently',
      () async {
        final binpkg = RuntimeBinaryPackageService();
        expect(await binpkg.editorMuxInstalled(), isFalse);

        final first = await binpkg.ensureEditorMuxInstalled();
        expect(first.isError, isFalse, reason: first.output);
        expect(await binpkg.editorMuxInstalled(), isTrue);

        final usr = '${tempDir.path}/files/usr';
        expect(File('$usr/lib/libmagic.so').existsSync(), isTrue);
        expect(File('$usr/lib/libpixman-1.so').existsSync(), isTrue);
        expect(File('$usr/lib/libsodium.so').existsSync(), isTrue);
        expect(File('$usr/lib/libacl.so').existsSync(), isTrue);
        expect(File('$usr/lib/libevent_core-2.1.so').existsSync(), isTrue);
        expect(File('$usr/lib/libevent-2.1.so').existsSync(), isTrue);
        expect(File('$usr/lib/libutf8proc.so.3').existsSync(), isTrue);
        expect(File('$usr/lib/libandroid-glob.so').existsSync(), isTrue);
        expect(File('$usr/etc/tmux.conf').existsSync(), isTrue);
        expect(File('$usr/etc/nanorc').existsSync(), isTrue);
        expect(File('$usr/share/vim/vimrc').existsSync(), isTrue);
        expect(Directory('$usr/share/vim/vim92').existsSync(), isTrue);
        expect(Directory('$usr/share/nano').existsSync(), isTrue);
        expect(Directory('$usr/tmp').existsSync(), isTrue);

        final nanorc = File('$usr/etc/nanorc').readAsStringSync();
        expect(nanorc, contains('$usr/share/nano/*.nanorc'));
        expect(nanorc, isNot(contains('com.termux')));

        final bashrc = File('$usr/etc/termode-bashrc').readAsStringSync();
        expect(bashrc, contains('nano()'));
        expect(bashrc, contains('vim()'));
        expect(bashrc, contains('vi()'));
        expect(bashrc, contains('tmux()'));
        expect(bashrc, contains('--rcfile='));
        expect(bashrc, contains(r'$TERMODE_USR/share/vim/vimrc'));
        expect(bashrc, contains(r'$TERMODE_USR/etc/tmux.conf'));

        final second = await binpkg.ensureEditorMuxInstalled();
        expect(second.isError, isFalse);
        expect(second.output, contains('already installed'));

        final verify = await binpkg.verify('editor-mux');
        expect(verify.isError, isFalse);
        expect(verify.output, contains('HEALTHY'));
        expect(verify.output, contains('nano, vim, vi, vimdiff, tmux'));

        final avail = await binpkg.available();
        expect(avail, contains('editor-mux'));
        final info = await binpkg.info('editor-mux');
        expect(info, contains('nano, vim, vi, vimdiff, tmux'));
      },
    );

    test(
      'MainActivity.kt, build.gradle.kts, and pubspec.yaml wire v0.94 editor-mux payloads',
      () {
        final kt = File(
          'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
        ).readAsStringSync();
        expect(kt, contains('libtermode_nano_exec.so'));
        expect(kt, contains('libtermode_vim_exec.so'));
        expect(kt, contains('libtermode_tmux_exec.so'));
        expect(kt, contains('"VIM"'));
        expect(kt, contains('"VIMRUNTIME"'));
        expect(kt, contains('"TMUX_TMPDIR"'));
        expect(kt, contains('nano()'));
        expect(kt, contains('vim()'));
        expect(kt, contains('tmux()'));

        final gradle = File('android/app/build.gradle.kts').readAsStringSync();
        expect(gradle, contains('libtermode_nano_exec.so'));
        expect(gradle, contains('libtermode_vim_exec.so'));
        expect(gradle, contains('libtermode_tmux_exec.so'));

        final pubspec = File('pubspec.yaml').readAsStringSync();
        expect(pubspec, contains('editor-mux/arm64-v8a/manifest.json'));
        expect(pubspec, contains('editor-mux.tar.gz'));
      },
    );
  });
}
