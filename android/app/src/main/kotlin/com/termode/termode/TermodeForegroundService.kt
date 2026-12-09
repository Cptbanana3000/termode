package com.termode.termode

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.content.ContextCompat

/**
 * Android Foreground Service that keeps active Termode PTY shells and local
 * background development servers alive when the app moves to the background,
 * with on-demand CPU/Wi-Fi wake lock control and notification actions.
 */
class TermodeForegroundService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_STOP_AND_EXIT -> {
                releaseWakeLockInternal()
                isServiceRunning = false
                isWakeLockHeld = false
                stopForegroundCompat()
                stopSelf()
                broadcastStateChanged(exitRequested = true)
                return START_NOT_STICKY
            }
            ACTION_STOP_SERVICE -> {
                releaseWakeLockInternal()
                isServiceRunning = false
                isWakeLockHeld = false
                stopForegroundCompat()
                stopSelf()
                broadcastStateChanged(exitRequested = false)
                return START_NOT_STICKY
            }
            ACTION_ACQUIRE_WAKELOCK -> {
                acquireWakeLockInternal()
            }
            ACTION_RELEASE_WAKELOCK -> {
                releaseWakeLockInternal()
            }
            ACTION_TOGGLE_WAKELOCK -> {
                if (wakeLock?.isHeld == true) {
                    releaseWakeLockInternal()
                } else {
                    acquireWakeLockInternal()
                }
            }
            else -> {
                if (intent != null && intent.hasExtra(EXTRA_PTY_COUNT)) {
                    latestPtyCount = intent.getIntExtra(EXTRA_PTY_COUNT, latestPtyCount).coerceAtLeast(0)
                }
                if (intent != null && intent.hasExtra(EXTRA_SERVER_COUNT)) {
                    latestServerCount = intent.getIntExtra(EXTRA_SERVER_COUNT, latestServerCount).coerceAtLeast(0)
                }
                if (intent != null && intent.hasExtra(EXTRA_HOLD_WAKELOCK)) {
                    val requestedWake = intent.getBooleanExtra(EXTRA_HOLD_WAKELOCK, false)
                    if (requestedWake && wakeLock?.isHeld != true) {
                        acquireWakeLockInternal()
                    } else if (!requestedWake && wakeLock?.isHeld == true) {
                        releaseWakeLockInternal()
                    }
                }
            }
        }

        val notification = buildNotification()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                NOTIFICATION_ID,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            )
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        isServiceRunning = true
        broadcastStateChanged(exitRequested = false)
        return START_STICKY
    }

    override fun onDestroy() {
        releaseWakeLockInternal()
        isServiceRunning = false
        isWakeLockHeld = false
        broadcastStateChanged(exitRequested = false)
        super.onDestroy()
    }

    private fun stopForegroundCompat() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            @Suppress("DEPRECATION")
            stopForeground(true)
        }
    }

    @Suppress("WakelockTimeout")
    private fun acquireWakeLockInternal() {
        if (wakeLock == null) {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, WAKELOCK_TAG).apply {
                setReferenceCounted(false)
            }
        }
        if (wakeLock?.isHeld != true) {
            wakeLock?.acquire()
        }

        if (wifiLock == null) {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            @Suppress("DEPRECATION")
            val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm?.createWifiLock(lockMode, WIFILOCK_TAG)?.apply {
                setReferenceCounted(false)
            }
        }
        if (wifiLock?.isHeld != true) {
            wifiLock?.acquire()
        }

        isWakeLockHeld = wakeLock?.isHeld == true
    }

    private fun releaseWakeLockInternal() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Exception) {
        }
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (_: Exception) {
        }
        isWakeLockHeld = false
    }

    private fun ensureNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val manager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val existing = manager.getNotificationChannel(CHANNEL_ID)
            if (existing == null) {
                val channel = NotificationChannel(
                    CHANNEL_ID,
                    "Termode Background Sessions",
                    NotificationManager.IMPORTANCE_LOW
                ).apply {
                    description = "Keeps active terminal shells and local dev servers alive in background"
                    setShowBadge(false)
                }
                manager.createNotificationChannel(channel)
            }
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val immutableFlag = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val contentPendingIntent = PendingIntent.getActivity(this, 0, openIntent, immutableFlag)

        val toggleWakeIntent = Intent(this, TermodeForegroundService::class.java).apply {
            action = ACTION_TOGGLE_WAKELOCK
        }
        val toggleWakePendingIntent = PendingIntent.getService(
            this,
            1,
            toggleWakeIntent,
            immutableFlag
        )

        val exitIntent = Intent(this, TermodeForegroundService::class.java).apply {
            action = ACTION_STOP_AND_EXIT
        }
        val exitPendingIntent = PendingIntent.getService(
            this,
            2,
            exitIntent,
            immutableFlag
        )

        val summary = formatContentText(latestPtyCount, latestServerCount, isWakeLockHeld)
        val wakeActionLabel = if (isWakeLockHeld) "Release WakeLock" else "Acquire WakeLock"

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setContentTitle("Termode Session Active")
            .setContentText(summary)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(contentPendingIntent)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            builder.addAction(
                Notification.Action.Builder(null, wakeActionLabel, toggleWakePendingIntent).build()
            )
            builder.addAction(
                Notification.Action.Builder(null, "Exit", exitPendingIntent).build()
            )
        } else {
            @Suppress("DEPRECATION")
            builder.addAction(0, wakeActionLabel, toggleWakePendingIntent)
            @Suppress("DEPRECATION")
            builder.addAction(0, "Exit", exitPendingIntent)
        }

        return builder.build()
    }

    private fun broadcastStateChanged(exitRequested: Boolean) {
        val action = if (exitRequested) ACTION_EXIT_REQUESTED else ACTION_STATE_CHANGED
        val intent = Intent(action).apply {
            setPackage(packageName)
            putExtra(EXTRA_SERVICE_RUNNING, isServiceRunning)
            putExtra(EXTRA_HOLD_WAKELOCK, isWakeLockHeld)
            putExtra(EXTRA_PTY_COUNT, latestPtyCount)
            putExtra(EXTRA_SERVER_COUNT, latestServerCount)
        }
        sendBroadcast(intent)
    }

    companion object {
        const val CHANNEL_ID = "termode_background_sessions"
        const val NOTIFICATION_ID = 9501
        const val WAKELOCK_TAG = "Termode:SessionWakeLock"
        const val WIFILOCK_TAG = "Termode:SessionWifiLock"

        const val ACTION_UPDATE = "com.termode.termode.action.FGS_UPDATE"
        const val ACTION_STOP_SERVICE = "com.termode.termode.action.FGS_STOP"
        const val ACTION_STOP_AND_EXIT = "com.termode.termode.action.FGS_STOP_AND_EXIT"
        const val ACTION_ACQUIRE_WAKELOCK = "com.termode.termode.action.FGS_ACQUIRE_WAKELOCK"
        const val ACTION_RELEASE_WAKELOCK = "com.termode.termode.action.FGS_RELEASE_WAKELOCK"
        const val ACTION_TOGGLE_WAKELOCK = "com.termode.termode.action.FGS_TOGGLE_WAKELOCK"

        const val ACTION_STATE_CHANGED = "com.termode.termode.event.FGS_STATE_CHANGED"
        const val ACTION_EXIT_REQUESTED = "com.termode.termode.event.FGS_EXIT_REQUESTED"

        const val EXTRA_PTY_COUNT = "pty_count"
        const val EXTRA_SERVER_COUNT = "server_count"
        const val EXTRA_HOLD_WAKELOCK = "hold_wakelock"
        const val EXTRA_SERVICE_RUNNING = "service_running"

        @Volatile
        var isServiceRunning: Boolean = false
            private set

        @Volatile
        var isWakeLockHeld: Boolean = false
            private set

        @Volatile
        var latestPtyCount: Int = 0
            private set

        @Volatile
        var latestServerCount: Int = 0
            private set

        fun formatContentText(ptyCount: Int, serverCount: Int, wakeLockHeld: Boolean): String {
            val parts = mutableListOf<String>()
            if (ptyCount > 0) {
                parts.add("$ptyCount terminal ${if (ptyCount == 1) "session" else "sessions"}")
            }
            if (serverCount > 0) {
                parts.add("$serverCount dev ${if (serverCount == 1) "server" else "servers"}")
            }
            if (parts.isEmpty()) {
                parts.add("Background runtime ready")
            }
            val base = parts.joinToString(" • ")
            return if (wakeLockHeld) "$base (WakeLock held)" else base
        }

        fun startOrUpdate(
            context: Context,
            ptyCount: Int,
            serverCount: Int,
            holdWakeLock: Boolean? = null
        ) {
            latestPtyCount = ptyCount.coerceAtLeast(0)
            latestServerCount = serverCount.coerceAtLeast(0)
            val intent = Intent(context, TermodeForegroundService::class.java).apply {
                action = ACTION_UPDATE
                putExtra(EXTRA_PTY_COUNT, latestPtyCount)
                putExtra(EXTRA_SERVER_COUNT, latestServerCount)
                if (holdWakeLock != null) {
                    putExtra(EXTRA_HOLD_WAKELOCK, holdWakeLock)
                }
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ContextCompat.startForegroundService(context, intent)
            } else {
                context.startService(intent)
            }
        }

        fun acquireWakeLock(context: Context, ptyCount: Int, serverCount: Int) {
            latestPtyCount = ptyCount.coerceAtLeast(0)
            latestServerCount = serverCount.coerceAtLeast(0)
            val intent = Intent(context, TermodeForegroundService::class.java).apply {
                action = ACTION_ACQUIRE_WAKELOCK
                putExtra(EXTRA_PTY_COUNT, latestPtyCount)
                putExtra(EXTRA_SERVER_COUNT, latestServerCount)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ContextCompat.startForegroundService(context, intent)
            } else {
                context.startService(intent)
            }
        }

        fun releaseWakeLock(context: Context) {
            if (!isServiceRunning) {
                isWakeLockHeld = false
                return
            }
            val intent = Intent(context, TermodeForegroundService::class.java).apply {
                action = ACTION_RELEASE_WAKELOCK
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                ContextCompat.startForegroundService(context, intent)
            } else {
                context.startService(intent)
            }
        }

        fun stop(context: Context) {
            if (!isServiceRunning) {
                isWakeLockHeld = false
                return
            }
            val intent = Intent(context, TermodeForegroundService::class.java).apply {
                action = ACTION_STOP_SERVICE
            }
            context.startService(intent)
        }

        fun isNotificationPermissionGranted(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) {
                return true
            }
            return ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.POST_NOTIFICATIONS
            ) == PackageManager.PERMISSION_GRANTED
        }

        fun isIgnoringBatteryOptimizations(context: Context): Boolean {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
                return true
            }
            val pm = context.getSystemService(Context.POWER_SERVICE) as PowerManager
            return pm.isIgnoringBatteryOptimizations(context.packageName)
        }
    }
}
