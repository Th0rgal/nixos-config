package md.thomas.sidesystem

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.content.ContextCompat
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * Silent ongoing foreground notification while SideSystem / Local NPU is running.
 * Displays live Bonsai NPU status (phase, tok/s, battery °C) when screen is on,
 * and exposes one-tap "Pause NPU" (unloads 27B model) and "Stop" actions.
 */
class SideSystemStatusService : Service() {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private var pollJob: Job? = null

    companion object {
        private const val CHANNEL_ID = "sidesystem_status"
        private const val NOTIFICATION_ID = 4201
        private const val ACTION_PAUSE_NPU = "md.thomas.sidesystem.ACTION_PAUSE_NPU"
        private const val ACTION_STOP_ALL = "md.thomas.sidesystem.ACTION_STOP_ALL"

        @Volatile
        var isRunning: Boolean = false
            private set

        fun sync(context: Context, containerRunning: Boolean) {
            if (containerRunning && !isRunning) {
                runCatching {
                    ContextCompat.startForegroundService(
                        context.applicationContext,
                        Intent(context.applicationContext, SideSystemStatusService::class.java)
                    )
                }
            } else if (!containerRunning && isRunning) {
                runCatching {
                    context.applicationContext.stopService(
                        Intent(context.applicationContext, SideSystemStatusService::class.java)
                    )
                }
            }
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PAUSE_NPU -> {
                scope.launch {
                    runCatching {
                        ProcessBuilder(
                            "su",
                            "-c",
                            "if [ -x /data/local/linfer/bin/linfer-razr-ctl.sh ]; then sh /data/local/linfer/bin/linfer-razr-ctl.sh restart; else /data/local/tmp/bonsai-shootout/bonsai-backend-ctl.sh stop; fi"
                        ).start().waitFor()
                    }
                    updateNotification("NPU paused · model unloaded")
                }
                return START_STICKY
            }
            ACTION_STOP_ALL -> {
                scope.launch {
                    runCatching {
                        ProcessBuilder(
                            "su",
                            "-c",
                            "/data/local/tmp/bonsai-shootout/bonsai-backend-ctl.sh stop >/dev/null 2>&1 || true; /data/local/nixos/bin/sidesystem-ctl container stop"
                        ).start().waitFor()
                    }
                    SideSystemTileService.requestTileUpdate(this@SideSystemStatusService)
                    stopSelf()
                }
                return START_NOT_STICKY
            }
        }

        val initial = buildNotification("NixOS active · checking NPU…")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(NOTIFICATION_ID, initial, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            startForeground(NOTIFICATION_ID, initial)
        }

        if (pollJob == null) {
            pollJob = scope.launch {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                while (isActive) {
                    if (pm?.isInteractive != false) {
                        val line = fetchNpuSummary()
                        updateNotification(line)
                    }
                    delay(3000L)
                }
            }
        }
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        pollJob?.cancel()
        scope.cancel()
        super.onDestroy()
    }

    private fun ensureChannel() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (nm.getNotificationChannel(CHANNEL_ID) == null) {
            val ch = NotificationChannel(
                CHANNEL_ID,
                "SideSystem & Local NPU",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Ongoing status and quick controls for NixOS SideSystem and Bonsai NPU"
                setShowBadge(false)
            }
            nm.createNotificationChannel(ch)
        }
    }

    private fun updateNotification(body: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIFICATION_ID, buildNotification(body))
    }

    private fun buildNotification(body: String): Notification {
        val openIntent = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            },
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val pauseIntent = PendingIntent.getService(
            this,
            1,
            Intent(this, SideSystemStatusService::class.java).setAction(ACTION_PAUSE_NPU),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stopIntent = PendingIntent.getService(
            this,
            2,
            Intent(this, SideSystemStatusService::class.java).setAction(ACTION_STOP_ALL),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        return Notification.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_nixos_snowflake)
            .setContentTitle("SideSystem · NixOS")
            .setContentText(body)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openIntent)
            .addAction(Notification.Action.Builder(null, "Pause NPU", pauseIntent).build())
            .addAction(Notification.Action.Builder(null, "Stop", stopIntent).build())
            .build()
    }

    private fun fetchNpuSummary(): String {
        return runCatching {
            val conn = (URL("http://127.0.0.1:8090/health").openConnection() as HttpURLConnection).apply {
                connectTimeout = 800
                readTimeout = 800
                requestMethod = "GET"
            }
            try {
                if (conn.responseCode != 200) return@runCatching "Running · NPU standby"
                val obj = JSONObject(conn.inputStream.bufferedReader().readText())
                val phase = obj.optString("phase", "idle").lowercase()
                val state = obj.optString("state", "idle").lowercase()
                val tokS = obj.optDouble("tok_s", 0.0).let { if (it.isNaN()) 0.0 else it }
                val batt = if (obj.has("batt_c") && !obj.isNull("batt_c")) obj.optDouble("batt_c").toInt() else -1
                val tempStr = if (batt > 0) " · ${batt}°C" else ""
                when {
                    phase == "prefill" || phase == "prefilling" -> "Prefilling Qwen4 on NPU$tempStr"
                    phase == "decode" || phase == "decoding" || phase == "generating" || phase == "stream" ->
                        if (tokS > 0.1) "Generating · %.1f tok/s%s".format(tokS, tempStr) else "Generating on NPU$tempStr"
                    state == "loading" || state == "starting" -> "Loading Qwen4 35B on NPU$tempStr"
                    else -> "Qwen4 Tri-Engine ready · idle$tempStr"
                }
            } finally {
                conn.disconnect()
            }
        }.getOrElse { "Running · NPU standby" }
    }
}
