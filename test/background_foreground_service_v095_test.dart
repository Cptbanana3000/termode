import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:termode/screens/settings_screen.dart';
import 'package:termode/services/background_execution_service.dart';
import 'package:termode/services/command_service.dart';
import 'package:termode/services/runtime_bootstrap_service.dart';
import 'package:termode/services/settings_service.dart';
import 'package:termode/services/virtual_filesystem.dart';
import 'package:termode/termode_bridge.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Milestone v0.95: Background Execution & Android Foreground Service', () {
    late Directory tempDir;
    final recordedCalls = <String>[];
    var serviceRunning = false;
    var wakeLockHeld = false;
    var keepScreenOn = false;
    var autoForeground = true;
    var notificationsGranted = true;
    var activePtys = 2;
    var activeServers = 1;

    Map<String, dynamic> buildNativeState() {
      final base = '$activePtys terminal sessions • $activeServers dev server';
      final summary = wakeLockHeld ? '$base (WakeLock held)' : base;
      return {
        'supported': true,
        'serviceRunning': serviceRunning,
        'wakeLockHeld': wakeLockHeld,
        'activePtyCount': activePtys,
        'activeServerCount': activeServers,
        'notificationsGranted': notificationsGranted,
        'ignoringBatteryOptimizations': false,
        'keepScreenOn': keepScreenOn,
        'autoForegroundService': autoForeground,
        'notificationSummary': summary,
      };
    }

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('termode_v095_fgs_');
      RuntimeBootstrapService().overrideBaseDir = tempDir;
      await RuntimeBootstrapService().init();
      SettingsService().loadFromJson(null);

      recordedCalls.clear();
      serviceRunning = false;
      wakeLockHeld = false;
      keepScreenOn = false;
      autoForeground = true;
      notificationsGranted = true;
      activePtys = 2;
      activeServers = 1;

      final bg = BackgroundExecutionService();
      bg.isSupportedOverrideForTesting = true;
      bg.applyPlatformStatusUpdate(const BackgroundExecutionStatus().toJson());

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
        const MethodChannel('com.termode/native_shell'),
        (call) async {
          recordedCalls.add(call.method);
          switch (call.method) {
            case 'backgroundServiceStatus':
              return buildNativeState();
            case 'startBackgroundService':
              serviceRunning = true;
              final args = call.arguments as Map?;
              if (args != null && args['holdWakeLock'] != null) {
                wakeLockHeld = args['holdWakeLock'] == true;
              }
              return buildNativeState();
            case 'stopBackgroundService':
              serviceRunning = false;
              wakeLockHeld = false;
              return buildNativeState();
            case 'updateBackgroundServiceStatus':
              final args = call.arguments as Map?;
              activePtys = (args?['ptyCount'] as num?)?.toInt() ?? activePtys;
              activeServers =
                  (args?['serverCount'] as num?)?.toInt() ?? activeServers;
              if (activePtys > 0 || activeServers > 0) {
                if (autoForeground) serviceRunning = true;
              } else if (args?['autoStop'] == true && !wakeLockHeld) {
                serviceRunning = false;
              }
              return buildNativeState();
            case 'acquireWakeLock':
              serviceRunning = true;
              wakeLockHeld = true;
              return buildNativeState();
            case 'releaseWakeLock':
              wakeLockHeld = false;
              return buildNativeState();
            case 'setKeepScreenOn':
              final args = call.arguments as Map?;
              keepScreenOn = args?['enabled'] == true;
              return keepScreenOn;
            case 'setAutoForegroundService':
              final args = call.arguments as Map?;
              autoForeground = args?['enabled'] != false;
              if (!autoForeground && !wakeLockHeld) {
                serviceRunning = false;
              }
              return buildNativeState();
            case 'requestNotificationPermission':
              notificationsGranted = true;
              return true;
            case 'openBatteryOptimizationSettings':
              return true;
            case 'listDevServers':
              return <dynamic>[];
          }
          return null;
        },
      );
    });

    tearDown(() async {
      BackgroundExecutionService().isSupportedOverrideForTesting = null;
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
      'AndroidManifest.xml, TermodeForegroundService.kt, and MainActivity.kt wire permissions & specialUse FGS',
      () {
        final manifest =
            File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
        expect(
          manifest,
          contains('android.permission.FOREGROUND_SERVICE'),
        );
        expect(
          manifest,
          contains('android.permission.FOREGROUND_SERVICE_SPECIAL_USE'),
        );
        expect(manifest, contains('android.permission.WAKE_LOCK'));
        expect(manifest, contains('android.permission.POST_NOTIFICATIONS'));
        expect(manifest, contains('android:name=".TermodeForegroundService"'));
        expect(manifest, contains('android:foregroundServiceType="specialUse"'));
        expect(
          manifest,
          contains('android.app.PROPERTY_SPECIAL_USE_FGS_SUBTYPE'),
        );

        final fgsKt = File(
          'android/app/src/main/kotlin/com/termode/termode/TermodeForegroundService.kt',
        ).readAsStringSync();
        expect(fgsKt, contains('PARTIAL_WAKE_LOCK'));
        expect(fgsKt, contains('Termode:SessionWakeLock'));
        expect(fgsKt, contains('FOREGROUND_SERVICE_TYPE_SPECIAL_USE'));
        expect(fgsKt, contains('ACTION_TOGGLE_WAKELOCK'));
        expect(fgsKt, contains('ACTION_STOP_AND_EXIT'));
        expect(fgsKt, contains('isIgnoringBatteryOptimizations'));

        final mainKt = File(
          'android/app/src/main/kotlin/com/termode/termode/MainActivity.kt',
        ).readAsStringSync();
        expect(mainKt, contains('"startBackgroundService"'));
        expect(mainKt, contains('"stopBackgroundService"'));
        expect(mainKt, contains('"acquireWakeLock"'));
        expect(mainKt, contains('"releaseWakeLock"'));
        expect(mainKt, contains('"backgroundServiceStatus"'));
        expect(mainKt, contains('"setKeepScreenOn"'));
        expect(mainKt, contains('"requestNotificationPermission"'));
        expect(mainKt, contains('"openBatteryOptimizationSettings"'));
        expect(mainKt, contains('FLAG_KEEP_SCREEN_ON'));
        expect(mainKt, contains('syncForegroundServiceNotification()'));
      },
    );

    test(
      'BackgroundExecutionService manages foreground service, WakeLock, keepScreenOn, and permissions',
      () async {
        final bg = BackgroundExecutionService();
        final started = await bg.startForegroundService(holdWakeLock: false);
        expect(started.serviceRunning, isTrue);
        expect(started.wakeLockHeld, isFalse);

        final acquired = await bg.acquireWakeLock();
        expect(acquired.serviceRunning, isTrue);
        expect(acquired.wakeLockHeld, isTrue);
        expect(acquired.notificationSummary, contains('WakeLock held'));

        final released = await bg.releaseWakeLock();
        expect(released.wakeLockHeld, isFalse);
        expect(released.serviceRunning, isTrue);

        final screenOnApplied = await bg.setKeepScreenOn(true);
        expect(screenOnApplied, isTrue);
        expect(bg.status.keepScreenOn, isTrue);

        final stopped = await bg.stopForegroundService();
        expect(stopped.serviceRunning, isFalse);
        expect(stopped.wakeLockHeld, isFalse);

        final report = await bg.formatStatusReport();
        expect(report, contains('Foreground Service:'));
        expect(report, contains('CPU/Wi-Fi WakeLock:'));
        expect(report, contains('Battery Optimization:'));

        expect(
          recordedCalls,
          containsAll([
            'startBackgroundService',
            'acquireWakeLock',
            'releaseWakeLock',
            'setKeepScreenOn',
            'stopBackgroundService',
            'backgroundServiceStatus',
          ]),
        );
      },
    );

    test(
      'SettingsService persists backgroundForegroundEnabled alongside keepScreenOn',
      () {
        final settings = SettingsService();
        expect(settings.backgroundForegroundEnabled, isTrue);

        settings.setBackgroundForegroundEnabled(false);
        settings.setKeepScreenOn(true);
        final json = settings.toJson();
        expect(json['backgroundForegroundEnabled'], isFalse);
        expect(json['keepScreenOn'], isTrue);

        settings.loadFromJson(null);
        expect(settings.backgroundForegroundEnabled, isTrue);
        expect(settings.keepScreenOn, isFalse);

        settings.loadFromJson(json);
        expect(settings.backgroundForegroundEnabled, isFalse);
        expect(settings.keepScreenOn, isTrue);
      },
    );

    test(
      'CommandService wakelock and bg-status commands control WakeLock & Foreground Service',
      () async {
        final cmd = CommandService(VirtualFileSystem(), 'test_session');

        final onRes = await cmd.execute('wakelock on');
        expect(onRes.isError, isFalse);
        expect(onRes.output, contains('HELD'));
        expect(BackgroundExecutionService().status.wakeLockHeld, isTrue);

        final statusRes = await cmd.execute('bg-status');
        expect(statusRes.isError, isFalse);
        expect(statusRes.output, contains('Foreground Service: ACTIVE'));
        expect(statusRes.output, contains('HELD (PARTIAL_WAKE_LOCK)'));

        final offRes = await cmd.execute('wakelock off');
        expect(offRes.isError, isFalse);
        expect(offRes.output, contains('RELEASED'));

        final fgsOffRes = await cmd.execute('wakelock fgs-off');
        expect(fgsOffRes.isError, isFalse);
        expect(fgsOffRes.output, contains('STOPPED'));
        expect(SettingsService().backgroundForegroundEnabled, isFalse);

        final fgsOnRes = await cmd.execute('wakelock fgs-on');
        expect(fgsOnRes.isError, isFalse);
        expect(fgsOnRes.output, contains('ACTIVE'));
        expect(SettingsService().backgroundForegroundEnabled, isTrue);
      },
    );

    testWidgets(
      'SettingsScreen displays Background & Power controls',
      (tester) async {
        await tester.pumpWidget(
          const MaterialApp(home: SettingsScreen()),
        );
        await tester.pumpAndSettle();

        final scrollable = find.byType(Scrollable);
        await tester.scrollUntilVisible(
          find.text('Background & Power'),
          300,
          scrollable: scrollable,
        );
        await tester.pumpAndSettle();

        expect(find.text('Background & Power'), findsOneWidget);
        expect(find.text('Foreground Service'), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('Background Notifications'),
          200,
          scrollable: scrollable,
        );
        expect(find.text('CPU & Wi-Fi WakeLock'), findsOneWidget);
        expect(find.text('Battery Optimization'), findsOneWidget);
        expect(find.text('Background Notifications'), findsOneWidget);
      },
    );

    test(
      'TermodeEngine diagnostics reports v0.95 background execution block',
      () async {
        final engine = TermodeEngine();
        final diag = await engine.diagnostics();
        expect(
          diag['engineMilestone'],
          anyOf([startsWith('v0.9'), startsWith('v1.0')]),
        );
        expect(diag['background'], isA<Map<String, dynamic>>());
        final bg = diag['background'] as Map<String, dynamic>;
        expect(bg.containsKey('serviceRunning'), isTrue);
        expect(bg.containsKey('wakeLockHeld'), isTrue);
      },
    );
  });
}
