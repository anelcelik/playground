import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:path/path.dart';
import '../models/family.dart';
import '../models/entry.dart';
import '../models/place.dart';
import '../models/recurring_activity.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._();

  /// Tests override this to use an in-memory database.
  static String? databasePathOverride;

  // Cache the Future (not the Database) so two concurrent first calls
  // can't open the database twice.
  static Future<Database>? _dbFuture;

  DatabaseHelper._();

  /// Counts up whenever entries change (saved, edited, deleted, merged from
  /// iCloud). The daily reminders listen: a logged day needs none.
  final ValueNotifier<int> entriesVersion = ValueNotifier(0);

  /// Counts up when a plan or a plan's day (Done / Skip) is saved here, so
  /// the Home Screen widget can show the next plan.
  final ValueNotifier<int> plansVersion = ValueNotifier(0);

  Future<Database> get database => _dbFuture ??= _initDB();

  /// Settings › Delete all data: closes the database and deletes its file,
  /// so the next access creates a fresh, empty one.
  Future<void> deleteEverything() async {
    final future = _dbFuture;
    _dbFuture = null;
    if (future != null) await (await future).close();
    await deleteDatabase(
        databasePathOverride ?? join(await getDatabasesPath(), 'playground.db'));
  }

  /// Test-only: closes the database so the next access reopens it.
  static Future<void> resetForTests() async {
    final future = _dbFuture;
    _dbFuture = null;
    if (future != null) await (await future).close();
  }

  Future<Database> _initDB() async {
    final path = databasePathOverride ??
        join(await getDatabasesPath(), 'playground.db');
    return openDatabase(
      path,
      version: 11,
      onCreate: _onCreate,
      onUpgrade: _onUpgrade,
    );
  }

  // ── Schema ────────────────────────────────────────────────

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE parents (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        sort_order INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE kids (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        name TEXT NOT NULL UNIQUE,
        sort_order INTEGER DEFAULT 0
      )
    ''');
    await db.execute('''
      CREATE TABLE entries (
        id            INTEGER PRIMARY KEY AUTOINCREMENT,
        uuid          TEXT NOT NULL UNIQUE,
        date          TEXT NOT NULL,
        shift         TEXT NOT NULL,
        user          TEXT NOT NULL,
        vacation      INTEGER DEFAULT 0,
        no_playground INTEGER DEFAULT 0,
        duration      TEXT,
        kids          TEXT,
        activities    TEXT,
        excuse        TEXT,
        start_time    TEXT,
        end_time      TEXT,
        place_name    TEXT,
        place_id      TEXT,
        place_lat     REAL,
        place_lon     REAL,
        last_modified INTEGER NOT NULL,
        is_deleted    INTEGER DEFAULT 0,
        needs_push    INTEGER DEFAULT 1,
        created_at    TIMESTAMP DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    await db.execute('''
      CREATE TABLE tags (
        id   INTEGER PRIMARY KEY AUTOINCREMENT,
        type TEXT NOT NULL,
        name TEXT NOT NULL,
        UNIQUE(type, name)
      )
    ''');
    // Stores timestamps used by the sync layer
    await db.execute('''
      CREATE TABLE sync_meta (
        key   TEXT PRIMARY KEY,
        value TEXT NOT NULL
      )
    ''');
    await _createRecurringTables(db);
  }

  Future<void> _createRecurringTables(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS recurring_activities (
        id             TEXT PRIMARY KEY,
        title          TEXT NOT NULL,
        kid_names      TEXT NOT NULL DEFAULT '[]',
        repeat_days    TEXT NOT NULL DEFAULT '[]',
        date_from      TEXT,
        date_to        TEXT,
        shift          TEXT NOT NULL DEFAULT 'morning',
        outdoor        INTEGER DEFAULT 1,
        is_active      INTEGER DEFAULT 1,
        notify_enabled INTEGER DEFAULT 0,
        notify_hour    INTEGER,
        notify_minute  INTEGER,
        notify_message TEXT,
        last_modified  INTEGER DEFAULT 0,
        is_deleted     INTEGER DEFAULT 0,
        needs_push     INTEGER DEFAULT 1,
        created_at     TIMESTAMP DEFAULT CURRENT_TIMESTAMP
      )
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS recurring_activity_logs (
        id          TEXT PRIMARY KEY,
        activity_id TEXT NOT NULL,
        date        TEXT NOT NULL,
        status      TEXT NOT NULL,
        entry_uuid  TEXT,
        skip_reason TEXT,
        last_modified INTEGER DEFAULT 0,
        needs_push    INTEGER DEFAULT 1,
        created_at  TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
        UNIQUE(activity_id, date)
      )
    ''');
  }

  /// True if [column] exists on [table] — lets migrations be idempotent
  /// without swallowing real errors (disk full, corruption, …).
  Future<bool> _columnExists(Database db, String table, String column) async {
    final info = await db.rawQuery('PRAGMA table_info($table)');
    return info.any((row) => row['name'] == column);
  }

  Future<void> _onUpgrade(Database db, int oldVersion, int newVersion) async {
    // Recurring tables must exist before the column checks below touch them.
    // _createRecurringTables uses IF NOT EXISTS and already includes the
    // columns added in v4/v5, so the PRAGMA checks then skip those ALTERs.
    if (oldVersion < 3) {
      await _createRecurringTables(db);
    }
    if (oldVersion < 4 &&
        !await _columnExists(db, 'recurring_activities', 'shift')) {
      await db.execute(
          "ALTER TABLE recurring_activities ADD COLUMN shift TEXT NOT NULL DEFAULT 'morning'");
    }
    if (oldVersion < 5 &&
        !await _columnExists(db, 'recurring_activities', 'notify_message')) {
      await db.execute(
          'ALTER TABLE recurring_activities ADD COLUMN notify_message TEXT');
    }
    if (oldVersion < 6 &&
        !await _columnExists(db, 'entries', 'no_playground')) {
      await db.execute(
          'ALTER TABLE entries ADD COLUMN no_playground INTEGER DEFAULT 0');
    }
    if (oldVersion < 7 &&
        !await _columnExists(db, 'entries', 'needs_push')) {
      // Dirty flag for incremental sync. DEFAULT 1 → every pre-existing row
      // is pushed once on the first sync after upgrading, then only changes.
      await db.execute(
          'ALTER TABLE entries ADD COLUMN needs_push INTEGER DEFAULT 1');
    }
    if (oldVersion < 8 &&
        !await _columnExists(db, 'entries', 'start_time')) {
      // Advanced log: exact start and end of a visit, "15:10".
      await db.execute('ALTER TABLE entries ADD COLUMN start_time TEXT');
      await db.execute('ALTER TABLE entries ADD COLUMN end_time TEXT');
    }
    if (oldVersion < 9 &&
        !await _columnExists(db, 'recurring_activities', 'outdoor')) {
      // Plans that aren't time outside (piano lessons). Existing plans were
      // all logged as visits, so they stay outdoor.
      await db.execute(
          'ALTER TABLE recurring_activities ADD COLUMN outdoor INTEGER DEFAULT 1');
    }
    if (oldVersion < 10) {
      // Plans and how each day went now sync like visits do. DEFAULT 1 →
      // everything already on this phone is pushed once.
      await _createRecurringTables(db);
      if (!await _columnExists(db, 'recurring_activities', 'needs_push')) {
        await db.execute(
            'ALTER TABLE recurring_activities ADD COLUMN last_modified INTEGER DEFAULT 0');
        await db.execute(
            'ALTER TABLE recurring_activities ADD COLUMN is_deleted INTEGER DEFAULT 0');
        await db.execute(
            'ALTER TABLE recurring_activities ADD COLUMN needs_push INTEGER DEFAULT 1');
      }
      if (!await _columnExists(db, 'recurring_activity_logs', 'needs_push')) {
        await db.execute(
            'ALTER TABLE recurring_activity_logs ADD COLUMN last_modified INTEGER DEFAULT 0');
        await db.execute(
            'ALTER TABLE recurring_activity_logs ADD COLUMN needs_push INTEGER DEFAULT 1');
      }
    }
    if (oldVersion < 11 &&
        !await _columnExists(db, 'entries', 'place_name')) {
      // Where a visit was (Nearby).
      await db.execute('ALTER TABLE entries ADD COLUMN place_name TEXT');
      await db.execute('ALTER TABLE entries ADD COLUMN place_id TEXT');
      await db.execute('ALTER TABLE entries ADD COLUMN place_lat REAL');
      await db.execute('ALTER TABLE entries ADD COLUMN place_lon REAL');
    }
    if (oldVersion < 2) {
      // Add sync columns to existing entries table
      await db.execute('ALTER TABLE entries ADD COLUMN uuid TEXT');
      await db.execute('ALTER TABLE entries ADD COLUMN last_modified INTEGER DEFAULT 0');
      await db.execute('ALTER TABLE entries ADD COLUMN is_deleted INTEGER DEFAULT 0');
      // Backfill: every existing row gets a stable UUID and "now" as lastModified
      final rows = await db.rawQuery('SELECT id FROM entries');
      final now = DateTime.now().millisecondsSinceEpoch;
      for (final row in rows) {
        await db.update(
          'entries',
          {'uuid': Entry.generateUuid(), 'last_modified': now},
          where: 'id = ?',
          whereArgs: [row['id']],
        );
      }
      // Make uuid NOT NULL after backfill (SQLite doesn't support ADD CONSTRAINT,
      // but the NOT NULL will be enforced on all future inserts via _onCreate)
      await db.execute('''
        CREATE TABLE sync_meta (
          key   TEXT PRIMARY KEY,
          value TEXT NOT NULL
        )
      ''');
    }
  }

  // ── Family ────────────────────────────────────────────────

  Future<Family> getFamily() async {
    final db = await database;
    final parents = await db.query('parents', orderBy: 'sort_order, id');
    final kids = await db.query('kids', orderBy: 'sort_order, id');
    return Family(
      parents: parents.map((r) => r['name'] as String).toList(),
      kids: kids.map((r) => r['name'] as String).toList(),
    );
  }

  /// Names and tags are stored in comma-separated entry fields, so a comma
  /// inside a name would corrupt parsing — replace it on the way in.
  static String sanitizeName(String name) =>
      name.replaceAll(',', ' ').trim().replaceAll(RegExp(r'\s+'), ' ');

  /// [renamedParents] / [renamedKids] map an old name to its new one (Mom →
  /// Mama). Visits and plans store names as text, so they are rewritten
  /// here; otherwise the old visits would drop out of that person's counts.
  Future<void> saveFamily(
    List<String> parents,
    List<String> kids, {
    Map<String, String> renamedParents = const {},
    Map<String, String> renamedKids = const {},
  }) async {
    final db = await database;
    final cleanParents =
        parents.map(sanitizeName).where((n) => n.isNotEmpty).toList();
    final cleanKids =
        kids.map(sanitizeName).where((n) => n.isNotEmpty).toList();
    await db.transaction((txn) async {
      await txn.delete('parents');
      await txn.delete('kids');
      for (var i = 0; i < cleanParents.length; i++) {
        await txn.insert('parents', {'name': cleanParents[i], 'sort_order': i},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (var i = 0; i < cleanKids.length; i++) {
        await txn.insert('kids', {'name': cleanKids[i], 'sort_order': i},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      await _renameInEntries(txn, 'user', renamedParents);
      await _renameInEntries(txn, 'kids', renamedKids);
      await _renameInPlans(txn, renamedKids);
      // Record when family config last changed — used by sync merge,
      // and mark the config for push on the next sync cycle.
      await txn.insert(
        'sync_meta',
        {'key': 'family_updated_at', 'value': '${DateTime.now().millisecondsSinceEpoch}'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      await txn.insert(
        'sync_meta',
        {'key': 'config_needs_push', 'value': '1'},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    });
  }

  static Map<String, String> _cleanRenames(Map<String, String> renames) => {
        for (final e in renames.entries)
          if (sanitizeName(e.value).isNotEmpty &&
              sanitizeName(e.value) != e.key)
            e.key: sanitizeName(e.value),
      };

  /// Rewrites the comma-separated names in [column] of every entry, marking
  /// the changed ones for push so the other phone follows.
  Future<void> _renameInEntries(
      Transaction txn, String column, Map<String, String> renames) async {
    final map = _cleanRenames(renames);
    if (map.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final rows = await txn.query('entries',
        columns: ['id', column], where: "$column IS NOT NULL AND $column != ''");
    for (final row in rows) {
      final old = (row[column] as String)
          .split(',')
          .map((n) => n.trim())
          .where((n) => n.isNotEmpty)
          .toList();
      if (!old.any(map.containsKey)) continue;
      final renamed = <String>[];
      for (final n in old) {
        final name = map[n] ?? n;
        if (!renamed.contains(name)) renamed.add(name);
      }
      await txn.update(
          'entries',
          {column: renamed.join(','), 'last_modified': now, 'needs_push': 1},
          where: 'id = ?',
          whereArgs: [row['id']]);
    }
  }

  Future<void> _renameInPlans(
      Transaction txn, Map<String, String> renames) async {
    final map = _cleanRenames(renames);
    if (map.isEmpty) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final rows = await txn.query('recurring_activities',
        columns: ['id', 'kid_names'], where: 'is_deleted = 0');
    for (final row in rows) {
      final old =
          List<String>.from(jsonDecode(row['kid_names'] as String? ?? '[]'));
      if (!old.any(map.containsKey)) continue;
      final renamed = <String>[];
      for (final n in old) {
        final name = map[n] ?? n;
        if (!renamed.contains(name)) renamed.add(name);
      }
      await txn.update(
          'recurring_activities',
          {
            'kid_names': jsonEncode(renamed),
            'last_modified': now,
            'needs_push': 1,
          },
          where: 'id = ?',
          whereArgs: [row['id']]);
    }
  }

  // ── Tags ──────────────────────────────────────────────────

  Future<List<String>> getTags(String type) async {
    final db = await database;
    final rows = await db.query('tags',
        where: 'type = ?', whereArgs: [type], orderBy: 'id');
    return rows.map((r) => r['name'] as String).toList();
  }

  Future<void> addTag(String type, String name) async {
    final clean = sanitizeName(name);
    if (clean.isEmpty) return;
    final db = await database;
    await db.insert('tags', {'type': type, 'name': clean},
        conflictAlgorithm: ConflictAlgorithm.ignore);
    // Tags travel inside the config record — flag it for the next push
    await setMeta('config_needs_push', '1');
  }

  // ── Entries ───────────────────────────────────────────────

  Future<List<Entry>> getEntriesForDate(String date) async {
    final db = await database;
    final rows = await db.query(
      'entries',
      where: 'date = ? AND is_deleted = 0',
      whereArgs: [date],
      orderBy: 'shift, id',
    );
    return rows.map(Entry.fromMap).toList();
  }

  /// Every entry, newest day first (Settings › Log).
  Future<List<Entry>> getAllEntries() async {
    final db = await database;
    final rows = await db.query(
      'entries',
      where: 'is_deleted = 0',
      orderBy: 'date DESC, shift, id',
    );
    return rows.map(Entry.fromMap).toList();
  }

  // Most recent real visit (excludes vacation / no-playground, which have
  // nothing worth copying) — powers "Copy last visit" on the entry screen.
  // Returns every shift logged for that date, so a two-shift day copies
  // whole.
  Future<List<Entry>> getMostRecentVisitEntries() async {
    final db = await database;
    final dateRows = await db.rawQuery(
      'SELECT date FROM entries '
      'WHERE is_deleted = 0 AND vacation = 0 AND no_playground = 0 '
      'ORDER BY date DESC LIMIT 1',
    );
    if (dateRows.isEmpty) return [];
    final date = dateRows.first['date'] as String;
    final rows = await db.query(
      'entries',
      where: 'date = ? AND is_deleted = 0 AND vacation = 0 AND no_playground = 0',
      whereArgs: [date],
      orderBy: 'shift',
    );
    return rows.map(Entry.fromMap).toList();
  }

  // ── Places ────────────────────────────────────────────────

  /// Visits that have a place, newest first: Nearby counts them per place.
  Future<List<Entry>> getPlaceVisits() async {
    final db = await database;
    final rows = await db.query('entries',
        where: "is_deleted = 0 AND vacation = 0 AND no_playground = 0 "
            "AND place_name IS NOT NULL AND place_name != ''",
        orderBy: 'date DESC, last_modified DESC');
    return rows.map(Entry.fromMap).toList();
  }

  /// The places of the latest visits, each once, newest first: the chips
  /// under Where in the visit sheet.
  Future<List<Place>> recentPlaces({int limit = 6}) async {
    final out = <Place>[];
    for (final e in await getPlaceVisits()) {
      final p = e.place;
      if (p == null || out.any((q) => q.sameAs(p))) continue;
      out.add(p);
      if (out.length >= limit) break;
    }
    return out;
  }

  Future<Entry> insertEntry(Entry entry) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    final map = entry.toMap()
      ..['uuid'] = entry.uuid.isEmpty ? Entry.generateUuid() : entry.uuid
      ..['last_modified'] = entry.lastModified == 0 ? now : entry.lastModified
      ..['needs_push'] = 1;
    final id = await db.insert('entries', map);
    entriesVersion.value++;
    final rows = await db.query('entries', where: 'id = ?', whereArgs: [id]);
    return Entry.fromMap(rows.first);
  }

  // Soft-delete so the deletion propagates via sync
  Future<void> deleteEntry(int id) async {
    final db = await database;
    await db.update(
      'entries',
      {
        'is_deleted': 1,
        'last_modified': DateTime.now().millisecondsSinceEpoch,
        'needs_push': 1,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    entriesVersion.value++;
  }

  // Undo — flips a soft-deleted entry back to present. Bumping
  // last_modified/needs_push means the restore propagates via sync too,
  // same as the delete it's reversing.
  Future<void> restoreEntry(int id) async {
    final db = await database;
    await db.update(
      'entries',
      {
        'is_deleted': 0,
        'last_modified': DateTime.now().millisecondsSinceEpoch,
        'needs_push': 1,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    entriesVersion.value++;
  }

  // ── Dashboard ─────────────────────────────────────────────

  Future<Map<String, dynamic>> getDashboard({
    required String period,
    String? weekStart,
    String? weekEnd,
    String? month,
    String? year,
  }) async {
    final db = await database;

    String where;
    List<dynamic> args;

    switch (period) {
      case 'week':
        where = 'date >= ? AND date <= ? AND is_deleted = 0';
        args = [weekStart!, weekEnd!];
      case 'month':
        where = 'date LIKE ? AND is_deleted = 0';
        args = ['$month%'];
      case 'year':
        where = 'date LIKE ? AND is_deleted = 0';
        args = ['$year%'];
      default:
        where = 'is_deleted = 0';
        args = [];
    }

    final parentRows = await db.query('parents', orderBy: 'sort_order, id');
    final kidRows = await db.query('kids', orderBy: 'sort_order, id');
    final parents = parentRows.map((r) => r['name'] as String).toList();
    final kids = kidRows.map((r) => r['name'] as String).toList();

    final rows = await db.query('entries',
        where: where, whereArgs: args, orderBy: 'date, shift');
    final entries = rows.map(Entry.fromMap).toList();

    final byUser = {for (final p in parents) p: _countInField(entries, 'user', p)};
    final byKid = {for (final k in kids) k: _countInField(entries, 'kids', k)};

    int morning = 0, evening = 0, missed = 0;
    for (final e in entries) {
      if (e.noPlayground) {
        missed++;
      } else if (!e.vacation) {
        if (e.shift == 'morning') {
          morning++;
        } else {
          evening++;
        }
      }
    }

    return {
      'entries': entries,
      'by_user': byUser,
      'kids': byKid,
      'shifts': {'morning': morning, 'evening': evening},
      'missed': missed,
      'parents': parents,
      'kids_list': kids,
    };
  }

  int _countInField(List<Entry> entries, String field, String name) {
    return entries.where((e) {
      if (e.vacation || e.noPlayground) return false;
      final val = field == 'user' ? e.user : (e.kids ?? '');
      return val.split(',').map((s) => s.trim()).contains(name);
    }).length;
  }

  // ── Sync helpers ──────────────────────────────────────────

  Future<String?> getMeta(String key) async {
    final db = await database;
    final rows = await db.query('sync_meta', where: 'key = ?', whereArgs: [key]);
    return rows.isEmpty ? null : rows.first['value'] as String;
  }

  Future<void> setMeta(String key, String value) async {
    final db = await database;
    await db.insert('sync_meta', {'key': key, 'value': value},
        conflictAlgorithm: ConflictAlgorithm.replace);
  }

  // ── Notification prefs ────────────────────────────────────

  Future<NotifPrefs> getNotifPrefs() async {
    Future<String?> g(String k) => getMeta(k);
    return NotifPrefs(
      outdoorEnabled: (await g('notif_outdoor_on')) == '1',
      outdoorHour: int.tryParse(await g('notif_outdoor_h') ?? '') ?? 15,
      outdoorMinute: int.tryParse(await g('notif_outdoor_m') ?? '') ?? 0,
      logEnabled: (await g('notif_log_on')) == '1',
      logHour: int.tryParse(await g('notif_log_h') ?? '') ?? 20,
      logMinute: int.tryParse(await g('notif_log_m') ?? '') ?? 0,
    );
  }

  Future<void> saveNotifPrefs(NotifPrefs p) async {
    final db = await database;
    Future<void> s(String k, String v) => db.insert(
        'sync_meta', {'key': k, 'value': v},
        conflictAlgorithm: ConflictAlgorithm.replace);
    await s('notif_outdoor_on', p.outdoorEnabled ? '1' : '0');
    await s('notif_outdoor_h', '${p.outdoorHour}');
    await s('notif_outdoor_m', '${p.outdoorMinute}');
    await s('notif_log_on', p.logEnabled ? '1' : '0');
    await s('notif_log_h', '${p.logHour}');
    await s('notif_log_m', '${p.logMinute}');
  }

  // ── Incremental push helpers ──────────────────────────────

  /// Entries modified since their last successful push to CloudKit.
  Future<List<Entry>> getDirtyEntries() async {
    final db = await database;
    final rows = await db.query('entries',
        where: 'needs_push = 1', orderBy: 'last_modified');
    return rows.map(Entry.fromMap).toList();
  }

  /// Clears the dirty flag after a successful push. Guarded by last_modified
  /// so an edit made while the push was in flight stays dirty.
  Future<void> markEntriesPushed(
      List<({String uuid, int lastModified})> pushed) async {
    if (pushed.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final p in pushed) {
      batch.update(
        'entries',
        {'needs_push': 0},
        where: 'uuid = ? AND last_modified = ?',
        whereArgs: [p.uuid, p.lastModified],
      );
    }
    await batch.commit(noResult: true);
  }

  /// Everything goes to iCloud again on the next sync (the device switched
  /// to a zone that has none of its records, see SyncService).
  Future<void> markAllForPush() async {
    final db = await database;
    await db.update('entries', {'needs_push': 1});
    await db.update('recurring_activities', {'needs_push': 1});
    await db.update('recurring_activity_logs', {'needs_push': 1});
    await setMeta('config_needs_push', '1');
  }

  // ── Plans: push helpers ───────────────────────────────────
  // A plan and each day's Done / Skip sync like visits. What stays on this
  // phone: the plan's reminder (notify_*), so one parent's reminder doesn't
  // start ringing on the other's phone, and "missed" days, which every
  // phone works out for itself from the days nobody marked.

  /// Plans changed since their last push, deleted ones included, as the
  /// fields of their iCloud record ("" for none: an unset field would keep
  /// its old value on the server).
  Future<List<Map<String, Object>>> getDirtyPlans() async {
    final db = await database;
    final rows = await db.query('recurring_activities',
        where: 'needs_push = 1', orderBy: 'last_modified');
    return rows.map(_planFields).toList();
  }

  /// A visit's place from an iCloud record or a backup, as the four
  /// columns; all null when it has none (a record from a version without
  /// places has no such keys).
  static Map<String, Object?> _placeFields(Map<String, dynamic> r) {
    final name = r['place_name'] as String?;
    final lat = r['place_lat'] as num?;
    final lon = r['place_lon'] as num?;
    final has = name != null && name.isNotEmpty && lat != null && lon != null;
    return {
      'place_name': has ? name : null,
      'place_id': has ? r['place_id'] as String? : null,
      'place_lat': has ? lat.toDouble() : null,
      'place_lon': has ? lon.toDouble() : null,
    };
  }

  static Map<String, Object> _planFields(Map<String, Object?> r) => {
        'id': r['id'] as String,
        'title': r['title'] as String,
        'kid_names': r['kid_names'] as String? ?? '[]',
        'repeat_days': r['repeat_days'] as String? ?? '[]',
        'date_from': r['date_from'] as String? ?? '',
        'date_to': r['date_to'] as String? ?? '',
        'shift': r['shift'] as String? ?? 'morning',
        'outdoor': r['outdoor'] as int? ?? 1,
        'is_active': r['is_active'] as int? ?? 1,
        'created_at': r['created_at']?.toString() ?? '',
        'last_modified': r['last_modified'] as int? ?? 0,
        'is_deleted': r['is_deleted'] as int? ?? 0,
      };

  /// Done and Skip days changed since their last push.
  Future<List<Map<String, Object>>> getDirtyPlanLogs() async {
    final db = await database;
    final rows = await db.query('recurring_activity_logs',
        where: "needs_push = 1 AND status != 'missed'",
        orderBy: 'last_modified');
    return rows.map(_planLogFields).toList();
  }

  static Map<String, Object> _planLogFields(Map<String, Object?> r) => {
        'id': r['id'] as String,
        'activity_id': r['activity_id'] as String,
        'date': r['date'] as String,
        'status': r['status'] as String,
        'entry_uuid': r['entry_uuid'] as String? ?? '',
        'skip_reason': r['skip_reason'] as String? ?? '',
        'last_modified': r['last_modified'] as int? ?? 0,
      };

  /// Clears the dirty flags after a push of what [getDirtyPlans] and
  /// [getDirtyPlanLogs] returned. Guarded by last_modified, so a change made
  /// while the push was in flight stays dirty.
  Future<void> markPlansPushed(List<Map<String, Object>> plans,
      List<Map<String, Object>> logs) async {
    if (plans.isEmpty && logs.isEmpty) return;
    final db = await database;
    final batch = db.batch();
    for (final p in plans) {
      batch.update('recurring_activities', {'needs_push': 0},
          where: 'id = ? AND last_modified = ?',
          whereArgs: [p['id'], p['last_modified']]);
    }
    for (final l in logs) {
      batch.update('recurring_activity_logs', {'needs_push': 0},
          where: 'activity_id = ? AND date = ? AND last_modified = ?',
          whereArgs: [l['activity_id'], l['date'], l['last_modified']]);
    }
    await batch.commit(noResult: true);
  }

  /// True when family/tags changed since the last config push.
  /// Defaults to true so a fresh install pushes its config once.
  Future<bool> isConfigDirty() async =>
      (await getMeta('config_needs_push')) != '0';

  Future<void> markConfigPushed() => setMeta('config_needs_push', '0');

  /// Family + tags payload for the CloudKit FamilyConfig record.
  Future<Map<String, dynamic>> exportConfig() async {
    final family = await getFamily();
    return {
      'parents': family.parents,
      'kids': family.kids,
      'activity_tags': await getTags('activity'),
      'excuse_tags': await getTags('excuse'),
      'family_updated_at':
          int.parse(await getMeta('family_updated_at') ?? '0'),
    };
  }

  /// Merges a remote JSON snapshot into local SQLite.
  /// Rules:
  ///   • New UUID on remote  → insert locally (unless is_deleted)
  ///   • Same UUID, remote newer → overwrite local
  ///   • Same UUID, same timestamp → keep local (local device wins tie)
  ///   • deleted_uuids (hard-deleted on server) → soft-delete locally
  ///   • Family/tags: remote wins only if its family_updated_at > ours
  /// Rows written here come FROM the server, so needs_push stays 0.
  /// Returns true when anything the screens show changed (an entry, the
  /// names), so they know to reload.
  Future<bool> mergeFromJson(Map<String, dynamic> remote) async {
    final db = await database;
    var changed = false;

    await db.transaction((txn) async {
      // ── Entries ──────────────────────────────────────────
      final remoteEntries = (remote['entries'] as List? ?? [])
          .cast<Map<String, dynamic>>();

      for (final r in remoteEntries) {
        final uuid = r['uuid'] as String;
        final remoteTs = r['last_modified'] as int? ?? 0;
        final remoteDeleted = r['is_deleted'] as bool? ?? false;

        final existing = await txn.query('entries',
            where: 'uuid = ?', whereArgs: [uuid]);

        if (existing.isEmpty) {
          // New entry from remote — insert even if deleted (so we know it was deleted)
          await txn.insert('entries', {
            'uuid': uuid,
            'date': r['date'] as String,
            'shift': r['shift'] as String,
            'user': r['user'] as String,
            'vacation': (r['vacation'] as bool? ?? false) ? 1 : 0,
            'no_playground': (r['no_playground'] as bool? ?? false) ? 1 : 0,
            'duration': r['duration'] as String?,
            'kids': r['kids'] as String?,
            'activities': r['activities'] as String?,
            'excuse': r['excuse'] as String?,
            'start_time': r['start_time'] as String?,
            'end_time': r['end_time'] as String?,
            ..._placeFields(r),
            'last_modified': remoteTs,
            'is_deleted': remoteDeleted ? 1 : 0,
            'needs_push': 0,
            'created_at': r['created_at'] as String?,
          }, conflictAlgorithm: ConflictAlgorithm.ignore);
          if (!remoteDeleted) changed = true;
        } else {
          final localTs = existing.first['last_modified'] as int? ?? 0;
          // Remote strictly newer → take remote version
          if (remoteTs > localTs) {
            await txn.update(
              'entries',
              {
                'date': r['date'] as String,
                'shift': r['shift'] as String,
                'user': r['user'] as String,
                'vacation': (r['vacation'] as bool? ?? false) ? 1 : 0,
                'no_playground': (r['no_playground'] as bool? ?? false) ? 1 : 0,
                'duration': r['duration'] as String?,
                'kids': r['kids'] as String?,
                'activities': r['activities'] as String?,
                'excuse': r['excuse'] as String?,
                'start_time': r['start_time'] as String?,
                'end_time': r['end_time'] as String?,
                ..._placeFields(r),
                'last_modified': remoteTs,
                'is_deleted': remoteDeleted ? 1 : 0,
                'needs_push': 0,
              },
              where: 'uuid = ?',
              whereArgs: [uuid],
            );
            changed = true;
          }
          // remoteTs <= localTs → keep local (tie-break: local device wins)
        }
      }

      // ── Records hard-deleted on the server ───────────────
      for (final uuid
          in (remote['deleted_uuids'] as List? ?? []).cast<String>()) {
        final n = await txn.update(
          'entries',
          {'is_deleted': 1, 'needs_push': 0},
          where: 'uuid = ? AND is_deleted = 0',
          whereArgs: [uuid],
        );
        if (n > 0) changed = true;
      }

      // ── Plans ─────────────────────────────────────────────
      // Newer wins, like entries. The reminder columns are never touched:
      // each phone keeps its own.
      String? text(Object? v) => v is String && v.isNotEmpty ? v : null;
      for (final r
          in (remote['plans'] as List? ?? []).cast<Map<String, dynamic>>()) {
        final id = r['id'] as String? ?? '';
        if (id.isEmpty) continue;
        final remoteTs = r['last_modified'] as int? ?? 0;
        final deleted = (r['is_deleted'] as int? ?? 0) == 1;
        final values = <String, Object?>{
          'title': r['title'] as String? ?? '',
          'kid_names': text(r['kid_names']) ?? '[]',
          'repeat_days': text(r['repeat_days']) ?? '[]',
          'date_from': text(r['date_from']),
          'date_to': text(r['date_to']),
          'shift': text(r['shift']) ?? 'morning',
          'outdoor': r['outdoor'] as int? ?? 1,
          'is_active': r['is_active'] as int? ?? 1,
          'last_modified': remoteTs,
          'is_deleted': deleted ? 1 : 0,
          'needs_push': 0,
        };
        final createdAt = text(r['created_at']);
        if (createdAt != null) values['created_at'] = createdAt;

        final existing = await txn
            .query('recurring_activities', where: 'id = ?', whereArgs: [id]);
        if (existing.isEmpty) {
          await txn.insert('recurring_activities', {'id': id, ...values});
          if (!deleted) changed = true;
        } else if (remoteTs >
            (existing.first['last_modified'] as int? ?? 0)) {
          await txn.update('recurring_activities', values,
              where: 'id = ?', whereArgs: [id]);
          changed = true;
        } else {
          continue;
        }
        if (deleted) {
          await txn.delete('recurring_activity_logs',
              where: 'activity_id = ?', whereArgs: [id]);
        }
      }

      // ── Plan days (Done / Skip) ──────────────────────────
      // One per plan and day. A day this phone only assumed was missed
      // gives way to what the other phone actually marked.
      for (final r in (remote['plan_logs'] as List? ?? [])
          .cast<Map<String, dynamic>>()) {
        final activityId = r['activity_id'] as String? ?? '';
        final date = r['date'] as String? ?? '';
        final status = r['status'] as String? ?? '';
        if (activityId.isEmpty || date.isEmpty) continue;
        if (status != 'confirmed' && status != 'skipped') continue;
        final gone = await txn.query('recurring_activities',
            where: 'id = ? AND is_deleted = 1', whereArgs: [activityId]);
        if (gone.isNotEmpty) continue;

        final remoteTs = r['last_modified'] as int? ?? 0;
        final values = <String, Object?>{
          'status': status,
          'entry_uuid': text(r['entry_uuid']),
          'skip_reason': text(r['skip_reason']),
          'last_modified': remoteTs,
          'needs_push': 0,
        };
        final existing = await txn.query('recurring_activity_logs',
            where: 'activity_id = ? AND date = ?',
            whereArgs: [activityId, date]);
        if (existing.isEmpty) {
          await txn.insert(
              'recurring_activity_logs',
              {
                'id': text(r['id']) ?? Entry.generateUuid(),
                'activity_id': activityId,
                'date': date,
                ...values,
              },
              conflictAlgorithm: ConflictAlgorithm.replace);
          changed = true;
        } else if (existing.first['status'] == 'missed' ||
            remoteTs > (existing.first['last_modified'] as int? ?? 0)) {
          await txn.update('recurring_activity_logs', values,
              where: 'activity_id = ? AND date = ?',
              whereArgs: [activityId, date]);
          changed = true;
        }
      }

      // ── Family config & tags ──────────────────────────────
      // Only overwrite if remote was updated more recently than our local
      // config. Must read through txn — using the db handle here would
      // deadlock behind this very transaction.
      final metaRows = await txn.query('sync_meta',
          where: 'key = ?', whereArgs: ['family_updated_at']);
      final localFamilyTs = metaRows.isEmpty
          ? 0
          : int.tryParse(metaRows.first['value'] as String) ?? 0;
      final remoteFamilyTs = remote['family_updated_at'] as int? ?? 0;

      if (remoteFamilyTs > localFamilyTs) {
        final rParents = (remote['parents'] as List? ?? []).cast<String>();
        final rKids = (remote['kids'] as List? ?? []).cast<String>();
        if (rParents.isNotEmpty && rKids.isNotEmpty) {
          await txn.delete('parents');
          await txn.delete('kids');
          for (var i = 0; i < rParents.length; i++) {
            await txn.insert('parents', {'name': rParents[i], 'sort_order': i},
                conflictAlgorithm: ConflictAlgorithm.ignore);
          }
          for (var i = 0; i < rKids.length; i++) {
            await txn.insert('kids', {'name': rKids[i], 'sort_order': i},
                conflictAlgorithm: ConflictAlgorithm.ignore);
          }
          await txn.insert('sync_meta',
              {'key': 'family_updated_at', 'value': '$remoteFamilyTs'},
              conflictAlgorithm: ConflictAlgorithm.replace);
          changed = true;
        }
      }

      // Tags: always union — never remove a tag a user previously created
      for (final tag in (remote['activity_tags'] as List? ?? []).cast<String>()) {
        await txn.insert('tags', {'type': 'activity', 'name': tag},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
      for (final tag in (remote['excuse_tags'] as List? ?? []).cast<String>()) {
        await txn.insert('tags', {'type': 'excuse', 'name': tag},
            conflictAlgorithm: ConflictAlgorithm.ignore);
      }
    });
    if (changed) entriesVersion.value++;
    return changed;
  }

  // ── Backup (Settings › Your data) ─────────────────────────
  // A backup is the family's whole log in the shape mergeFromJson reads
  // from iCloud, so a restore merges like a sync does: what is already on
  // the phone stays, and the newer copy of a visit or plan wins.

  /// sync_meta keys that are the family's own choices (language, look,
  /// goal, daily reminders, Today's sections) and travel with a backup.
  /// The rest (iCloud zone, push flags, reminder id scheme) belongs to the
  /// install that wrote it.
  static bool isBackupSetting(String key) =>
      key.startsWith('setting_') ||
      key.startsWith('custom_') ||
      key.startsWith('goal_') ||
      key.startsWith('notif_outdoor_') ||
      key.startsWith('notif_log_') ||
      key == 'dashboard_layout';

  /// Everything on this phone for a backup file: visits (deleted ones too,
  /// so a delete isn't undone by an older copy elsewhere), plans with their
  /// reminders, the Done / Skip days, names, tags and settings.
  Future<Map<String, dynamic>> backupSnapshot() async {
    final db = await database;
    final entries = await db.query('entries', orderBy: 'date, id');
    final plans = await db.query('recurring_activities', orderBy: 'id');
    final logs = await db.query('recurring_activity_logs',
        where: "status != 'missed'", orderBy: 'date, activity_id');
    final meta = await db.query('sync_meta', orderBy: 'key');
    return {
      ...await exportConfig(),
      'entries': [for (final r in entries) Entry.fromMap(r).toJsonMap()],
      'plans': [
        for (final r in plans)
          {
            ..._planFields(r),
            'notify_enabled': r['notify_enabled'] as int? ?? 0,
            'notify_hour': r['notify_hour'] as int?,
            'notify_minute': r['notify_minute'] as int?,
            'notify_message': r['notify_message'] as String?,
          },
      ],
      'plan_logs': logs.map(_planLogFields).toList(),
      'settings': {
        for (final m in meta)
          if (isBackupSetting(m['key'] as String))
            m['key'] as String: m['value'] as String,
      },
    };
  }

  /// Adds a [backupSnapshot] to this phone. The backup's names win over the
  /// ones here (whoever restores wants their family back), its settings
  /// replace these, and each plan gets its reminder back. Everything is
  /// then marked for iCloud, so a family log this phone shares gets it too.
  Future<void> restoreBackup(Map<String, dynamic> backup) async {
    // Strictly newer than the names here, even when they were saved this
    // very millisecond: mergeFromJson only takes a newer family.
    final localFamilyTs = int.tryParse(await getMeta('family_updated_at') ?? '') ?? 0;
    final now = DateTime.now().millisecondsSinceEpoch;
    await mergeFromJson({
      ...backup,
      'deleted_uuids': const <String>[],
      'family_updated_at': now > localFamilyTs ? now : localFamilyTs + 1,
    });
    final db = await database;
    await db.transaction((txn) async {
      for (final p
          in (backup['plans'] as List? ?? []).cast<Map<String, dynamic>>()) {
        final id = p['id'] as String? ?? '';
        if (id.isEmpty) continue;
        // Only a plan the merge kept as the backup's version: a newer one
        // already on this phone keeps its own reminder.
        await txn.update(
          'recurring_activities',
          {
            'notify_enabled': p['notify_enabled'] as int? ?? 0,
            'notify_hour': p['notify_hour'] as int?,
            'notify_minute': p['notify_minute'] as int?,
            'notify_message': p['notify_message'] as String?,
          },
          where: 'id = ? AND last_modified = ?',
          whereArgs: [id, p['last_modified'] as int? ?? 0],
        );
      }
      final settings =
          (backup['settings'] as Map? ?? {}).cast<String, dynamic>();
      for (final s in settings.entries) {
        final value = s.value;
        if (!isBackupSetting(s.key) || value is! String) continue;
        await txn.insert('sync_meta', {'key': s.key, 'value': value},
            conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    await markAllForPush();
    entriesVersion.value++;
  }

  // ── Entry update (for edit-after-confirm) ─────────────────

  Future<Entry> updateEntry(Entry entry) async {
    final db = await database;
    final map = entry.toMap()
      ..['last_modified'] = DateTime.now().millisecondsSinceEpoch
      ..['needs_push'] = 1;
    await db.update('entries', map, where: 'uuid = ?', whereArgs: [entry.uuid]);
    entriesVersion.value++;
    final rows = await db.query('entries', where: 'uuid = ?', whereArgs: [entry.uuid]);
    return Entry.fromMap(rows.first);
  }

  Future<Entry?> getEntryByUuid(String uuid) async {
    final db = await database;
    final rows =
        await db.query('entries', where: 'uuid = ?', whereArgs: [uuid]);
    return rows.isEmpty ? null : Entry.fromMap(rows.first);
  }

  // ── Recurring activities CRUD ──────────────────────────────

  Future<List<RecurringActivity>> getAllRecurringActivities() async {
    final db = await database;
    final rows = await db.query('recurring_activities',
        where: 'is_deleted = 0', orderBy: 'created_at');
    return rows.map(RecurringActivity.fromMap).toList();
  }

  Future<List<RecurringActivity>> getActiveRecurringActivities() async {
    final db = await database;
    final rows = await db.query('recurring_activities',
        where: 'is_active = 1 AND is_deleted = 0', orderBy: 'created_at');
    return rows.map(RecurringActivity.fromMap).toList();
  }

  Future<void> upsertRecurringActivity(RecurringActivity a) async {
    final db = await database;
    await db.insert(
        'recurring_activities',
        a.toMap()
          ..['last_modified'] = DateTime.now().millisecondsSinceEpoch
          ..['is_deleted'] = 0
          ..['needs_push'] = 1,
        conflictAlgorithm: ConflictAlgorithm.replace);
    plansVersion.value++;
  }

  /// The plan with [id]; null when there is none or it was deleted.
  Future<RecurringActivity?> getRecurringActivity(String id) async {
    final db = await database;
    final rows = await db.query('recurring_activities',
        where: 'id = ? AND is_deleted = 0', whereArgs: [id]);
    return rows.isEmpty ? null : RecurringActivity.fromMap(rows.first);
  }

  // The row stays as a marker so the deletion reaches the other phone;
  // the plan's days go right away.
  Future<void> deleteRecurringActivity(String id) async {
    final db = await database;
    await db.update(
      'recurring_activities',
      {
        'is_deleted': 1,
        'is_active': 0,
        'notify_enabled': 0,
        'last_modified': DateTime.now().millisecondsSinceEpoch,
        'needs_push': 1,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    await db.delete('recurring_activity_logs',
        where: 'activity_id = ?', whereArgs: [id]);
    plansVersion.value++;
  }

  // ── Recurring logs ─────────────────────────────────────────

  Future<List<RecurringLog>> getRecurringLogsForDate(String date) async {
    final db = await database;
    final rows = await db.query('recurring_activity_logs',
        where: 'date = ?', whereArgs: [date]);
    return rows.map(RecurringLog.fromMap).toList();
  }

  Future<List<RecurringLog>> getRecurringLogsForActivity(
      String activityId) async {
    final db = await database;
    final rows = await db.query('recurring_activity_logs',
        where: 'activity_id = ?', whereArgs: [activityId]);
    return rows.map(RecurringLog.fromMap).toList();
  }

  Future<RecurringLog> upsertRecurringLog(RecurringLog log) async {
    final db = await database;
    await db.insert(
        'recurring_activity_logs',
        log.toMap()
          ..['last_modified'] = DateTime.now().millisecondsSinceEpoch
          ..['needs_push'] = log.status == 'missed' ? 0 : 1,
        conflictAlgorithm: ConflictAlgorithm.replace);
    final rows = await db.query('recurring_activity_logs',
        where: 'activity_id = ? AND date = ?',
        whereArgs: [log.activityId, log.date]);
    plansVersion.value++;
    return RecurringLog.fromMap(rows.first);
  }
}

// ── Notification preferences data class ──────────────────

class NotifPrefs {
  final bool outdoorEnabled;
  final int outdoorHour;
  final int outdoorMinute;
  final bool logEnabled;
  final int logHour;
  final int logMinute;

  const NotifPrefs({
    this.outdoorEnabled = false,
    this.outdoorHour = 15,   // 3 PM default
    this.outdoorMinute = 0,
    this.logEnabled = false,
    this.logHour = 20,       // 8 PM default
    this.logMinute = 0,
  });

  NotifPrefs copyWith({
    bool? outdoorEnabled,
    int? outdoorHour,
    int? outdoorMinute,
    bool? logEnabled,
    int? logHour,
    int? logMinute,
  }) =>
      NotifPrefs(
        outdoorEnabled: outdoorEnabled ?? this.outdoorEnabled,
        outdoorHour: outdoorHour ?? this.outdoorHour,
        outdoorMinute: outdoorMinute ?? this.outdoorMinute,
        logEnabled: logEnabled ?? this.logEnabled,
        logHour: logHour ?? this.logHour,
        logMinute: logMinute ?? this.logMinute,
      );
}
