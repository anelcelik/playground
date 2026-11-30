// Settings › Backup: a backup made on one install restores everything on
// another (the hand-installed app → the App Store app), merges instead of
// replacing, and refuses files that aren't backups.

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:playground_tracker/db/database_helper.dart';
import 'package:playground_tracker/models/entry.dart';
import 'package:playground_tracker/models/recurring_activity.dart';
import 'package:playground_tracker/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    DatabaseHelper.databasePathOverride = inMemoryDatabasePath;
  });

  setUp(() async => DatabaseHelper.resetForTests());

  /// A phone that has been in use: two visits (one deleted), a vacation
  /// day, a plan with a reminder and a Done day, names, tags, settings.
  Future<void> fillPhone() async {
    await db.saveFamily(['Mom', 'Dad'], ['Bean', 'Pea']);
    await db.addTag('activity', 'Swings');
    await db.addTag('excuse', 'Rain');
    final visit = await db.insertEntry(const Entry(
      date: '2026-10-01',
      shift: 'evening',
      user: 'Mom,Dad',
      vacation: false,
      kids: 'Bean',
      duration: '1h 25m',
      startTime: '15:10',
      endTime: '16:35',
      activities: 'Swings',
      placeName: 'Letná playground',
      placeId: 'I12345',
      placeLat: 50.0975,
      placeLon: 14.4236,
    ));
    final gone = await db.insertEntry(const Entry(
        date: '2026-10-02', shift: 'morning', user: 'Dad', vacation: false));
    await db.deleteEntry(gone.id!);
    await db.insertEntry(const Entry(
        date: '2026-10-03', shift: 'morning', user: '', vacation: true));
    await db.upsertRecurringActivity(const RecurringActivity(
      id: 'football',
      title: 'Football',
      kidNames: ['Bean'],
      repeatDays: [0, 2],
      shift: 'evening',
      notifyEnabled: true,
      notifyHour: 16,
      notifyMinute: 30,
      notifyMessage: 'Boots!',
    ));
    await db.upsertRecurringLog(RecurringLog(
      id: 'log1',
      activityId: 'football',
      date: '2026-10-01',
      status: 'confirmed',
      entryUuid: visit.uuid,
    ));
    await db.setMeta('setting_language', 'bs');
    await db.setMeta('setting_palette', 'swing');
    await db.setMeta('goal_period', 'week');
    await db.setMeta('goal_minutes', '420');
    await db.setMeta('notif_outdoor_on', '1');
    await db.setMeta('dashboard_layout', '["streak"]');
    await db.setMeta('notif_scheme', '2');
    await db.setMeta('ck_zone_owner', 'someone');
  }

  /// The backup as it would come back from the file.
  Future<Backup> backupRoundTrip() async =>
      BackupService.parse(jsonEncode(await BackupService.create()));

  Future<void> freshPhone() => DatabaseHelper.resetForTests();

  test('everything comes back on a fresh install', () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    expect(backup.entries, 2); // the deleted visit isn't counted
    expect(backup.plans, 1);
    expect(backup.parents, ['Mom', 'Dad']);
    expect(backup.savedAt, isNotNull);

    await freshPhone();
    await db.restoreBackup(backup.data);

    final family = await db.getFamily();
    expect(family.parents, ['Mom', 'Dad']);
    expect(family.kids, ['Bean', 'Pea']);
    expect(await db.getTags('activity'), contains('Swings'));
    expect(await db.getTags('excuse'), contains('Rain'));

    final entries = await db.getAllEntries();
    expect(entries.map((e) => e.date), ['2026-10-03', '2026-10-01']);
    final visit = entries.firstWhere((e) => e.date == '2026-10-01');
    expect(visit.user, 'Mom,Dad');
    expect(visit.duration, '1h 25m');
    expect(visit.startTime, '15:10');
    expect(visit.endTime, '16:35');
    expect(visit.activities, 'Swings');
    expect(visit.place!.name, 'Letná playground');
    expect(visit.place!.id, 'I12345');
    expect(visit.place!.lat, closeTo(50.0975, 1e-9));
    expect(visit.place!.lon, closeTo(14.4236, 1e-9));
    expect(entries.firstWhere((e) => e.date == '2026-10-03').vacation, isTrue);

    final plan = await db.getRecurringActivity('football');
    expect(plan, isNotNull);
    expect(plan!.repeatDays, [0, 2]);
    expect(plan.shift, 'evening');
    expect(plan.notifyEnabled, isTrue, reason: 'the reminder comes back');
    expect(plan.notifyHour, 16);
    expect(plan.notifyMinute, 30);
    expect(plan.notifyMessage, 'Boots!');
    final logs = await db.getRecurringLogsForActivity('football');
    expect(logs.single.status, 'confirmed');
    expect(logs.single.entryUuid, visit.uuid);

    expect(await db.getMeta('setting_language'), 'bs');
    expect(await db.getMeta('setting_palette'), 'swing');
    expect(await db.getMeta('goal_minutes'), '420');
    expect(await db.getMeta('notif_outdoor_on'), '1');
    expect(await db.getMeta('dashboard_layout'), '["streak"]');
    // What belongs to the install that wrote the backup stays behind.
    expect(await db.getMeta('notif_scheme'), isNull);
    expect(await db.getMeta('ck_zone_owner'), isNull);
  });

  test('a deleted visit stays deleted', () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    await freshPhone();
    await db.restoreBackup(backup.data);
    expect((await db.getAllEntries()).any((e) => e.date == '2026-10-02'),
        isFalse);
  });

  test('everything restored goes to iCloud on the next sync', () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    await freshPhone();
    await db.restoreBackup(backup.data);
    expect((await db.getDirtyEntries()).length, 3);
    expect((await db.getDirtyPlans()).single['id'], 'football');
    expect((await db.getDirtyPlanLogs()).length, 1);
    expect(await db.isConfigDirty(), isTrue);
  });

  test('a restore adds to what is there and keeps the newer copy', () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    final visit = (await db.getAllEntries())
        .firstWhere((e) => e.date == '2026-10-01');

    // Later on this phone: the visit gets edited, a new one is logged.
    await db.updateEntry(Entry(
      id: visit.id,
      uuid: visit.uuid,
      date: visit.date,
      shift: visit.shift,
      user: visit.user,
      vacation: false,
      duration: '2h',
      lastModified: visit.lastModified + 1000,
    ));
    await db.insertEntry(const Entry(
        date: '2026-11-01', shift: 'morning', user: 'Mom', vacation: false));

    await db.restoreBackup(backup.data);

    final entries = await db.getAllEntries();
    expect(entries.map((e) => e.date),
        containsAll(['2026-11-01', '2026-10-01', '2026-10-03']));
    expect(entries.where((e) => e.date == '2026-10-01').single.duration, '2h',
        reason: 'the newer edit on this phone wins over the older backup');
  });

  test("the backup's names replace the ones typed during onboarding",
      () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    await freshPhone();
    await db.saveFamily(['Me'], ['Kid']);
    await db.restoreBackup(backup.data);
    final family = await db.getFamily();
    expect(family.parents, ['Mom', 'Dad']);
    expect(family.kids, ['Bean', 'Pea']);
  });

  test('a newer plan on this phone keeps its own reminder', () async {
    await fillPhone();
    final backup = await backupRoundTrip();
    final plan = (await db.getRecurringActivity('football'))!;
    await Future<void>.delayed(const Duration(milliseconds: 5));
    await db.upsertRecurringActivity(plan.copyWith(notifyHour: 9));
    await db.restoreBackup(backup.data);
    expect((await db.getRecurringActivity('football'))!.notifyHour, 9);
  });

  group('parse refuses', () {
    void refused(String text, BackupProblem problem) => expect(
        () => BackupService.parse(text),
        throwsA(isA<BackupException>()
            .having((e) => e.problem, 'problem', problem)));

    test('text that is not JSON',
        () => refused('date,part of day\n2026-10-01,morning', BackupProblem.notBackup));
    test('other JSON', () => refused('{"entries": []}', BackupProblem.notBackup));
    test('a list', () => refused('[1, 2]', BackupProblem.notBackup));
    test('a backup without a version', () => refused(
        '{"format": "playground-tracker-backup"}', BackupProblem.notBackup));
    test('a backup from a newer app', () => refused(
        '{"format": "playground-tracker-backup", "version": 99}',
        BackupProblem.tooNew));
    test('a visit without its date', () => refused(
        jsonEncode({
          'format': BackupService.format,
          'version': 1,
          'entries': [
            {'uuid': 'a', 'shift': 'morning', 'user': 'Mom'}
          ],
        }),
        BackupProblem.notBackup));
    test('a name that is not text', () => refused(
        jsonEncode({
          'format': BackupService.format,
          'version': 1,
          'parents': [1],
        }),
        BackupProblem.notBackup));
  });

  test('an empty backup is fine', () async {
    final backup = await backupRoundTrip();
    expect(backup.entries, 0);
    expect(backup.plans, 0);
    await db.restoreBackup(backup.data);
    expect(await db.getAllEntries(), isEmpty);
  });
}
