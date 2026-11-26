// What the Home Screen widgets are given: day marks, the streak on each
// coming day, and the plans still to come.

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:playground_tracker/db/database_helper.dart';
import 'package:playground_tracker/models/entry.dart';
import 'package:playground_tracker/models/recurring_activity.dart';
import 'package:playground_tracker/services/widget_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final db = DatabaseHelper.instance;
  // Thursday 26 November 2026, mid-morning.
  final now = DateTime(2026, 11, 26, 10);

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    DatabaseHelper.databasePathOverride = inMemoryDatabasePath;
  });

  setUp(() async {
    await DatabaseHelper.resetForTests();
  });

  Entry visit(String date, String user) =>
      Entry(date: date, shift: 'morning', user: user, vacation: false);

  test('the week marks and the streak on the coming days', () async {
    await db.insertEntry(visit('2026-11-24', 'Mom'));
    await db.insertEntry(visit('2026-11-25', 'Mom,Dad'));
    await db.insertEntry(const Entry(
        date: '2026-11-20', shift: 'morning', user: 'Mom', vacation: true));

    final data = await WidgetService.build(now);
    final days = data['days'] as Map<String, int>;
    // From last week's Monday to two weeks ahead.
    expect(days.keys.first, '2026-11-16');
    expect(days.keys.last, '2026-12-10');
    expect(days['2026-11-20'], -1);
    expect(days['2026-11-24'], 1);
    expect(days['2026-11-25'], 2);
    expect(days['2026-11-26'], 0);

    final streaks = data['streaks'] as Map<String, Map<String, dynamic>>;
    expect(streaks['2026-11-26']!['days'], 2);
    expect(streaks['2026-11-26']!['status'], 'Go out today to keep it going');
    // Nothing logged today: tomorrow the streak is at risk, after that gone.
    expect(streaks['2026-11-27']!['atRisk'], true);
    expect(streaks['2026-11-28']!['days'], 0);
    expect(streaks['2026-11-28']!['status'], 'Go out today to start one');
    expect(streaks.length, 8);

    expect(data['weekdays'], ['M', 'T', 'W', 'T', 'F', 'S', 'S']);
  });

  test('plans still to come: done ones today are left out, mornings first',
      () async {
    // 0 = Monday, so 3 = Thursday and 4 = Friday.
    await db.upsertRecurringActivity(const RecurringActivity(
        id: 'football',
        title: 'Football',
        kidNames: ['Bean'],
        repeatDays: [3],
        shift: 'evening'));
    await db.upsertRecurringActivity(const RecurringActivity(
        id: 'swim', title: 'Swimming', kidNames: [], repeatDays: [3, 4]));
    await db.upsertRecurringLog(const RecurringLog(
        id: 'l1', activityId: 'swim', date: '2026-11-26', status: 'confirmed'));

    final plans = (await WidgetService.build(now))['plans'] as List;
    expect(plans.map((p) => '${p['date']} ${p['title']}'), [
      '2026-11-26 Football',
      '2026-11-27 Swimming',
      '2026-12-03 Swimming',
      '2026-12-03 Football',
      '2026-12-04 Swimming',
    ]);
    expect(plans.first['detail'], 'Evening · Bean');
    expect(plans[1]['detail'], 'Morning');
    // The app's date order (European by default), as everywhere else.
    expect(plans[1]['day'], 'Fri, 27 Nov');
  });

  test('colours go as #AARRGGBB, texts in the app language', () async {
    final data = await WidgetService.build(now);
    final colors = data['colors'] as Map<String, dynamic>;
    expect(colors['bg'], matches(RegExp(r'^#[0-9A-F]{8}$')));
    expect((data['texts'] as Map)['tomorrow'], 'Tomorrow');
    expect(data['plans'], isEmpty);
  });
}
