import glob
import math
import os
import re
import struct
import wave

APP = 'app/android/app'
MAIN = APP + '/src/main'

# ------------------------------------------- plugins compiled with an old SDK
# Some plugins (e.g. file_picker) pin compileSdk 34 but need 36 now. Raise them.
import json
import shutil
import subprocess

if shutil.which('flutter') and os.path.exists('app/pubspec.yaml'):
    subprocess.run(['flutter', 'pub', 'get'], cwd='app', check=True)
    deps = json.load(open('app/.flutter-plugins-dependencies'))
    for pl in deps.get('plugins', {}).get('android', []):
        for gname in ('build.gradle', 'build.gradle.kts'):
            gp = os.path.join(pl['path'], 'android', gname)
            if not os.path.exists(gp):
                continue
            txt = open(gp).read()
            new = re.sub(r'(compileSdk(?:Version)?\s*=?\s*)(\d+)',
                         lambda mm: mm.group(1) + '36' if int(mm.group(2)) < 36 else mm.group(0), txt)
            if new != txt:
                open(gp, 'w').write(new)
                print('raised compileSdk to 36 for', pl['name'])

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
    <activity android:name=".CrashActivity" android:process=":crash" android:exported="false"
        android:theme="@android:style/Theme.DeviceDefault.Light"/>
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
    <receiver android:name=".ReminderWidget" android:exported="true">
        <intent-filter>
            <action android:name="android.appwidget.action.APPWIDGET_UPDATE"/>
        </intent-filter>
        <meta-data android:name="android.appwidget.provider" android:resource="@xml/reminder_widget_info"/>
    </receiver>
    <receiver android:name="es.antonborri.home_widget.HomeWidgetBackgroundReceiver" android:exported="true">
        <intent-filter>
            <action android:name="es.antonborri.home_widget.action.BACKGROUND"/>
        </intent-filter>
    </receiver>
    <service android:name="es.antonborri.home_widget.HomeWidgetBackgroundService"
        android:permission="android.permission.BIND_JOB_SERVICE" android:exported="true"/>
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
    s, n = re.subn(r'(buildTypes\s*\{\s*release\s*\{)',
                   r'\1\n            isMinifyEnabled = false\n            isShrinkResources = false', s, count=1)
else:
    s = s.replace('compileOptions {', 'compileOptions {\n        coreLibraryDesugaringEnabled true', 1)
    s += '\ndependencies {\n    coreLibraryDesugaring "com.android.tools:desugar_jdk_libs:2.1.4"\n}\n'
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

# -------------------------------------------------------------- kotlin files
kt = glob.glob(MAIN + '/kotlin/**/MainActivity.kt', recursive=True)[0]
pkg = re.search(r'package\s+([\w.]+)', open(kt).read()).group(1)
kdir = os.path.dirname(kt)


def write_kt(name, text):
    open(kdir + '/' + name, 'w').write(text.replace('__PKG__', pkg))


write_kt('MainActivity.kt', '''package __PKG__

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
''')

write_kt('CrashActivity.kt', '''package __PKG__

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
''')

write_kt('ReminderWidget.kt', '''package __PKG__

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetBackgroundIntent
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

class ReminderWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        val rows = arrayOf(
            intArrayOf(R.id.w_row1, R.id.w_time1, R.id.w_title1, R.id.w_check1),
            intArrayOf(R.id.w_row2, R.id.w_time2, R.id.w_title2, R.id.w_check2),
            intArrayOf(R.id.w_row3, R.id.w_time3, R.id.w_title3, R.id.w_check3),
            intArrayOf(R.id.w_row4, R.id.w_time4, R.id.w_title4, R.id.w_check4)
        )
        appWidgetIds.forEach { wid ->
            val v = RemoteViews(context.packageName, R.layout.reminder_widget)
            v.setTextViewText(R.id.w_date, widgetData.getString("w_date", "") ?: "")
            v.setOnClickPendingIntent(
                R.id.w_add,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("remindery://add"))
            )
            v.setOnClickPendingIntent(
                R.id.w_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("remindery://open"))
            )
            var shown = 0
            for (i in 0 until 4) {
                val n = i + 1
                val id = widgetData.getString("w_id" + n, "") ?: ""
                val r = rows[i]
                if (id.isEmpty()) {
                    v.setViewVisibility(r[0], View.GONE)
                } else {
                    v.setViewVisibility(r[0], View.VISIBLE)
                    v.setTextViewText(r[1], widgetData.getString("w_t" + n, "") ?: "")
                    v.setTextViewText(r[2], widgetData.getString("w_n" + n, "") ?: "")
                    v.setOnClickPendingIntent(
                        r[3],
                        HomeWidgetBackgroundIntent.getBroadcast(context, Uri.parse("remindery://done?id=" + id))
                    )
                    shown++
                }
            }
            v.setTextViewText(R.id.w_more, widgetData.getString("w_more", "") ?: "")
            v.setViewVisibility(R.id.w_empty, if (shown == 0) View.VISIBLE else View.GONE)
            appWidgetManager.updateAppWidget(wid, v)
        }
    }
}
''')

# ------------------------------------------------------------ widget resources
for d in ('layout', 'xml', 'drawable'):
    os.makedirs('%s/res/%s' % (MAIN, d), exist_ok=True)


def row_xml(n):
    return '''
    <LinearLayout
        android:id="@+id/w_row%(n)d"
        android:layout_width="match_parent"
        android:layout_height="38dp"
        android:orientation="horizontal"
        android:gravity="center_vertical">
        <TextView
            android:id="@+id/w_time%(n)d"
            android:layout_width="62dp"
            android:layout_height="wrap_content"
            android:textColor="#E0E7FF"
            android:textSize="13sp"/>
        <TextView
            android:id="@+id/w_title%(n)d"
            android:layout_width="0dp"
            android:layout_height="wrap_content"
            android:layout_weight="1"
            android:maxLines="1"
            android:ellipsize="end"
            android:textColor="#FFFFFF"
            android:textSize="15sp"
            android:textStyle="bold"/>
        <TextView
            android:id="@+id/w_check%(n)d"
            android:layout_width="30dp"
            android:layout_height="30dp"
            android:gravity="center"
            android:text="\u2713"
            android:textColor="#FFFFFF"
            android:textSize="15sp"
            android:background="@drawable/widget_check"/>
    </LinearLayout>
''' % {'n': n}


open(MAIN + '/res/layout/reminder_widget.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/w_root"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:orientation="vertical"
    android:padding="14dp"
    android:background="@drawable/widget_bg">
    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="36dp"
        android:orientation="horizontal"
        android:gravity="center_vertical"
        android:layout_marginBottom="6dp">
        <TextView
            android:id="@+id/w_add"
            android:layout_width="36dp"
            android:layout_height="36dp"
            android:gravity="center"
            android:text="+"
            android:textColor="#FFFFFF"
            android:textSize="24sp"
            android:background="@drawable/widget_btn"/>
        <TextView
            android:layout_width="0dp"
            android:layout_height="wrap_content"
            android:layout_weight="1"
            android:layout_marginStart="10dp"
            android:text="Today"
            android:textColor="#FFFFFF"
            android:textSize="17sp"
            android:textStyle="bold"/>
        <TextView
            android:id="@+id/w_date"
            android:layout_width="wrap_content"
            android:layout_height="wrap_content"
            android:textColor="#E0E7FF"
            android:textSize="12sp"/>
    </LinearLayout>
''' + ''.join(row_xml(i) for i in (1, 2, 3, 4)) + '''
    <TextView
        android:id="@+id/w_more"
        android:layout_width="wrap_content"
        android:layout_height="wrap_content"
        android:textColor="#E0E7FF"
        android:textSize="12sp"/>
    <TextView
        android:id="@+id/w_empty"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="12dp"
        android:text="All clear. Tap + to add a reminder."
        android:textColor="#E0E7FF"
        android:textSize="14sp"
        android:visibility="gone"/>
</LinearLayout>
''')

open(MAIN + '/res/drawable/widget_bg.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="rectangle">
    <solid android:color="#4F46E5"/>
    <corners android:radius="24dp"/>
</shape>
''')

open(MAIN + '/res/drawable/widget_btn.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="oval">
    <solid android:color="#33FFFFFF"/>
</shape>
''')

open(MAIN + '/res/drawable/widget_check.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<shape xmlns:android="http://schemas.android.com/apk/res/android" android:shape="oval">
    <solid android:color="#00000000"/>
    <stroke android:width="2dp" android:color="#BFFFFFFF"/>
</shape>
''')

open(MAIN + '/res/xml/reminder_widget_info.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:minWidth="250dp"
    android:minHeight="180dp"
    android:updatePeriodMillis="1800000"
    android:initialLayout="@layout/reminder_widget"
    android:resizeMode="horizontal|vertical"
    android:widgetCategory="home_screen"/>
''')

print('patched OK, package =', pkg)
