import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/timezone.dart' as tz_local;

import 'db/database_helper.dart';
import 'l10n/l10n.dart';
import 'models/dashboard_prefs.dart';
import 'notifications/notification_service.dart';
import 'screens/onboarding_screen.dart';
import 'screens/home_screen.dart';
import 'services/data_reset.dart';
import 'services/demo_places.dart';
import 'services/places_service.dart';
import 'services/quick_action_service.dart';
import 'services/widget_service.dart';
import 'settings/app_settings.dart';
import 'sync/sync_controller.dart';
import 'sync/sync_service.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // sqflite needs FFI on Linux / macOS / Windows desktop
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.linux ||
          defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }
  // No Apple Maps in the Linux simulator: Nearby shows made-up places.
  if (kDebugMode &&
      !kIsWeb &&
      defaultTargetPlatform == TargetPlatform.linux) {
    PlacesService.instance = DemoPlacesService();
  }

  // Nothing below may keep runApp() from running. iOS can reclaim a
  // backgrounded app's scene, which destroys this engine; reopening starts a
  // fresh engine and runs main() again inside the still-running process.
  // A step that threw or never answered then left the white launch screen
  // up for good. Each step is bounded so a slow or failing one degrades to
  // defaults instead.

  // Timezone setup — required for scheduling notifications at local time
  tz.initializeTimeZones();
  await _startupStep('timezone', () async {
    final localTz = await FlutterTimezone.getLocalTimezone();
    tz_local.setLocalLocation(tz_local.getLocation(localTz));
  }); // falls back to UTC (e.g. on Linux desktop)

  // Month and day names for every language, before anything formats a date.
  await _startupStep('date names', () => initializeDateFormatting());

  // Load display preferences (language, date/time format) + dashboard layout
  await _startupStep('settings', AppSettings.instance.load);
  AppSettings.instance.onLanguageChanged = () async {
    await NotificationService.instance.restoreSchedule();
    await QuickActionService.instance.setTitles();
  };
  await _startupStep('dashboard prefs', DashboardPrefs.instance.load);

  // Local notifications (no-op on unsupported platforms)
  await _startupStep('notifications', NotificationService.instance.init);
  // A day that gets logged no longer needs its reminders.
  DatabaseHelper.instance.entriesVersion
      .addListener(NotificationService.instance.refreshDaily);

  // iCloud sync (no-op on non-iOS platforms)
  SyncController.instance.start();

  // Home Screen widgets: streak, week and next plan (iOS only).
  WidgetService.instance.start();

  // Home Screen long-press shortcuts ("Log a Visit" / "View Dashboard")
  await _startupStep('quick actions', QuickActionService.instance.init);

  runApp(const PlaygroundTrackerApp());
}

/// Runs one startup step with a time limit; a failure is logged, not fatal.
Future<void> _startupStep(String name, Future<void> Function() run) async {
  try {
    await run().timeout(const Duration(seconds: 8));
  } catch (e, st) {
    debugPrint('[startup] $name failed: $e\n$st');
  }
}

class PlaygroundTrackerApp extends StatelessWidget {
  const PlaygroundTrackerApp({super.key});

  @override
  Widget build(BuildContext context) {
    // ListenableBuilder rebuilds MaterialApp whenever AppSettings changes —
    // this is how the theme-mode switch propagates to the whole tree.
    return ListenableBuilder(
      listenable: AppSettings.instance,
      builder: (_, __) => MaterialApp(
        title: 'Playground Tracker',
        debugShowCheckedModeBanner: false,
        // The chosen language (onboarding, Settings), else the phone's.
        locale: AppSettings.instance.locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        // One theme, fully light or dark, picked in Settings (no System
        // / Light / Dark switch any more).
        theme: buildTheme(AppSettings.instance.colors),
        // Status bar icons follow the app's colours, not the system setting:
        // a fixed palette can be dark while the iPhone is in light mode.
        builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
          value: Theme.of(context).brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark,
          child: child!,
        ),
        // Keyed on appGeneration: Delete all data bumps it, which rebuilds
        // the router from scratch and lands on onboarding.
        home: ValueListenableBuilder<int>(
          valueListenable: appGeneration,
          builder: (_, generation, __) => _AppRouter(key: ValueKey(generation)),
        ),
      ),
    );
  }
}

class _AppRouter extends StatefulWidget {
  const _AppRouter({super.key});

  @override
  State<_AppRouter> createState() => _AppRouterState();
}

class _AppRouterState extends State<_AppRouter> {
  bool _loading = true;
  bool _hasFamily = false;

  @override
  void initState() {
    super.initState();
    _check();
    SyncService.instance.dataVersion.addListener(_onSynced);
  }

  @override
  void dispose() {
    SyncService.instance.dataVersion.removeListener(_onSynced);
    super.dispose();
  }

  /// Still at onboarding when iCloud delivers a family (a second iPhone, or
  /// an accepted invitation): the names are already there, go to the app.
  void _onSynced() {
    if (!_hasFamily) _check();
  }

  Future<void> _check() async {
    final family = await DatabaseHelper.instance.getFamily();
    if (mounted) {
      setState(() {
        _hasFamily = family.parents.isNotEmpty;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      // A bare 2px accent bar rather than a spinner — the first frame the
      // user ever sees should already look like the app.
      return Scaffold(
        body: Center(
          child: SizedBox(
            width: 120,
            child: LinearProgressIndicator(
              minHeight: 2,
              backgroundColor: AppColors.of(context).hairline,
              color: AppColors.of(context).green,
            ),
          ),
        ),
      );
    }
    if (!_hasFamily) {
      return OnboardingScreen(
        onComplete: () => setState(() => _hasFamily = true),
      );
    }
    return const HomeScreen();
  }
}
