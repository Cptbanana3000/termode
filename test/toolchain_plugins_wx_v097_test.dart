import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/toolchain_plugin_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';
import 'package:termode/widgets/toolchain_plugins_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.97: Extensible Native Package & W^X Toolchain Strategy', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v097_plugins_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();

      final svc = ToolchainPluginService();
      svc.isAndroidOverrideForTesting = true;
      svc.discoverOverrideForTesting = () async => [
            {
              'packageName': 'com.termode.plugin.toolchain',
              'pluginId': 'toolchain-sample',
              'displayName': 'Termode C/Build Toolchain',
              'version': '1.0.0',
              'nativeLibraryDir': '/data/app/plugin/lib/arm64',
              'signerSha256': 'deadbeef1234',
              'trustedBySelfSignature': true,
              'executables': [
                {
                  'command': 'make',
                  'libraryName': 'libtermode_plugin_make_exec.so',
                  'absolutePath':
                      '/data/app/plugin/lib/arm64/libtermode_plugin_make_exec.so',
                  'exists': true,
                  'canExecute': true,
                  'bytes': 262144,
                },
              ],
            },
            {
              'packageName': 'com.example.thirdparty',
              'pluginId': 'third-party-tools',
              'displayName': 'Third-Party Tools',
              'version': '0.2.0',
              'nativeLibraryDir': '/data/app/third/lib/arm64',
              'signerSha256': 'cafebabe9999',
              'trustedBySelfSignature': false,
              'executables': [
                {
                  'command': 'cmake',
                  'libraryName': 'libtermode_plugin_cmake_exec.so',
                  'absolutePath':
                      '/data/app/third/lib/arm64/libtermode_plugin_cmake_exec.so',
                  'exists': true,
                  'canExecute': true,
                  'bytes': 512000,
                },
              ],
            },
          ];
      svc.probeOverrideForTesting = () async => {
            'abi': 'arm64-v8a',
            'targetSdk': 36,
            'androidSdkInt': 35,
            'nativeLibraryDir': '/data/app/termode/lib/arm64',
            'writableStoragePath': '${tempDir.path}/files/tmp',
            'writableStorageExecBlocked': true,
            'writableStorageProbeError':
                'Cannot run program: error=13, Permission denied',
            'dataMountNoExec': true,
            'trustedSignerSha256': 'deadbeef1234',
            'verifiedNativeBinaries': 8,
            'expectedNativeBinaries': 8,
            'discoveredPluginCount': 2,
            'detectedCompilers': <String>[],
            'compilerInstalled': false,
          };
    });

    tearDown(() async {
      final svc = ToolchainPluginService();
      svc.discoverOverrideForTesting = null;
      svc.probeOverrideForTesting = null;
      svc.isAndroidOverrideForTesting = null;
      RuntimeBootstrapService().overrideBaseDir = null;
      if (await tempDir.exists()) {
        try {
          await tempDir.delete(recursive: true);
        } catch (_) {}
      }
    });

    test(
      'AndroidManifest.xml, ToolchainPluginBridge.kt, MainActivity.kt, and tools/plugin-template define W^X plugin contract',
      () {
        final manifest =
            File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
        expect(manifest, contains('com.termode.PLUGIN'));

        final bridgeKt = File(
          'android/app/src/main/kotlin/com/termode/termode/ToolchainPluginBridge.kt',
        ).readAsStringSync();
        expect(bridgeKt, contains('evaluateWxExecutionEnvironment'));
        expect(bridgeKt, contains('discoverPlugins'));
        expect(bridgeKt, contains('syncPluginSymlinks'));
        expect(bridgeKt, contains('protectedBuiltinCommands'));

        final mainKt = File(
          'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
        ).readAsStringSync();
        expect(mainKt, contains('"discoverToolchainPlugins"'));
        expect(mainKt, contains('"syncPluginSymlinks"'));
        expect(mainKt, contains('"evaluateWxExecutionEnvironment"'));
        expect(mainKt, contains('buildRuntimeLdLibraryPath'));

        expect(File('tools/plugin-template/README.md').existsSync(), isTrue);
        expect(
          File('tools/plugin-template/AndroidManifest.xml').readAsStringSync(),
          contains('com.termode.PLUGIN'),
        );
        expect(
          File('tools/plugin-template/build.gradle.kts').readAsStringSync(),
          contains('libtermode_plugin_*_exec.so'),
        );
      },
    );

    test(
      'ToolchainPluginService verifies self-signed plugins, pins third-party trust, and evaluates W^X strategies',
      () async {
        final svc = ToolchainPluginService();
        final mountedBefore = await svc.syncPlugins();
        expect(mountedBefore, equals(['make']));
        expect(svc.plugins, hasLength(2));
        expect(svc.plugins[0].isTrusted, isTrue);
        expect(svc.plugins[0].enabled, isTrue);
        expect(svc.plugins[1].isTrusted, isFalse);
        expect(svc.plugins[1].enabled, isFalse);

        await svc.trustSigner('cafebabe9999');
        expect(svc.mountedCommands, containsAll(['make', 'cmake']));

        await svc.setPluginEnabled('com.example.thirdparty', false);
        expect(svc.mountedCommands, equals(['make']));

        final report = await svc.runFullEvaluation();
        expect(report.probe.writableStorageExecBlocked, isTrue);
        expect(report.probe.verifiedNativeBinaries, equals(8));
        expect(
          report.strategies.any((s) => s.status.contains('BLOCKED (W^X)')),
          isTrue,
        );
        expect(
          report.strategies.any((s) => s.name.contains('Companion Plugin APKs')),
          isTrue,
        );
      },
    );

    test(
      'CommandService toolchain-eval, plugin-list, plugin-scan, and toolchain-doctor execute cleanly',
      () async {
        final cmd = CommandService(VirtualFileSystem(), 'v097_session');

        final evalRes = await cmd.execute('toolchain-eval');
        expect(evalRes.isError, isFalse);
        expect(evalRes.output, contains('Termode W^X & Compiler Evaluation'));
        expect(evalRes.output, contains('BLOCKED (W^X / SELinux)'));
        expect(evalRes.output, contains('Permission denied'));

        final scanRes = await cmd.execute('plugin-scan');
        expect(scanRes.isError, isFalse);
        expect(scanRes.output, contains('Termode C/Build Toolchain'));
        expect(scanRes.output, contains('Mounted commands: make'));

        final doctorRes = await cmd.execute('toolchain-doctor');
        expect(doctorRes.isError, isFalse);
        expect(doctorRes.output, contains('ENFORCED (noexec)'));

        final diag = await TermodeEngine().diagnostics();
        expect(
          diag['engineMilestone'],
          anyOf([startsWith('v0.9'), startsWith('v1.0')]),
        );
        expect(diag['toolchainStrategy'], isA<Map<String, dynamic>>());
      },
    );

    testWidgets(
      'ToolchainPluginsSheet renders W^X kernel probe, strategy matrix, and plugins tab',
      (tester) async {
        tester.view.physicalSize = const Size(1200, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(
              body: ToolchainPluginsSheet(),
            ),
          ),
        );
        await tester.pump();
        await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 50));
        });
        await tester.pumpAndSettle();

        expect(find.text('Toolchains & W^X Plugins'), findsOneWidget);
        expect(find.text('SELINUX NOEXEC'), findsOneWidget);
        expect(
          find.text('Writable Storage ELF / ./a.out (app files/home)'),
          findsOneWidget,
        );

        await tester.tap(find.text('Plugins (2)'));
        await tester.pumpAndSettle();

        expect(find.text('Termode C/Build Toolchain (v1.0.0)'), findsOneWidget);
        expect(find.text('Third-Party Tools (v0.2.0)'), findsOneWidget);
        expect(find.text('Pin Signer SHA-256 & Enable'), findsOneWidget);
      },
    );
  });
}
