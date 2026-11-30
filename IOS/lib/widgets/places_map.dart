import 'dart:io' show Platform;
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/place.dart';
import '../services/places_service.dart';
import '../theme.dart';

/// SF Symbol inside each marker, per chip. Names iOS doesn't know (older
/// iPhones) show the plain marker.
const _glyphs = {
  PlaceGroup.playground: 'figure.play',
  PlaceGroup.park: 'tree.fill',
  PlaceGroup.water: 'drop.fill',
  PlaceGroup.animals: 'pawprint.fill',
  PlaceGroup.fun: 'star.fill',
  PlaceGroup.culture: 'building.columns.fill',
  PlaceGroup.cinema: 'film.fill',
};

/// Apple's map with a marker per place (PlacesMapView in
/// ios/Runner/PlacesPlugin.swift). It moves to [center] whenever
/// [regionVersion] changes, so a new search can recenter it while the
/// user's own panning is left alone otherwise. Elsewhere (tests, the Linux
/// simulator) a drawn stand-in shows the same markers.
class PlacesMap extends StatefulWidget {
  /// True only on an iPhone; tests keep the stand-in.
  static bool useNative = Platform.isIOS;

  final LatLon center;
  final double radius;
  final int regionVersion;
  final List<Place> places;
  final String? selected;
  final bool showUser;
  final ValueChanged<String> onSelected;

  /// The user panned or zoomed: the new middle and half its size in metres.
  final void Function(LatLon center, double radius) onMoved;

  const PlacesMap({
    super.key,
    required this.center,
    required this.radius,
    required this.regionVersion,
    required this.places,
    required this.selected,
    required this.showUser,
    required this.onSelected,
    required this.onMoved,
  });

  @override
  State<PlacesMap> createState() => _PlacesMapState();
}

class _PlacesMapState extends State<PlacesMap> {
  MethodChannel? _channel;
  AppColors? _colors;

  List<Map<String, Object?>> get _markers => [
        for (final p in widget.places)
          {
            'key': p.key,
            'name': p.name,
            'lat': p.lat,
            'lon': p.lon,
            'glyph': _glyphs[p.group] ?? '',
          },
      ];

  Map<String, Object?> _style(AppColors c) => {
        'dark': c.isDark,
        'tint': c.green.toARGB32(),
        'showUser': widget.showUser,
      };

  Map<String, Object?> get _region => {
        'lat': widget.center.lat,
        'lon': widget.center.lon,
        'radius': widget.radius,
      };

  void _created(int id) {
    final channel = MethodChannel('com.playground.tracker/places_map_$id');
    channel.setMethodCallHandler((call) async {
      final a = call.arguments;
      switch (call.method) {
        case 'selected':
          if (a is String) widget.onSelected(a);
        case 'moved':
          if (a is Map) {
            widget.onMoved(
                LatLon((a['lat'] as num).toDouble(), (a['lon'] as num).toDouble()),
                (a['radius'] as num).toDouble());
          }
      }
    });
    _channel = channel;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final c = AppColors.of(context);
    if (_colors != null && _colors != c) {
      _channel?.invokeMethod('setStyle', _style(c));
    }
    _colors = c;
  }

  @override
  void didUpdateWidget(PlacesMap old) {
    super.didUpdateWidget(old);
    final ch = _channel;
    if (ch == null) return;
    if (old.showUser != widget.showUser) {
      ch.invokeMethod('setStyle', _style(AppColors.of(context)));
    }
    if (old.regionVersion != widget.regionVersion) {
      ch.invokeMethod('setRegion', _region);
    }
    if (!identical(old.places, widget.places)) {
      ch.invokeMethod('setPlaces', {'places': _markers, 'selected': widget.selected});
    } else if (old.selected != widget.selected) {
      ch.invokeMethod('select', {'key': widget.selected});
    }
  }

  @override
  void dispose() {
    _channel?.setMethodCallHandler(null);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    if (!PlacesMap.useNative) {
      return _StandInMap(
        center: widget.center,
        radius: widget.radius,
        places: widget.places,
        selected: widget.selected,
        onSelected: widget.onSelected,
      );
    }
    return UiKitView(
      viewType: 'com.playground.tracker/places_map',
      creationParams: {
        ..._region,
        ..._style(c),
        'places': _markers,
        'selected': widget.selected,
      },
      creationParamsCodec: const StandardMessageCodec(),
      onPlatformViewCreated: _created,
      // The map gets every touch on it: pan and pinch, not the page.
      gestureRecognizers: <Factory<OneSequenceGestureRecognizer>>{
        Factory<OneSequenceGestureRecognizer>(() => EagerGestureRecognizer()),
      },
    );
  }
}

/// Square markers on a plain grid, placed like on the map: enough to see
/// and tap the places in tests and on the Linux simulator.
class _StandInMap extends StatelessWidget {
  final LatLon center;
  final double radius;
  final List<Place> places;
  final String? selected;
  final ValueChanged<String> onSelected;

  const _StandInMap({
    required this.center,
    required this.radius,
    required this.places,
    required this.selected,
    required this.onSelected,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = box.maxHeight;
      // Metres per pixel: the radius fits the shorter side.
      final scale = radius * 2 / min(w, h);
      Offset at(Place p) {
        const mPerDeg = 111320.0;
        final dx = (p.lon - center.lon) * mPerDeg * cos(center.lat * pi / 180);
        final dy = (p.lat - center.lat) * mPerDeg;
        return Offset(w / 2 + dx / scale, h / 2 - dy / scale);
      }

      return ClipRect(
        child: Container(
          color: c.recessed,
          child: Stack(
            children: [
              Positioned.fill(child: CustomPaint(painter: _Grid(c.hairline))),
              Positioned(
                left: w / 2 - 5,
                top: h / 2 - 5,
                child: Container(width: 10, height: 10, color: c.txt2),
              ),
              for (final p in places)
                Positioned(
                  left: at(p).dx - 9,
                  top: at(p).dy - 9,
                  child: GestureDetector(
                    onTap: () => onSelected(p.key),
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        color: c.green,
                        border: Border.all(
                            color: p.key == selected ? c.txt : c.bg, width: 2),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }
}

class _Grid extends CustomPainter {
  final Color color;
  _Grid(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    for (var x = 0.0; x < size.width; x += 32) {
      canvas.drawLine(Offset(x, 0), Offset(x, size.height), paint);
    }
    for (var y = 0.0; y < size.height; y += 32) {
      canvas.drawLine(Offset(0, y), Offset(size.width, y), paint);
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.color != color;
}
