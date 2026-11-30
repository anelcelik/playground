// Nearby: places from Apple Maps (faked here), the visit logged at one, and
// the small pieces underneath (same place, nearest first, search words,
// distances).

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:playground_tracker/db/database_helper.dart';
import 'package:playground_tracker/l10n/app_localizations.dart';
import 'package:playground_tracker/models/family.dart';
import 'package:playground_tracker/models/place.dart';
import 'package:playground_tracker/screens/nearby_screen.dart';
import 'package:playground_tracker/services/places_service.dart';
import 'package:playground_tracker/theme.dart';

const _home = LatLon(50.1000, 14.4000);

/// Apple Maps stand-in: a fixed position and fixed places.
class FakePlaces extends PlacesService {
  LocationAccess access;
  final List<Place> places;
  final searched = <PlaceGroup>[];
  final opened = <(String, bool)>[];
  var settingsOpened = 0;

  FakePlaces({this.access = LocationAccess.ok, required this.places});

  @override
  bool get supported => true;

  @override
  Future<LocationAccess> locationAccess() async => access;

  @override
  Future<LatLon> currentLocation() async {
    if (access == LocationAccess.denied) throw const PlacesException('DENIED');
    access = LocationAccess.ok;
    return _home;
  }

  @override
  Future<List<Place>> search(PlaceGroup group, LatLon at,
      {double radius = 2500}) async {
    searched.add(group);
    return nearestFirst(
        places.where((p) => p.group == group).map((p) => Place(
            id: p.id,
            name: p.name,
            lat: p.lat,
            lon: p.lon,
            address: p.address,
            group: group)),
        at,
        radius: radius);
  }

  @override
  Future<({LatLon at, String name})?> findArea(String query,
          {LatLon? near}) async =>
      query == 'Vienna' ? (at: const LatLon(48.2, 16.37), name: 'Vienna') : null;

  @override
  Future<void> openInMaps(Place place, {bool directions = false}) async =>
      opened.add((place.name, directions));

  @override
  Future<void> openSettings() async => settingsOpened++;
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    DatabaseHelper.databasePathOverride = inMemoryDatabasePath;
  });

  group('places', () {
    const letna = Place(id: 'A', name: 'Letná', lat: 50.1000, lon: 14.4000);

    test('the same place: by Apple ID, else by name within 150 m', () {
      expect(letna.sameAs(const Place(id: 'A', name: 'Other', lat: 0, lon: 0)),
          isTrue);
      expect(letna.sameAs(const Place(id: 'B', name: 'Letná', lat: 50.1, lon: 14.4)),
          isFalse);
      // An older iPhone has no ID: the name and about the same spot.
      expect(letna.sameAs(const Place(name: ' letná ', lat: 50.1005, lon: 14.4)),
          isTrue);
      expect(letna.sameAs(const Place(name: 'Letná', lat: 50.11, lon: 14.4)),
          isFalse);
    });

    test('nearest first, each once, far-away text matches dropped', () {
      final list = nearestFirst([
        const Place(name: 'Far', lat: 50.1270, lon: 14.4),        // 3.0 km
        const Place(name: 'Middle', lat: 50.1090, lon: 14.4),     // 1.0 km
        const Place(name: 'Near', lat: 50.1009, lon: 14.4),       // 100 m
        const Place(name: 'Near', lat: 50.1010, lon: 14.4),       // same one
        const Place(name: 'Other town', lat: 50.5, lon: 14.4),    // 44 km
        const Place(name: ' ', lat: 50.1, lon: 14.4),
      ], _home, radius: 2500);
      expect(list.map((p) => p.name), ['Near', 'Middle', 'Far']);
      expect(list.first.metresTo(_home.lat, _home.lon), closeTo(100, 1));
    });

    test('searches: English plus the local words, Apple categories', () {
      final play = searchFor(PlaceGroup.playground, ['cs', 'cs']);
      expect(play.queries,
          ['playground', 'indoor playground', 'dětské hřiště', 'dětská herna']);
      expect(play.categories, isEmpty);
      final parks = searchFor(PlaceGroup.park, ['de']);
      expect(parks.queries, isEmpty);
      expect(parks.categories, ['park', 'nationalPark']);
      expect(searchFor(PlaceGroup.water, ['xx']).queries, ['swimming pool']);
    });

    test('distances in metres or miles', () {
      expect(formatDistance(347, miles: false), '350 m');
      expect(formatDistance(1234, miles: false), '1.2 km');
      expect(formatDistance(23400, miles: false), '23 km');
      expect(formatDistance(804.672, miles: true), '0.5 mi');
    });
  });

  group('Nearby', () {
    late FakePlaces fake;
    final original = PlacesService.instance;

    setUp(() {
      fake = FakePlaces(places: const [
        Place(name: 'Letná playground', lat: 50.1054, lon: 14.4,
            address: 'Letenské sady', group: PlaceGroup.playground),
        Place(name: 'Stromovka', lat: 50.1018, lon: 14.4,
            group: PlaceGroup.playground),
        Place(name: 'Too far', lat: 50.4, lon: 14.4,
            group: PlaceGroup.playground),
        Place(name: 'Riegrovy sady', lat: 50.1030, lon: 14.4,
            group: PlaceGroup.park),
      ]);
      PlacesService.instance = fake;
    });
    tearDown(() => PlacesService.instance = original);

    Future<void> settle(WidgetTester tester) async {
      for (var i = 0; i < 8; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)));
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    Future<void> open(WidgetTester tester) async {
      await tester.runAsync(() async {
        await DatabaseHelper.resetForTests();
        await DatabaseHelper.instance.saveFamily(['Mom', 'Dad'], ['Bean']);
      });
      // Tall enough for the map, the list and the sheets.
      tester.view.physicalSize = const Size(1170, 2532);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: buildTheme(AppColors.modernistLight),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: const Scaffold(
          body: SafeArea(
            child: NearbyScreen(
                family: Family(parents: ['Mom', 'Dad'], kids: ['Bean'])),
          ),
        ),
      ));
      await settle(tester);
    }

    testWidgets('lists playgrounds nearest first and logs a visit at one',
        (tester) async {
      await open(tester);
      expect(find.text('NEAR YOU'), findsOneWidget);
      expect(find.text('Too far'), findsNothing);
      final near = tester.getTopLeft(find.text('Stromovka')).dy;
      final far = tester.getTopLeft(find.text('Letná playground')).dy;
      expect(near, lessThan(far));
      // The test machine's region is the US: miles.
      expect(find.textContaining('0.1 mi'), findsOneWidget);

      await tester.tap(find.text('Stromovka'));
      await settle(tester);
      expect(find.text('A new visit for today'), findsOneWidget);
      await tester.tap(find.text('A new visit for today'));
      await settle(tester);

      // The visit sheet, with the place under Where.
      expect(find.text('WHERE (OPTIONAL)'), findsOneWidget);
      expect(find.text('STROMOVKA'), findsOneWidget);
      await tester.tap(find.text('Mom'));
      await tester.pump();
      await tester.tap(find.text('SAVE VISIT'));
      await settle(tester);

      expect(find.text('Visit logged at Stromovka'), findsOneWidget);
      final saved = await tester
          .runAsync(() => DatabaseHelper.instance.getPlaceVisits());
      expect(saved!.single.place!.name, 'Stromovka');
      expect(saved.single.place!.lat, closeTo(50.1018, 1e-9));
      // The list now says the family went there.
      expect(find.textContaining('VISITED ON'), findsOneWidget);

      // Logging there again adds the place to the same visit.
      await tester.tap(find.text('Stromovka'));
      await settle(tester);
      expect(find.text('Adds this place to today’s visit'), findsOneWidget);
    });

    testWidgets('directions and Open in Maps hand over to Apple Maps',
        (tester) async {
      await open(tester);
      await tester.tap(find.text('Letná playground'));
      await settle(tester);
      await tester.tap(find.text('DIRECTIONS'));
      await tester.tap(find.text('OPEN IN MAPS'));
      await tester.pump();
      expect(fake.opened,
          [('Letná playground', true), ('Letná playground', false)]);
    });

    testWidgets('the chips search other kinds of places', (tester) async {
      await open(tester);
      await tester.tap(find.text('PARKS'));
      await settle(tester);
      expect(fake.searched, [PlaceGroup.playground, PlaceGroup.park]);
      expect(find.text('Riegrovy sady'), findsOneWidget);
      expect(find.text('Stromovka'), findsNothing);
    });

    testWidgets('asks before using the location', (tester) async {
      fake.access = LocationAccess.ask;
      await open(tester);
      expect(find.text('Find places to play'), findsOneWidget);
      expect(fake.searched, isEmpty);
      await tester.tap(find.text('USE MY LOCATION'));
      await settle(tester);
      expect(find.text('Stromovka'), findsOneWidget);
    });

    testWidgets('location turned off: Settings, or search a town',
        (tester) async {
      fake.access = LocationAccess.denied;
      await open(tester);
      expect(find.text('Location is off'), findsOneWidget);
      await tester.tap(find.text('OPEN SETTINGS'));
      expect(fake.settingsOpened, 1);

      await tester.tap(find.text('SEARCH A TOWN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Atlantis');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester);
      expect(find.text('Apple Maps doesn’t know “Atlantis”.'), findsOneWidget);

      await tester.tap(find.text('SEARCH A TOWN'));
      await settle(tester);
      await tester.enterText(find.byType(TextField), 'Vienna');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester);
      expect(find.text('NEAR VIENNA'), findsOneWidget);
    });
  });
}
