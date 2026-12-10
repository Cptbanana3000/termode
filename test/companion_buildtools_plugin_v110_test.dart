import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/toolchain_plugin_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v1.1.0: Companion Build Tools W^X Plugin', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v110_plugin_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
    });

    tearDown(() async {
      final svc = ToolchainPluginService();
      svc.discoverOverrideForTesting = null;
      svc.isAndroidOverrideForTesting = null;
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
      'Companion buildtools plugin project, arm64-v8a ELFs, and sysroot archive are staged',
      () {
        final manifest = File(
          'tools/plugins/buildtools/app/src/main/AndroidManifest.xml',
        ).readAsStringSync();
        expect(manifest, contains('com.termode.PLUGIN'));
        expect(manifest, contains('com.termode.plugin.id'));
        expect(manifest, contains('buildtools'));
        expect(manifest, contains('make,tcc'));
        expect(manifest, contains('com.termode.plugin.sysrootAsset'));
        expect(manifest, contains('buildtools-sysroot.tgz'));

        final gradle = File(
          'tools/plugins/buildtools/app/build.gradle.kts',
        ).readAsStringSync();
        expect(gradle, contains('applicationId = "com.termode.plugin.buildtools"'));
        expect(gradle, contains('useLegacyPackaging = true'));
        expect(gradle, contains('libtermode_plugin_*_exec.so'));

        final makeSo = File(
          'tools/plugins/buildtools/app/src/main/jniLibs/arm64-v8a/libtermode_plugin_make_exec.so',
        );
        final tccSo = File(
          'tools/plugins/buildtools/app/src/main/jniLibs/arm64-v8a/libtermode_plugin_tcc_exec.so',
        );
        final sysrootTar = File(
          'tools/plugins/buildtools/app/src/main/assets/buildtools-sysroot.tgz',
        );
        expect(makeSo.existsSync(), isTrue);
        expect(makeSo.lengthSync(), greaterThan(100000));
        expect(tccSo.existsSync(), isTrue);
        expect(tccSo.lengthSync(), greaterThan(150000));
        expect(sysrootTar.existsSync(), isTrue);
        expect(sysrootTar.lengthSync(), greaterThan(500000));

        final bridgeKt = File(
          'android/app/src/main/kotlin/com/termode/termode/ToolchainPluginBridge.kt',
        ).readAsStringSync();
        expect(bridgeKt, contains('com.termode.plugin.sysrootAsset'));
        expect(bridgeKt, contains('extractTarStream'));
        expect(bridgeKt, contains('.sysroot-version'));
      },
    );

    test(
      'ToolchainPluginService forwards sysroot archives cleanly during syncPluginSymlinks',
      () async {
        Map<String, dynamic>? recordedSyncArgs;
        const channel = MethodChannel('com.termode/native_shell');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
          switch (call.method) {
            case 'discoverToolchainPlugins':
              return [
                {
                  'packageName': 'com.termode.plugin.buildtools',
                  'pluginId': 'buildtools',
                  'displayName': 'Termode C & Make Build Tools',
                  'version': '1.0.0',
                  'nativeLibraryDir': '/data/app/com.termode.plugin.buildtools/lib/arm64',
                  'signerSha256': 'self123',
                  'trustedBySelfSignature': true,
                  'sysrootAsset': 'buildtools-sysroot.tgz',
                  'executables': [
                    {
                      'command': 'make',
                      'libraryName': 'libtermode_plugin_make_exec.so',
                      'absolutePath': '/data/app/com.termode.plugin.buildtools/lib/arm64/libtermode_plugin_make_exec.so',
                      'exists': true,
                      'canExecute': true,
                      'bytes': 248000,
                    },
                    {
                      'command': 'tcc',
                      'libraryName': 'libtermode_plugin_tcc_exec.so',
                      'absolutePath': '/data/app/com.termode.plugin.buildtools/lib/arm64/libtermode_plugin_tcc_exec.so',
                      'exists': true,
                      'canExecute': true,
                      'bytes': 392000,
                    },
                  ],
                },
              ];
            case 'syncPluginSymlinks':
              recordedSyncArgs = Map<String, dynamic>.from(
                call.arguments as Map<dynamic, dynamic>,
              );
              return {
                'mountedCommands': ['make', 'tcc'],
                'pluginLdPathCount': 1,
                'pluginLdPath': '/data/app/com.termode.plugin.buildtools/lib/arm64',
                'extractedSysroots': ['buildtools'],
              };
            default:
              return null;
          }
        });

        final svc = ToolchainPluginService();
        svc.isAndroidOverrideForTesting = true;

        final mounted = await svc.syncPlugins();
        expect(mounted, equals(['make', 'tcc']));
        expect(svc.plugins.single.sysrootAsset, equals('buildtools-sysroot.tgz'));

        final sysroots = recordedSyncArgs?['sysroots'] as List<dynamic>;
        expect(sysroots.length, equals(1));
        final first = Map<String, dynamic>.from(sysroots.first as Map);
        expect(first['pluginId'], equals('buildtools'));
        expect(first['packageName'], equals('com.termode.plugin.buildtools'));
        expect(first['asset'], equals('buildtools-sysroot.tgz'));
      },
    );
  });
}
