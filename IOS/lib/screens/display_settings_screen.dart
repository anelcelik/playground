import 'package:flutter/material.dart';
import '../settings/app_settings.dart';
import '../services/places_service.dart' show formatDistance;
import '../theme.dart';
import 'custom_theme_screen.dart';
import '../l10n/l10n.dart';

class DisplaySettingsScreen extends StatelessWidget {
  const DisplaySettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    // ListenableBuilder rebuilds this whole screen whenever a toggle is tapped
    return ListenableBuilder(
      listenable: AppSettings.instance,
      builder: (context, _) {
        final c = AppColors.of(context);
        final s = AppSettings.instance;

        return Scaffold(
          backgroundColor: c.bg,
          appBar: AppBar(
            title: Text(context.l10n.languageDateTheme,
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 17)),
          ),
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: [

              // ── Language ───────────────────────────────────
              // Follow the phone until someone picks one.
              _SectionHeader(context.l10n.language, c),
              _card(c, Column(children: [
                _RadioRow(
                  c: c,
                  title: context.l10n.phoneLanguage,
                  subtitle: AppSettings.languageNames[AppSettings.phoneLanguage]!,
                  selected: s.language == null,
                  onTap: () => s.setLanguage(null),
                ),
                for (final code in AppSettings.languages) ...[
                  Divider(height: 1, color: c.border),
                  _RadioRow(
                    c: c,
                    title: AppSettings.languageNames[code]!,
                    selected: s.language == code,
                    onTap: () => s.setLanguage(code),
                  ),
                ],
              ])),

              const SizedBox(height: 16),

              // ── Colour theme ─────────────────────────────────
              // One flat list: every theme is fully light or dark.
              _SectionHeader(context.l10n.colorTheme, c),
              _card(c, Column(children: [
                for (final p in AppPalette.values) ...[
                  if (p.index > 0) Divider(height: 1, color: c.border),
                  _RadioRow(
                    c: c,
                    title: p.label,
                    subtitle: p.description,
                    swatches: swatchesOf(p.fixed ?? s.customColors),
                    selected: s.palette == p,
                    onTap: () => s.setPalette(p),
                  ),
                ],
              ])),
              if (s.palette == AppPalette.custom)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: OutlinedButton.icon(
                    onPressed: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                            builder: (_) => const CustomThemeScreen())),
                    icon: const Icon(Icons.palette_outlined),
                    label: Text(context.l10n.editMyColors),
                  ),
                ),

              const SizedBox(height: 16),

              // ── Time ─────────────────────────────────────────
              _SectionHeader(context.l10n.timeFormat, c),
              _card(c, Column(children: [
                _RadioRow(
                  c: c,
                  title: context.l10n.hour12,
                  subtitle: '3:30 PM  ·  8:00 AM',
                  selected: !s.use24h,
                  onTap: () => s.setUse24h(false),
                ),
                Divider(height: 1, color: c.border),
                _RadioRow(
                  c: c,
                  title: context.l10n.hour24,
                  subtitle: '15:30  ·  08:00',
                  selected: s.use24h,
                  onTap: () => s.setUse24h(true),
                ),
              ])),

              const SizedBox(height: 16),

              // ── Distances (Nearby) ───────────────────────────
              _SectionHeader(context.l10n.distanceUnits, c),
              _card(c, Column(children: [
                _RadioRow(
                  c: c,
                  title: context.l10n.kilometers,
                  subtitle: '${formatDistance(350, miles: false)}  ·  '
                      '${formatDistance(1200, miles: false)}',
                  selected: !s.useMiles,
                  onTap: () => s.setUseMiles(false),
                ),
                Divider(height: 1, color: c.border),
                _RadioRow(
                  c: c,
                  title: context.l10n.miles,
                  subtitle: '${formatDistance(400, miles: true)}  ·  '
                      '${formatDistance(1931, miles: true)}',
                  selected: s.useMiles,
                  onTap: () => s.setUseMiles(true),
                ),
              ])),

              const SizedBox(height: 16),

              // ── Date ─────────────────────────────────────────
              // English only: other languages write dates their own way.
              if (s.isEnglish) ...[
              _SectionHeader('Date format', c),
              _card(c, Column(children: [
                _RadioRow(
                  c: c,
                  title: 'European',
                  subtitle: '3 Jun 2025  ·  Mon, 3 Jun 2025',
                  selected: s.euDate,
                  onTap: () => s.setEuDate(true),
                ),
                Divider(height: 1, color: c.border),
                _RadioRow(
                  c: c,
                  title: 'US',
                  subtitle: 'Jun 3, 2025  ·  Mon, Jun 3, 2025',
                  selected: !s.euDate,
                  onTap: () => s.setEuDate(false),
                ),
              ])),
              ],

              const SizedBox(height: 24),
              Center(
                child: Text(
                  context.l10n.changesApplyImmediately,
                  style: TextStyle(fontSize: 12, color: c.txt2),
                ),
              ),
              const SizedBox(height: 20),
            ],
          ),
        );
      },
    );
  }

  Widget _card(AppColors c, Widget child) => Container(
        margin: const EdgeInsets.only(bottom: 0),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.zero,
          boxShadow: [
            BoxShadow(
                color: Colors.black.withAlpha(18),
                blurRadius: 4,
                offset: const Offset(0, 1)),
          ],
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.zero,
          child: child,
        ),
      );
}

class _SectionHeader extends StatelessWidget {
  final String text;
  final AppColors c;
  const _SectionHeader(this.text, this.c);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(
          text.toUpperCase(),
          style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: c.txt2,
              letterSpacing: 0.8),
        ),
      );
}

class _RadioRow extends StatelessWidget {
  final AppColors c;
  final String title;
  final String? subtitle;
  final List<Color> swatches; // a colour theme's preview chips
  final bool selected;
  final VoidCallback onTap;

  const _RadioRow({
    required this.c,
    required this.title,
    this.subtitle,
    this.swatches = const [],
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) => InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
          child: Row(children: [
            for (final sw in swatches)
              Container(
                width: 18,
                height: 36,
                decoration: BoxDecoration(
                  color: sw,
                  border: Border.all(color: c.hairline, width: 1),
                ),
              ),
            if (swatches.isNotEmpty) const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: c.txt)),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!,
                        style: TextStyle(fontSize: 13, color: c.txt2)),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 12),
            selected
                ? Icon(Icons.check_box, color: c.green, size: 24)
                : Icon(Icons.check_box_outline_blank, color: c.hairline, size: 24),
          ]),
        ),
      );
}
