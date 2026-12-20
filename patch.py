import glob
import math
import os
import re
import struct
import wave

APP = 'app/android/app'
MAIN = APP + '/src/main'

# ---------------------------------------------------------------- manifest
m = MAIN + '/AndroidManifest.xml'
s = open(m).read()

perms = '''
    <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/>
    <uses-permission android:name="android.permission.SCHEDULE_EXACT_ALARM"/>
    <uses-permission android:name="android.permission.USE_EXACT_ALARM"/>
    <uses-permission android:name="android.permission.USE_FULL_SCREEN_INTENT"/>
    <uses-permission android:name="android.permission.RECEIVE_BOOT_COMPLETED"/>
    <uses-permission android:name="android.permission.VIBRATE"/>
    <uses-permission android:name="android.permission.WAKE_LOCK"/>
    <uses-permission android:name="android.permission.RECORD_AUDIO"/>
    <uses-permission android:name="android.permission.INTERNET"/>
'''
s = s.replace('<application', perms + '\n<application', 1)

recv = '''
    <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationReceiver"/>
    <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ActionBroadcastReceiver"/>
    <receiver android:exported="false" android:name="com.dexterous.flutterlocalnotifications.ScheduledNotificationBootReceiver">
        <intent-filter>
            <action android:name="android.intent.action.BOOT_COMPLETED"/>
            <action android:name="android.intent.action.MY_PACKAGE_REPLACED"/>
            <action android:name="android.intent.action.QUICKBOOT_POWERON"/>
            <action android:name="com.htc.intent.action.QUICKBOOT_POWERON"/>
        </intent-filter>
    </receiver>
    <activity android:name=".CrashActivity" android:process=":crash" android:exported="false"
        android:theme="@android:style/Theme.DeviceDefault.Light"/>
    <receiver android:name=".ReminderWidget" android:exported="true">
        <intent-filter>
            <action android:name="android.appwidget.action.APPWIDGET_UPDATE"/>
        </intent-filter>
        <meta-data android:name="android.appwidget.provider" android:resource="@xml/reminder_widget_info"/>
    </receiver>
'''
s = s.replace('</application>', recv + '\n</application>', 1)

q = '<intent><action android:name="android.speech.RecognitionService"/></intent>'
if '<queries>' in s:
    s = s.replace('<queries>', '<queries>' + q, 1)
else:
    s = s.replace('</manifest>', '<queries>' + q + '</queries>\n</manifest>', 1)

s = s.replace('android:name=".MainActivity"',
              'android:name=".MainActivity" android:showWhenLocked="true" android:turnScreenOn="true"', 1)
open(m, 'w').write(s)

# ------------------------------------------------------------------ gradle
g = glob.glob(APP + '/build.gradle*')[0]
s = open(g).read()
if g.endswith('.kts'):
    s = s.replace('compileOptions {', 'compileOptions {\n        isCoreLibraryDesugaringEnabled = true', 1)
    s += '\ndependencies {\n    coreLibraryDesugaring("com.android.tools:desugar_jdk_libs:2.1.4")\n}\n'
else:
    s = s.replace('compileOptions {', 'compileOptions {\n        coreLibraryDesugaringEnabled true', 1)
    s += '\ndependencies {\n    coreLibraryDesugaring "com.android.tools:desugar_jdk_libs:2.1.4"\n}\n'
if g.endswith('.kts'):
    s, n = re.subn(r'(buildTypes\s*\{\s*release\s*\{)',
                   r'\1\n            isMinifyEnabled = false\n            isShrinkResources = false', s, count=1)
else:
    s, n = re.subn(r'(buildTypes\s*\{\s*release\s*\{)',
                   r'\1\n            minifyEnabled false\n            shrinkResources false', s, count=1)
print('minify disabled:', n == 1)
open(g, 'w').write(s)

# ------------------------------------------------------------ alarm sounds
raw = MAIN + '/res/raw'
os.makedirs(raw, exist_ok=True)
SR = 22050


def tone(name, notes):
    frames = bytearray()
    for f, dur in notes:
        n = int(SR * dur)
        for i in range(n):
            if f == 0:
                v = 0
            else:
                env = min(1.0, i / (SR * 0.01), (n - i) / (SR * 0.02))
                v = int(20000 * env * math.sin(2 * math.pi * f * i / SR))
            frames += struct.pack('<h', v)
    w = wave.open('%s/%s.wav' % (raw, name), 'wb')
    w.setnchannels(1)
    w.setsampwidth(2)
    w.setframerate(SR)
    w.writeframes(bytes(frames))
    w.close()


tone('tone_beep', [(880, 0.2), (0, 0.15)] * 3 + [(0, 0.9)])
tone('tone_chime', [(660, 0.35), (880, 0.35), (1100, 0.55), (0, 0.9)])
tone('tone_rise', [(400 + i * 70, 0.12) for i in range(10)] + [(0, 0.9)])
tone('tone_pulse', [(700, 0.45), (0, 0.45)])

# ------------------------------------------------------------------ widget
kt = glob.glob(MAIN + '/kotlin/**/MainActivity.kt', recursive=True)[0]
pkg = re.search(r'package\s+([\w.]+)', open(kt).read()).group(1)
kdir = os.path.dirname(kt)

open(kdir + '/ReminderWidget.kt', 'w').write('''package %s

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

class ReminderWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { id ->
            val views = RemoteViews(context.packageName, R.layout.reminder_widget).apply {
                setTextViewText(R.id.w_text, widgetData.getString("w_text", "Open the app") ?: "Open the app")
                setOnClickPendingIntent(R.id.w_root, HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java))
            }
            appWidgetManager.updateAppWidget(id, views)
        }
    }
}
''' % pkg)

open(kt, 'w').write('''package %s

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import java.io.PrintWriter
import java.io.StringWriter

class MainActivity : FlutterActivity() {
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
    }
}
''' % pkg)

open(kdir + '/CrashActivity.kt', 'w').write('''package %s

import android.app.Activity
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.graphics.Typeface
import android.os.Bundle
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

class CrashActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val full = intent.getStringExtra("trace") ?: "No details"
        val trace = if (full.length > 5000) full.take(1500) + "\\n...\\n" + full.takeLast(3500) else full
        val root = LinearLayout(this)
        root.orientation = LinearLayout.VERTICAL
        root.setPadding(32, 64, 32, 32)
        val title = TextView(this)
        title.text = "App crashed. Screenshot this and send it to Claude"
        title.textSize = 18f
        title.setTypeface(null, Typeface.BOLD)
        root.addView(title)
        val btn = Button(this)
        btn.text = "Copy"
        btn.setOnClickListener {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
            cm.setPrimaryClip(ClipData.newPlainText("crash", full))
        }
        root.addView(btn)
        val sv = ScrollView(this)
        val tv = TextView(this)
        tv.text = trace
        tv.textSize = 11f
        tv.setTextIsSelectable(true)
        sv.addView(tv)
        root.addView(sv)
        setContentView(root)
    }
}
''' % pkg)

os.makedirs(MAIN + '/res/layout', exist_ok=True)
os.makedirs(MAIN + '/res/xml', exist_ok=True)
os.makedirs(MAIN + '/res/drawable', exist_ok=True)

open(MAIN + '/res/layout/reminder_widget.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/w_root"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:orientation="vertical"
    android:padding="14dp"
    android:background="@drawable/widget_bg">
    <TextView
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:text="NEXT UP"
        android:textColor="#E0E7FF"
        android:textSize="12sp"
        android:textStyle="bold"/>
    <TextView
        android:id="@+id/w_text"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="6dp"
        android:textColor="#FFFFFF"
        android:textSize="15sp"
        android:lineSpacingExtra="4dp"/>
</LinearLayout>
''')

open(MAIN + '/res/drawable/widget_bg.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#4F46E5"/>
    <corners android:radius="22dp"/>
</shape>
''')

open(MAIN + '/res/xml/reminder_widget_info.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:minWidth="250dp"
    android:minHeight="110dp"
    android:updatePeriodMillis="1800000"
    android:initialLayout="@layout/reminder_widget"
    android:resizeMode="horizontal|vertical"
    android:widgetCategory="home_screen"/>
''')

print('patched OK, package =', pkg)
