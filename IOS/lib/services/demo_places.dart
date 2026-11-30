import 'package:flutter/foundation.dart';

import '../models/place.dart';
import 'places_service.dart';

/// Nearby for the Linux simulator, debug builds only (see main.dart): there
/// is no Apple Maps there, so made-up places appear around wherever the
/// search is, to click through the screens. The first search asks for the
/// location like a fresh install does.
class DemoPlacesService extends PlacesService {
  var _access = LocationAccess.ask;

  // Letná, Prague: somewhere to start.
  static const _here = LatLon(50.0990, 14.4180);

  /// Name, metres east, metres north of the search centre.
  static const _places = <PlaceGroup, List<(String, double, double)>>{
    PlaceGroup.playground: [
      ('Riverside playground', 180, 90),
      ('Oak Street playground', -420, 260),
      ('Castle Hill playground', 650, -380),
      ('Jump & Play indoor centre', -900, -700),
      ('Rope park playground', 1300, 900),
    ],
    PlaceGroup.park: [
      ('Letná Park', 120, 300),
      ('Royal Game Reserve', -1500, 1200),
      ('Riegrovy Gardens', 1900, -1600),
    ],
    PlaceGroup.water: [
      ('City swimming pool', 800, -500),
      ('Lake beach', -2100, 900),
    ],
    PlaceGroup.animals: [
      ('Petting zoo', 600, 1100),
      ('City zoo', -2300, 1800),
    ],
    PlaceGroup.fun: [
      ('Mini golf', 400, -900),
      ('Trampoline park', -1100, 300),
    ],
    PlaceGroup.culture: [
      ('Children’s museum', 900, 200),
      ('City library', -300, -600),
    ],
    PlaceGroup.cinema: [
      ('Riverside cinema', 1400, -300),
    ],
  };

  @override
  bool get supported => true;

  @override
  Future<LocationAccess> locationAccess() async => _access;

  @override
  Future<LatLon> currentLocation() async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    _access = LocationAccess.ok;
    return _here;
  }

  @override
  Future<List<Place>> search(PlaceGroup group, LatLon at,
      {double? radius, bool widen = true}) async {
    await Future<void>.delayed(const Duration(milliseconds: 400));
    const mPerDeg = 111320.0;
    final places = [
      for (final (name, east, north)
          in _places[group] ?? const <(String, double, double)>[])
        Place(
          name: name,
          lat: at.lat + north / mPerDeg,
          lon: at.lon + east / (mPerDeg * 0.64),
          address: 'Demo street ${name.length}',
          group: group,
        ),
    ];
    return nearestFirst(places, at, radius: radius ?? groupRadius(group));
  }

  @override
  Future<({LatLon at, String name})?> findArea(String query,
      {LatLon? near}) async {
    await Future<void>.delayed(const Duration(milliseconds: 300));
    if (query.trim().isEmpty) return null;
    return (at: const LatLon(48.2082, 16.3738), name: query.trim());
  }

  @override
  Future<void> openInMaps(Place place, {bool directions = false}) async =>
      debugPrint('[demo] Apple Maps: ${place.name}'
          '${directions ? ' (directions)' : ''}');

  @override
  Future<void> openSettings() async => debugPrint('[demo] iOS Settings');
}
