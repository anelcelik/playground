import 'dart:math';

/// The chips on Nearby, grouped the way parents look for a place. How each
/// is searched (Apple Maps text searches and/or Apple's categories) is in
/// lib/services/places_service.dart.
enum PlaceGroup { playground, park, water, animals, fun, culture, cinema }

/// A place from Apple Maps: found on Nearby, or saved with a visit.
class Place {
  /// Apple Maps place ID (iOS 18 and later), '' on older iPhones.
  final String id;
  final String name;
  final double lat;
  final double lon;

  /// Apple's category in PlacesPlugin.swift's names ("park", "zoo"), '' for
  /// none (most playgrounds).
  final String category;

  /// Street and town, '' when Apple Maps has none.
  final String address;

  /// The chip that found it; null for a place saved with a visit.
  final PlaceGroup? group;

  const Place({
    this.id = '',
    required this.name,
    required this.lat,
    required this.lon,
    this.category = '',
    this.address = '',
    this.group,
  });

  factory Place.fromMap(Map<dynamic, dynamic> m, {PlaceGroup? group}) => Place(
        id: m['id'] as String? ?? '',
        name: m['name'] as String? ?? '',
        lat: (m['lat'] as num).toDouble(),
        lon: (m['lon'] as num).toDouble(),
        category: m['category'] as String? ?? '',
        address: m['address'] as String? ?? '',
        group: group,
      );

  /// Identity on the map and in lists: Apple's ID, else the position.
  String get key =>
      id.isNotEmpty ? id : '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';

  /// Straight-line distance in metres (haversine).
  double metresTo(double toLat, double toLon) {
    const r = 6371000.0;
    double rad(double d) => d * pi / 180;
    final dLat = rad(toLat - lat);
    final dLon = rad(toLon - lon);
    final a = pow(sin(dLat / 2), 2) +
        cos(rad(lat)) * cos(rad(toLat)) * pow(sin(dLon / 2), 2);
    return 2 * r * asin(sqrt(a));
  }

  /// The same place as [other], e.g. a search result and a logged visit.
  /// Apple's ID when both have one; otherwise the same name within 150 m
  /// (an older iPhone has no ID, and Apple's pin can move a little).
  bool sameAs(Place other) {
    if (id.isNotEmpty && other.id.isNotEmpty) return id == other.id;
    return name.trim().toLowerCase() == other.name.trim().toLowerCase() &&
        metresTo(other.lat, other.lon) < 150;
  }
}

/// Several searches can find one place twice (by "playground" and by
/// "Spielplatz"): each kept once, the first one found wins.
List<Place> uniquePlaces(Iterable<Place> places) {
  final out = <Place>[];
  for (final p in places) {
    if (p.name.trim().isEmpty) continue;
    if (!out.any((q) => q.sameAs(p))) out.add(p);
  }
  return out;
}
