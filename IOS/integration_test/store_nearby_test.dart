// App Store screenshots of Nearby made with the real app and the real Apple
// Maps search: .github/workflows/store-shots.yml runs this in the iOS
// Simulator on GitHub's Mac, with the simulator's location set (Central
// Park, New York unless the run says otherwise). The workflow takes each
// screenshot itself (`xcrun simctl io screenshot`, so the real status bar
// and the real map are in it) when this test asks for one through a file in
// the app's container: see tool/store_media/sim_shots.sh.
//
// Not part of `flutter test`, which only runs test/.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'package:playground_tracker/db/database_helper.dart';
import 'package:playground_tracker/l10n/app_localizations.dart';
import 'package:playground_tracker/main.dart' as app;
import 'package:playground_tracker/settings/app_settings.dart';
import 'package:playground_tracker/theme.dart';
import 'package:playground_tracker/widgets/place_picker.dart' show PlaceRow;

/// Searched by name if the workflow could not grant the location.
const _town =
    String.fromEnvironment('SHOT_TOWN', defaultValue: 'Central Park, New York');

Future<void> _real(double s) =>
    Future<void>.delayed(Duration(milliseconds: (s * 1000).round()));

/// Lets the app run for [seconds] of real time (map tiles, searches).
Future<void> _run(WidgetTester t, double seconds) async {
  final end = DateTime.now().add(Duration(milliseconds: (seconds * 1000).round()));
  while (DateTime.now().isBefore(end)) {
    await t.pump();
    await _real(0.1);
  }
}

Future<void> _until(WidgetTester t, Finder f,
    {double seconds = 30, required String what}) async {
  final end = DateTime.now().add(Duration(seconds: seconds.round()));
  while (f.evaluate().isEmpty) {
    if (DateTime.now().isAfter(end)) fail('Timed out waiting for $what');
    await t.pump();
    await _real(0.2);
  }
  debugPrint('[shots] found $what');
}

/// The app's data container (HOME in the simulator); the workflow finds the
/// same folder with `xcrun simctl get_app_container`.
Directory get _docs {
  final home = Platform.environment['HOME'];
  final root = home != null && home.isNotEmpty
      ? Directory(home)
      : Directory.systemTemp.parent;
  return Directory('${root.path}/Documents')..createSync(recursive: true);
}

Future<void> _shot(WidgetTester t, String name) async {
  await _run(t, 1);
  final docs = _docs.path;
  final done = File('$docs/shot-done-$name');
  if (done.existsSync()) done.deleteSync();
  File('$docs/shot-request.tmp')
    ..writeAsStringSync(name)
    ..renameSync('$docs/shot-request');
  debugPrint('[shots] asked for $name in $docs');
  final end = DateTime.now().add(const Duration(seconds: 90));
  while (!done.existsSync()) {
    if (DateTime.now().isAfter(end)) {
      fail('Nobody took screenshot $name: is sim_shots.sh running?');
    }
    await t.pump();
    await _real(0.25);
  }
  debugPrint('[shots] got $name');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Nearby for the App Store', (t) async {
    final l = lookupAppLocalizations(const Locale('en'));
    // The same family and look as the other App Store screenshots.
    await DatabaseHelper.instance.saveFamily(['Mom', 'Dad'], ['Mia', 'Leo']);
    await AppSettings.instance.load();
    await AppSettings.instance.setPalette(AppPalette.swingLight);
    await AppSettings.instance.setLanguage('en');
    await AppSettings.instance.setUse24h(true);
    await AppSettings.instance.setEuDate(true);

    await app.main();
    await _until(t, find.text(l.today.toUpperCase()), what: 'the app');
    await _run(t, 2);
    await t.tap(find.text(l.nearby.toUpperCase()).last);

    // With the location granted the list comes straight away; otherwise
    // (iOS would show its own alert, which a test can't tap) the same spot
    // is searched by name.
    final rows = find.byType(PlaceRow);
    final intro = find.text(l.nearbyUseLocation.toUpperCase());
    await _until(t, find.byWidgetPredicate((w) =>
            w is PlaceRow ||
            (w is Text && w.data == l.nearbyUseLocation.toUpperCase())),
        seconds: 90, what: 'places or the location question');
    if (rows.evaluate().isEmpty && intro.evaluate().isNotEmpty) {
      debugPrint('[shots] no location permission: searching "$_town"');
      await t.tap(find.text(l.nearbySearchTown.toUpperCase()).first);
      await _until(t, find.byType(TextField), what: 'the town field');
      t.widget<TextField>(find.byType(TextField)).controller!.text = _town;
      await t.tap(find.text(l.nearbySearchTown.toUpperCase()).last);
      await _until(t, rows, seconds: 90, what: 'places');
    }
    await _run(t, 8); // map tiles and markers
    await _shot(t, '10-nearby-list');

    await t.tap(rows.first);
    await _until(t, find.text(l.placeNewVisit), what: 'the place sheet');
    await _run(t, 2);
    await _shot(t, '10-nearby-place');

    await t.tap(find.text(l.placeNewVisit));
    await _until(t, find.text(l.whereOptional.toUpperCase()),
        what: 'the visit sheet');
    await _run(t, 1);
    await t.tap(find.text('Mom').last);
    await _run(t, 0.5);
    await t.tap(find.text('1h').last);
    await _shot(t, '10-nearby-where');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
