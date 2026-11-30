import 'package:flutter/material.dart';
import '../db/database_helper.dart';
import '../theme.dart';
import '../models/family.dart';
import '../sync/sync_controller.dart';
import '../sync/sync_service.dart';
import '../services/recurring_service.dart';
import '../services/quick_action_service.dart';
import '../widgets/modernist.dart';
import 'today_screen.dart';
import 'dashboard_screen.dart';
import 'manage_recurring_screen.dart';
import 'nearby_screen.dart';
import 'settings_screen.dart';
import '../l10n/l10n.dart';

/// Five destinations in a bottom tab bar: Today, History, Nearby, Plans,
/// Settings.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  int _index = 0;
  Family _family = const Family(parents: [], kids: []);

  @override
  void initState() {
    super.initState();
    // A shortcut tap can race main()'s init — it may already be sitting on
    // the notifier by the time we mount, so fold it into the start index.
    final pending = QuickActionService.instance.lastAction.value;
    if (pending == QuickActionService.dashboardType) _index = 1;
    if (pending != null) QuickActionService.instance.lastAction.value = null;

    _loadFamily();
    RecurringService.instance.autoMarkMissed();
    QuickActionService.instance.lastAction.addListener(_onQuickAction);
    // Names changed on the other phone.
    SyncService.instance.dataVersion.addListener(_loadFamily);
  }

  @override
  void dispose() {
    QuickActionService.instance.lastAction.removeListener(_onQuickAction);
    SyncService.instance.dataVersion.removeListener(_loadFamily);
    super.dispose();
  }

  void _onQuickAction() {
    final type = QuickActionService.instance.lastAction.value;
    if (type == null) return;
    setState(() {
      _index = type == QuickActionService.dashboardType ? 1 : 0;
    });
    QuickActionService.instance.lastAction.value = null; // consumed
  }

  Future<void> _loadFamily() async {
    final f = await DatabaseHelper.instance.getFamily();
    if (mounted) setState(() => _family = f);
  }

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);

    if (_family.isEmpty) {
      return const Scaffold(body: SizedBox.shrink());
    }

    final tabs = [
      TodayScreen(
        family: _family,
        onEntrySaved: () => SyncService.instance.sync(),
        onSeeHistory: () => setState(() => _index = 1),
      ),
      DashboardScreen(family: _family),
      NearbyScreen(family: _family),
      const ManageRecurringScreen(),
      SettingsScreen(family: _family, onFamilyChanged: _loadFamily),
    ];

    return Scaffold(
      body: SafeArea(bottom: false, child: tabs[_index]),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Rule(),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(top: 8, bottom: 2),
              child: Row(
                children: [
                  _Tab(
                      icon: Icons.calendar_today_outlined,
                      label: context.l10n.today,
                      selected: _index == 0,
                      onTap: () => setState(() => _index = 0)),
                  _Tab(
                      icon: Icons.bar_chart_rounded,
                      label: context.l10n.history,
                      selected: _index == 1,
                      onTap: () => setState(() => _index = 1)),
                  _Tab(
                      icon: Icons.place_outlined,
                      label: context.l10n.nearby,
                      selected: _index == 2,
                      onTap: () => setState(() => _index = 2)),
                  _Tab(
                      icon: Icons.repeat_rounded,
                      label: context.l10n.plans,
                      selected: _index == 3,
                      onTap: () => setState(() => _index = 3)),
                  _Tab(
                      icon: Icons.settings_outlined,
                      label: context.l10n.settings,
                      selected: _index == 4,
                      onTap: () => setState(() => _index = 4),
                      // The sync dot sits on Settings, where sync lives.
                      badge: ValueListenableBuilder<SyncStatus>(
                        valueListenable: SyncController.instance.statusNotifier,
                        builder: (_, status, __) => _SyncDot(status: status),
                      )),
                ]
                    .map((t) => Expanded(child: t))
                    .toList(),
              ),
            ),
          ),
        ],
      ),
      backgroundColor: c.bg,
    );
  }
}

class _Tab extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final Widget? badge;
  const _Tab({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.badge,
  });

  @override
  Widget build(BuildContext context) {
    final c = AppColors.of(context);
    final fg = selected ? c.green : c.txt2;
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Container(
          constraints: const BoxConstraints(minHeight: 48),
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(icon, size: 21, color: fg),
                  if (badge != null)
                    Positioned(right: -4, top: -2, child: badge!),
                ],
              ),
              const SizedBox(height: 3),
              // Five tabs: a long word ("EINSTELLUNGEN") shrinks a little
              // instead of breaking onto a second line.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(label.toUpperCase(),
                      maxLines: 1,
                      style: AppType.label.copyWith(
                          color: fg, fontSize: 9.5, letterSpacing: 0.6)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A 7px square (squares, not circles, per the system) only when the last
/// sync failed; Settings › Family sync says why. Syncing itself shows
/// nothing: it runs at every start, and a dot for it only confused.
class _SyncDot extends StatelessWidget {
  final SyncStatus status;
  const _SyncDot({required this.status});

  @override
  Widget build(BuildContext context) {
    if (status != SyncStatus.error) return const SizedBox.shrink();
    return Container(width: 7, height: 7, color: AppColors.pending);
  }
}
