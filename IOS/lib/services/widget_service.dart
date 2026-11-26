import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:intl/intl.dart';

import '../db/database_helper.dart';
import '../l10n/l10n.dart';
import '../models/calendar_days.dart';
import '../models/entry.dart';
import '../models/streak.dart';
import '../settings/app_settings.dart';
import '../sync/sync_service.dart';

/// Feeds the Home Screen widgets (ios/PlaygroundWidgets): the streak, the
/// week and the next plans, already in the app's language and colours.
/// AppDelegate's WidgetBridge stores it in the App Group the widgets read.
///
/// The widgets work out "today" themselves, so they stay right after
/// midnight without the app: the data covers last week to two weeks ahead,
/// with the streak worked out for each of the coming days.
class WidgetService with WidgetsBindingObserver {
  WidgetService._();
  static final WidgetService instance = WidgetService._();

  static const _channel = MethodChannel('com.playground.tracker/widget');

  /// The plans shown come from this many days, today included.
  static const planDays = 14;

  Timer? _debounce;
  String? _lastSent;
  bool _started = false;

  bool get _isIos => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  void start() {
    if (_started || !_isIos) return;
    _started = true;
    final db = DatabaseHelper.instance;
    db.entriesVersion.addListener(schedule);
    db.plansVersion.addListener(schedule);
    SyncService.instance.dataVersion.addListener(schedule);
    // Language, date format and colours.
    AppSettings.instance.addListener(schedule);
    WidgetsBinding.instance.addObserver(this);
    schedule();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A new day since the app was last open, perhaps.
    if (state == AppLifecycleState.resumed) schedule();
  }

  /// Many changes come in a burst (a sync, a backup restore): send once.
  void schedule() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 600), _send);
  }

  Future<void> _send() async {
    try {
      final now = DateTime.now();
      final data = await build(now);
      final json = jsonEncode(data);
      if (json == _lastSent) return;
      await _channel.invokeMethod<void>('update',
          jsonEncode({...data, 'updated': now.toIso8601String()}));
      _lastSent = json;
    } on MissingPluginException {
      // A build without the widget bridge.
    } catch (e, st) {
      debugPrint('[widget] update failed: $e\n$st');
    }
  }

  /// What the widgets get, for [now]. Public for the tests.
  static Future<Map<String, dynamic>> build(DateTime now) async {
    final db = DatabaseHelper.instance;
    final l = currentL10n;
    final today = DateTime(now.year, now.month, now.day);
    final entries = await db.getAllEntries();
    final plans = await db.getActiveRecurringActivities();
    final todayLogs = await db.getRecurringLogsForDate(dayKey(today));

    // Day marks as on Today's week strip, from last week's Monday to the end
    // of the plan window: -1 vacation, else how many parents went out.
    final byDate = <String, List<Entry>>{};
    for (final e in entries) {
      if (!e.isDeleted) (byDate[e.date] ??= []).add(e);
    }
    final firstMonday = addDays(today, -(today.weekday - 1) - 7);
    final days = <String, int>{};
    for (var d = firstMonday;
        !d.isAfter(addDays(today, planDays));
        d = addDays(d, 1)) {
      final list = byDate[dayKey(d)] ?? const <Entry>[];
      days[dayKey(d)] = list.any((e) => e.vacation)
          ? -1
          : list
              .where((e) => !e.vacation && !e.noPlayground)
              .expand((e) => e.userList)
              .toSet()
              .length;
    }

    // The streak on each coming day, if nothing more gets logged.
    final streaks = <String, Map<String, dynamic>>{};
    for (var i = 0; i <= 7; i++) {
      final d = addDays(today, i);
      final s = currentStreak(entries, d);
      streaks[dayKey(d)] = {
        'days': s.days,
        'label': l.streakDays(s.days).toUpperCase(),
        'status': s.doneToday
            ? l.streakDoneToday
            : s.days == 0
                ? l.streakStart
                : s.atRisk
                    ? l.streakAtRisk
                    : l.streakKeepGoing,
        'atRisk': s.atRisk,
      };
    }

    // Plans still to come: today's that are not done or skipped yet, then
    // the next days', mornings first.
    final settled = {
      for (final log in todayLogs)
        if (log.status == 'confirmed' || log.status == 'skipped') log.activityId
    };
    final upcoming = <Map<String, dynamic>>[];
    for (var i = 0; i < planDays && upcoming.length < 6; i++) {
      final d = addDays(today, i);
      final due = plans
          .where((p) => p.appliesTo(d) && !(i == 0 && settled.contains(p.id)))
          .toList()
        ..sort((a, b) {
          final byShift = _shiftOrder(a.shift).compareTo(_shiftOrder(b.shift));
          return byShift != 0 ? byShift : a.title.compareTo(b.title);
        });
      for (final p in due) {
        upcoming.add({
          'date': dayKey(d),
          'day': _dayLabel(d),
          'title': p.title,
          'detail': [
            p.shift == 'evening' ? l.evening : l.morning,
            if (p.kidNames.isNotEmpty) p.kidNames.join(', '),
          ].join(' · '),
        });
      }
    }

    final c = AppSettings.instance.colors;
    final monday = addDays(today, -(today.weekday - 1));
    return {
      'version': 1,
      'days': days,
      'streaks': streaks,
      'plans': upcoming,
      'weekdays': [
        for (var i = 0; i < 7; i++)
          DateFormat('EEEEE').format(addDays(monday, i)).toUpperCase(),
      ],
      'texts': {
        'today': l.today,
        'tomorrow': l.tomorrow,
        'nextPlan': l.widgetNextPlan.toUpperCase(),
        'noPlans': l.widgetNoPlans,
      },
      'colors': {
        'bg': _hex(c.bg),
        'txt': _hex(c.txt),
        'txt2': _hex(c.txt2),
        'accent': _hex(c.green),
        'accentTxt': _hex(c.accentTxt),
        'accentLt': _hex(c.accentLt),
        'hairline': _hex(c.hairline),
        'dark': c.isDark,
      },
    };
  }

  static int _shiftOrder(String shift) => shift == 'evening' ? 1 : 0;

  /// "Thu, 3 Dec" / "Thu, Dec 3": English follows the app's date order
  /// (as fmtDateFull does), other languages their own.
  static String _dayLabel(DateTime d) {
    final s = AppSettings.instance;
    if (!s.isEnglish) return DateFormat.MMMEd().format(d);
    return DateFormat(s.euDate ? 'EEE, d MMM' : 'EEE, MMM d').format(d);
  }

  /// "#AARRGGBB".
  static String _hex(Color c) =>
      '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';
}
