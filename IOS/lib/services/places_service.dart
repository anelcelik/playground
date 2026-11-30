import 'dart:io' show Platform;
import 'dart:math';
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

/// What Apple Maps is asked for one chip: text searches as they are
/// ([queries]: playgrounds have no Apple category), text searches only
/// among the chip's categories ([filtered]: "zoo" without the pet shops
/// called Zoo), and Apple's categories, by PlacesPlugin.swift's names.
class PlaceSearch {
  final List<String> queries;
  final List<String> filtered;
  final List<String> categories;
  const PlaceSearch(this.queries, this.filtered, this.categories);
}

/// Text searches per chip and language, searched as they are. Apple
/// understands English anywhere, but local words find more ("Spielplatz" in
/// Vienna), so the app's and the phone's language are asked too.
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
    'de': ['Streichelzoo'],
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

/// Text searches per chip and language that only count among the chip's
/// Apple categories. They reach the whole search radius, which Apple's
/// category search alone doesn't (the zoo across town).
const _filtered = <PlaceGroup, Map<String, List<String>>>{
  PlaceGroup.park: {
    'en': ['park'],
    'es': ['parque'],
  },
  PlaceGroup.water: {
    'en': ['beach'],
    'de': ['Strandbad'],
    'cs': ['pláž'],
    'bs': ['plaža'],
    'es': ['playa'],
  },
  PlaceGroup.animals: {
    'en': ['zoo', 'aquarium', 'animal park'],
    'de': ['Tierpark', 'Wildpark'],
    'cs': ['zoologická zahrada', 'minizoo'],
    'bs': ['zoološki vrt', 'mini zoo'],
    'es': ['zoológico', 'acuario'],
  },
  PlaceGroup.fun: {
    'en': ['amusement park', 'mini golf'],
    'de': ['Freizeitpark'],
    'cs': ['zábavní park'],
    'bs': ['zabavni park'],
    'es': ['parque de atracciones'],
  },
  PlaceGroup.culture: {
    'en': ['museum'],
    'cs': ['muzeum'],
    'bs': ['muzej'],
    'es': ['museo'],
  },
  PlaceGroup.cinema: {
    'en': ['cinema'],
    'de': ['Kino'],
    'cs': ['kino'],
    'bs': ['kino'],
    'es': ['cine'],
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
  PlaceGroup.cinema: ['movieTheater'],
};

/// The searches for [group] in [languages] (English is always added), each
/// word once ("Park" and "park" are the same search).
PlaceSearch searchFor(PlaceGroup group, Iterable<String> languages) {
  final langs = {'en', ...languages};
  List<String> words(Map<String, List<String>>? table) {
    final out = <String>[];
    for (final lang in langs) {
      for (final w in table?[lang] ?? const <String>[]) {
        if (!out.any((o) => o.toLowerCase() == w.toLowerCase())) out.add(w);
      }
    }
    return out;
  }

  return PlaceSearch(words(_words[group]), words(_filtered[group]),
      _categories[group] ?? const []);
}

/// How far a chip looks at first, in metres: playgrounds and parks are
/// round the corner, a zoo or a cinema is across town.
double groupRadius(PlaceGroup group) => switch (group) {
      PlaceGroup.playground => 2500,
      PlaceGroup.park => 3000,
      PlaceGroup.water || PlaceGroup.culture || PlaceGroup.cinema => 10000,
      PlaceGroup.fun => 15000,
      PlaceGroup.animals => 30000,
    };

/// The farthest a search widens to when little is found (the countryside).
const maxSearchRadius = 50000.0;

/// How far the map shows around [at]: the nearest ten places, with a margin.
double fitRadius(List<Place> places, LatLon at) {
  final far = places
      .take(10)
      .map((p) => p.metresTo(at.lat, at.lon))
      .fold<double>(0, max);
  return (far * 1.2).clamp(800, maxSearchRadius * 1.2).toDouble();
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

  /// Places of [group] around [at] (within [radius] metres, by default the
  /// chip's own reach), nearest first. With fewer than three found it looks
  /// four times as far, twice at most, unless [widen] is off.
  Future<List<Place>> search(PlaceGroup group, LatLon at,
      {double? radius, bool widen = true}) async {
    var r = radius ?? groupRadius(group);
    var places = await _searchOnce(group, at, r);
    for (var i = 0;
        i < 2 && widen && places.length < 3 && r < maxSearchRadius;
        i++) {
      r = min(r * 4, maxSearchRadius);
      final wider = await _searchOnce(group, at, r);
      if (wider.length > places.length) places = wider;
    }
    return places;
  }

  /// Every chip at once ("All"), each with its own reach (at least
  /// [minRadius]), nearest first. A chip whose search failed is left out;
  /// only when all of them failed is that an error.
  Future<List<Place>> searchAll(LatLon at, {double minRadius = 0}) async {
    final results = await Future.wait([
      for (final g in PlaceGroup.values)
        search(g, at, radius: max(minRadius, groupRadius(g)), widen: false)
            .then<Object>((v) => v, onError: (Object e) => e),
    ]);
    final found = results.whereType<List<Place>>().toList();
    if (found.isEmpty) throw results.first;
    final all = uniquePlaces(found.expand((l) => l)).toList();
    all.sort((a, b) =>
        a.metresTo(at.lat, at.lon).compareTo(b.metresTo(at.lat, at.lon)));
    return all;
  }

  Future<List<Place>> _searchOnce(PlaceGroup group, LatLon at, double radius) async {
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
        'filtered': s.filtered,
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
