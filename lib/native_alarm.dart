import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

/// Thin wrapper around the native alarm engine (Kotlin side).
/// Every call is wrapped in try/catch so a missing channel never crashes the app
/// (for example inside the home-widget background isolate).
class Native {
  static const MethodChannel _ch = MethodChannel('remindery/alarm');

  /// Called when an alarm starts ringing: payload is "id|sound|title".
  static void Function(String payload, bool background)? onRing;

  /// Called when native wants Dart to refresh (alarm started/stopped, action pressed).
  static VoidCallback? onPoll;

  static void init() {
    _ch.setMethodCallHandler((call) async {
      try {
        if (call.method == 'ring') {
          final m = Map<String, dynamic>.from(call.arguments as Map);
          onRing?.call('${m['rid']}|${m['sound']}|${m['title']}', m['bg'] == true);
        } else if (call.method == 'poll') {
          onPoll?.call();
        }
      } catch (_) {}
      return null;
    });
  }

  static Future<void> schedule({
    required int id,
    required int rid,
    required DateTime time,
    required String title,
    required String note,
    required String sound,
    required String repeat,
  }) async {
    try {
      await _ch.invokeMethod('schedule', {
        'id': id,
        'rid': rid,
        'time': time.millisecondsSinceEpoch,
        'title': title,
        'note': note,
        'sound': sound,
        'repeat': repeat,
      });
    } catch (_) {}
  }

  static Future<void> cancel(int id) async {
    try {
      await _ch.invokeMethod('cancel', {'id': id});
    } catch (_) {}
  }

  /// Stops the ringing sound, only if this reminder is the one ringing.
  static Future<void> stop(int rid) async {
    try {
      await _ch.invokeMethod('stop', {'rid': rid});
    } catch (_) {}
  }

  static Future<void> snooze(int rid, String title, String note, String sound, int mins) async {
    try {
      await _ch.invokeMethod('snooze',
          {'rid': rid, 'title': title, 'note': note, 'sound': sound, 'mins': mins});
    } catch (_) {}
  }

  /// null when nothing is ringing, otherwise {rid, title, sound, bg}.
  static Future<Map<String, dynamic>?> ringingNow() async {
    try {
      final r = await _ch.invokeMethod<Map>('ringingNow');
      return r == null ? null : Map<String, dynamic>.from(r);
    } catch (_) {
      return null;
    }
  }

  /// Actions pressed on the alarm notification while the app was closed: "done:<id>:<millis>".
  static Future<List<String>> takeActions() async {
    try {
      final r = await _ch.invokeMethod<List>('takeActions');
      return (r ?? []).map((e) => e.toString()).toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> preview(String sound) async {
    try {
      await _ch.invokeMethod('preview', {'sound': sound});
    } catch (_) {}
  }

  static Future<void> stopPreview() async {
    try {
      await _ch.invokeMethod('stopPreview');
    } catch (_) {}
  }

  /// Opens the phone's own ringtone picker. Returns {uri, name} or null.
  static Future<Map<String, String>?> pickRingtone(String? currentUri) async {
    try {
      final r = await _ch.invokeMethod<Map>('pickRingtone', {'current': currentUri});
      if (r == null) return null;
      return {'uri': r['uri'].toString(), 'name': r['name'].toString()};
    } catch (_) {
      return null;
    }
  }

  /// Lets the user pick any audio file and keeps a private copy inside the app.
  static Future<Map<String, String>?> pickAudioFile() async {
    try {
      final res = await FilePicker.platform.pickFiles(type: FileType.audio);
      if (res == null || res.files.single.path == null) return null;
      final dir = Directory('${(await getApplicationSupportDirectory()).path}/sounds');
      await dir.create(recursive: true);
      final name = res.files.single.name;
      final dst = await File(res.files.single.path!)
          .copy('${dir.path}/${DateTime.now().millisecondsSinceEpoch}_$name');
      return {'key': 'file:${dst.path}', 'name': name};
    } catch (_) {
      return null;
    }
  }

  static Future<Map<String, bool>> permissions() async {
    try {
      final r = await _ch.invokeMethod<Map>('perms');
      if (r == null) return {};
      return {for (final e in r.entries) e.key.toString(): e.value == true};
    } catch (_) {
      return {};
    }
  }

  static Future<void> open(String what) async {
    try {
      await _ch.invokeMethod('open', {'what': what});
    } catch (_) {}
  }
}

/// Dialog that shows which alarm permissions are missing and opens the right settings page.
Future<void> showAlarmPermissions(BuildContext context) {
  return showDialog<void>(context: context, builder: (_) => const _PermDialog());
}

class _PermDialog extends StatefulWidget {
  const _PermDialog();
  @override
  State<_PermDialog> createState() => _PermDialogState();
}

class _PermDialogState extends State<_PermDialog> with WidgetsBindingObserver {
  Map<String, bool> p = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) refresh();
  }

  Future<void> refresh() async {
    final r = await Native.permissions();
    if (mounted) setState(() => p = r);
  }

  Widget row(String key, String title, String sub) {
    final ok = p[key] ?? false;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(ok ? Icons.check_circle : Icons.error_outline,
          color: ok ? Colors.green : Colors.orange),
      title: Text(title),
      subtitle: Text(sub, style: const TextStyle(fontSize: 12)),
      trailing: ok
          ? null
          : TextButton(onPressed: () => Native.open(key), child: const Text('Allow')),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Alarm permissions'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            row('overlay', 'Display over other apps',
                'Alarm screen pops up even while you use another app'),
            row('fullScreen', 'Full-screen alerts',
                'Wakes the screen and shows the alarm on the lock screen'),
            row('battery', 'Battery: Unrestricted',
                'Stops the phone from killing the alarm in the background'),
            const SizedBox(height: 8),
            const Text(
              'Xiaomi / Oppo / Vivo / Samsung: also turn on "Autostart" for this app and lock it in recent apps. Keep the Alarm volume up.',
              style: TextStyle(fontSize: 12),
            ),
          ],
        ),
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
    );
  }
}
