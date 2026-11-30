import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../db/database_helper.dart';
import '../models/dashboard_prefs.dart';
import '../notifications/notification_service.dart';
import '../settings/app_settings.dart';
import '../sync/sync_service.dart';

/// Settings › Your data › Backup: the family's whole log in one file that
/// the person keeps (Files, Mail, AirDrop), and the way back in on another
/// iPhone or another copy of the app. iOS gives every copy of an app its
/// own data: the App Store version starts empty even when a hand-installed
/// version of Playground Tracker is on the same phone, so a backup is how
/// the log moves over.
class BackupService {
  static const _channel = MethodChannel('com.playground.tracker/share');

  /// Written into every backup, so any other JSON file is turned away.
  static const format = 'playground-tracker-backup';

  /// Raise when the file's shape changes in a way older versions of the app
  /// can't read; they then refuse the file instead of half-reading it.
  static const version = 1;

  /// The backup of everything on this phone, ready to be written out.
  static Future<Map<String, dynamic>> create() async => {
        'format': format,
        'version': version,
        'saved_at': DateTime.now().toUtc().toIso8601String(),
        ...await DatabaseHelper.instance.backupSnapshot(),
      };

  /// Writes the backup and opens the share sheet (Save to Files, AirDrop,
  /// Mail). False when that isn't possible.
  static Future<bool> save() async {
    try {
      final day = DateFormat('yyyy-MM-dd').format(DateTime.now());
      final file = File(
          '${Directory.systemTemp.path}/playground-tracker-backup-$day.json');
      await file.writeAsString(
          const JsonEncoder.withIndent(' ').convert(await create()));
      await _channel.invokeMethod<void>('shareFile', {'path': file.path});
      return true;
    } catch (e) {
      debugPrint('[backup] save failed: $e');
      return false;
    }
  }

  /// Opens the iPhone's Files picker. The path of a copy of the chosen
  /// file, or null when the person cancelled.
  static Future<String?> pickFile() =>
      _channel.invokeMethod<String>('pickFile');

  /// Reads [text] as a backup. Throws a [BackupException] for anything
  /// else: another file, or one from a newer version of the app.
  static Backup parse(String text) {
    Object? data;
    try {
      data = jsonDecode(text);
    } on FormatException {
      throw const BackupException(BackupProblem.notBackup);
    }
    if (data is! Map<String, dynamic> || data['format'] != format) {
      throw const BackupException(BackupProblem.notBackup);
    }
    final v = data['version'];
    if (v is! int) throw const BackupException(BackupProblem.notBackup);
    if (v > version) throw const BackupException(BackupProblem.tooNew);
    if (!_wellFormed(data)) {
      throw const BackupException(BackupProblem.notBackup);
    }
    return Backup(data);
  }

  /// Every field the restore reads has the type it expects, so a damaged or
  /// hand-edited file is refused before anything is written.
  static bool _wellFormed(Map<String, dynamic> d) {
    bool listOf(Object? v, bool Function(Object?) ok) =>
        v == null || (v is List && v.every(ok));
    bool str(Object? v) => v is String;
    bool optStr(Object? v) => v == null || v is String;
    bool optInt(Object? v) => v == null || v is int;
    bool optBool(Object? v) => v == null || v is bool;
    bool optNum(Object? v) => v == null || v is num;

    bool entry(Object? e) =>
        e is Map<String, dynamic> &&
        e['uuid'] is String &&
        (e['uuid'] as String).isNotEmpty &&
        str(e['date']) &&
        str(e['shift']) &&
        str(e['user']) &&
        optBool(e['vacation']) &&
        optBool(e['no_playground']) &&
        optBool(e['is_deleted']) &&
        optInt(e['last_modified']) &&
        [
          'duration', 'kids', 'activities', 'excuse', 'start_time',
          'end_time', 'created_at', 'place_name', 'place_id',
        ].every((k) => optStr(e[k])) &&
        optNum(e['place_lat']) &&
        optNum(e['place_lon']);

    bool plan(Object? p) =>
        p is Map<String, dynamic> &&
        str(p['id']) &&
        optStr(p['title']) &&
        [
          'outdoor', 'is_active', 'last_modified', 'is_deleted',
          'notify_enabled', 'notify_hour', 'notify_minute',
        ].every((k) => optInt(p[k])) &&
        optStr(p['notify_message']);

    bool planLog(Object? l) =>
        l is Map<String, dynamic> &&
        optStr(l['activity_id']) &&
        optStr(l['date']) &&
        optStr(l['status']) &&
        optInt(l['last_modified']);

    final settings = d['settings'];
    return listOf(d['entries'], entry) &&
        listOf(d['plans'], plan) &&
        listOf(d['plan_logs'], planLog) &&
        listOf(d['parents'], str) &&
        listOf(d['kids'], str) &&
        listOf(d['activity_tags'], str) &&
        listOf(d['excuse_tags'], str) &&
        (settings == null ||
            (settings is Map && settings.values.every(str)));
  }

  /// Adds [backup] to this phone (see DatabaseHelper.restoreBackup), then
  /// brings the settings, reminders and screens up to date and sends the
  /// result to iCloud.
  static Future<void> restore(Backup backup) async {
    await DatabaseHelper.instance.restoreBackup(backup.data);
    await AppSettings.instance.reload();
    await DashboardPrefs.instance.load();
    try {
      await NotificationService.instance.restoreSchedule();
    } catch (e) {
      debugPrint('[backup] reminders not rescheduled: $e');
    }
    SyncService.instance.dataVersion.value++;
    SyncService.instance.sync();
  }
}

/// A backup file that passed [BackupService.parse].
class Backup {
  final Map<String, dynamic> data;
  const Backup(this.data);

  /// When it was saved, in local time; null if the file doesn't say.
  DateTime? get savedAt =>
      DateTime.tryParse(data['saved_at'] as String? ?? '')?.toLocal();

  List<Map<String, dynamic>> _list(String key) =>
      (data[key] as List? ?? []).cast<Map<String, dynamic>>();

  /// Days with a visit or "nobody went" / "on vacation", deleted ones left
  /// out: what the person sees in their log.
  int get entries =>
      _list('entries').where((e) => e['is_deleted'] != true).length;

  /// Plans, deleted ones left out.
  int get plans => _list('plans').where((p) => p['is_deleted'] != 1).length;

  List<String> get parents =>
      (data['parents'] as List? ?? []).cast<String>();
}

enum BackupProblem { notBackup, tooNew }

class BackupException implements Exception {
  final BackupProblem problem;
  const BackupException(this.problem);

  @override
  String toString() => 'BackupException($problem)';
}
