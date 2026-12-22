import glob
import os
import re

APP = 'app/android/app'
MAIN = APP + '/src/main'

# ---------------------------------------------------------------- manifest
m = MAIN + '/AndroidManifest.xml'
s = open(m).read()
recv = '''
    <receiver android:name=".NoteWidget" android:exported="true">
        <intent-filter>
            <action android:name="android.appwidget.action.APPWIDGET_UPDATE"/>
        </intent-filter>
        <meta-data android:name="android.appwidget.provider" android:resource="@xml/note_widget_info"/>
    </receiver>
'''
s = s.replace('</application>', recv + '\n</application>', 1)
open(m, 'w').write(s)

# ------------------------------------------------------------------ kotlin
kt = glob.glob(MAIN + '/kotlin/**/MainActivity.kt', recursive=True)[0]
pkg = re.search(r'package\s+([\w.]+)', open(kt).read()).group(1)
kdir = os.path.dirname(kt)

open(kdir + '/NoteWidget.kt', 'w').write('''package __PKG__

import android.appwidget.AppWidgetManager
import android.content.Context
import android.content.SharedPreferences
import android.net.Uri
import android.view.View
import android.widget.RemoteViews
import es.antonborri.home_widget.HomeWidgetLaunchIntent
import es.antonborri.home_widget.HomeWidgetProvider

// Home screen widget that shows the pinned (or latest) note.
class NoteWidget : HomeWidgetProvider() {
    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
        widgetData: SharedPreferences
    ) {
        appWidgetIds.forEach { wid ->
            val v = RemoteViews(context.packageName, R.layout.note_widget)
            val id = widgetData.getString("n_id", "") ?: ""
            v.setTextViewText(R.id.n_count, widgetData.getString("n_count", "") ?: "")
            v.setOnClickPendingIntent(
                R.id.n_add,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse("remindery://newnote"))
            )
            val open = if (id.isEmpty()) "remindery://newnote" else "remindery://note?id=" + id
            v.setOnClickPendingIntent(
                R.id.n_root,
                HomeWidgetLaunchIntent.getActivity(context, MainActivity::class.java, Uri.parse(open))
            )
            if (id.isEmpty()) {
                v.setViewVisibility(R.id.n_title, View.GONE)
                v.setViewVisibility(R.id.n_body, View.GONE)
                v.setViewVisibility(R.id.n_empty, View.VISIBLE)
            } else {
                v.setViewVisibility(R.id.n_title, View.VISIBLE)
                v.setViewVisibility(R.id.n_body, View.VISIBLE)
                v.setViewVisibility(R.id.n_empty, View.GONE)
                v.setTextViewText(R.id.n_title, widgetData.getString("n_title", "") ?: "")
                v.setTextViewText(R.id.n_body, widgetData.getString("n_body", "") ?: "")
            }
            appWidgetManager.updateAppWidget(wid, v)
        }
    }
}
'''.replace('__PKG__', pkg))

# ------------------------------------------------------------------ resources
for d in ('layout', 'xml', 'drawable'):
    os.makedirs('%s/res/%s' % (MAIN, d), exist_ok=True)

open(MAIN + '/res/layout/note_widget.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<LinearLayout xmlns:android="http://schemas.android.com/apk/res/android"
    android:id="@+id/n_root"
    android:layout_width="match_parent"
    android:layout_height="match_parent"
    android:orientation="vertical"
    android:padding="14dp"
    android:background="@drawable/widget_bg">
    <LinearLayout
        android:layout_width="match_parent"
        android:layout_height="36dp"
        android:orientation="horizontal"
        android:gravity="center_vertical">
        <TextView
            android:id="@+id/n_add"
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
            android:text="Notes"
            android:textColor="#FFFFFF"
            android:textSize="17sp"
            android:textStyle="bold"/>
        <TextView
            android:id="@+id/n_count"
            android:layout_width="wrap_content"
            android:layout_height="wrap_content"
            android:textColor="#E0E7FF"
            android:textSize="12sp"/>
    </LinearLayout>
    <TextView
        android:id="@+id/n_title"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="10dp"
        android:maxLines="1"
        android:ellipsize="end"
        android:textColor="#FFFFFF"
        android:textSize="16sp"
        android:textStyle="bold"/>
    <TextView
        android:id="@+id/n_body"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="4dp"
        android:maxLines="6"
        android:ellipsize="end"
        android:textColor="#E0E7FF"
        android:textSize="14sp"/>
    <TextView
        android:id="@+id/n_empty"
        android:layout_width="match_parent"
        android:layout_height="wrap_content"
        android:layout_marginTop="12dp"
        android:text="No notes yet. Tap + to write one."
        android:textColor="#E0E7FF"
        android:textSize="14sp"
        android:visibility="gone"/>
</LinearLayout>
''')

open(MAIN + '/res/xml/note_widget_info.xml', 'w').write('''<?xml version="1.0" encoding="utf-8"?>
<appwidget-provider xmlns:android="http://schemas.android.com/apk/res/android"
    android:minWidth="180dp"
    android:minHeight="110dp"
    android:updatePeriodMillis="1800000"
    android:initialLayout="@layout/note_widget"
    android:resizeMode="horizontal|vertical"
    android:widgetCategory="home_screen"/>
''')

print('note widget patched OK')