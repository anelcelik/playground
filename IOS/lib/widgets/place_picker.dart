import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../models/place.dart';
import '../services/places_service.dart';
import '../theme.dart';
import 'modernist.dart';

/// "+ Nearby" under Where in the visit sheet: playgrounds and parks around
/// the phone, nearest first. Returns the one tapped, or null.
Future<Place?> showPlacePicker(BuildContext context) =>
    showModalBottomSheet<Place>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => const _PlacePicker(),
    );

/// The message for a failed search or position, in the app's language.
String placesErrorText(AppLocalizations l, Object error) {
  final code = error is PlacesException ? error.code : 'FAILED';
  return switch (code) {
    'DENIED' => l.nearbyDenied,
    'UNAVAILABLE' => l.nearbyNoFix,
    'THROTTLED' => l.nearbyThrottled,
    'UNSUPPORTED' => l.nearbyUnsupported,
    _ => l.nearbyFailed,
  };
}

class _PlacePicker extends StatefulWidget {
  const _PlacePicker();

  @override
  State<_PlacePicker> createState() => _PlacePickerState();
}

class _PlacePickerState extends State<_PlacePicker> {
  LatLon? _here;
  List<Place>? _places;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _places = null;
      _error = null;
    });
    try {
      final service = PlacesService.instance;
      final here = await service.currentLocation();
      final found = await Future.wait([
        service.search(PlaceGroup.playground, here, radius: 1500, widen: false),
        service.search(PlaceGroup.park, here, radius: 1500, widen: false),
      ]);
      if (!mounted) return;
      setState(() {
        _here = here;
        _places = nearestFirst(found.expand((l) => l), here, radius: 1500)
            .take(20)
            .toList();
      });
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final l = context.l10n;
    final places = _places;
    final denied = _error is PlacesException &&
        (_error as PlacesException).code == 'DENIED';

    return Container(
      margin: const EdgeInsets.only(top: 52),
      decoration: BoxDecoration(
        color: c.bg,
        border: Border(top: BorderSide(color: c.border, width: 2)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(18, 14, 18, 13),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: c.border, width: 2)),
            ),
            child: Row(
              children: [
                InkWell(
                  onTap: () => Navigator.pop(context),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(l.cancel,
                        style: AppType.body.copyWith(
                            fontWeight: FontWeight.w600, color: c.txt2)),
                  ),
                ),
                Expanded(
                  child: Text(l.pickPlaceTitle.toUpperCase(),
                      textAlign: TextAlign.center,
                      style: AppType.label.copyWith(fontSize: 12, color: c.txt)),
                ),
                // Balances Cancel so the title stays centred.
                Opacity(
                  opacity: 0,
                  child: Text(l.cancel,
                      style: AppType.body.copyWith(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
          ),
          Flexible(
            child: _error != null
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(placesErrorText(l, _error!),
                            style: AppType.body.copyWith(color: c.txt)),
                        const SizedBox(height: 16),
                        BlockButton(
                          label: denied ? l.openSettings : l.retry,
                          onTap: denied
                              ? PlacesService.instance.openSettings
                              : _load,
                        ),
                      ],
                    ),
                  )
                : places == null
                    ? const Padding(
                        padding: EdgeInsets.all(40),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : places.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                            child: Text(l.nearbyNone,
                                style: AppType.body.copyWith(color: c.txt2)),
                          )
                        : ListView.separated(
                            shrinkWrap: true,
                            padding: const EdgeInsets.only(bottom: 20),
                            itemCount: places.length,
                            separatorBuilder: (_, __) => const Hairline(),
                            itemBuilder: (_, i) => PlaceRow(
                              place: places[i],
                              from: _here,
                              onTap: () => Navigator.pop(context, places[i]),
                            ),
                          ),
          ),
        ],
      ),
    );
  }
}

/// One place in a list: name, then what it is (under "All"), distance and
/// address, then how often the family went there.
class PlaceRow extends StatelessWidget {
  final Place place;
  final LatLon? from;
  final String? kind;
  final String? visits;
  final bool selected;
  final VoidCallback onTap;

  const PlaceRow({
    super.key,
    required this.place,
    required this.from,
    required this.onTap,
    this.kind,
    this.visits,
    this.selected = false,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final here = from;
    final detail = [
      if (kind != null) kind!,
      if (here != null) formatDistance(place.metresTo(here.lat, here.lon)),
      if (place.address.isNotEmpty) place.address,
    ].join('  ·  ');
    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected ? c.recessed : null,
        padding: const EdgeInsets.fromLTRB(20, 12, 14, 12),
        child: Row(
          children: [
            Container(
              width: 3,
              height: 34,
              margin: const EdgeInsets.only(right: 12),
              color: visits != null ? c.green : c.hairline,
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(place.name,
                      style: AppType.heading.copyWith(color: c.txt, fontSize: 15)),
                  if (detail.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(detail,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AppType.bodySm.copyWith(color: c.txt2)),
                  ],
                  if (visits != null) ...[
                    const SizedBox(height: 5),
                    Text(visits!.toUpperCase(),
                        style: AppType.label.copyWith(
                            color: c.accentTxt, fontSize: 9, letterSpacing: 0.9)),
                  ],
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: c.txt2),
          ],
        ),
      ),
    );
  }
}
