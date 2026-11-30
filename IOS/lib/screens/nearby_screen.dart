import 'dart:math';

import 'package:flutter/material.dart';

import '../db/database_helper.dart';
import '../l10n/l10n.dart';
import '../models/calendar_days.dart';
import '../models/entry.dart';
import '../models/family.dart';
import '../models/place.dart';
import '../services/places_service.dart';
import '../settings/app_settings.dart';
import '../sync/sync_service.dart';
import '../theme.dart';
import '../widgets/modernist.dart';
import '../widgets/place_picker.dart';
import '../widgets/places_map.dart';
import 'quick_visit_sheet.dart';

/// The Nearby tab: playgrounds and other places for kids around the phone
/// (or a town typed in), on Apple's map and in a list, nearest first. A
/// place opens a sheet to log a visit there, get directions, or open it in
/// Apple Maps. Places the family went to say how often.
class NearbyScreen extends StatefulWidget {
  final Family family;
  const NearbyScreen({super.key, required this.family});

  @override
  State<NearbyScreen> createState() => _NearbyScreenState();
}

class _NearbyScreenState extends State<NearbyScreen> {
  final _service = PlacesService.instance;

  /// The chip; null is "All".
  PlaceGroup? _group = PlaceGroup.playground;
  LocationAccess? _access;
  LatLon? _here;

  // Where the list is for: the phone, or a town typed in ([_areaName]).
  LatLon? _center;
  String? _areaName;
  // After "Search this area": how far the user's map reached.
  double? _areaRadius;
  // How far the map shows: fitted to the places found.
  double _mapRadius = 2500;
  int _regionVersion = 0;

  List<Place>? _places;
  Object? _error;
  bool _busy = false;
  String? _selected;

  // The user panned the map: "Search this area" searches there.
  ({LatLon center, double radius})? _moved;

  List<Entry> _visits = [];

  @override
  void initState() {
    super.initState();
    DatabaseHelper.instance.entriesVersion.addListener(_loadVisits);
    _loadVisits();
    _start();
  }

  @override
  void dispose() {
    DatabaseHelper.instance.entriesVersion.removeListener(_loadVisits);
    super.dispose();
  }

  Future<void> _loadVisits() async {
    final v = await DatabaseHelper.instance.getPlaceVisits();
    if (mounted) setState(() => _visits = v);
  }

  /// Searches right away when Location is allowed; otherwise the intro
  /// asks first (iOS's prompt comes with "Use my location").
  Future<void> _start() async {
    final access = await _service.locationAccess();
    if (!mounted) return;
    setState(() => _access = access);
    if (access == LocationAccess.ok) await _useMyLocation();
  }

  Future<void> _useMyLocation() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final here = await _service.currentLocation();
      if (!mounted) return;
      setState(() {
        _access = LocationAccess.ok;
        _here = here;
        _center = here;
        _areaName = null;
        _areaRadius = null;
        _mapRadius = 2500;
        _regionVersion++;
        _moved = null;
      });
      await _search();
    } on PlacesException catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        if (e.code == 'DENIED') {
          _access = LocationAccess.denied;
        } else {
          _error = e;
        }
      });
    }
  }

  Future<void> _search() async {
    final center = _center;
    if (center == null) return;
    setState(() {
      _busy = true;
      _error = null;
      _selected = null;
    });
    try {
      final g = _group;
      final reach = _areaRadius ?? 0;
      final places = g == null
          ? await _service.searchAll(center, minRadius: reach)
          : await _service.search(g, center,
              radius: max(reach, groupRadius(g)));
      if (!mounted) return;
      setState(() {
        _places = places;
        _busy = false;
        // Zoom to what was found: a zoo across town, or the playgrounds
        // round the corner.
        if (places.isNotEmpty) {
          _mapRadius = fitRadius(places, center);
          _regionVersion++;
        }
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _places = const [];
        _error = e;
        _busy = false;
      });
    }
  }

  void _pickGroup(PlaceGroup? g) {
    if (g == _group) return;
    setState(() => _group = g);
    _search();
  }

  Future<void> _searchTown() async {
    final l = context.l10n;
    final ctrl = TextEditingController();
    final query = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.nearbySearchTown,
            style: AppType.heading.copyWith(color: AppColors.of(ctx).txt)),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          textCapitalization: TextCapitalization.words,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(hintText: l.nearbySearchHint),
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(l.cancel.toUpperCase())),
          TextButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: Text(l.nearbySearchTown.toUpperCase())),
        ],
      ),
    );
    if (query == null || query.isEmpty || !mounted) return;
    setState(() => _busy = true);
    try {
      final area = await _service.findArea(query, near: _here);
      if (!mounted) return;
      if (area == null) {
        setState(() => _busy = false);
        _snack(l.nearbyNotFound(query));
        return;
      }
      setState(() {
        _center = area.at;
        _areaName = area.name;
        _areaRadius = null;
        _mapRadius = 3000;
        _regionVersion++;
        _moved = null;
      });
      await _search();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(placesErrorText(l, e));
    }
  }

  void _searchMovedArea() {
    final moved = _moved;
    if (moved == null) return;
    setState(() {
      _center = moved.center;
      _areaRadius = moved.radius.clamp(500, maxSearchRadius).toDouble();
      _moved = null;
    });
    _search();
  }

  void _snack(String text) => ScaffoldMessenger.of(context)
      .showSnackBar(SnackBar(content: Text(text), persist: false));

  /// Distances are from the phone, or from the middle of a town typed in
  /// (a trip: "250 km from you" says nothing about that town).
  LatLon? get _distanceFrom => _areaName == null ? _here : _center;

  /// The family's visits at [p], newest first.
  List<Entry> _visitsAt(Place p) =>
      _visits.where((e) => e.place?.sameAs(p) ?? false).toList();

  String? _visitsText(Place p) {
    final at = _visitsAt(p);
    if (at.isEmpty) return null;
    return context.l10n
        .placeVisited(at.length, AppSettings.instance.fmtDate(at.first.date));
  }

  Future<void> _open(Place p) async {
    setState(() => _selected = p.key);
    final shift = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => _PlaceSheet(
        place: p,
        from: _distanceFrom,
        visits: _visitsText(p),
      ),
    );
    if (shift != null && mounted) await _log(p, shift);
  }

  /// The visit sheet for today's [shift] with [p] as Where: today's visit
  /// gets the place, or a new one starts prefilled like on Today.
  Future<void> _log(Place p, String shift) async {
    final today = dayKey(DateTime.now());
    final db = DatabaseHelper.instance;
    final existing =
        (await db.getEntriesForDate(today)).where((e) => e.shift == shift);
    final last = await db.getMostRecentVisitEntries();
    if (!mounted) return;
    final saved = await showQuickVisitSheet(
      context,
      family: widget.family,
      date: today,
      shift: shift,
      existing: existing.firstOrNull,
      prefill: last.where((e) => e.shift == shift).firstOrNull ?? last.firstOrNull,
      place: p,
    );
    if (saved == true && mounted) {
      SyncService.instance.sync();
      _snack(context.l10n.placeLogged(p.name));
    }
  }

  String _groupLabel(AppLocalizations l, PlaceGroup g) => switch (g) {
        PlaceGroup.playground => l.placeGroupPlayground,
        PlaceGroup.park => l.placeGroupPark,
        PlaceGroup.water => l.placeGroupWater,
        PlaceGroup.animals => l.placeGroupAnimals,
        PlaceGroup.fun => l.placeGroupFun,
        PlaceGroup.culture => l.placeGroupCulture,
        PlaceGroup.cinema => l.placeGroupCinema,
      };

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final l = context.l10n;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 6, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: Text(l.nearby, style: AppType.title.copyWith(color: c.txt)),
              ),
              if (_access != LocationAccess.unsupported && _access != null) ...[
                if (_areaName != null && _access == LocationAccess.ok)
                  _IconButton(
                      icon: Icons.near_me_outlined,
                      label: l.nearbyBackToMe,
                      onTap: _busy ? null : _useMyLocation),
                _IconButton(
                    icon: Icons.search,
                    label: l.nearbySearchTown,
                    onTap: _busy ? null : _searchTown),
              ],
            ],
          ),
        ),
        Expanded(child: _body(c, l)),
      ],
    );
  }

  Widget _body(AppColors c, AppLocalizations l) {
    final access = _access;
    if (access == null) return const SizedBox.shrink();
    if (access == LocationAccess.unsupported) {
      return _Message(text: l.nearbyUnsupported);
    }
    // No position and no town yet: say what this is, then ask.
    if (_center == null) {
      final denied = access == LocationAccess.denied;
      return ListView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
        children: [
          Block(
            recessed: true,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(denied ? l.nearbyDeniedTitle : l.nearbyIntroTitle,
                    style: AppType.heading.copyWith(color: c.txt)),
                const SizedBox(height: 8),
                Text(
                    _error != null
                        ? placesErrorText(l, _error!)
                        : denied
                            ? l.nearbyDenied
                            : l.nearbyIntro,
                    style: AppType.body.copyWith(color: c.txt2)),
              ],
            ),
          ),
          const SizedBox(height: 16),
          if (_busy)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Center(child: CircularProgressIndicator()),
            )
          else ...[
            BlockButton(
              label: denied ? l.openSettings : l.nearbyUseLocation,
              icon: denied ? Icons.settings_outlined : Icons.near_me_outlined,
              onTap: denied ? _service.openSettings : _useMyLocation,
            ),
            const SizedBox(height: 10),
            BlockButton(
              label: l.nearbySearchTown,
              icon: Icons.search,
              outlined: true,
              onTap: _searchTown,
            ),
          ],
        ],
      );
    }

    final places = _places ?? const <Place>[];
    final area = _areaName == null ? l.nearbyNearYou : l.nearbyNear(_areaName!);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 44,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 20),
            children: [
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: SquareChip(
                  label: l.placeGroupAll,
                  small: true,
                  selected: _group == null,
                  onTap: () => _pickGroup(null),
                ),
              ),
              for (final g in PlaceGroup.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SquareChip(
                    label: _groupLabel(l, g),
                    small: true,
                    selected: g == _group,
                    onTap: () => _pickGroup(g),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        const Rule(),
        SizedBox(
          height: (MediaQuery.sizeOf(context).height * 0.32).clamp(200, 320),
          child: Stack(
            children: [
              Positioned.fill(
                child: PlacesMap(
                  center: _center!,
                  radius: _mapRadius,
                  regionVersion: _regionVersion,
                  places: places,
                  selected: _selected,
                  showUser: _access == LocationAccess.ok,
                  onSelected: (key) {
                    final p = places.where((p) => p.key == key).firstOrNull;
                    if (p != null) _open(p);
                  },
                  onMoved: (center, radius) =>
                      setState(() => _moved = (center: center, radius: radius)),
                ),
              ),
              if (_moved != null && !_busy)
                Positioned(
                  top: 10,
                  left: 0,
                  right: 0,
                  child: Center(
                    child: Material(
                      color: c.green,
                      child: InkWell(
                        onTap: _searchMovedArea,
                        child: Container(
                          constraints: const BoxConstraints(minHeight: 40),
                          padding: const EdgeInsets.symmetric(horizontal: 14),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.refresh, size: 16, color: c.onAccent),
                              const SizedBox(width: 6),
                              Text(l.nearbySearchArea.toUpperCase(),
                                  style: AppType.label.copyWith(
                                      color: c.onAccent, fontSize: 11)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const Rule(),
        SectionLabel(area,
            trailing: _busy || _places == null ? null : '${places.length}'),
        Expanded(
          child: _busy
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? _Message(
                      text: placesErrorText(l, _error!),
                      action: l.retry,
                      onAction: _search)
                  : places.isEmpty
                      ? _Message(text: l.nearbyNone)
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: 24),
                          itemCount: places.length,
                          separatorBuilder: (_, __) => const Hairline(),
                          itemBuilder: (_, i) => PlaceRow(
                            place: places[i],
                            from: _distanceFrom,
                            kind: _group == null && places[i].group != null
                                ? _groupLabel(l, places[i].group!)
                                : null,
                            visits: _visitsText(places[i]),
                            selected: places[i].key == _selected,
                            onTap: () => _open(places[i]),
                          ),
                        ),
        ),
      ],
    );
  }
}

class _IconButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  const _IconButton({required this.icon, required this.label, this.onTap});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return Semantics(
      button: true,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: SizedBox(
          width: 48,
          height: 48,
          child: Icon(icon, size: 22, color: onTap == null ? c.hairline : c.txt2),
        ),
      ),
    );
  }
}

class _Message extends StatelessWidget {
  final String text;
  final String? action;
  final VoidCallback? onAction;
  const _Message({required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
      children: [
        Text(text, style: AppType.body.copyWith(color: c.txt2)),
        if (action != null) ...[
          const SizedBox(height: 14),
          BlockButton(label: action!, outlined: true, onTap: onAction),
        ],
      ],
    );
  }
}

/// A place: where it is, how often the family went, and what to do. Pops
/// with the part of today ("morning" / "evening") to log a visit for.
class _PlaceSheet extends StatefulWidget {
  final Place place;
  final LatLon? from;
  final String? visits;

  const _PlaceSheet({required this.place, required this.from, this.visits});

  @override
  State<_PlaceSheet> createState() => _PlaceSheetState();
}

class _PlaceSheetState extends State<_PlaceSheet> {
  // Before 2 pm a visit is most likely the morning one.
  String _shift = DateTime.now().hour < 14 ? 'morning' : 'evening';
  Set<String> _loggedToday = {};

  @override
  void initState() {
    super.initState();
    _loadToday();
  }

  Future<void> _loadToday() async {
    final today = await DatabaseHelper.instance
        .getEntriesForDate(dayKey(DateTime.now()));
    if (mounted) setState(() => _loggedToday = today.map((e) => e.shift).toSet());
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final l = context.l10n;
    final p = widget.place;
    final here = widget.from;
    final facts = [
      if (here != null) formatDistance(p.metresTo(here.lat, here.lon)),
      if (p.address.isNotEmpty) p.address,
    ].join('  ·  ');

    return Container(
      margin: const EdgeInsets.only(top: 52),
      decoration: BoxDecoration(
        color: c.bg,
        border: Border(top: BorderSide(color: c.border, width: 2)),
      ),
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
            20, 18, 20, 18 + MediaQuery.paddingOf(context).bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(p.name,
                      style: AppType.title.copyWith(fontSize: 26, color: c.txt)),
                ),
                Semantics(
                  button: true,
                  label: l.cancel,
                  child: InkWell(
                    onTap: () => Navigator.pop(context),
                    child: SizedBox(
                      width: 44,
                      height: 44,
                      child: Icon(Icons.close, size: 22, color: c.txt2),
                    ),
                  ),
                ),
              ],
            ),
            if (facts.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(facts, style: AppType.body.copyWith(color: c.txt2)),
            ],
            if (widget.visits != null) ...[
              const SizedBox(height: 8),
              Text(widget.visits!.toUpperCase(),
                  style: AppType.label.copyWith(color: c.accentTxt)),
            ],
            SectionLabel(l.placeLogHere,
                padding: const EdgeInsets.fromLTRB(0, 22, 0, 9)),
            Row(
              children: [
                for (final s in const ['morning', 'evening']) ...[
                  Expanded(
                    child: SquareChip(
                      label: s == 'morning' ? l.morning : l.evening,
                      selected: _shift == s,
                      onTap: () => setState(() => _shift = s),
                    ),
                  ),
                  if (s == 'morning') const SizedBox(width: 8),
                ],
              ],
            ),
            const SizedBox(height: 10),
            BlockButton(
              label: l.placeLogHere,
              sublabel: _loggedToday.contains(_shift)
                  ? l.placeAddsToVisit
                  : l.placeNewVisit,
              icon: Icons.add,
              onTap: () => Navigator.pop(context, _shift),
            ),
            const SizedBox(height: 10),
            // Both as tall as the taller one ("In Karten öffnen" wraps).
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: BlockButton(
                      label: l.placeDirections,
                      icon: Icons.directions_outlined,
                      outlined: true,
                      onTap: () => PlacesService.instance
                          .openInMaps(p, directions: true),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: BlockButton(
                      label: l.placeOpenMaps,
                      icon: Icons.map_outlined,
                      outlined: true,
                      onTap: () => PlacesService.instance.openInMaps(p),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
