import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

// ============================================================
// Globals
// ============================================================
final FlutterLocalNotificationsPlugin notif = FlutterLocalNotificationsPlugin();
final ValueNotifier<bool> darkMode = ValueNotifier(false);
final ValueNotifier<bool> bigFont = ValueNotifier(false);
final ValueNotifier<String?> ringing = ValueNotifier(null);
final ValueNotifier<int> reloadTick = ValueNotifier(0);

const Map<String, Color> cats = {
  'Work': Colors.blue,
  'Medicine': Colors.red,
  'Bill': Colors.orange,
  'Family': Colors.green,
  'Other': Colors.grey,
};

// ============================================================
// Model + storage
// ============================================================
class Reminder {
  int id;
  String title;
  DateTime time;
  String repeat; // none, daily, weekly
  String cat;
  int pre; // minutes before (0 = off)
  bool done;
  List<String> log; // medicine "taken" log

  Reminder({
    this.id = 0,
    required this.title,
    required this.time,
    this.repeat = 'none',
    this.cat = 'Work',
    this.pre = 0,
    this.done = false,
    List<String>? log,
  }) : log = log ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'time': time.toIso8601String(),
        'repeat': repeat,
        'cat': cat,
        'pre': pre,
        'done': done,
        'log': log,
      };

  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
        id: j['id'] as int,
        title: j['title'] as String,
        time: DateTime.parse(j['time'] as String),
        repeat: j['repeat'] as String? ?? 'none',
        cat: j['cat'] as String? ?? 'Work',
        pre: j['pre'] as int? ?? 0,
        done: j['done'] as bool? ?? false,
        log: (j['log'] as List?)?.map((e) => e.toString()).toList() ?? [],
      );
}

class Store {
  static Future<List<Reminder>> load() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final s = p.getString('reminders');
    if (s == null) return [];
    return (jsonDecode(s) as List)
        .map((e) => Reminder.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  static Future<void> save(List<Reminder> l) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('reminders', jsonEncode(l.map((e) => e.toJson()).toList()));
  }

  static Future<int> nextId() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final n = (p.getInt('nextId') ?? 100) + 1;
    await p.setInt('nextId', n);
    return n;
  }
}

// ============================================================
// Helpers
// ============================================================
String fmt(DateTime d) {
  const w = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  const mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final ap = d.hour >= 12 ? 'PM' : 'AM';
  return '${w[d.weekday - 1]} ${d.day} ${mo[d.month - 1]}, $h:${d.minute.toString().padLeft(2, '0')} $ap';
}

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

DateTime nextOcc(Reminder r) {
  final now = DateTime.now();
  var t = r.time;
  if (r.repeat == 'daily') {
    while (t.isBefore(now)) {
      t = DateTime(t.year, t.month, t.day + 1, t.hour, t.minute);
    }
  } else if (r.repeat == 'weekly') {
    while (t.isBefore(now)) {
      t = DateTime(t.year, t.month, t.day + 7, t.hour, t.minute);
    }
  }
  return t;
}

// ============================================================
// Notifications / alarms
// ============================================================
NotificationDetails alarmDetails() => NotificationDetails(
      android: AndroidNotificationDetails(
        'alarm_channel_v1',
        'Reminder alarms',
        channelDescription: 'Rings at reminder time',
        importance: Importance.max,
        priority: Priority.max,
        category: AndroidNotificationCategory.alarm,
        fullScreenIntent: true,
        audioAttributesUsage: AudioAttributesUsage.alarm,
        playSound: true,
        enableVibration: true,
        visibility: NotificationVisibility.public,
        additionalFlags: Int32List.fromList(<int>[4]), // repeat sound until dismissed
        ongoing: true,
        autoCancel: false,
        actions: const <AndroidNotificationAction>[
          AndroidNotificationAction('snooze', 'Snooze 10 min', cancelNotification: true),
          AndroidNotificationAction('done', 'Done', cancelNotification: true),
        ],
      ),
    );

NotificationDetails softDetails() => const NotificationDetails(
      android: AndroidNotificationDetails(
        'soft_channel_v1',
        'Early alerts & summary',
        channelDescription: 'Heads-up before a reminder and daily summary',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

Future<void> initNotifications() async {
  tzdata.initializeTimeZones();
  final name = await FlutterTimezone.getLocalTimezone();
  tz.setLocalLocation(tz.getLocation(name));
  await notif.initialize(
    const InitializationSettings(android: AndroidInitializationSettings('@mipmap/ic_launcher')),
    onDidReceiveNotificationResponse: onResponse,
    onDidReceiveBackgroundNotificationResponse: notifBg,
  );
}

@pragma('vm:entry-point')
Future<void> notifBg(NotificationResponse r) async {
  await initNotifications();
  await handleAction(r);
}

void onResponse(NotificationResponse r) async {
  if (r.actionId == null || r.actionId!.isEmpty) {
    ringing.value = r.payload; // tapped / full-screen launch: show big dialog
    return;
  }
  await handleAction(r);
}

Future<void> handleAction(NotificationResponse r) async {
  final parts = (r.payload ?? '').split('|');
  final id = int.tryParse(parts.first);
  if (id == null) return;
  final title = parts.length > 1 ? parts.sublist(1).join('|') : 'Reminder';
  if (r.actionId == 'snooze') {
    await snooze(id, title);
  } else if (r.actionId == 'done') {
    await markDone(id);
  }
}

Future<void> cancelFor(int id, {bool clearSnooze = true}) async {
  await notif.cancel(id);
  await notif.cancel(id + 500000);
  if (clearSnooze) await notif.cancel(id + 900000);
}

Future<void> schedule(Reminder r, {bool clearSnooze = true}) async {
  await cancelFor(r.id, clearSnooze: clearSnooze);
  if (r.done) return;
  final payload = '${r.id}|${r.title}';
  final now = tz.TZDateTime.now(tz.local);
  final t = tz.TZDateTime.from(r.time, tz.local);
  DateTimeComponents? comp;
  if (r.repeat == 'daily') comp = DateTimeComponents.time;
  if (r.repeat == 'weekly') comp = DateTimeComponents.dayOfWeekAndTime;
  if (comp == null && !t.isAfter(now)) return;

  await notif.zonedSchedule(
    r.id,
    r.title,
    'Reminder',
    t,
    alarmDetails(),
    payload: payload,
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
    matchDateTimeComponents: comp,
  );

  if (r.pre > 0) {
    final p = t.subtract(Duration(minutes: r.pre));
    if (comp != null || p.isAfter(now)) {
      await notif.zonedSchedule(
        r.id + 500000,
        'In ${r.pre} min: ${r.title}',
        'Coming up soon',
        p,
        softDetails(),
        payload: payload,
        androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
        matchDateTimeComponents: comp,
      );
    }
  }
}

Future<void> snooze(int id, String title, {int mins = 10}) async {
  final t = tz.TZDateTime.now(tz.local).add(Duration(minutes: mins));
  await notif.zonedSchedule(
    id + 900000,
    title,
    'Snoozed reminder',
    t,
    alarmDetails(),
    payload: '$id|$title',
    androidScheduleMode: AndroidScheduleMode.exactAllowWhileIdle,
  );
}

// Snooze pressed inside the app dialog: stop the ringing one, keep future repeats.
Future<void> snoozeFromDialog(int id, String title) async {
  await notif.cancel(id);
  final l = await Store.load();
  final i = l.indexWhere((e) => e.id == id);
  if (i >= 0 && l[i].repeat != 'none' && !l[i].done) {
    await schedule(l[i], clearSnooze: false);
  }
  await snooze(id, title);
}

Future<void> markDone(int id) async {
  final l = await Store.load();
  final i = l.indexWhere((e) => e.id == id);
  if (i < 0) return;
  final r = l[i];
  if (r.cat == 'Medicine') r.log.add(DateTime.now().toIso8601String());
  if (r.repeat == 'none') r.done = true;
  await Store.save(l);
  await notif.cancel(id);
  await notif.cancel(id + 900000);
  if (r.repeat != 'none') await schedule(r);
  reloadTick.value++;
}

Future<void> setSummary(bool on) async {
  if (!on) {
    await notif.cancel(1);
    return;
  }
  final now = tz.TZDateTime.now(tz.local);
  var t = tz.TZDateTime(tz.local, now.year, now.month, now.day, 8);
  if (t.isBefore(now)) t = t.add(const Duration(days: 1));
  await notif.zonedSchedule(
    1,
    'Good morning',
    "Open the app to see today's reminders",
    t,
    softDetails(),
    androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
    matchDateTimeComponents: DateTimeComponents.time,
  );
}

// ============================================================
// Voice text -> title + time parser (Bangla / Banglish / English)
// ============================================================
class Parsed {
  final String title;
  final DateTime time;
  Parsed(this.title, this.time);
}

String _digits(String s) {
  const b = '০১২৩৪৫৬৭৮৯';
  var o = s;
  for (var i = 0; i < 10; i++) {
    o = o.replaceAll(b[i], '$i');
  }
  return o;
}

String _clean(String t, String raw) {
  var x = t.replaceAll(
      RegExp(
          r'(amake|amar)?\s*(mone koriye dao|mone koriye diyo|mone koriye|mone kore dao|মনে করিয়ে দাও|মনে করিয়ে দিও|remind me to|remind me|reminder|set a|please|dao|দাও)'),
      ' ');
  x = x.replaceAll(RegExp(r'(?<![a-z])(at|on|by)(?![a-z])'), ' ');
  x = x.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (x.isEmpty) x = raw.trim();
  if (x.isEmpty) return 'Reminder';
  return x[0].toUpperCase() + x.substring(1);
}

Parsed parseText(String raw) {
  final s = _digits(raw.toLowerCase().trim());
  final now = DateTime.now();

  // 1) relative: "10 minute por", "in 2 hours", "২ ঘণ্টা পরে"
  final rel = RegExp(
          r'(in\s+)?(\d+)\s*(minutes?|min|মিনিট|ghont[ao]|ghanta|hours?|hr|ঘণ্টা|ঘন্টা)\s*(por|পরে|পর|later|from now)?')
      .firstMatch(s);
  if (rel != null && (rel.group(1) != null || rel.group(4) != null)) {
    final n = int.parse(rel.group(2)!);
    final u = rel.group(3)!;
    final isHour = RegExp(r'^(h|g|ঘ)').hasMatch(u);
    final time = now.add(isHour ? Duration(hours: n) : Duration(minutes: n));
    return Parsed(_clean(s.replaceFirst(rel.group(0)!, ' '), raw), time);
  }

  bool has(String p) => RegExp(p).hasMatch(s);

  // 2) day
  var off = 0;
  var dayFound = false;
  if (has(r'(?<![a-z])porshu(?![a-z])|পরশু')) {
    off = 2;
    dayFound = true;
  } else if (has(r'(?<![a-z])(kalke|kal|tomorrow)(?![a-z])|কালকে|(?<![সি])কাল')) {
    off = 1;
    dayFound = true;
  } else if (has(r'(?<![a-z])(ajke|aj|today)(?![a-z])|আজকে|আজ')) {
    dayFound = true;
  }

  // 3) part of day
  final isMorning = has(r'shokal|sokal|সকাল|morning');
  final isNoon = has(r'dupur|দুপুর|noon|afternoon');
  final isEve = has(r'bikel|bikal|বিকাল|বিকেল|evening|sondha|সন্ধ্যা');
  final isNight = has(r'raat|রাত|night');
  final hasPeriod = isMorning || isNoon || isEve || isNight;
  final sare = has(r'(?<![a-z])(sare|share)(?![a-z])|সাড়ে');

  var t = s.replaceAll(
      RegExp(
          r'(?<![a-z])(porshu|kalke|kal|tomorrow|ajke|aj|today)(?![a-z])|পরশু|কালকে|(?<![সি])কাল|আজকে|আজ|shokal|sokal|সকাল|morning|dupur|দুপুর|noon|afternoon|bikel|bikal|বিকাল|বিকেল|evening|sondha|সন্ধ্যা|raat|রাত|night|(?<![a-z])(sare|share)(?![a-z])|সাড়ে'),
      ' ');

  // 4) clock time
  final tm = RegExp(r'(\d{1,2})(?:[:.](\d{1,2}))?\s*((?:am|pm|tay|ta|te)(?![a-z])|টায়|টার|টা)?')
      .firstMatch(t);
  final usable = tm != null && (tm.group(3) != null || tm.group(2) != null || hasPeriod);

  if (!usable) {
    final dt = DateTime(now.year, now.month, now.day + off, now.hour + 1, 0);
    return Parsed(_clean(t, raw), dt);
  }

  var h = int.parse(tm.group(1)!);
  var m = tm.group(2) != null ? int.parse(tm.group(2)!) : (sare ? 30 : 0);
  final marker = tm.group(3);
  t = t.replaceFirst(tm.group(0)!, ' ');

  if (marker == 'pm' && h < 12) {
    h += 12;
  } else if (marker == 'am' && h == 12) {
    h = 0;
  } else if (isNoon) {
    if (h < 5) h += 12;
  } else if (isEve) {
    if (h < 12) h += 12;
  } else if (isNight) {
    if (h == 12) {
      h = 0;
    } else if (h >= 6 && h < 12) {
      h += 12;
    }
  } else if (isMorning) {
    if (h == 12) h = 0;
  }
  if (h > 23) h = 23;
  if (m > 59) m = 59;

  var dt = DateTime(now.year, now.month, now.day + off, h, m);
  if (!dayFound && dt.isBefore(now)) {
    final alt = dt.add(const Duration(hours: 12));
    if (!hasPeriod && marker == null && h < 12 && alt.isAfter(now)) {
      dt = alt;
    } else {
      dt = DateTime(dt.year, dt.month, dt.day + 1, dt.hour, dt.minute);
    }
  }
  return Parsed(_clean(t, raw), dt);
}

// ============================================================
// App
// ============================================================
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initNotifications();
  final p = await SharedPreferences.getInstance();
  darkMode.value = p.getBool('dark') ?? false;
  bigFont.value = p.getBool('big') ?? false;
  if (p.getBool('summary') ?? false) await setSummary(true);

  final d = await notif.getNotificationAppLaunchDetails();
  if (d?.didNotificationLaunchApp ?? false) {
    final r = d!.notificationResponse;
    if (r != null && (r.actionId == null || r.actionId!.isEmpty)) {
      ringing.value = r.payload;
    }
  }
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<bool>(
      valueListenable: darkMode,
      builder: (_, dark, __) => ValueListenableBuilder<bool>(
        valueListenable: bigFont,
        builder: (_, big, __) => MaterialApp(
          title: 'Reminder',
          debugShowCheckedModeBanner: false,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(colorSchemeSeed: Colors.indigo, useMaterial3: true),
          darkTheme: ThemeData(
              colorSchemeSeed: Colors.indigo, brightness: Brightness.dark, useMaterial3: true),
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(big ? 1.3 : 1.0)),
            child: child!,
          ),
          home: const HomePage(),
        ),
      ),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  List<Reminder> items = [];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reloadTick.addListener(load);
    ringing.addListener(showRinging);
    load();
    askPermissions();
    WidgetsBinding.instance.addPostFrameCallback((_) => showRinging());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    reloadTick.removeListener(load);
    ringing.removeListener(showRinging);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) load();
  }

  Future<void> askPermissions() async {
    final a = notif.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await a?.requestNotificationsPermission();
    await a?.requestExactAlarmsPermission();
  }

  Future<void> load() async {
    final l = await Store.load();
    l.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      return nextOcc(a).compareTo(nextOcc(b));
    });
    if (mounted) setState(() => items = l);
  }

  void showRinging() {
    final p = ringing.value;
    if (p == null || !mounted) return;
    ringing.value = null;
    final parts = p.split('|');
    final id = int.tryParse(parts.first);
    if (id == null) return;
    final title = parts.sublist(1).join('|');
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('⏰ Reminder'),
        content: Text(title, style: Theme.of(c).textTheme.headlineMedium),
        actions: [
          TextButton(
            onPressed: () async {
              await snoozeFromDialog(id, title);
              if (c.mounted) Navigator.pop(c);
            },
            child: const Text('Snooze 10 min'),
          ),
          FilledButton(
            onPressed: () async {
              await markDone(id);
              if (c.mounted) Navigator.pop(c);
            },
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> voiceFlow() async {
    final text = await showDialog<String>(context: context, builder: (_) => const VoiceDialog());
    if (text == null || text.trim().isEmpty) return;
    final p = parseText(text);
    await openEditor(title: p.title, time: p.time);
  }

  Future<void> openEditor({Reminder? existing, String? title, DateTime? time}) async {
    final r = await showModalBottomSheet<Reminder>(
      context: context,
      isScrollControlled: true,
      builder: (_) => EditorSheet(existing: existing, title: title, time: time),
    );
    if (r == null) return;
    final l = await Store.load();
    if (r.id == 0) {
      r.id = await Store.nextId();
      l.add(r);
    } else {
      final i = l.indexWhere((e) => e.id == r.id);
      if (i >= 0) {
        l[i] = r;
      } else {
        l.add(r);
      }
    }
    r.done = false;
    await Store.save(l);
    await schedule(r);
    await load();
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Set for ${fmt(nextOcc(r))}')));
    }
  }

  Future<void> remove(Reminder r) async {
    setState(() => items.removeWhere((e) => e.id == r.id));
    final l = await Store.load();
    l.removeWhere((e) => e.id == r.id);
    await Store.save(l);
    await cancelFor(r.id);
  }

  Future<void> openSettings() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (ctx, set) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SwitchListTile(
              title: const Text('Dark mode'),
              value: darkMode.value,
              onChanged: (v) {
                darkMode.value = v;
                p.setBool('dark', v);
                set(() {});
              },
            ),
            SwitchListTile(
              title: const Text('Big text'),
              value: bigFont.value,
              onChanged: (v) {
                bigFont.value = v;
                p.setBool('big', v);
                set(() {});
              },
            ),
            SwitchListTile(
              title: const Text('Daily morning summary (8:00 AM)'),
              value: p.getBool('summary') ?? false,
              onChanged: (v) async {
                await p.setBool('summary', v);
                await setSummary(v);
                set(() {});
              },
            ),
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Tip: for reliable alarms set Battery to "Unrestricted" for this app and allow "Alarms & reminders" in phone settings.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget tile(Reminder r) {
    final color = cats[r.cat] ?? Colors.grey;
    final next = nextOcc(r);
    final rep = r.repeat == 'daily'
        ? ' • Daily'
        : r.repeat == 'weekly'
            ? ' • Weekly'
            : '';
    final taken = r.cat == 'Medicine' &&
        r.log.isNotEmpty &&
        _sameDay(DateTime.parse(r.log.last), DateTime.now());
    return Dismissible(
      key: ValueKey(r.id),
      background: Container(
        color: Colors.red,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      secondaryBackground: Container(
        color: Colors.red,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      onDismissed: (_) => remove(r),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: color,
          child: Icon(r.cat == 'Medicine' ? Icons.medication : Icons.alarm, color: Colors.white),
        ),
        title: Text(
          r.title,
          style: TextStyle(decoration: r.done ? TextDecoration.lineThrough : null),
        ),
        subtitle: Text('${fmt(next)}$rep${r.pre > 0 ? ' • ${r.pre}m early' : ''}${taken ? '  ✓ taken today' : ''}'),
        trailing: r.done
            ? null
            : IconButton(
                icon: const Icon(Icons.check_circle_outline),
                onPressed: () => markDone(r.id),
              ),
        onTap: () => openEditor(existing: r),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = items.where((e) => !e.done).toList();
    final done = items.where((e) => e.done).toList();
    return Scaffold(
      appBar: AppBar(
        title: const Text('My Reminders'),
        actions: [IconButton(icon: const Icon(Icons.settings), onPressed: openSettings)],
      ),
      body: items.isEmpty
          ? const Center(
              child: Text('No reminders yet.\nTap the mic and speak, or tap Add.',
                  textAlign: TextAlign.center),
            )
          : ListView(
              padding: const EdgeInsets.only(bottom: 170),
              children: [
                ...active.map(tile),
                if (done.isNotEmpty)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 4),
                    child: Text('Done', style: TextStyle(fontWeight: FontWeight.bold)),
                  ),
                ...done.map(tile),
              ],
            ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          FloatingActionButton(
            heroTag: 'voice',
            onPressed: voiceFlow,
            child: const Icon(Icons.mic),
          ),
          const SizedBox(height: 12),
          FloatingActionButton.extended(
            heroTag: 'add',
            onPressed: () => openEditor(),
            icon: const Icon(Icons.add),
            label: const Text('Add'),
          ),
        ],
      ),
    );
  }
}

// ============================================================
// Voice dialog
// ============================================================
class VoiceDialog extends StatefulWidget {
  const VoiceDialog({super.key});
  @override
  State<VoiceDialog> createState() => _VoiceDialogState();
}

class _VoiceDialogState extends State<VoiceDialog> {
  final SpeechToText stt = SpeechToText();
  String text = '';
  String status = 'Tap the mic and speak';
  bool bn = true;
  bool listening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => start());
  }

  @override
  void dispose() {
    stt.cancel();
    super.dispose();
  }

  Future<void> start() async {
    final ok = await stt.initialize(
      onError: (e) {
        if (mounted) setState(() => status = 'Error: ${e.errorMsg}');
      },
      onStatus: (s) {
        if ((s == 'done' || s == 'notListening') && mounted) setState(() => listening = false);
      },
    );
    if (!ok) {
      if (mounted) setState(() => status = 'Mic / speech not available');
      return;
    }
    setState(() {
      listening = true;
      text = '';
      status = 'Listening...';
    });
    await stt.listen(
      localeId: bn ? 'bn_BD' : 'en_US',
      listenFor: const Duration(seconds: 25),
      pauseFor: const Duration(seconds: 3),
      onResult: (r) {
        if (!mounted) return;
        setState(() => text = r.recognizedWords);
        if (r.finalResult && r.recognizedWords.trim().isNotEmpty) {
          Navigator.pop(context, r.recognizedWords);
        }
      },
    );
  }

  Future<void> stop() async {
    await stt.stop();
    if (mounted) setState(() => listening = false);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Speak your reminder'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: true, label: Text('বাংলা')),
              ButtonSegment(value: false, label: Text('English')),
            ],
            selected: {bn},
            onSelectionChanged: listening ? null : (s) => setState(() => bn = s.first),
          ),
          const SizedBox(height: 16),
          IconButton.filled(
            iconSize: 48,
            icon: Icon(listening ? Icons.stop : Icons.mic),
            onPressed: listening ? stop : start,
          ),
          const SizedBox(height: 8),
          Text(text.isEmpty ? status : text, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          const Text('e.g. kal shokal 9tay doctor / 10 minute por chaa',
              style: TextStyle(fontSize: 12)),
        ],
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: text.isEmpty ? null : () => Navigator.pop(context, text),
          child: const Text('Use this'),
        ),
      ],
    );
  }
}

// ============================================================
// Add / edit sheet
// ============================================================
class EditorSheet extends StatefulWidget {
  final Reminder? existing;
  final String? title;
  final DateTime? time;
  const EditorSheet({super.key, this.existing, this.title, this.time});
  @override
  State<EditorSheet> createState() => _EditorSheetState();
}

class _EditorSheetState extends State<EditorSheet> {
  late TextEditingController tc;
  late DateTime time;
  String repeat = 'none';
  String cat = 'Work';
  int pre = 0;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    tc = TextEditingController(text: e?.title ?? widget.title ?? '');
    time = e?.time ?? widget.time ?? DateTime.now().add(const Duration(hours: 1));
    repeat = e?.repeat ?? 'none';
    cat = e?.cat ?? 'Work';
    pre = e?.pre ?? 0;
  }

  Future<void> pickDate() async {
    final d = await showDatePicker(
      context: context,
      initialDate: time,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 3650)),
    );
    if (d != null) {
      setState(() => time = DateTime(d.year, d.month, d.day, time.hour, time.minute));
    }
  }

  Future<void> pickTime() async {
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: time.hour, minute: time.minute),
    );
    if (t != null) {
      setState(() => time = DateTime(time.year, time.month, time.day, t.hour, t.minute));
    }
  }

  void save() {
    final title = tc.text.trim();
    if (title.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Please enter a reminder name')));
      return;
    }
    if (repeat == 'none' && time.isBefore(DateTime.now())) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('That time has already passed')));
      return;
    }
    final r = widget.existing ?? Reminder(title: title, time: time);
    r.title = title;
    r.time = time;
    r.repeat = repeat;
    r.cat = cat;
    r.pre = pre;
    Navigator.pop(context, r);
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: tc,
              decoration: const InputDecoration(
                labelText: 'Reminder name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            Row(children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: pickDate,
                  icon: const Icon(Icons.calendar_today),
                  label: Text('${time.day}/${time.month}/${time.year}'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: pickTime,
                  icon: const Icon(Icons.access_time),
                  label: Text(fmt(time).split(', ').last),
                ),
              ),
            ]),
            const SizedBox(height: 12),
            const Text('Repeat'),
            const SizedBox(height: 4),
            SegmentedButton<String>(
              segments: const [
                ButtonSegment(value: 'none', label: Text('Once')),
                ButtonSegment(value: 'daily', label: Text('Daily')),
                ButtonSegment(value: 'weekly', label: Text('Weekly')),
              ],
              selected: {repeat},
              onSelectionChanged: (s) => setState(() => repeat = s.first),
            ),
            const SizedBox(height: 12),
            const Text('Category'),
            Wrap(
              spacing: 8,
              children: cats.keys
                  .map((c) => ChoiceChip(
                        label: Text(c),
                        selected: cat == c,
                        onSelected: (_) => setState(() {
                          cat = c;
                          if (c == 'Medicine' && repeat == 'none') repeat = 'daily';
                        }),
                      ))
                  .toList(),
            ),
            const SizedBox(height: 12),
            const Text('Early alert'),
            Wrap(
              spacing: 8,
              children: [0, 5, 10, 30]
                  .map((m) => ChoiceChip(
                        label: Text(m == 0 ? 'Off' : '$m min'),
                        selected: pre == m,
                        onSelected: (_) => setState(() => pre = m),
                      ))
                  .toList(),
            ),
            const SizedBox(height: 16),
            SizedBox(
              width: double.infinity,
              child: FilledButton(onPressed: save, child: const Text('Save reminder')),
            ),
          ],
        ),
      ),
    );
  }
}
