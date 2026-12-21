import glob
import os
import re

APP = 'app/android/app'
MAIN = APP + '/src/main'

# ---------------------------------------------------------------- manifest
m = MAIN + '/AndroidManifest.xml'
s = open(m).read()

# lock-screen flags are now set from code, only while an alarm is ringing
s = s.replace(' android:showWhenLocked="true" android:turnScreenOn="true"', '')

perms = '''
    <uses-permission android:name="android.permission.SYSTEM_ALERT_WINDOW"/>
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE"/>
    <uses-permission android:name="android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"/>
    <uses-permission android:name="android.permission.REQUEST_IGNORE_BATTERY_OPTIMIZATIONS"/>
'''
s = s.replace('<application', perms + '\n<application', 1)

extra = '''
    <service android:name=".AlarmService" android:exported="false"
        android:foregroundServiceType="mediaPlayback"/>
    <receiver android:name=".AlarmReceiver" android:exported="false"/>
    <receiver android:name=".BootReceiver" android:exported="false">
        <intent-filter>
            <action android:name="android.intent.action.BOOT_COMPLETED"/>
            <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
            <action android:name="android.intent.action.QUICKBOOT_POWERON"/>
            <action android:name="android.intent.action.TIME_SET"/>
            <action android:name="android.intent.action.TIMEZONE_CHANGED"/>
        </intent-filter>
    </receiver>
'''
s = s.replace('</application>', extra + '\n</application>', 1)
open(m, 'w').write(s)

# -------------------------------------------------------------- kotlin files
kt = glob.glob(MAIN + '/kotlin/**/MainActivity.kt', recursive=True)[0]
pkg = re.search(r'package\s+([\w.]+)', open(kt).read()).group(1)
kdir = os.path.dirname(kt)


def write_kt(name, text):
    open(kdir + '/' + name, 'w').write(text.replace('__PKG__', pkg))


write_kt('AlarmCore.kt', '''package __PKG__

import android.app.AlarmManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.media.RingtoneManager
import android.net.Uri
import android.os.Handler
import android.os.Looper
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.util.Calendar

// Shared helpers: scheduling, sound lookup, pending actions.
object AlarmCore {
    private const val PREFS = "alarm_store"
    private const val ACTIONS = "alarm_actions"

    @Volatile var listener: (() -> Unit)? = null
    private var preview: MediaPlayer? = null
    private val handler = Handler(Looper.getMainLooper())

    private fun firePi(ctx: Context, id: Int, o: JSONObject?): PendingIntent {
        val i = Intent(ctx, AlarmReceiver::class.java).setAction("REMINDERY_FIRE")
        if (o != null) i.putExtra("json", o.toString())
        return PendingIntent.getBroadcast(
            ctx, id, i, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    // o = {id (alarm slot), rid (reminder id), time (ms), title, note, sound, repeat}
    fun schedule(ctx: Context, o: JSONObject) {
        val id = o.getInt("id")
        val at = o.getLong("time")
        ctx.getSharedPreferences(PREFS, 0).edit().putString("a" + id, o.toString()).commit()
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        val show = PendingIntent.getActivity(
            ctx, id, Intent(ctx, MainActivity::class.java),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        am.setAlarmClock(AlarmManager.AlarmClockInfo(at, show), firePi(ctx, id, o))
    }

    fun forget(ctx: Context, id: Int) {
        ctx.getSharedPreferences(PREFS, 0).edit().remove("a" + id).commit()
    }

    fun cancel(ctx: Context, id: Int) {
        forget(ctx, id)
        val am = ctx.getSystemService(Context.ALARM_SERVICE) as AlarmManager
        am.cancel(firePi(ctx, id, null))
    }

    fun snooze(ctx: Context, rid: Int, title: String, note: String, sound: String, mins: Int) {
        val o = JSONObject()
        o.put("id", rid + 900000)
        o.put("rid", rid)
        o.put("time", System.currentTimeMillis() + mins * 60000L)
        o.put("title", title)
        o.put("note", note)
        o.put("sound", sound)
        o.put("repeat", "none")
        schedule(ctx, o)
    }

    // next time (>= now) for a repeating alarm
    fun nextTime(base: Long, repeat: String): Long {
        if (repeat == "none") return base
        val now = System.currentTimeMillis()
        val c = Calendar.getInstance()
        c.timeInMillis = base
        var k = 0
        while (c.timeInMillis <= now) {
            k++
            c.timeInMillis = base
            when (repeat) {
                "daily" -> c.add(Calendar.DAY_OF_MONTH, k)
                "weekly" -> c.add(Calendar.DAY_OF_MONTH, 7 * k)
                "monthly" -> c.add(Calendar.MONTH, k)
                else -> return base
            }
        }
        return c.timeInMillis
    }

    // after reboot / time change: put every saved alarm back
    fun restoreAll(ctx: Context) {
        val p = ctx.getSharedPreferences(PREFS, 0)
        for ((key, v) in p.all) {
            if (!key.startsWith("a") || v !is String) continue
            try {
                val o = JSONObject(v)
                val t = nextTime(o.getLong("time"), o.optString("repeat", "none"))
                if (t > System.currentTimeMillis()) {
                    o.put("time", t)
                    schedule(ctx, o)
                } else {
                    p.edit().remove(key).commit()
                }
            } catch (e: Exception) {
            }
        }
    }

    // Safety net: if the reminder was marked done / deleted (e.g. from the widget), do not ring.
    fun stillWanted(ctx: Context, rid: Int): Boolean {
        try {
            val s = ctx.getSharedPreferences("FlutterSharedPreferences", 0)
                .getString("flutter.reminders", null) ?: return true
            val arr = JSONArray(s)
            for (i in 0 until arr.length()) {
                val o = arr.getJSONObject(i)
                if (o.getInt("id") == rid) return !o.optBoolean("done", false)
            }
            return false
        } catch (e: Exception) {
            return true
        }
    }

    // ---- actions pressed on the notification while the app is closed
    fun addAction(ctx: Context, a: String) {
        val p = ctx.getSharedPreferences(ACTIONS, 0)
        val arr = JSONArray(p.getString("list", "[]"))
        arr.put(a)
        p.edit().putString("list", arr.toString()).commit()
        listener?.invoke()
    }

    fun takeActions(ctx: Context): List<String> {
        val p = ctx.getSharedPreferences(ACTIONS, 0)
        val arr = JSONArray(p.getString("list", "[]"))
        p.edit().remove("list").commit()
        val out = ArrayList<String>()
        for (i in 0 until arr.length()) out.add(arr.getString(i))
        return out
    }

    // ---- sounds
    fun defaultUri(): Uri =
        RingtoneManager.getDefaultUri(RingtoneManager.TYPE_ALARM)
            ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)

    // "default" | "beep".."pulse" (our raw files) | "sys:<uri>" (phone ringtone) | "file:<path>" (user file)
    fun soundUri(ctx: Context, s: String): Uri {
        if (s.startsWith("sys:")) return Uri.parse(s.substring(4))
        if (s.startsWith("file:")) return Uri.fromFile(File(s.substring(5)))
        if (s.isEmpty() || s == "default") return defaultUri()
        val res = ctx.resources.getIdentifier("tone_" + s, "raw", ctx.packageName)
        return if (res != 0) Uri.parse("android.resource://" + ctx.packageName + "/" + res)
        else defaultUri()
    }

    fun player(ctx: Context, uri: Uri, loop: Boolean): MediaPlayer {
        val mp = MediaPlayer()
        try {
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_ALARM)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )
            mp.setDataSource(ctx, uri)
            mp.isLooping = loop
            mp.prepare()
            mp.start()
        } catch (e: Exception) {
            mp.release()
            throw e
        }
        return mp
    }

    fun preview(ctx: Context, s: String) {
        stopPreview()
        try {
            preview = try {
                player(ctx, soundUri(ctx, s), true)
            } catch (e: Exception) {
                player(ctx, defaultUri(), true)
            }
            handler.postDelayed({ stopPreview() }, 5000)
        } catch (e: Exception) {
        }
    }

    fun stopPreview() {
        handler.removeCallbacksAndMessages(null)
        try { preview?.stop() } catch (e: Exception) {}
        try { preview?.release() } catch (e: Exception) {}
        preview = null
    }
}
''')

write_kt('AlarmReceiver.kt', '''package __PKG__

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat
import org.json.JSONObject

// Fires when AlarmManager says "it is time".
class AlarmReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        val s = intent.getStringExtra("json") ?: return
        val o = try { JSONObject(s) } catch (e: Exception) { return }
        val slot = o.getInt("id")
        val rid = o.optInt("rid", slot)
        val rep = o.optString("repeat", "none")

        if (rep != "none") {
            // schedule the next occurrence right away
            val next = JSONObject(s)
            next.put("time", AlarmCore.nextTime(o.getLong("time"), rep))
            AlarmCore.schedule(ctx, next)
        } else {
            AlarmCore.forget(ctx, slot)
        }

        if (!AlarmCore.stillWanted(ctx, rid)) return

        val si = Intent(ctx, AlarmService::class.java)
            .setAction("RING")
            .putExtra("rid", rid)
            .putExtra("title", o.optString("title", "Reminder"))
            .putExtra("note", o.optString("note", ""))
            .putExtra("sound", o.optString("sound", "default"))
        ContextCompat.startForegroundService(ctx, si)
    }
}
''')

write_kt('BootReceiver.kt', '''package __PKG__

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

class BootReceiver : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        AlarmCore.restoreAll(ctx)
    }
}
''')

write_kt('AlarmService.kt', '''package __PKG__

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaPlayer
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.NotificationCompat

// Plays the alarm sound in a loop until the user stops it (swipe up / Done / Snooze).
class AlarmService : Service() {
    companion object {
        @Volatile var ringingId = -1
        @Volatile var ringTitle = ""
        @Volatile var ringNote = ""
        @Volatile var ringSound = "default"
        private const val CH = "alarm_ring_v1"
        private const val NID = 7001

        fun stop(ctx: Context) {
            ctx.stopService(Intent(ctx, AlarmService::class.java))
        }

        fun current(): Map<String, Any>? {
            if (ringingId == -1) return null
            return mapOf(
                "rid" to ringingId,
                "title" to ringTitle,
                "sound" to ringSound,
                "bg" to !MainActivity.resumed
            )
        }
    }

    private var player: MediaPlayer? = null
    private var vib: Vibrator? = null
    private var wl: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            "DONE" -> {
                val id = ringingId
                ringingId = -1
                if (id != -1) AlarmCore.addAction(this, "done:" + id + ":" + System.currentTimeMillis())
                stopSelf()
                return START_NOT_STICKY
            }
            "SNOOZE" -> {
                val id = ringingId
                ringingId = -1
                if (id != -1) AlarmCore.snooze(this, id, ringTitle, ringNote, ringSound, 10)
                stopSelf()
                return START_NOT_STICKY
            }
        }
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        ringingId = intent.getIntExtra("rid", -1)
        ringTitle = intent.getStringExtra("title") ?: "Reminder"
        ringNote = intent.getStringExtra("note") ?: ""
        ringSound = intent.getStringExtra("sound") ?: "default"

        val n = buildNotification()
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NID, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NID, n)
        }
        startRing()
        AlarmCore.listener?.invoke()
        // Works from the background when "Display over other apps" is allowed.
        try { startActivity(openIntent()) } catch (e: Exception) {}
        return START_NOT_STICKY
    }

    private fun openIntent(): Intent =
        Intent(this, MainActivity::class.java)
            .addFlags(
                Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
            )
            .putExtra("ring", true)

    private fun buildNotification(): Notification {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        if (Build.VERSION.SDK_INT >= 26 && nm.getNotificationChannel(CH) == null) {
            val ch = NotificationChannel(CH, "Alarm ringing", NotificationManager.IMPORTANCE_HIGH)
            ch.setSound(null, null)
            ch.enableVibration(false)
            ch.lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            nm.createNotificationChannel(ch)
        }
        val flags = PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        val openPi = PendingIntent.getActivity(this, 1, openIntent(), flags)
        val donePi = PendingIntent.getService(
            this, 2, Intent(this, AlarmService::class.java).setAction("DONE"), flags
        )
        val snoozePi = PendingIntent.getService(
            this, 3, Intent(this, AlarmService::class.java).setAction("SNOOZE"), flags
        )
        return NotificationCompat.Builder(this, CH)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(ringTitle)
            .setContentText(if (ringNote.isEmpty()) "Reminder" else ringNote)
            .setCategory(NotificationCompat.CATEGORY_ALARM)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(false)
            .setContentIntent(openPi)
            .setFullScreenIntent(openPi, true)
            .addAction(0, "Snooze 10 min", snoozePi)
            .addAction(0, "Done", donePi)
            .build()
    }

    private fun startRing() {
        stopRing()
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wl = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "remindery:ring")
            wl?.acquire(30 * 60 * 1000L)
        } catch (e: Exception) {
        }
        player = try {
            AlarmCore.player(this, AlarmCore.soundUri(this, ringSound), true)
        } catch (e: Exception) {
            try { AlarmCore.player(this, AlarmCore.defaultUri(), true) } catch (e2: Exception) { null }
        }
        startVibrate()
    }

    private fun startVibrate() {
        try {
            val v: Vibrator = if (Build.VERSION.SDK_INT >= 31) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            vib = v
            val pattern = longArrayOf(0, 800, 700)
            if (Build.VERSION.SDK_INT >= 26) {
                v.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                v.vibrate(pattern, 0)
            }
        } catch (e: Exception) {
        }
    }

    private fun stopRing() {
        try { player?.stop() } catch (e: Exception) {}
        try { player?.release() } catch (e: Exception) {}
        player = null
        try { vib?.cancel() } catch (e: Exception) {}
        vib = null
        try { if (wl?.isHeld == true) wl?.release() } catch (e: Exception) {}
        wl = null
    }

    override fun onDestroy() {
        stopRing()
        ringingId = -1
        AlarmCore.listener?.invoke()
        super.onDestroy()
    }
}
''')

write_kt('MainActivity.kt', '''package __PKG__

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.media.RingtoneManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.PowerManager
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.PrintWriter
import java.io.StringWriter

class MainActivity : FlutterActivity() {
    companion object {
        @Volatile var resumed = false
        var channel: MethodChannel? = null
    }

    private var pickResult: MethodChannel.Result? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        val ctx = applicationContext
        val old = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { thread, e ->
            try {
                val sw = StringWriter()
                e.printStackTrace(PrintWriter(sw))
                val i = Intent(ctx, CrashActivity::class.java)
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                i.putExtra("trace", sw.toString())
                ctx.startActivity(i)
                Thread.sleep(1500)
            } catch (x: Throwable) {
            }
            old?.uncaughtException(thread, e)
        }
        super.onCreate(savedInstanceState)
        applyLockFlags()
    }

    // Show over the lock screen and wake the display ONLY while an alarm is ringing.
    private fun applyLockFlags() {
        val ringing = AlarmService.ringingId != -1
        if (Build.VERSION.SDK_INT >= 27) {
            setShowWhenLocked(ringing)
            setTurnScreenOn(ringing)
        }
    }

    override fun onResume() {
        super.onResume()
        resumed = true
        applyLockFlags()
    }

    override fun onPause() {
        resumed = false
        super.onPause()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        applyLockFlags()
        val c = AlarmService.current()
        if (c != null) channel?.invokeMethod("ring", c)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        AlarmCore.listener = null
        channel = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode == 4711) {
            val r = pickResult
            pickResult = null
            var out: Map<String, String>? = null
            if (resultCode == RESULT_OK && data != null) {
                val uri = data.getParcelableExtra<Uri>(RingtoneManager.EXTRA_RINGTONE_PICKED_URI)
                if (uri != null) {
                    val title = try {
                        RingtoneManager.getRingtone(this, uri).getTitle(this)
                    } catch (e: Exception) {
                        "Ringtone"
                    }
                    out = mapOf("uri" to uri.toString(), "name" to title)
                }
            }
            r?.success(out)
            return
        }
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "remindery/alarm")
        channel = ch
        AlarmCore.listener = { runOnUiThread { ch.invokeMethod("poll", null) } }

        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "schedule" -> {
                    val o = JSONObject()
                    o.put("id", call.argument<Int>("id")!!)
                    o.put("rid", call.argument<Int>("rid")!!)
                    o.put("time", call.argument<Number>("time")!!.toLong())
                    o.put("title", call.argument<String>("title") ?: "")
                    o.put("note", call.argument<String>("note") ?: "")
                    o.put("sound", call.argument<String>("sound") ?: "default")
                    o.put("repeat", call.argument<String>("repeat") ?: "none")
                    AlarmCore.schedule(this, o)
                    result.success(null)
                }
                "cancel" -> {
                    AlarmCore.cancel(this, call.argument<Int>("id")!!)
                    result.success(null)
                }
                "stop" -> {
                    // only stop if this reminder is the one ringing
                    if (AlarmService.ringingId == call.argument<Int>("rid")) AlarmService.stop(this)
                    result.success(null)
                }
                "snooze" -> {
                    val rid = call.argument<Int>("rid")!!
                    AlarmCore.snooze(
                        this, rid,
                        call.argument<String>("title") ?: "",
                        call.argument<String>("note") ?: "",
                        call.argument<String>("sound") ?: "default",
                        call.argument<Int>("mins") ?: 10
                    )
                    if (AlarmService.ringingId == rid) AlarmService.stop(this)
                    result.success(null)
                }
                "ringingNow" -> result.success(AlarmService.current())
                "takeActions" -> result.success(AlarmCore.takeActions(this))
                "preview" -> {
                    AlarmCore.preview(this, call.argument<String>("sound") ?: "default")
                    result.success(null)
                }
                "stopPreview" -> {
                    AlarmCore.stopPreview()
                    result.success(null)
                }
                "pickRingtone" -> {
                    val i = Intent(RingtoneManager.ACTION_RINGTONE_PICKER)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_TYPE, RingtoneManager.TYPE_ALL)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_DEFAULT, true)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_SHOW_SILENT, false)
                    i.putExtra(RingtoneManager.EXTRA_RINGTONE_TITLE, "Choose alarm sound")
                    val cur = call.argument<String>("current")
                    if (cur != null) {
                        i.putExtra(RingtoneManager.EXTRA_RINGTONE_EXISTING_URI, Uri.parse(cur))
                    }
                    pickResult = result
                    startActivityForResult(i, 4711)
                }
                "perms" -> {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                    val fs = if (Build.VERSION.SDK_INT >= 34) nm.canUseFullScreenIntent() else true
                    result.success(
                        mapOf(
                            "overlay" to Settings.canDrawOverlays(this),
                            "fullScreen" to fs,
                            "battery" to pm.isIgnoringBatteryOptimizations(packageName)
                        )
                    )
                }
                "open" -> {
                    val pkg = Uri.parse("package:" + packageName)
                    var i: Intent? = null
                    when (call.argument<String>("what")) {
                        "overlay" -> i = Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, pkg)
                        "battery" -> i = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS, pkg)
                        "fullScreen" -> {
                            if (Build.VERSION.SDK_INT >= 34) {
                                i = Intent(Settings.ACTION_MANAGE_APP_USE_FULL_SCREEN_INTENT, pkg)
                            }
                        }
                    }
                    if (i != null) {
                        try {
                            startActivity(i)
                        } catch (e: Exception) {
                            startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, pkg))
                        }
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }
}
''')

print('alarm engine patched OK, package =', pkg)
