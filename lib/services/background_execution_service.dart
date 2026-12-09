import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Immutable snapshot of Android Foreground Service, WakeLock, and power state.
class BackgroundExecutionStatus {
  final bool supported;
  final bool serviceRunning;
  final bool wakeLockHeld;
  final int activePtyCount;
  final int activeServerCount;
  final bool notificationsGranted;
  final bool ignoringBatteryOptimizations;
  final bool keepScreenOn;
  final bool autoForegroundService;
  final String notificationSummary;

  const BackgroundExecutionStatus({
    this.supported = false,
    this.serviceRunning = false,
    this.wakeLockHeld = false,
    this.activePtyCount = 0,
    this.activeServerCount = 0,
    this.notificationsGranted = true,
    this.ignoringBatteryOptimizations = true,
    this.keepScreenOn = false,
    this.autoForegroundService = true,
    this.notificationSummary = 'Background runtime idle',
  });

  factory BackgroundExecutionStatus.fromMap(Map<dynamic, dynamic> map) {
    return BackgroundExecutionStatus(
      supported: map['supported'] == true,
      serviceRunning: map['serviceRunning'] == true,
      wakeLockHeld: map['wakeLockHeld'] == true,
      activePtyCount: (map['activePtyCount'] as num?)?.toInt() ?? 0,
      activeServerCount: (map['activeServerCount'] as num?)?.toInt() ?? 0,
      notificationsGranted: map['notificationsGranted'] as bool? ?? true,
      ignoringBatteryOptimizations:
          map['ignoringBatteryOptimizations'] as bool? ?? true,
      keepScreenOn: map['keepScreenOn'] == true,
      autoForegroundService: map['autoForegroundService'] as bool? ?? true,
      notificationSummary:
          map['notificationSummary']?.toString() ?? 'Background runtime idle',
    );
  }

  Map<String, dynamic> toJson() => {
        'supported': supported,
        'serviceRunning': serviceRunning,
        'wakeLockHeld': wakeLockHeld,
        'activePtyCount': activePtyCount,
        'activeServerCount': activeServerCount,
        'notificationsGranted': notificationsGranted,
        'ignoringBatteryOptimizations': ignoringBatteryOptimizations,
        'keepScreenOn': keepScreenOn,
        'autoForegroundService': autoForegroundService,
        'notificationSummary': notificationSummary,
      };
}

/// Manages Termode's Android Foreground Service, partial CPU/Wi-Fi WakeLock,
/// `FLAG_KEEP_SCREEN_ON`, and notification/battery settings via the native shell
/// method channel.
class BackgroundExecutionService extends ChangeNotifier {
  static final BackgroundExecutionService _instance =
      BackgroundExecutionService._internal();
  factory BackgroundExecutionService() => _instance;
  BackgroundExecutionService._internal();

  static const MethodChannel _channel = MethodChannel('com.termode/native_shell');

  /// Optional test hook to override channel availability checks in unit tests.
  bool? isSupportedOverrideForTesting;

  BackgroundExecutionStatus _status = const BackgroundExecutionStatus();
  BackgroundExecutionStatus get status => _status;

  bool get _isAndroidSupported =>
      isSupportedOverrideForTesting ?? Platform.isAndroid;

  /// Updates the cached snapshot directly from a Kotlin broadcast event.
  void applyPlatformStatusUpdate(Map<dynamic, dynamic> map) {
    _status = BackgroundExecutionStatus.fromMap(map);
    notifyListeners();
  }

  /// Queries live service, WakeLock, and battery status from Android.
  Future<BackgroundExecutionStatus> refreshStatus() async {
    if (!_isAndroidSupported) {
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('backgroundServiceStatus');
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error querying background service status: $e');
    }
    return _status;
  }

  /// Starts or updates the Android Foreground Service notification with live
  /// active PTY and dev server counts.
  Future<BackgroundExecutionStatus> startForegroundService({
    int? ptyCount,
    int? serverCount,
    bool? holdWakeLock,
  }) async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: true,
        wakeLockHeld: holdWakeLock ?? _status.wakeLockHeld,
        activePtyCount: ptyCount ?? _status.activePtyCount,
        activeServerCount: serverCount ?? _status.activeServerCount,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('startBackgroundService', {
        'ptyCount': ?ptyCount,
        'serverCount': ?serverCount,
        'holdWakeLock': ?holdWakeLock,
      });
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error starting foreground service: $e');
    }
    return _status;
  }

  /// Stops the Android Foreground Service and releases any held WakeLock.
  Future<BackgroundExecutionStatus> stopForegroundService() async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: false,
        wakeLockHeld: false,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('stopBackgroundService');
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error stopping foreground service: $e');
    }
    return _status;
  }

  /// Syncs notification counts with running PTY and server totals.
  Future<BackgroundExecutionStatus> syncWithCounts({
    required int ptyCount,
    required int serverCount,
    bool autoStopWhenIdle = false,
  }) async {
    if (!_isAndroidSupported) {
      final shouldRun = _status.serviceRunning ||
          (_status.autoForegroundService && (ptyCount > 0 || serverCount > 0));
      final running = autoStopWhenIdle &&
              ptyCount == 0 &&
              serverCount == 0 &&
              !_status.wakeLockHeld
          ? false
          : shouldRun;
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: running,
        wakeLockHeld: _status.wakeLockHeld,
        activePtyCount: ptyCount,
        activeServerCount: serverCount,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>(
        'updateBackgroundServiceStatus',
        {
          'ptyCount': ptyCount,
          'serverCount': serverCount,
          'autoStop': autoStopWhenIdle,
        },
      );
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error syncing foreground service counts: $e');
    }
    return _status;
  }

  /// Acquires `PARTIAL_WAKE_LOCK` + Wi-Fi lock and promotes the foreground service.
  Future<BackgroundExecutionStatus> acquireWakeLock({
    int? ptyCount,
    int? serverCount,
  }) async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: true,
        wakeLockHeld: true,
        activePtyCount: ptyCount ?? _status.activePtyCount,
        activeServerCount: serverCount ?? _status.activeServerCount,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('acquireWakeLock', {
        'ptyCount': ?ptyCount,
        'serverCount': ?serverCount,
      });
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error acquiring WakeLock: $e');
    }
    return _status;
  }

  /// Releases the held CPU/Wi-Fi WakeLock while leaving active PTYs untouched.
  Future<BackgroundExecutionStatus> releaseWakeLock() async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: _status.serviceRunning,
        wakeLockHeld: false,
        activePtyCount: _status.activePtyCount,
        activeServerCount: _status.activeServerCount,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>('releaseWakeLock');
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error releasing WakeLock: $e');
    }
    return _status;
  }

  /// Enables or disables automatic foreground service lifecycle management.
  Future<BackgroundExecutionStatus> setAutoForegroundService(bool enabled) async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: enabled ? _status.serviceRunning : false,
        wakeLockHeld: _status.wakeLockHeld,
        activePtyCount: _status.activePtyCount,
        activeServerCount: _status.activeServerCount,
        keepScreenOn: _status.keepScreenOn,
        autoForegroundService: enabled,
      );
      notifyListeners();
      return _status;
    }
    try {
      final res = await _channel.invokeMethod<dynamic>(
        'setAutoForegroundService',
        {'enabled': enabled},
      );
      if (res is Map) {
        _status = BackgroundExecutionStatus.fromMap(res);
        notifyListeners();
      }
    } catch (e) {
      debugPrint('Error setting auto foreground service: $e');
    }
    return _status;
  }

  /// Applies `WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON` on Android.
  Future<bool> setKeepScreenOn(bool enabled) async {
    if (!_isAndroidSupported) {
      _status = BackgroundExecutionStatus(
        supported: false,
        serviceRunning: _status.serviceRunning,
        wakeLockHeld: _status.wakeLockHeld,
        activePtyCount: _status.activePtyCount,
        activeServerCount: _status.activeServerCount,
        keepScreenOn: enabled,
        autoForegroundService: _status.autoForegroundService,
      );
      notifyListeners();
      return enabled;
    }
    try {
      final applied = await _channel.invokeMethod<bool>(
        'setKeepScreenOn',
        {'enabled': enabled},
      );
      await refreshStatus();
      return applied ?? enabled;
    } catch (e) {
      debugPrint('Error setting keepScreenOn: $e');
      return false;
    }
  }

  /// Requests `POST_NOTIFICATIONS` runtime permission on Android 13+.
  Future<bool> requestNotificationPermission() async {
    if (!_isAndroidSupported) {
      return true;
    }
    try {
      final granted =
          await _channel.invokeMethod<bool>('requestNotificationPermission');
      await refreshStatus();
      return granted ?? false;
    } catch (e) {
      debugPrint('Error requesting notification permission: $e');
      return false;
    }
  }

  /// Opens Android's Battery Optimization settings screen for Termode.
  Future<bool> openBatteryOptimizationSettings() async {
    if (!_isAndroidSupported) {
      return false;
    }
    try {
      final opened =
          await _channel.invokeMethod<bool>('openBatteryOptimizationSettings');
      return opened ?? false;
    } catch (e) {
      debugPrint('Error opening battery optimization settings: $e');
      return false;
    }
  }

  /// Human-readable status summary used by `wakelock status` / `bg-status`.
  Future<String> formatStatusReport() async {
    final s = await refreshStatus();
    return '=== Background Execution & Foreground Service ===\n'
        'Foreground Service: ${s.serviceRunning ? "ACTIVE" : "IDLE"}\n'
        'Auto Foreground Service: ${s.autoForegroundService ? "ON" : "OFF"}\n'
        'CPU/Wi-Fi WakeLock: ${s.wakeLockHeld ? "HELD (PARTIAL_WAKE_LOCK)" : "RELEASED"}\n'
        'Active PTY Sessions: ${s.activePtyCount}\n'
        'Active Dev Servers: ${s.activeServerCount}\n'
        'Notifications Permission: ${s.notificationsGranted ? "GRANTED" : "NOT GRANTED"}\n'
        'Battery Optimization: ${s.ignoringBatteryOptimizations ? "UNRESTRICTED" : "OPTIMIZED (may sleep in background)"}\n'
        'Keep Screen On: ${s.keepScreenOn ? "ON" : "OFF"}\n'
        'Notification Summary: ${s.notificationSummary}';
  }
}
