import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:home_widget/home_widget.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:speech_to_text/speech_to_text.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'native_alarm.dart';
import 'profile_notes.dart';

// ============================================================
// Globals
// ============================================================
final FlutterLocalNotificationsPlugin notif = FlutterLocalNotificationsPlugin();
final ValueNotifier<bool> darkMode = ValueNotifier(false);
final ValueNotifier<bool> bigFont = ValueNotifier(false);
final ValueNotifier<String?> ringing = ValueNotifier(null);
final ValueNotifier<int> reloadTick = ValueNotifier(0);
bool alarmLaunch = false;

const Color indigo = Color(0xFF4F46E5);

const Map<String, Color> cats = {
  'Work': Color(0xFF4F46E5),
  'Medicine': Color(0xFFDC2626),
  'Bill': Color(0xFFEA580C),
  'Family': Color(0xFF16A34A),
  'Other': Color(0xFF6B7280),
};

const Map<String, IconData> catIcons = {
  'Work': Icons.work_outline,
  'Medicine': Icons.medication_outlined,
  'Bill': Icons.receipt_long_outlined,
  'Family': Icons.family_restroom,
  'Other': Icons.alarm,
};

const Map<String, String> sounds = {
  'default': 'Default',
  'beep': 'Beep',
  'chime': 'Chime',
  'rise': 'Rise',
  'pulse': 'Pulse',
};

const Map<String, String> repLabel = {
  'none': 'Once',
  'daily': 'Daily',
  'weekly': 'Weekly',
  'monthly': 'Monthly',
};

// Name shown for a sound: custom name (ringtone / file) or the built-in label.
String soundLabel(String key, String name) => name.isNotEmpty ? name : (sounds[key] ?? 'Default');

Color cardColor(BuildContext c) =>
    Theme.of(c).brightness == Brightness.dark ? const Color(0xFF171C26) : Colors.white;

Color muted(BuildContext c) =>
    Theme.of(c).brightness == Brightness.dark ? const Color(0xFF9CA3AF) : const Color(0xFF5B5B66);

// ============================================================
// Model + storage
// ============================================================
class Reminder {
  int id;
  String title;
  String note;
  DateTime time;
  String repeat; // none, daily, weekly, monthly
  String cat;
  int pre; // minutes before (0 = off)
  String sound; // default | beep.. | sys:<uri> | file:<path>
  String soundName; // display name for custom sounds
  bool done;
  String? lastDone;
  List<String> log;

  Reminder({
    this.id = 0,
    required this.title,
    this.note = '',
    required this.time,
    this.repeat = 'none',
    this.cat = 'Work',
    this.pre = 0,
    this.sound = 'default',
    this.soundName = '',
    this.done = false,
    this.lastDone,
    List<String>? log,
  }) : log = log ?? [];

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'note': note,
        'time': time.toIso8601String(),
        'repeat': repeat,
        'cat': cat,
        'pre': pre,
        'sound': sound,
        'soundName': soundName,
        'done': done,
        'lastDone': lastDone,
        'log': log,
      };

  factory Reminder.fromJson(Map<String, dynamic> j) => Reminder(
        id: j['id'] as int,
        title: j['title'] as String,
        note: j['note'] as String? ?? '',
        time: DateTime.parse(j['time'] as String),
        repeat: j['repeat'] as String? ?? 'none',
        cat: j['cat'] as String? ?? 'Work',
        pre: j['pre'] as int? ?? 0,
        sound: j['sound'] as String? ?? 'default',
        soundName: j['soundName'] as String? ?? '',
        done: j['done'] as bool? ?? false,
        lastDone: j['lastDone'] as String?,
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
    await pushWidget(l);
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
// Time helpers
// ============================================================
const _wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _mo = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String clock(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  return '$h:${d.minute.toString().padLeft(2, '0')} ${d.hour >= 12 ? 'PM' : 'AM'}';
}

String dateShort(DateTime d) => '${_wd[d.weekday - 1]} ${d.day} ${_mo[d.month - 1]}';
String fmt(DateTime d) => '${dateShort(d)}, ${clock(d)}';

bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

DateTime addMonths(DateTime b, int k) {
  final idx = b.month - 1 + k;
  final y = b.year + idx ~/ 12;
  final m = idx % 12 + 1;
  final last = DateTime(y, m + 1, 0).day;
  return DateTime(y, m, b.day > last ? last : b.day, b.hour, b.minute);
}

DateTime nextOcc(Reminder r) {
  final now = DateTime.now();
  var t = r.time;
  if (r.repeat == 'none' || t.isAfter(now)) return t;
  if (r.repeat == 'daily') {
    while (t.isBefore(now)) {
      t = DateTime(t.year, t.month, t.day + 1, t.hour, t.minute);
    }
  } else if (r.repeat == 'weekly') {
    while (t.isBefore(now)) {
      t = DateTime(t.year, t.month, t.day + 7, t.hour, t.minute);
    }
  } else if (r.repeat == 'monthly') {
    var k = 0;
    while (t.isBefore(now)) {
      k++;
      t = addMonths(r.time, k);
    }
  }
  return t;
}

String relTime(DateTime t) {
  final d = t.difference(DateTime.now());
  if (d.inSeconds < -60) return 'overdue';
  if (d.inMinutes < 1) return 'now';
  if (d.inMinutes < 60) return 'in ${d.inMinutes} min';
  if (d.inHours < 24) {
    final m = d.inMinutes % 60;
    return m == 0 ? 'in ${d.inHours} h' : 'in ${d.inHours} h $m min';
  }
  return fmt(t);
}

// ============================================================
// Home screen widget
// ============================================================
Future<void> pushWidget(List<Reminder> l) async {
  try {
    final now = DateTime.now();
    final act = l.where((e) => !e.done).toList()
      ..sort((a, b) => nextOcc(a).compareTo(nextOcc(b)));
    for (var i = 0; i < 4; i++) {
      final n = i + 1;
      if (i < act.length) {
        final r = act[i];
        final t = nextOcc(r);
        await HomeWidget.saveWidgetData<String>('w_id$n', r.id.toString());
        await HomeWidget.saveWidgetData<String>(
            'w_t$n', _sameDay(t, now) ? clock(t) : '${t.day} ${_mo[t.month - 1]}');
        await HomeWidget.saveWidgetData<String>('w_n$n', r.title);
      } else {
        await HomeWidget.saveWidgetData<String>('w_id$n', '');
      }
    }
    await HomeWidget.saveWidgetData<String>(
        'w_more', act.length > 4 ? '+${act.length - 4} more' : '');
    await HomeWidget.saveWidgetData<String>('w_date', dateShort(now));
    await HomeWidget.updateWidget(androidName: 'ReminderWidget');
  } catch (_) {}
}

// Called when a tick on the home screen widget is pressed (runs in background).
@pragma('vm:entry-point')
Future<void> widgetCallback(Uri? uri) async {
  if (uri == null || uri.host != 'done') return;
  final id = int.tryParse(uri.queryParameters['id'] ?? '');
  if (id == null) return;
  try {
    await initNotifications();
  } catch (_) {}
  await markDone(id);
}

// ============================================================
// Notifications / alarms
// (the main alarm is handled by the native engine, see native_alarm.dart)
// ============================================================
NotificationDetails softDetails() => const NotificationDetails(
      android: AndroidNotificationDetails(
        'soft_channel_v1',
        'Early alerts & summary',
        channelDescription: 'Heads-up before a reminder and daily summary',
        importance: Importance.high,
        priority: Priority.high,
      ),
    );

class Pl {
  final int id;
  final String sound;
  final String title;
  Pl(this.id, this.sound, this.title);

  static Pl? parse(String? s) {
    if (s == null) return null;
    final p = s.split('|');
    if (p.length < 3) return null;
    final id = int.tryParse(p[0]);
    if (id == null) return null;
    return Pl(id, p[1], p.sublist(2).join('|'));
  }
}

String payloadOf(Reminder r) => '${r.id}|${r.sound}|${r.title}';

String? startupError;

Future<void> initTimezone() async {
  tzdata.initializeTimeZones();
  try {
    final name = await FlutterTimezone.getLocalTimezone();
    tz.setLocalLocation(tz.getLocation(name));
  } catch (_) {
    // fallback: pick any zone whose current offset matches the phone's
    final off = DateTime.now().timeZoneOffset;
    for (final loc in tz.timeZoneDatabase.locations.values) {
      if (tz.TZDateTime.now(loc).timeZoneOffset == off) {
        tz.setLocalLocation(loc);
        break;
      }
    }
  }
}

Future<void> initNotifications() async {
  await initTimezone();
  await notif.initialize(
    const InitializationSettings(
        android: AndroidInitializationSettings('@drawable/ic_stat_bell')),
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
  final p = Pl.parse(r.payload);
  if (p == null) return;
  if (r.actionId == 'snooze') {
    await snooze(p.id, p.title, p.sound);
  } else if (r.actionId == 'done') {
    await markDone(p.id);
  }
}

Future<void> cancelFor(int id, {bool clearSnooze = true}) async {
  await notif.cancel(id); // old notification-style alarms from earlier app versions
  await notif.cancel(id + 500000);
  await Native.cancel(id);
  if (clearSnooze) {
    await notif.cancel(id + 900000);
    await Native.cancel(id + 900000);
  }
}

Future<void> schedule(Reminder r, {bool clearSnooze = true}) async {
  await cancelFor(r.id, clearSnooze: clearSnooze);
  if (r.done) return;
  final payload = payloadOf(r);
  final now = tz.TZDateTime.now(tz.local);
  final t = tz.TZDateTime.from(r.time, tz.local);
  DateTimeComponents? comp;
  if (r.repeat == 'daily') comp = DateTimeComponents.time;
  if (r.repeat == 'weekly') comp = DateTimeComponents.dayOfWeekAndTime;
  if (r.repeat == 'monthly') comp = DateTimeComponents.dayOfMonthAndTime;
  if (comp == null && !t.isAfter(now)) return;

  // Main alarm -> native engine (loops sound, full-screen page, survives reboot).
  await Native.schedule(
    id: r.id,
    rid: r.id,
    time: r.repeat == 'none' ? r.time : nextOcc(r),
    title: r.title,
    note: r.note,
    sound: r.sound,
    repeat: r.repeat,
  );

  // Early alert stays a normal soft notification.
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

// Re-registers every alarm. Runs at app start (also migrates alarms from older versions).
Future<void> rescheduleAll() async {
  final l = await Store.load();
  for (final r in l) {
    await schedule(r, clearSnooze: false);
  }
}

Future<void> snooze(int id, String title, String sound, {int mins = 10}) async {
  await Native.snooze(id, title, '', sound, mins);
}

// Snooze pressed on the alarm page: native stops the ringing and sets a one-shot alarm.
// Future repeats are already scheduled by the native engine.
Future<void> snoozeFromDialog(Pl p, {int mins = 10}) async {
  await Native.snooze(p.id, p.title, '', p.sound, mins);
}

Future<void> markDone(int id, {DateTime? at}) async {
  final l = await Store.load();
  final i = l.indexWhere((e) => e.id == id);
  if (i < 0) return;
  final r = l[i];
  final nowIso = (at ?? DateTime.now()).toIso8601String();
  r.lastDone = nowIso;
  if (r.cat == 'Medicine') r.log.add(nowIso);
  if (r.repeat == 'none') r.done = true;
  await Store.save(l);
  await notif.cancel(id);
  await notif.cancel(id + 900000);
  await Native.stop(id);
  await Native.cancel(id + 900000);
  if (r.repeat != 'none') await schedule(r);
  reloadTick.value++;
}

Future<void> testSound(String s) => Native.preview(s);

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
// Voice text -> title + time + repeat (Bangla / Banglish / English)
// ============================================================
class Parsed {
  final String title;
  final DateTime time;
  final String repeat;
  Parsed(this.title, this.time, [this.repeat = 'none']);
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

  // 2) repeat words
  var rep = 'none';
  if (has(r'protimash|প্রতি মাস|every ?month|monthly')) {
    rep = 'monthly';
  } else if (has(r'protishoptaha|প্রতি সপ্তাহ|every ?week|weekly')) {
    rep = 'weekly';
  } else if (has(r'protidin|প্রতিদিন|(?<![a-z])roj(?![a-z])|রোজ|every ?day|daily')) {
    rep = 'daily';
  }

  // 3) day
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

  // 4) part of day
  final isMorning = has(r'shokal|sokal|সকাল|morning');
  final isNoon = has(r'dupur|দুপুর|noon|afternoon');
  final isEve = has(r'bikel|bikal|বিকাল|বিকেল|evening|sondh|সন্ধ্যা');
  final isNight = has(r'raat|রাত|night');
  final hasPeriod = isMorning || isNoon || isEve || isNight;
  final sare = has(r'(?<![a-z])(sare|share)(?![a-z])|সাড়ে');

  var t = s.replaceAll(
      RegExp(
          r'protimash|প্রতি মাস|every ?month|monthly|protishoptaha|প্রতি সপ্তাহ|every ?week|weekly|protidin|প্রতিদিন|(?<![a-z])roj(?![a-z])|রোজ|every ?day|daily|(?<![a-z])(porshu|kalke|kal|tomorrow|ajke|aj|today)(?![a-z])|পরশু|কালকে|(?<![সি])কাল|আজকে|আজ|shokal|sokal|সকাল|morning|dupur|দুপুর|noon|afternoon|bikel|bikal|বিকাল|বিকেল|evening|sondha|সন্ধ্যা|raat|রাত|night|(?<![a-z])(sare|share)(?![a-z])|সাড়ে'),
      ' ');

  // 5) clock time
  final tm = RegExp(r'(\d{1,2})(?:[:.](\d{1,2}))?\s*((?:am|pm|tay|ta|te)(?![a-z])|টায়|টার|টা)?')
      .firstMatch(t);

  if (tm == null || !(tm.group(3) != null || tm.group(2) != null || hasPeriod)) {
    final dt = DateTime(now.year, now.month, now.day + off, now.hour + 1, 0);
    return Parsed(_clean(t, raw), dt, rep);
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
  return Parsed(_clean(t, raw), dt, rep);
}

// ============================================================
// App
// ============================================================
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  Native.init();
  Native.onRing = (payload, bg) {
    if (bg) alarmLaunch = true;
    ringing.value = payload;
  };
  try {
    await initNotifications();
  } catch (e) {
    startupError = 'Notifications setup failed: $e';
  }
  try {
    final p = await SharedPreferences.getInstance();
    darkMode.value = p.getBool('dark') ?? false;
    bigFont.value = p.getBool('big') ?? false;
    if (p.getBool('summary') ?? false) await setSummary(true);
  } catch (e) {
    startupError = '${startupError ?? ''}\nSettings load failed: $e';
  }
  try {
    // app was started by a ringing alarm
    final m = await Native.ringingNow();
    if (m != null) {
      ringing.value = '${m['rid']}|${m['sound']}|${m['title']}';
      alarmLaunch = m['bg'] == true;
    }
  } catch (_) {}
  try {
    await rescheduleAll();
  } catch (_) {}
  try {
    await HomeWidget.registerInteractivityCallback(widgetCallback);
  } catch (_) {}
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
          title: 'NudgeNote',
          debugShowCheckedModeBanner: false,
          themeMode: dark ? ThemeMode.dark : ThemeMode.light,
          theme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: indigo),
            scaffoldBackgroundColor: const Color(0xFFF6F5F1),
          ),
          darkTheme: ThemeData(
            useMaterial3: true,
            colorScheme: ColorScheme.fromSeed(seedColor: indigo, brightness: Brightness.dark),
            scaffoldBackgroundColor: const Color(0xFF0E1117),
          ),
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
  bool showDone = false;
  final TextEditingController qc = TextEditingController();
  Timer? ticker;
  Timer? poller;
  bool ringingOpen = false;
  StreamSubscription<Uri?>? wsub;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    reloadTick.addListener(load);
    ringing.addListener(showRinging);
    Native.onPoll = processNative;
    ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
    // checks every 3 s that a ringing alarm always has its full-screen page
    poller = Timer.periodic(const Duration(seconds: 3), (_) => processNative());
    load();
    startup();
    processNative();
    try {
      HomeWidget.initiallyLaunchedFromHomeWidget().then(widgetUri);
      wsub = HomeWidget.widgetClicked.listen(widgetUri);
    } catch (_) {}
    WidgetsBinding.instance.addPostFrameCallback((_) => showRinging());
  }

  @override
  void dispose() {
    ticker?.cancel();
    poller?.cancel();
    wsub?.cancel();
    Native.onPoll = null;
    WidgetsBinding.instance.removeObserver(this);
    reloadTick.removeListener(load);
    ringing.removeListener(showRinging);
    qc.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      load();
      processNative();
    }
  }

  // first launch: create the offline account, then ask for permissions
  Future<void> startup() async {
    await ProfileStore.load();
    NoteStore.load().then(pushNoteWidget);
    if (profile.value == null && mounted) {
      await Navigator.of(context).push<bool>(MaterialPageRoute<bool>(
        fullscreenDialog: true,
        builder: (_) => const ProfilePage(first: true),
      ));
    }
    if (mounted) setState(() {});
    await askPermissions();
  }

  Future<void> openNotes({int? openId, bool createNew = false}) async {
    final r = await Navigator.of(context).push<String>(MaterialPageRoute<String>(
      builder: (_) => NotesPage(openId: openId, createNew: createNew),
    ));
    // "Set reminder" was pressed on a note
    if (r != null && r.isNotEmpty) openEditor(title: r);
  }

  Future<void> askPermissions() async {
    final a = notif.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    await a?.requestNotificationsPermission();
    await a?.requestExactAlarmsPermission();
    // first run: show the alarm permission checklist once
    final sp = await SharedPreferences.getInstance();
    if (!(sp.getBool('permShown') ?? false) && mounted) {
      await sp.setBool('permShown', true);
      await showAlarmPermissions(context);
    }
  }

  // Handles Done pressed on the notification while the app was closed,
  // and makes sure the alarm page is shown whenever an alarm is ringing.
  Future<void> processNative() async {
    try {
      for (final a in await Native.takeActions()) {
        final p = a.split(':'); // done:<reminderId>:<millis>
        if (p.length >= 2 && p[0] == 'done') {
          final id = int.tryParse(p[1]);
          final ms = p.length > 2 ? int.tryParse(p[2]) : null;
          if (id != null) {
            await markDone(id, at: ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms));
          }
        }
      }
      final m = await Native.ringingNow();
      if (m != null && !ringingOpen) {
        ringing.value = '${m['rid']}|${m['sound']}|${m['title']}';
      }
    } catch (_) {}
  }

  Future<void> load() async {
    final l = await Store.load();
    l.sort((a, b) {
      if (a.done != b.done) return a.done ? 1 : -1;
      return nextOcc(a).compareTo(nextOcc(b));
    });
    await pushWidget(l);
    if (mounted) setState(() => items = l);
  }

  void snack(String msg, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), action: action));
  }

  void widgetUri(Uri? u) {
    if (u == null || !mounted) return;
    if (u.host == 'add') {
      WidgetsBinding.instance.addPostFrameCallback((_) => openEditor());
    } else if (u.host == 'note' || u.host == 'newnote') {
      final id = int.tryParse(u.queryParameters['id'] ?? '');
      WidgetsBinding.instance
          .addPostFrameCallback((_) => openNotes(openId: id, createNew: u.host == 'newnote'));
    }
  }

  void showRinging() {
    final raw = ringing.value;
    if (raw == null || !mounted) return;
    ringing.value = null;
    if (ringingOpen) return;
    final p = Pl.parse(raw);
    if (p == null || p.id == 0) return;
    final st = WidgetsBinding.instance.lifecycleState;
    final closeApp = alarmLaunch || (st != null && st != AppLifecycleState.resumed);
    alarmLaunch = false;
    ringingOpen = true;
    Navigator.of(context)
        .push(MaterialPageRoute<void>(
          fullscreenDialog: true,
          builder: (_) => RingingPage(p: p, closeApp: closeApp),
        ))
        .then((_) => ringingOpen = false);
  }

  // ---------- actions ----------
  Future<void> voiceFlow() async {
    final text = await showDialog<String>(context: context, builder: (_) => const VoiceDialog());
    if (text == null || text.trim().isEmpty) return;
    final p = parseText(text);
    await openEditor(title: p.title, time: p.time, repeat: p.repeat);
  }

  void quickSubmit(String v) {
    final t = v.trim();
    if (t.isEmpty) return;
    qc.clear();
    FocusScope.of(context).unfocus();
    final p = parseText(t);
    openEditor(title: p.title, time: p.time, repeat: p.repeat);
  }

  Future<void> openEditor({Reminder? existing, String? title, DateTime? time, String? repeat}) async {
    final r = await Navigator.of(context).push<Reminder>(MaterialPageRoute<Reminder>(
      builder: (_) => EditorPage(existing: existing, title: title, time: time, repeat: repeat),
    ));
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
    snack('Set for ${fmt(nextOcc(r))}');
  }

  Future<void> complete(Reminder r) async {
    final snap = jsonEncode(r.toJson());
    await markDone(r.id);
    snack('"${r.title}" done', action: SnackBarAction(label: 'Undo', onPressed: () => restore(snap)));
  }

  Future<void> restore(String snap) async {
    final r = Reminder.fromJson(jsonDecode(snap) as Map<String, dynamic>);
    final l = await Store.load();
    final i = l.indexWhere((e) => e.id == r.id);
    if (i >= 0) {
      l[i] = r;
    } else {
      l.add(r);
    }
    await Store.save(l);
    await schedule(r);
    await load();
  }

  Future<void> pushBack(Reminder r) async {
    final l = await Store.load();
    final i = l.indexWhere((e) => e.id == r.id);
    if (i < 0) return;
    final base = l[i].time.isAfter(DateTime.now()) ? l[i].time : DateTime.now();
    l[i].time = base.add(const Duration(minutes: 10));
    await Store.save(l);
    await schedule(l[i]);
    await load();
    snack('Moved to ${clock(l[i].time)}');
  }

  Future<void> remove(Reminder r) async {
    final snap = jsonEncode(r.toJson());
    setState(() => items.removeWhere((e) => e.id == r.id));
    final l = await Store.load();
    l.removeWhere((e) => e.id == r.id);
    await Store.save(l);
    await cancelFor(r.id);
    snack('Deleted', action: SnackBarAction(label: 'Undo', onPressed: () => restore(snap)));
  }

  Future<String> backupJson(List<Reminder> l) async => jsonEncode({
        'app': 'nudgenote',
        'v': 2,
        'reminders': l.map((e) => e.toJson()).toList(),
        'notes': (await NoteStore.load()).map((e) => e.toJson()).toList(),
        'profile': profile.value?.toJson(),
      });

  Future<void> backup() async {
    final l = await Store.load();
    await Clipboard.setData(ClipboardData(text: await backupJson(l)));
    snack('Backup copied (${l.length} reminders).');
  }

  Future<void> exportFile() async {
    try {
      final l = await Store.load();
      final f = File('${Directory.systemTemp.path}/nudgenote-backup.json');
      await f.writeAsString(await backupJson(l));
      await Share.shareXFiles([XFile(f.path, mimeType: 'application/json')],
          subject: 'NudgeNote backup');
    } catch (e) {
      snack('Could not export: $e');
    }
  }

  Future<void> importFile() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
      if (res == null || res.files.isEmpty) return;
      final bytes = res.files.single.bytes;
      if (bytes == null) {
        snack('Could not read that file');
        return;
      }
      await restoreFromText(utf8.decode(bytes));
    } catch (e) {
      snack('Could not import: $e');
    }
  }

  Future<void> restoreBackup() async {
    final d = await Clipboard.getData('text/plain');
    await restoreFromText(d?.text ?? '');
  }

  Future<void> restoreFromText(String text) async {
    try {
      final m = jsonDecode(text) as Map<String, dynamic>;
      final list = (m['reminders'] as List)
          .map((e) => Reminder.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Restore backup?'),
          content: Text('This will replace your current reminders with ${list.length} from the backup.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Restore')),
          ],
        ),
      );
      if (ok != true) return;
      // remove the alarms of the reminders that are being replaced
      for (final old in await Store.load()) {
        await cancelFor(old.id);
      }
      await Store.save(list);
      if (m['notes'] is List) {
        await NoteStore.save((m['notes'] as List)
            .map((e) => Note.fromJson(Map<String, dynamic>.from(e as Map)))
            .toList());
      }
      if (m['profile'] is Map) {
        await ProfileStore.save(Profile.fromJson(Map<String, dynamic>.from(m['profile'] as Map)));
      }
      final p = await SharedPreferences.getInstance();
      final mx = list.fold<int>(100, (a, e) => e.id > a ? e.id : a);
      if ((p.getInt('nextId') ?? 100) < mx) await p.setInt('nextId', mx);
      await notif.cancelAll();
      if (p.getBool('summary') ?? false) await setSummary(true);
      for (final r in list) {
        await schedule(r);
      }
      await load();
      snack('Restored ${list.length} reminders');
    } catch (_) {
      snack('No valid backup found');
    }
  }

  Future<void> openSettings() async {
    final p = await SharedPreferences.getInstance();
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: CircleAvatar(
                    backgroundColor: indigo,
                    foregroundColor: Colors.white,
                    child: Text(profile.value?.initial ?? '?'),
                  ),
                  title: Text(profile.value?.name ?? 'Create account'),
                  subtitle: Text(profile.value?.summary ?? ''),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () async {
                    Navigator.pop(ctx);
                    await Navigator.of(context).push<bool>(
                        MaterialPageRoute<bool>(builder: (_) => const ProfilePage()));
                    if (mounted) setState(() {});
                  },
                ),
                const Divider(),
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
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('Alarm permissions'),
                  subtitle: const Text('Overlay, full-screen, battery'),
                  onTap: () {
                    Navigator.pop(ctx);
                    showAlarmPermissions(context);
                  },
                ),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.ios_share),
                  title: const Text('Export backup file'),
                  subtitle: const Text('Send to WhatsApp, Gmail, Drive or save to Files'),
                  onTap: () {
                    Navigator.pop(ctx);
                    exportFile();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.file_open_outlined),
                  title: const Text('Import backup file'),
                  onTap: () {
                    Navigator.pop(ctx);
                    importFile();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.copy),
                  title: const Text('Copy backup text'),
                  onTap: () {
                    Navigator.pop(ctx);
                    backup();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.restore),
                  title: const Text('Restore from copied text'),
                  onTap: () {
                    Navigator.pop(ctx);
                    restoreBackup();
                  },
                ),
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Tip: for reliable alarms set Battery to "Unrestricted" for this app and allow "Alarms & reminders" in phone settings. To add the home screen widget: long-press the home screen, Widgets, NudgeNote.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------- UI pieces ----------
  Widget label(String s) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
        child: Text(s,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600, color: muted(context))),
      );

  Widget nextCard(Reminder? r) {
    if (r == null) {
      return Container(
        padding: const EdgeInsets.all(22),
        decoration: BoxDecoration(color: indigo, borderRadius: BorderRadius.circular(24)),
        child: const Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('All clear 🎉',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: Colors.white)),
            SizedBox(height: 6),
            Text('Tap the mic, type below, or press + to add a reminder.',
                style: TextStyle(fontSize: 14, color: Color(0xFFE0E7FF))),
          ],
        ),
      );
    }
    final t = nextOcc(r);
    final today = _sameDay(t, DateTime.now());
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(color: indigo, borderRadius: BorderRadius.circular(24)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('NEXT UP · ${relTime(t).toUpperCase()}',
              style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.8,
                  color: Color(0xFFE0E7FF))),
          const SizedBox(height: 4),
          Text(r.title,
              style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white)),
          Text(clock(t),
              style: const TextStyle(
                  fontSize: 44, fontWeight: FontWeight.w700, letterSpacing: -1, color: Colors.white)),
          if (!today)
            Text(dateShort(t), style: const TextStyle(fontSize: 14, color: Color(0xFFE0E7FF))),
          if (r.note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(r.note, style: const TextStyle(fontSize: 14, color: Color(0xFFE0E7FF))),
            ),
          const SizedBox(height: 14),
          Row(children: [
            FilledButton(
              onPressed: () => complete(r),
              style: FilledButton.styleFrom(
                  backgroundColor: Colors.white, foregroundColor: const Color(0xFF3730A3)),
              child: const Text('Done'),
            ),
            const SizedBox(width: 10),
            FilledButton(
              onPressed: r.repeat == 'none' ? () => pushBack(r) : () => openEditor(existing: r),
              style: FilledButton.styleFrom(
                  backgroundColor: const Color(0xFF6366F1), foregroundColor: Colors.white),
              child: Text(r.repeat == 'none' ? '+10 min' : 'Edit'),
            ),
          ]),
        ],
      ),
    );
  }

  Widget tile(Reminder r, {bool isDone = false}) {
    final color = cats[r.cat] ?? Colors.grey;
    final t = nextOcc(r);
    final now = DateTime.now();
    final overdue =
        !isDone && r.repeat == 'none' && t.isBefore(now.subtract(const Duration(minutes: 1)));
    final parts = <String>[];
    if (!_sameDay(t, now)) parts.add(dateShort(t));
    if (r.repeat != 'none') parts.add(repLabel[r.repeat] ?? '');
    parts.add(r.cat);
    if (r.pre > 0) parts.add('${r.pre}m early');
    final doneToday = r.repeat != 'none' &&
        r.lastDone != null &&
        _sameDay(DateTime.parse(r.lastDone!), now);
    if (doneToday) parts.add('✓ done today');
    final red = Colors.red.shade400;
    return Dismissible(
      key: ValueKey('t${r.id}'),
      background: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(18)),
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.only(left: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      secondaryBackground: Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(18)),
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      ),
      onDismissed: (_) => remove(r),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: cardColor(context),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => openEditor(existing: r),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
              child: Row(children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: color.withOpacity(0.14),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(catIcons[r.cat] ?? Icons.alarm, color: color),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            decoration: isDone ? TextDecoration.lineThrough : null,
                          )),
                      Text(parts.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: muted(context))),
                      if (r.note.isNotEmpty)
                        Text(r.note,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: 13, fontStyle: FontStyle.italic, color: muted(context))),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Text(clock(t),
                    style: TextStyle(
                        fontSize: 15, fontWeight: FontWeight.w600, color: overdue ? red : null)),
                if (!isDone)
                  IconButton(
                    icon: Icon(Icons.check_circle_outline, color: muted(context)),
                    tooltip: 'Done',
                    onPressed: () => complete(r),
                  )
                else
                  const SizedBox(width: 12),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  String greeting() {
    final h = DateTime.now().hour;
    final g = h < 12 ? 'Good morning' : (h < 17 ? 'Good afternoon' : 'Good evening');
    final n = profile.value?.firstName ?? '';
    return n.isEmpty ? g : '$g, $n';
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final active = items.where((e) => !e.done).toList();
    final done = items.where((e) => e.done).toList();
    final next = active.isNotEmpty ? active.first : null;
    final rest = active.skip(1).toList();
    final today = rest.where((e) => _sameDay(nextOcc(e), now) || nextOcc(e).isBefore(now)).toList();
    final later = rest.where((e) => !today.contains(e)).toList();

    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            ListView(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(greeting(), style: TextStyle(fontSize: 14, color: muted(context))),
                        const Text('Today',
                            style: TextStyle(
                                fontSize: 32, fontWeight: FontWeight.w700, letterSpacing: -0.5)),
                      ],
                    ),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      IconButton.filled(
                        onPressed: () => openNotes(),
                        tooltip: 'Notes',
                        style: IconButton.styleFrom(
                          backgroundColor: cardColor(context),
                          foregroundColor: Theme.of(context).colorScheme.onSurface,
                        ),
                        icon: const Icon(Icons.sticky_note_2_outlined),
                      ),
                      const SizedBox(width: 8),
                      IconButton.filled(
                        onPressed: openSettings,
                        tooltip: 'Settings',
                        style: IconButton.styleFrom(
                          backgroundColor: cardColor(context),
                          foregroundColor: Theme.of(context).colorScheme.onSurface,
                        ),
                        icon: const Icon(Icons.menu),
                      ),
                    ]),
                  ],
                ),
                if (startupError != null)
                  Container(
                    margin: const EdgeInsets.only(top: 12),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: Colors.red.withOpacity(0.12), borderRadius: BorderRadius.circular(12)),
                    child: SelectableText('Setup problem (send this to Claude):\n$startupError',
                        style: const TextStyle(fontSize: 12)),
                  ),
                const SizedBox(height: 16),
                nextCard(next),
                if (today.isNotEmpty) label('Later today'),
                ...today.map((r) => tile(r)),
                if (later.isNotEmpty) label('Upcoming'),
                ...later.map((r) => tile(r)),
                if (done.isNotEmpty)
                  InkWell(
                    onTap: () => setState(() => showDone = !showDone),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 14, 4, 8),
                      child: Row(children: [
                        Text('Done · ${done.length}',
                            style: TextStyle(
                                fontSize: 14, fontWeight: FontWeight.w600, color: muted(context))),
                        Icon(showDone ? Icons.expand_less : Icons.expand_more, color: muted(context)),
                      ]),
                    ),
                  ),
                if (showDone) ...done.map((r) => tile(r, isDone: true)),
              ],
            ),
            Positioned(
              left: 20,
              right: 20,
              bottom: 16,
              child: Material(
                color: cardColor(context),
                elevation: 6,
                shadowColor: Colors.black38,
                borderRadius: BorderRadius.circular(32),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(22, 8, 8, 8),
                  child: Row(children: [
                    Expanded(
                      child: TextField(
                        controller: qc,
                        textInputAction: TextInputAction.done,
                        onSubmitted: quickSubmit,
                        decoration: InputDecoration.collapsed(
                          hintText: 'Type or speak a reminder…',
                          hintStyle: TextStyle(color: muted(context)),
                        ),
                      ),
                    ),
                    IconButton.filledTonal(
                      onPressed: () => openEditor(),
                      tooltip: 'Add reminder',
                      icon: const Icon(Icons.add),
                    ),
                    const SizedBox(width: 6),
                    IconButton.filled(
                      onPressed: voiceFlow,
                      tooltip: 'Speak',
                      style: IconButton.styleFrom(backgroundColor: indigo),
                      icon: const Icon(Icons.mic, color: Colors.white),
                    ),
                  ]),
                ),
              ),
            ),
          ],
        ),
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
          const Text('e.g. kal shokal 9tay doctor / protidin raat 10tay ouushudh',
              textAlign: TextAlign.center, style: TextStyle(fontSize: 12)),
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
// Add / edit page (Editor B)
// ============================================================
class EditorPage extends StatefulWidget {
  final Reminder? existing;
  final String? title;
  final DateTime? time;
  final String? repeat;
  const EditorPage({super.key, this.existing, this.title, this.time, this.repeat});
  @override
  State<EditorPage> createState() => _EditorPageState();
}

class _EditorPageState extends State<EditorPage> {
  late TextEditingController tc;
  late TextEditingController nc;
  late DateTime time;
  String repeat = 'none';
  String cat = 'Work';
  String sound = 'default';
  String soundName = '';
  int pre = 0;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    tc = TextEditingController(text: e?.title ?? widget.title ?? '');
    nc = TextEditingController(text: e?.note ?? '');
    // for repeating reminders show the next time it will ring, not the day it was created
    time = e != null
        ? nextOcc(e)
        : (widget.time ?? DateTime.now().add(const Duration(hours: 1)));
    repeat = e?.repeat ?? widget.repeat ?? 'none';
    cat = e?.cat ?? 'Work';
    pre = e?.pre ?? 0;
    sound = e?.sound ?? 'default';
    soundName = e?.soundName ?? '';
  }

  @override
  void dispose() {
    tc.dispose();
    nc.dispose();
    super.dispose();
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

  Future<void> pickSound() async {
    final v = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (c) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ...sounds.entries.map((e) => ListTile(
                    title: Text(e.value),
                    leading: Icon(
                        sound == e.key ? Icons.radio_button_checked : Icons.radio_button_off),
                    trailing: IconButton(
                      icon: const Icon(Icons.volume_up),
                      tooltip: 'Test',
                      onPressed: () => Native.preview(e.key),
                    ),
                    onTap: () => Navigator.pop(c, e.key),
                  )),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.library_music_outlined),
                title: const Text('Phone ringtones & alarms'),
                subtitle: const Text('Use any sound from your phone library'),
                onTap: () => Navigator.pop(c, '@ringtone'),
              ),
              ListTile(
                leading: const Icon(Icons.audio_file_outlined),
                title: const Text('Choose my own audio file'),
                subtitle: const Text('MP3, WAV, M4A...'),
                onTap: () => Navigator.pop(c, '@file'),
              ),
            ],
          ),
        ),
      ),
    );
    await Native.stopPreview();
    if (v == null) return;
    if (v == '@ringtone') {
      final r = await Native.pickRingtone(sound.startsWith('sys:') ? sound.substring(4) : null);
      if (r != null) {
        setState(() {
          sound = 'sys:${r['uri']}';
          soundName = r['name']!;
        });
      }
    } else if (v == '@file') {
      final r = await Native.pickAudioFile();
      if (r != null) {
        setState(() {
          sound = r['key']!;
          soundName = r['name']!;
        });
      }
    } else {
      setState(() {
        sound = v;
        soundName = '';
      });
    }
  }

  Future<void> pickPre() async {
    final v = await showModalBottomSheet<int>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [0, 5, 10, 30]
              .map((m) => ListTile(
                    title: Text(m == 0 ? 'Off' : '$m min before'),
                    leading: Icon(pre == m ? Icons.radio_button_checked : Icons.radio_button_off),
                    onTap: () => Navigator.pop(c, m),
                  ))
              .toList(),
        ),
      ),
    );
    if (v != null) setState(() => pre = v);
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
    r.note = nc.text.trim();
    r.time = time;
    r.repeat = repeat;
    r.cat = cat;
    r.pre = pre;
    r.sound = sound;
    r.soundName = soundName;
    Navigator.pop(context, r);
  }

  Widget panel(Widget child, {EdgeInsets padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 14)}) =>
      Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: padding,
        decoration: BoxDecoration(color: cardColor(context), borderRadius: BorderRadius.circular(18)),
        child: child,
      );

  Widget sub(String s) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(s, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: muted(context))),
      );

  Widget linkRow(String label, String value, VoidCallback onTap) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 14),
          child: Row(children: [
            Text(label, style: const TextStyle(fontSize: 15)),
            const Spacer(),
            Flexible(
              child: Text('$value ›',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15, color: muted(context))),
            ),
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final editing = widget.existing != null;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
              child: Row(children: [
                IconButton.filled(
                  onPressed: () => Navigator.pop(context),
                  tooltip: 'Back',
                  style: IconButton.styleFrom(
                    backgroundColor: cardColor(context),
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                  ),
                  icon: const Icon(Icons.arrow_back),
                ),
                Expanded(
                  child: Center(
                    child: Text(editing ? 'Edit reminder' : 'New reminder',
                        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(width: 40),
              ]),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
                children: [
                  Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(color: indigo, borderRadius: BorderRadius.circular(24)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextField(
                          controller: tc,
                          textCapitalization: TextCapitalization.sentences,
                          cursorColor: Colors.white,
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: Colors.white),
                          decoration: const InputDecoration(
                            hintText: 'Reminder name',
                            hintStyle: TextStyle(color: Color(0xFFC7D2FE)),
                            enabledBorder:
                                UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFFA5B4FC), width: 1.5)),
                            focusedBorder:
                                UnderlineInputBorder(borderSide: BorderSide(color: Colors.white, width: 2)),
                          ),
                        ),
                        const SizedBox(height: 12),
                        InkWell(
                          onTap: pickTime,
                          child: Text(clock(time),
                              style: const TextStyle(
                                  fontSize: 48, fontWeight: FontWeight.w700, letterSpacing: -1, color: Colors.white)),
                        ),
                        InkWell(
                          onTap: pickDate,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 6),
                            child: Text('${dateShort(time)} · tap to change',
                                style: const TextStyle(fontSize: 14, color: Color(0xFFE0E7FF))),
                          ),
                        ),
                      ],
                    ),
                  ),
                  panel(Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      sub('Repeat'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: repLabel.entries
                            .map((e) => ChoiceChip(
                                  label: Text(e.value),
                                  selected: repeat == e.key,
                                  onSelected: (_) => setState(() => repeat = e.key),
                                ))
                            .toList(),
                      ),
                      if (repeat == 'monthly')
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text('Repeats on day ${time.day} of every month',
                              style: TextStyle(fontSize: 12, color: muted(context))),
                        ),
                    ],
                  )),
                  panel(Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      sub('Category'),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: cats.keys
                            .map((c) => ChoiceChip(
                                  avatar: Container(
                                    width: 10,
                                    height: 10,
                                    decoration: BoxDecoration(color: cats[c], shape: BoxShape.circle),
                                  ),
                                  label: Text(c),
                                  showCheckmark: false,
                                  selected: cat == c,
                                  onSelected: (_) => setState(() {
                                    cat = c;
                                    if (c == 'Medicine' && repeat == 'none') repeat = 'daily';
                                  }),
                                ))
                            .toList(),
                      ),
                    ],
                  )),
                  panel(
                    Column(
                      children: [
                        linkRow('Alarm sound', soundLabel(sound, soundName), pickSound),
                        const Divider(height: 1),
                        linkRow('Early alert', pre == 0 ? 'Off' : '$pre min', pickPre),
                        const Divider(height: 1),
                        TextField(
                          controller: nc,
                          minLines: 1,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            hintText: 'Add a note (optional)',
                            border: InputBorder.none,
                            contentPadding: EdgeInsets.symmetric(vertical: 14),
                          ),
                        ),
                      ],
                    ),
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
              child: SizedBox(
                width: double.infinity,
                height: 56,
                child: FilledButton(
                  onPressed: save,
                  style: FilledButton.styleFrom(backgroundColor: indigo, foregroundColor: Colors.white),
                  child: const Text('Save reminder', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// Full-screen alarm page (swipe up to mark done)
// ============================================================
class RingingPage extends StatefulWidget {
  final Pl p;
  final bool closeApp;
  const RingingPage({super.key, required this.p, required this.closeApp});
  @override
  State<RingingPage> createState() => _RingingPageState();
}

class _RingingPageState extends State<RingingPage> {
  double drag = 0;
  Reminder? rem;
  Timer? watch;
  bool busy = false;
  bool closing = false;

  @override
  void initState() {
    super.initState();
    Store.load().then((l) {
      final i = l.indexWhere((e) => e.id == widget.p.id);
      if (i >= 0 && mounted) setState(() => rem = l[i]);
    });
    // Close this page by itself if the alarm was stopped from the notification (Done / Snooze).
    watch = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (busy || closing) return;
      final m = await Native.ringingNow();
      if (m == null) leave();
    });
  }

  @override
  void dispose() {
    watch?.cancel();
    super.dispose();
  }

  void leave() {
    if (closing || !mounted) return;
    closing = true;
    if (widget.closeApp) {
      SystemNavigator.pop();
    } else {
      Navigator.of(context).pop();
    }
  }

  Future<void> finish(Future<void> Function() action) async {
    if (closing || busy) return;
    busy = true;
    await action();
    leave();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.p;
    final r = rem;
    const soft = Color(0xFFE0E7FF);
    return Scaffold(
      body: Container(
        width: double.infinity,
        height: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF4F46E5), Color(0xFF312E81)],
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(28, 32, 28, 16),
            child: Column(
              children: [
                SizedBox(
                  width: 220,
                  height: 220,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 220,
                        height: 220,
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, border: Border.all(color: Colors.white24, width: 1.5)),
                      ),
                      Container(
                        width: 160,
                        height: 160,
                        decoration: const BoxDecoration(shape: BoxShape.circle, color: Color(0x14FFFFFF)),
                      ),
                      Container(
                        width: 96,
                        height: 96,
                        decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white),
                        child: const Icon(Icons.notifications_active, size: 44, color: indigo),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                Text(r == null ? 'REMINDER' : 'REMINDER · ${r.cat.toUpperCase()}',
                    style: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w600, letterSpacing: 1, color: soft)),
                const SizedBox(height: 8),
                Text(p.title,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        fontSize: 36, fontWeight: FontWeight.w700, letterSpacing: -0.5, color: Colors.white)),
                const SizedBox(height: 6),
                Text(clock(r?.time ?? DateTime.now()),
                    style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: soft)),
                if (r != null && r.note.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Text(r.note,
                        textAlign: TextAlign.center, style: const TextStyle(fontSize: 16, color: soft)),
                  ),
                const Spacer(),
                const Text('Snooze for', style: TextStyle(fontSize: 13, color: soft)),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [5, 10, 30]
                      .map((m) => Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 5),
                            child: FilledButton(
                              onPressed: () => finish(() => snoozeFromDialog(p, mins: m)),
                              style: FilledButton.styleFrom(
                                backgroundColor: Colors.white.withOpacity(0.18),
                                foregroundColor: Colors.white,
                                minimumSize: const Size(0, 44),
                              ),
                              child: Text('$m min'),
                            ),
                          ))
                      .toList(),
                ),
                const SizedBox(height: 16),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onVerticalDragUpdate: (d) =>
                      setState(() => drag = (drag + d.delta.dy).clamp(-300.0, 0.0).toDouble()),
                  onVerticalDragEnd: (d) {
                    if (drag < -110 || (d.primaryVelocity ?? 0) < -700) {
                      finish(() => markDone(p.id));
                    } else {
                      setState(() => drag = 0);
                    }
                  },
                  child: Transform.translate(
                    offset: Offset(0, drag),
                    child: Opacity(
                      opacity: (1 + drag / 300).clamp(0.25, 1.0).toDouble(),
                      child: const SizedBox(
                        width: double.infinity,
                        height: 120,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.end,
                          children: [
                            Icon(Icons.keyboard_arrow_up, size: 30, color: Colors.white38),
                            Icon(Icons.keyboard_arrow_up, size: 30, color: Colors.white70),
                            Icon(Icons.keyboard_arrow_up, size: 30, color: Colors.white),
                            SizedBox(height: 4),
                            Text('Swipe up to mark done',
                                style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
