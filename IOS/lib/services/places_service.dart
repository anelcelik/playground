import 'dart:io' show Platform;
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../models/place.dart';
import '../settings/app_settings.dart';

/// Whether Nearby may use the phone's position.
enum LocationAccess {
  /// Never asked: the first search shows iOS's prompt.
  ask,

  /// Said no (or Location Services are off): Settings, or search a town.
  denied,
  ok,

  /// Not an iPhone (tests, the Linux simulator).
  unsupported,
}

class LatLon {
  final double lat;
  final double lon;
  const LatLon(this.lat, this.lon);
}

/// Why a search or the position failed: DENIED, UNAVAILABLE (no fix),
/// THROTTLED (too many searches, Apple asks to wait), FAILED (offline).
class PlacesException implements Exception {
  final String code;
  const PlacesException(this.code);

  @override
  String toString() => 'PlacesException($code)';
}

/// What Apple Maps is asked for one chip: text searches (playgrounds have no
/// Apple category) and Apple's categories, by PlacesPlugin.swift's names.
class PlaceSearch {
  final List<String> queries;
  final List<String> categories;
  const PlaceSearch(this.queries, this.categories);
}

/// Text searches per chip and language. Apple understands English anywhere,
/// but local words find more ("Spielplatz" in Vienna), so the app's and the
/// phone's language are asked too.
const _words = <PlaceGroup, Map<String, List<String>>>{
  PlaceGroup.playground: {
    'en': ['playground', 'indoor playground'],
    'de': ['Spielplatz', 'Indoorspielplatz'],
    'cs': ['dětské hřiště', 'dětská herna'],
    'bs': ['igralište', 'igraonica'],
    'es': ['parque infantil', 'parque de bolas'],
  },
  PlaceGroup.water: {
    'en': ['swimming pool'],
    'de': ['Schwimmbad', 'Freibad'],
    'cs': ['koupaliště', 'bazén'],
    'bs': ['bazen'],
    'es': ['piscina'],
  },
  PlaceGroup.animals: {
    'en': ['petting zoo'],
    'de': ['Streichelzoo', 'Tierpark'],
    'cs': ['minizoo'],
    'bs': ['mini zoo'],
    'es': ['granja escuela'],
  },
  PlaceGroup.fun: {
    'en': ['trampoline park'],
    'de': ['Trampolinpark'],
    'cs': ['trampolínový park'],
    'bs': ['trampolin park'],
    'es': ['parque de trampolines'],
  },
  PlaceGroup.culture: {
    'en': ['children’s museum'],
    'de': ['Kindermuseum'],
    'cs': ['muzeum pro děti'],
    'bs': ['dječiji muzej'],
    'es': ['museo infantil'],
  },
};

/// Apple's categories per chip. The iOS 18 ones (swimming, mini golf, ...)
/// are skipped on older iPhones by PlacesPlugin.swift.
const _categories = <PlaceGroup, List<String>>{
  PlaceGroup.playground: [],
  PlaceGroup.park: ['park', 'nationalPark'],
  PlaceGroup.water: ['swimming', 'beach'],
  PlaceGroup.animals: ['zoo', 'aquarium'],
  PlaceGroup.fun: [
    'amusementPark', 'fairground', 'miniGolf', 'bowling', 'goKart',
    'rockClimbing', 'skatePark',
  ],
  PlaceGroup.culture: ['museum', 'library', 'planetarium', 'castle'],
};

/// The searches for [group] in [languages] (English is always added).
PlaceSearch searchFor(PlaceGroup group, Iterable<String> languages) {
  final words = _words[group] ?? const {};
  final queries = <String>[];
  for (final lang in {'en', ...languages}) {
    for (final w in words[lang] ?? const <String>[]) {
      if (!queries.contains(w)) queries.add(w);
    }
  }
  return PlaceSearch(queries, _categories[group] ?? const []);
}

/// Apple Maps through ios/Runner/PlacesPlugin.swift: the phone's position,
/// searches around a point, a town typed in, and opening Apple Maps.
/// Tests and the Linux simulator replace [instance] with a fake.
class PlacesService {
  static PlacesService instance = PlacesService();

  static const _channel = MethodChannel('com.playground.tracker/places');

  /// Only an iPhone has Apple Maps.
  bool get supported => Platform.isIOS;

  // The same search again within a session (switching chips back and
  // forth) is answered from here: Apple limits how often an app may search.
  final _cache = <String, List<Place>>{};

  Future<LocationAccess> locationAccess() async {
    if (!supported) return LocationAccess.unsupported;
    final s = await _channel.invokeMethod<String>('locationStatus');
    return switch (s) {
      'ask' => LocationAccess.ask,
      'denied' => LocationAccess.denied,
      _ => LocationAccess.ok,
    };
  }

  /// The phone's position; asks for permission the first time.
  Future<LatLon> currentLocation() async {
    if (!supported) throw const PlacesException('UNSUPPORTED');
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('currentLocation');
      return LatLon((m!['lat'] as num).toDouble(), (m['lon'] as num).toDouble());
    } on PlatformException catch (e) {
      throw PlacesException(e.code);
    }
  }

  /// Places of [group] within about [radius] metres of [at], nearest first.
  Future<List<Place>> search(PlaceGroup group, LatLon at,
      {double radius = 2500}) async {
    if (!supported) throw const PlacesException('UNSUPPORTED');
    final key = '${group.name} ${at.lat.toStringAsFixed(3)} '
        '${at.lon.toStringAsFixed(3)} ${radius.round()}';
    final cached = _cache[key];
    if (cached != null) return cached;

    final s = searchFor(group, {
      AppSettings.instance.locale.languageCode,
      PlatformDispatcher.instance.locale.languageCode,
    });
    try {
      final raw = await _channel.invokeListMethod<Map<dynamic, dynamic>>('search', {
        'lat': at.lat,
        'lon': at.lon,
        'radius': radius,
        'queries': s.queries,
        'categories': s.categories,
      });
      final places = nearestFirst(
          (raw ?? const []).map((m) => Place.fromMap(m, group: group)),
          at,
          radius: radius);
      _cache[key] = places;
      return places;
    } on PlatformException catch (e) {
      throw PlacesException(e.code);
    }
  }

  /// A town or address typed in, for looking somewhere else (a trip).
  /// Null when Apple Maps doesn't know it.
  Future<({LatLon at, String name})?> findArea(String query,
      {LatLon? near}) async {
    if (!supported) throw const PlacesException('UNSUPPORTED');
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('findArea', {
        'query': query,
        if (near != null) 'lat': near.lat,
        if (near != null) 'lon': near.lon,
      });
      if (m == null) return null;
      return (
        at: LatLon((m['lat'] as num).toDouble(), (m['lon'] as num).toDouble()),
        name: m['name'] as String? ?? query,
      );
    } on PlatformException catch (e) {
      throw PlacesException(e.code);
    }
  }

  /// Apple Maps with the place (photos, hours, ratings where Apple has
  /// them), or with directions to it from here.
  Future<void> openInMaps(Place place, {bool directions = false}) async {
    if (!supported) return;
    await _channel.invokeMethod('openInMaps', {
      'id': place.id,
      'name': place.name,
      'lat': place.lat,
      'lon': place.lon,
      'directions': directions,
    });
  }

  /// iOS Settings › Playground Tracker, to turn Location back on.
  Future<void> openSettings() async {
    if (supported) await _channel.invokeMethod('openSettings');
  }
}

/// Each place once, nearest first, without the far-away ones a text search
/// sometimes adds (a shop called "Playground" in another town).
List<Place> nearestFirst(Iterable<Place> places, LatLon at,
    {required double radius}) {
  final list = uniquePlaces(places)
      .where((p) => p.metresTo(at.lat, at.lon) <= radius * 1.6)
      .toList();
  list.sort((a, b) =>
      a.metresTo(at.lat, at.lon).compareTo(b.metresTo(at.lat, at.lon)));
  return list;
}

/// Miles where the phone's region uses them for distances, else metres.
bool get usesMiles => const {'US', 'GB', 'LR', 'MM'}
    .contains(PlatformDispatcher.instance.locale.countryCode);

/// "350 m", "1.2 km", "0.4 mi" in the app's language.
String formatDistance(double metres, {bool? miles}) {
  final lang = AppSettings.instance.locale.languageCode;
  final oneDecimal = NumberFormat('0.0', lang);
  final whole = NumberFormat('0', lang);
  if (miles ?? usesMiles) {
    final mi = metres / 1609.344;
    return '${mi < 10 ? oneDecimal.format(mi) : whole.format(mi)} mi';
  }
  if (metres < 1000) return '${(metres / 10).round() * 10} m';
  final km = metres / 1000;
  return '${km < 10 ? oneDecimal.format(km) : whole.format(km)} km';
}
