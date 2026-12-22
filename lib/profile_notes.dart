import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:home_widget/home_widget.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'main.dart';

// ============================================================
// Offline profile (name, age, contact number) - stored on the phone only
// ============================================================
class Profile {
  String name;
  String age;
  String phone;
  Profile({required this.name, this.age = '', this.phone = ''});

  Map<String, dynamic> toJson() => {'name': name, 'age': age, 'phone': phone};

  factory Profile.fromJson(Map<String, dynamic> j) => Profile(
        name: j['name'] as String? ?? '',
        age: j['age']?.toString() ?? '',
        phone: j['phone'] as String? ?? '',
      );

  String get initial => name.trim().isEmpty ? '?' : name.trim()[0].toUpperCase();
  String get firstName => name.trim().isEmpty ? '' : name.trim().split(' ').first;
  String get summary => [if (age.isNotEmpty) 'Age $age', if (phone.isNotEmpty) phone].join(' · ');
}

final ValueNotifier<Profile?> profile = ValueNotifier(null);

class ProfileStore {
  static Future<void> load() async {
    final p = await SharedPreferences.getInstance();
    final s = p.getString('profile');
    if (s == null) return;
    try {
      profile.value = Profile.fromJson(jsonDecode(s) as Map<String, dynamic>);
    } catch (_) {}
  }

  static Future<void> save(Profile x) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('profile', jsonEncode(x.toJson()));
    profile.value = x;
  }
}

class ProfilePage extends StatefulWidget {
  final bool first; // first launch: cannot be skipped
  const ProfilePage({super.key, this.first = false});
  @override
  State<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends State<ProfilePage> {
  late final TextEditingController nameC;
  late final TextEditingController ageC;
  late final TextEditingController phoneC;
  String? err;

  @override
  void initState() {
    super.initState();
    final p = profile.value;
    nameC = TextEditingController(text: p?.name ?? '');
    ageC = TextEditingController(text: p?.age ?? '');
    phoneC = TextEditingController(text: p?.phone ?? '');
    nameC.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    nameC.dispose();
    ageC.dispose();
    phoneC.dispose();
    super.dispose();
  }

  Future<void> save() async {
    final name = nameC.text.trim();
    final age = ageC.text.trim();
    final phone = phoneC.text.trim();
    if (name.isEmpty) {
      setState(() => err = 'Please enter your name');
      return;
    }
    if (age.isNotEmpty) {
      final a = int.tryParse(age);
      if (a == null || a < 1 || a > 120) {
        setState(() => err = 'Enter a valid age (1-120)');
        return;
      }
    }
    if (phone.isNotEmpty && !RegExp(r'^\+?[0-9 ]{6,16}$').hasMatch(phone)) {
      setState(() => err = 'Enter a valid phone number');
      return;
    }
    await ProfileStore.save(Profile(name: name, age: age, phone: phone));
    if (mounted) Navigator.pop(context, true);
  }

  Widget field(TextEditingController c, String label, IconData icon,
      {TextInputType? type,
      List<TextInputFormatter>? formatters,
      int? max,
      TextCapitalization cap = TextCapitalization.none}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: TextField(
        controller: c,
        keyboardType: type,
        inputFormatters: formatters,
        maxLength: max,
        textCapitalization: cap,
        onChanged: (_) {
          if (err != null) setState(() => err = null);
        },
        decoration: InputDecoration(
          labelText: label,
          prefixIcon: Icon(icon),
          counterText: '',
          filled: true,
          fillColor: cardColor(context),
          border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final first = widget.first;
    final initial = nameC.text.trim().isEmpty ? '?' : nameC.text.trim()[0].toUpperCase();
    return PopScope(
      canPop: !first,
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Row(children: [
                  if (!first)
                    IconButton.filled(
                      onPressed: () => Navigator.pop(context),
                      tooltip: 'Back',
                      style: IconButton.styleFrom(
                        backgroundColor: cardColor(context),
                        foregroundColor: Theme.of(context).colorScheme.onSurface,
                      ),
                      icon: const Icon(Icons.arrow_back),
                    )
                  else
                    const SizedBox(width: 40),
                  Expanded(
                    child: Center(
                      child: Text(first ? 'Create your account' : 'My profile',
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
                      margin: const EdgeInsets.only(bottom: 16),
                      padding: const EdgeInsets.all(22),
                      decoration:
                          BoxDecoration(color: indigo, borderRadius: BorderRadius.circular(24)),
                      child: Column(children: [
                        CircleAvatar(
                          radius: 36,
                          backgroundColor: Colors.white,
                          child: Text(initial,
                              style: const TextStyle(
                                  fontSize: 32, fontWeight: FontWeight.w700, color: indigo)),
                        ),
                        const SizedBox(height: 12),
                        Text(first ? 'Welcome to NudgeNote' : 'Your account',
                            style: const TextStyle(
                                fontSize: 20, fontWeight: FontWeight.w700, color: Colors.white)),
                        const SizedBox(height: 4),
                        const Text(
                          'Works offline. Your details stay on this phone only.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 13, color: Color(0xFFE0E7FF)),
                        ),
                      ]),
                    ),
                    field(nameC, 'Name', Icons.person_outline,
                        max: 40, cap: TextCapitalization.words),
                    field(ageC, 'Age (optional)', Icons.cake_outlined,
                        type: TextInputType.number,
                        formatters: [FilteringTextInputFormatter.digitsOnly],
                        max: 3),
                    field(phoneC, 'Contact number (optional)', Icons.phone_outlined,
                        type: TextInputType.phone, max: 17),
                    if (err != null)
                      Padding(
                        padding: const EdgeInsets.only(left: 4),
                        child: Text(err!, style: TextStyle(color: Colors.red.shade400)),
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
                    style: FilledButton.styleFrom(
                        backgroundColor: indigo, foregroundColor: Colors.white),
                    child: Text(first ? 'Create account' : 'Save',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ============================================================
// Notes: model + storage
// ============================================================
const List<Color> _noteLight = [
  Color(0xFFFFFFFF),
  Color(0xFFFFF4B8),
  Color(0xFFD5F5E3),
  Color(0xFFDBEAFE),
  Color(0xFFFCE7F3),
  Color(0xFFE9D5FF),
];
const List<Color> _noteDark = [
  Color(0xFF171C26),
  Color(0xFF5C4B12),
  Color(0xFF14532D),
  Color(0xFF1E3A5F),
  Color(0xFF5B2145),
  Color(0xFF3B2A63),
];
const List<Color> noteAccent = [
  Color(0xFF4F46E5),
  Color(0xFFEAB308),
  Color(0xFF22C55E),
  Color(0xFF3B82F6),
  Color(0xFFEC4899),
  Color(0xFFA855F7),
];

Color noteBg(BuildContext c, int i) {
  final dark = Theme.of(c).brightness == Brightness.dark;
  final l = dark ? _noteDark : _noteLight;
  return l[i.clamp(0, l.length - 1)];
}

class Note {
  int id;
  String title;
  String body;
  int color;
  bool pinned;
  DateTime updated;

  Note({
    this.id = 0,
    this.title = '',
    this.body = '',
    this.color = 0,
    this.pinned = false,
    DateTime? updated,
  }) : updated = updated ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'body': body,
        'color': color,
        'pinned': pinned,
        'updated': updated.toIso8601String(),
      };

  factory Note.fromJson(Map<String, dynamic> j) => Note(
        id: j['id'] as int,
        title: j['title'] as String? ?? '',
        body: j['body'] as String? ?? '',
        color: j['color'] as int? ?? 0,
        pinned: j['pinned'] as bool? ?? false,
        updated: DateTime.tryParse(j['updated'] as String? ?? '') ?? DateTime.now(),
      );

  // title, or first line of the text when there is no title
  String get heading {
    if (title.trim().isNotEmpty) return title.trim();
    final b = body.trim();
    return b.isEmpty ? 'Untitled' : b.split('\n').first;
  }

  // text shown under the heading
  String get preview {
    final b = body.trim();
    if (title.trim().isNotEmpty) return b;
    final i = b.indexOf('\n');
    return i < 0 ? '' : b.substring(i + 1).trim();
  }
}

int noteOrder(Note a, Note b) {
  if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
  return b.updated.compareTo(a.updated);
}

class NoteStore {
  static Future<List<Note>> load() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final s = p.getString('notes');
    if (s == null) return [];
    try {
      return (jsonDecode(s) as List)
          .map((e) => Note.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<Note> l) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('notes', jsonEncode(l.map((e) => e.toJson()).toList()));
    await pushNoteWidget(l);
  }

  static Future<int> nextId() async {
    final p = await SharedPreferences.getInstance();
    await p.reload();
    final n = (p.getInt('noteNext') ?? 0) + 1;
    await p.setInt('noteNext', n);
    return n;
  }
}

// Sends the pinned (or latest) note to the home screen widget.
Future<void> pushNoteWidget(List<Note> l) async {
  try {
    final s = [...l]..sort(noteOrder);
    final n = s.isEmpty ? null : s.first;
    await HomeWidget.saveWidgetData<String>('n_id', n == null ? '' : n.id.toString());
    await HomeWidget.saveWidgetData<String>('n_title', n?.heading ?? '');
    await HomeWidget.saveWidgetData<String>('n_body', n?.preview ?? '');
    await HomeWidget.saveWidgetData<String>(
        'n_count', l.isEmpty ? '' : (l.length == 1 ? '1 note' : '${l.length} notes'));
    await HomeWidget.updateWidget(androidName: 'NoteWidget');
  } catch (_) {}
}

// ============================================================
// Notes list page with 3 layouts: Cards / List / Paper
// ============================================================
class NotesPage extends StatefulWidget {
  final int? openId; // open this note right away (from the widget)
  final bool createNew; // open a blank note right away (widget "+")
  const NotesPage({super.key, this.openId, this.createNew = false});
  @override
  State<NotesPage> createState() => _NotesPageState();
}

class _NotesPageState extends State<NotesPage> {
  List<Note> notes = [];
  int view = 0; // 0 cards, 1 list, 2 paper
  String q = '';

  @override
  void initState() {
    super.initState();
    init();
  }

  Future<void> init() async {
    final p = await SharedPreferences.getInstance();
    view = p.getInt('noteView') ?? 0;
    await load();
    if (!mounted) return;
    if (widget.createNew) {
      openNote(null);
    } else if (widget.openId != null) {
      final i = notes.indexWhere((e) => e.id == widget.openId);
      if (i >= 0) openNote(notes[i]);
    }
  }

  Future<void> load() async {
    final l = await NoteStore.load();
    l.sort(noteOrder);
    if (mounted) setState(() => notes = l);
  }

  Future<void> setView(int v) async {
    setState(() => view = v);
    final p = await SharedPreferences.getInstance();
    await p.setInt('noteView', v);
  }

  Future<void> openNote(Note? n) async {
    final r = await Navigator.of(context).push<String>(
      MaterialPageRoute<String>(builder: (_) => NoteEditorPage(existing: n)),
    );
    await load();
    // "Set reminder" pressed in the editor: go back home with the reminder title
    if (r != null && r.startsWith('@rem:') && mounted) {
      Navigator.of(context).pop(r.substring(5));
    }
  }

  Future<void> togglePin(Note n) async {
    final l = await NoteStore.load();
    final i = l.indexWhere((e) => e.id == n.id);
    if (i < 0) return;
    l[i].pinned = !l[i].pinned;
    await NoteStore.save(l);
    await load();
  }

  Future<void> deleteNote(Note n) async {
    setState(() => notes.removeWhere((e) => e.id == n.id));
    final l = await NoteStore.load();
    l.removeWhere((e) => e.id == n.id);
    await NoteStore.save(l);
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: const Text('Note deleted'),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () async {
            final l2 = await NoteStore.load();
            l2.add(n);
            await NoteStore.save(l2);
            await load();
          },
        ),
      ));
  }

  // ---------- layout 1: cards ----------
  Widget cardsView(List<Note> f) {
    final a = <Widget>[];
    final b = <Widget>[];
    for (var i = 0; i < f.length; i++) {
      (i.isEven ? a : b).add(gridCard(f[i]));
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 110),
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: Column(children: a)),
            const SizedBox(width: 12),
            Expanded(child: Column(children: b)),
          ],
        ),
      ],
    );
  }

  Widget gridCard(Note n) {
    final prev = n.preview;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: noteBg(context, n.color),
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => openNote(n),
          onLongPress: () => togglePin(n),
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Expanded(
                    child: Text(n.heading,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                  ),
                  if (n.pinned) const Icon(Icons.push_pin, size: 16, color: indigo),
                ]),
                if (prev.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(prev,
                        maxLines: 7,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 14, color: muted(context))),
                  ),
                const SizedBox(height: 10),
                Text(dateShort(n.updated), style: TextStyle(fontSize: 12, color: muted(context))),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ---------- layout 2: list ----------
  Widget listView(List<Note> f) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 110),
      children: f.map(listTileNote).toList(),
    );
  }

  Widget swipeBg(Alignment al) => Container(
        margin: const EdgeInsets.only(bottom: 10),
        decoration: BoxDecoration(color: Colors.red, borderRadius: BorderRadius.circular(18)),
        alignment: al,
        padding: const EdgeInsets.symmetric(horizontal: 20),
        child: const Icon(Icons.delete, color: Colors.white),
      );

  Widget listTileNote(Note n) {
    final prev = n.preview;
    return Dismissible(
      key: ValueKey('n${n.id}'),
      background: swipeBg(Alignment.centerLeft),
      secondaryBackground: swipeBg(Alignment.centerRight),
      onDismissed: (_) => deleteNote(n),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Material(
          color: cardColor(context),
          borderRadius: BorderRadius.circular(18),
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => openNote(n),
            onLongPress: () => togglePin(n),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
              child: Row(children: [
                Container(
                  width: 5,
                  height: 46,
                  decoration: BoxDecoration(
                      color: noteAccent[n.color.clamp(0, noteAccent.length - 1)],
                      borderRadius: BorderRadius.circular(3)),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(n.heading,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
                      if (prev.isNotEmpty)
                        Text(prev.replaceAll('\n', ' '),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 13, color: muted(context))),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  Text(dateShort(n.updated), style: TextStyle(fontSize: 12, color: muted(context))),
                  if (n.pinned) const Icon(Icons.push_pin, size: 16, color: indigo),
                ]),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  // ---------- layout 3: lined paper ----------
  Widget paperView(List<Note> f) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 110),
      children: f.map(paperCard).toList(),
    );
  }

  Widget paperCard(Note n) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final paper = dark ? const Color(0xFF1B2030) : const Color(0xFFFFFDF5);
    final line = dark ? const Color(0x22FFFFFF) : const Color(0x224F46E5);
    final prev = n.preview;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: paper,
        elevation: 1,
        shadowColor: Colors.black26,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => openNote(n),
          onLongPress: () => togglePin(n),
          child: CustomPaint(
            painter: _LinedPainter(line),
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(48, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    Expanded(
                      child: Text(dateShort(n.updated),
                          style: TextStyle(fontSize: 12, height: 28 / 12, color: muted(context))),
                    ),
                    if (n.pinned) const Icon(Icons.push_pin, size: 16, color: indigo),
                    const SizedBox(width: 6),
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                          color: noteAccent[n.color.clamp(0, noteAccent.length - 1)],
                          shape: BoxShape.circle),
                    ),
                  ]),
                  Text(n.heading,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          fontSize: 18, fontWeight: FontWeight.w700, height: 28 / 18)),
                  if (prev.isNotEmpty)
                    Text(prev,
                        maxLines: 5,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 16, height: 28 / 16)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final f = q.isEmpty
        ? notes
        : notes
            .where((n) => n.title.toLowerCase().contains(q) || n.body.toLowerCase().contains(q))
            .toList();
    return Scaffold(
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => openNote(null),
        backgroundColor: indigo,
        foregroundColor: Colors.white,
        icon: const Icon(Icons.add),
        label: const Text('New note'),
      ),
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
                const Expanded(
                  child: Center(
                    child: Text('Notes',
                        style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
                  ),
                ),
                const SizedBox(width: 40),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 10),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                decoration: BoxDecoration(
                    color: cardColor(context), borderRadius: BorderRadius.circular(28)),
                child: Row(children: [
                  Icon(Icons.search, color: muted(context)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextField(
                      onChanged: (v) => setState(() => q = v.trim().toLowerCase()),
                      decoration: InputDecoration(
                        hintText: 'Search notes',
                        hintStyle: TextStyle(color: muted(context)),
                        border: InputBorder.none,
                      ),
                    ),
                  ),
                ]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: SizedBox(
                width: double.infinity,
                child: SegmentedButton<int>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 0, icon: Icon(Icons.grid_view), label: Text('Cards')),
                    ButtonSegment(
                        value: 1, icon: Icon(Icons.view_agenda_outlined), label: Text('List')),
                    ButtonSegment(
                        value: 2, icon: Icon(Icons.menu_book_outlined), label: Text('Paper')),
                  ],
                  selected: {view},
                  onSelectionChanged: (s) => setView(s.first),
                ),
              ),
            ),
            Expanded(
              child: f.isEmpty
                  ? Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.sticky_note_2_outlined, size: 56, color: muted(context)),
                          const SizedBox(height: 10),
                          Text(q.isEmpty ? 'No notes yet' : 'No matching notes',
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 4),
                          Text(q.isEmpty ? 'Tap "New note" to write your first one' : 'Try another word',
                              style: TextStyle(color: muted(context))),
                        ],
                      ),
                    )
                  : (view == 0 ? cardsView(f) : (view == 1 ? listView(f) : paperView(f))),
            ),
          ],
        ),
      ),
    );
  }
}

class _LinedPainter extends CustomPainter {
  final Color line;
  const _LinedPainter(this.line);

  @override
  void paint(Canvas canvas, Size size) {
    final p = Paint()
      ..color = line
      ..strokeWidth = 1;
    for (double y = 42; y < size.height; y += 28) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), p);
    }
    canvas.drawLine(
      const Offset(36, 0),
      Offset(36, size.height),
      Paint()
        ..color = const Color(0x55EF4444)
        ..strokeWidth = 1.2,
    );
  }

  @override
  bool shouldRepaint(covariant _LinedPainter old) => old.line != line;
}

// ============================================================
// Note editor (auto-saves when you go back)
// ============================================================
class NoteEditorPage extends StatefulWidget {
  final Note? existing;
  const NoteEditorPage({super.key, this.existing});
  @override
  State<NoteEditorPage> createState() => _NoteEditorPageState();
}

class _NoteEditorPageState extends State<NoteEditorPage> {
  late final TextEditingController tc;
  late final TextEditingController bc;
  int color = 0;
  bool pinned = false;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    tc = TextEditingController(text: e?.title ?? '');
    bc = TextEditingController(text: e?.body ?? '');
    color = e?.color ?? 0;
    pinned = e?.pinned ?? false;
  }

  @override
  void dispose() {
    tc.dispose();
    bc.dispose();
    super.dispose();
  }

  bool get isEmpty => tc.text.trim().isEmpty && bc.text.trim().isEmpty;

  Future<void> persist() async {
    final l = await NoteStore.load();
    final e = widget.existing;
    if (isEmpty) {
      // an empty note is not kept
      if (e != null) {
        l.removeWhere((x) => x.id == e.id);
        await NoteStore.save(l);
      }
      return;
    }
    final t = tc.text.trim();
    final b = bc.text.trimRight();
    if (e == null) {
      l.add(Note(id: await NoteStore.nextId(), title: t, body: b, color: color, pinned: pinned));
    } else {
      final i = l.indexWhere((x) => x.id == e.id);
      if (i >= 0) {
        final n = l[i];
        if (n.title != t || n.body != b) n.updated = DateTime.now();
        n.title = t;
        n.body = b;
        n.color = color;
        n.pinned = pinned;
      } else {
        l.add(Note(id: e.id, title: t, body: b, color: color, pinned: pinned));
      }
    }
    await NoteStore.save(l);
  }

  Future<void> closeSave([String? result]) async {
    await persist();
    if (mounted) Navigator.pop(context, result);
  }

  Future<void> remind() async {
    if (isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Write something first')));
      return;
    }
    final t = tc.text.trim().isNotEmpty ? tc.text.trim() : bc.text.trim().split('\n').first;
    await closeSave('@rem:$t');
  }

  Future<void> remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Delete note?'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Delete')),
        ],
      ),
    );
    if (ok != true) return;
    final e = widget.existing;
    if (e != null) {
      final l = await NoteStore.load();
      l.removeWhere((x) => x.id == e.id);
      await NoteStore.save(l);
    }
    if (mounted) Navigator.pop(context);
  }

  Widget topButton(IconData icon, String tip, VoidCallback onTap, {bool on = false}) {
    return IconButton.filled(
      onPressed: onTap,
      tooltip: tip,
      style: IconButton.styleFrom(
        backgroundColor: on ? indigo : cardColor(context),
        foregroundColor: on ? Colors.white : Theme.of(context).colorScheme.onSurface,
      ),
      icon: Icon(icon),
    );
  }

  @override
  Widget build(BuildContext context) {
    final e = widget.existing;
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) closeSave();
      },
      child: Scaffold(
        body: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 8),
                child: Row(children: [
                  topButton(Icons.arrow_back, 'Back', () => closeSave()),
                  const Spacer(),
                  topButton(pinned ? Icons.push_pin : Icons.push_pin_outlined, 'Pin',
                      () => setState(() => pinned = !pinned),
                      on: pinned),
                  const SizedBox(width: 8),
                  topButton(Icons.alarm_add_outlined, 'Set reminder', remind),
                  if (e != null) ...[
                    const SizedBox(width: 8),
                    topButton(Icons.delete_outline, 'Delete', remove),
                  ],
                ]),
              ),
              Expanded(
                child: Container(
                  margin: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
                  decoration: BoxDecoration(
                      color: noteBg(context, color), borderRadius: BorderRadius.circular(24)),
                  child: Column(
                    children: [
                      TextField(
                        controller: tc,
                        textCapitalization: TextCapitalization.sentences,
                        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                        decoration: InputDecoration.collapsed(
                          hintText: 'Title',
                          hintStyle: TextStyle(color: muted(context)),
                        ),
                      ),
                      const Divider(height: 24),
                      Expanded(
                        child: TextField(
                          controller: bc,
                          expands: true,
                          maxLines: null,
                          minLines: null,
                          textAlignVertical: TextAlignVertical.top,
                          textCapitalization: TextCapitalization.sentences,
                          style: const TextStyle(fontSize: 16, height: 1.5),
                          decoration: InputDecoration.collapsed(
                            hintText: 'Start typing...',
                            hintStyle: TextStyle(color: muted(context)),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 4, 24, 16),
                child: Row(children: [
                  ...List.generate(
                    noteAccent.length,
                    (i) => GestureDetector(
                      onTap: () => setState(() => color = i),
                      child: Container(
                        margin: const EdgeInsets.only(right: 10),
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(color: noteAccent[i], shape: BoxShape.circle),
                        child: color == i
                            ? const Icon(Icons.check, size: 18, color: Colors.white)
                            : null,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (e != null)
                    Text(dateShort(e.updated), style: TextStyle(fontSize: 12, color: muted(context))),
                ]),
              ),
            ],
          ),
        ),
      ),
    );
  }
}