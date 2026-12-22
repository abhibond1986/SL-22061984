// lib/screens/spi_dashboard.dart
//
// ★ 2026-12-22 — SAIL SPI v5 (Testing): its own page, with a link.
//
//   SpiHubScreen  full page: "Dashboard" | "Data entry" tabs, AppBar with
//                 "Copy page link". Opened from Home (users given testing
//                 access), from Admin → SPI v5, or directly by the web link
//                 https://safetylens.in/?page=spi (HomeScreen handles it after
//                 sign-in, and only for admins / granted users).
//   SpiDashboard  plant and department comparison built from the entries the
//                 users have saved: SAIL SPI, plant leaderboard by group,
//                 SAIL-wide department top / bottom with each one's weakest
//                 parameter, plant drill-down heat-map, 12-month trend, and a
//                 data-quality panel driven by the same field check as entry.
//                 Refreshes every 60 s and on pull, so it shows the picture as
//                 soon as an entry is saved anywhere.
//
// Figures: lib/services/spi_analytics.dart (tested). Nothing here fetches
// other Safety Lens data — owner decision: SPI uses only what users enter.

import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../main.dart';
import '../services/spi_analytics.dart';
import '../services/spi_service.dart';
import 'admin/spi_panel.dart';

class SpiLink {
  const SpiLink._();
  static const String query = 'spi';

  /// The page's own link.
  static String get url {
    if (kIsWeb) {
      final b = Uri.base;
      return '${b.origin}${b.path}?page=$query';
    }
    return 'https://safetylens.in/?page=$query';
  }

  /// Whether this web session was opened with the SPI link.
  static bool get requested =>
      kIsWeb && (Uri.base.queryParameters['page'] ?? '').toLowerCase() == query;
}

/// Tabs without a Scaffold — embedded in the Admin console.
class SpiHub extends StatelessWidget {
  const SpiHub({super.key, required this.actor, this.adminMode = false});
  final String actor;
  final bool adminMode;

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    return DefaultTabController(
      length: 2,
      child: Column(children: [
        Container(
          color: sl.card,
          child: Row(children: [
            Expanded(
              child: TabBar(
                labelColor: sl.accentText,
                unselectedLabelColor: sl.text3,
                indicatorColor: sl.accentText,
                tabs: const [
                  Tab(icon: Icon(Icons.leaderboard_rounded, size: 18), text: 'Dashboard'),
                  Tab(icon: Icon(Icons.edit_note_rounded, size: 18), text: 'Data entry'),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Copy page link',
              icon: Icon(Icons.link_rounded, color: sl.text2),
              onPressed: () {
                Clipboard.setData(ClipboardData(text: SpiLink.url));
                ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                    SnackBar(content: Text('Link copied: ${SpiLink.url}')));
              },
            ),
          ]),
        ),
        Expanded(
          child: TabBarView(children: [
            const SpiDashboard(),
            SpiPanel(actor: actor, adminMode: adminMode),
          ]),
        ),
      ]),
    );
  }
}

class SpiHubScreen extends StatelessWidget {
  const SpiHubScreen({super.key, required this.actor, this.adminMode = false});
  final String actor;
  final bool adminMode;

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    return Scaffold(
      backgroundColor: sl.bg,
      appBar: AppBar(
        backgroundColor: sl.card,
        foregroundColor: sl.text1,
        elevation: 0,
        title: const Text('SAIL Safety Performance Index — v5 (Testing)'),
      ),
      body: SpiHub(actor: actor, adminMode: adminMode),
    );
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  DASHBOARD
// ═══════════════════════════════════════════════════════════════════════════

class SpiDashboard extends StatefulWidget {
  const SpiDashboard({super.key, this.entries});

  /// For tests / previews; normally loaded from SpiService.
  final List<SpiInput>? entries;

  @override
  State<SpiDashboard> createState() => _SpiDashboardState();
}

class _SpiDashboardState extends State<SpiDashboard> {
  List<SpiInput> _entries = const [];
  String _month = '';
  String _plant = '';
  bool _loading = true;
  DateTime? _updated;
  Timer? _timer;

  static const _cPlants = Color(0xFF1D4ED8);
  static const _cDepts = Color(0xFF059669);
  static const _cDrill = Color(0xFF7C3AED);
  static const _cTrend = Color(0xFF0891B2);
  static const _cQuality = Color(0xFFB45309);

  @override
  void initState() {
    super.initState();
    _load();
    if (widget.entries == null) {
      _timer = Timer.periodic(const Duration(seconds: 60), (_) => _load());
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    final entries = widget.entries ?? (await SpiService.load()).$2;
    if (!mounted) return;
    final months = SpiBoard.months(entries);
    setState(() {
      _entries = entries;
      if (_month.isEmpty || !months.contains(_month)) {
        _month = months.isEmpty ? '' : months.first;
      }
      _loading = false;
      _updated = DateTime.now();
    });
  }

  // ── colours ──
  Color _bandFill(SpiBand b) => switch (b) {
        SpiBand.green => AppColors.green,
        SpiBand.yellow => const Color(0xFFEAB308),
        SpiBand.amber => AppColors.amber,
        SpiBand.red => AppColors.red,
      };
  Color _bandText(SL sl, SpiBand b) => switch (b) {
        SpiBand.green => sl.greenText,
        SpiBand.yellow => sl.isDark ? const Color(0xFFFACC15) : const Color(0xFF854D0E),
        SpiBand.amber => sl.amberText,
        SpiBand.red => sl.redText,
      };
  Color _ink(SL sl, Color c) => sl.isDark ? Color.lerp(c, Colors.white, 0.45)! : c;

  BoxDecoration _card(SL sl, Color tint) => BoxDecoration(
        color: Color.alphaBlend(tint.withOpacity(sl.isDark ? 0.10 : 0.04),
            sl.isDark ? const Color(0xFF252840) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: tint.withOpacity(0.45)),
      );

  Widget _title(SL sl, IconData icon, String t, Color c, [String sub = '']) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 17, color: _ink(sl, c)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(t.toUpperCase(),
                  style: TextStyle(color: _ink(sl, c), fontSize: 12,
                      fontWeight: FontWeight.w800, letterSpacing: 0.6)),
            ),
          ]),
          if (sub.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, left: 25),
              child: Text(sub, style: TextStyle(color: sl.text3, fontSize: 11.5, height: 1.3)),
            ),
        ]),
      );

  static String _code(String plant) {
    final m = RegExp(r'^([A-Z_]{2,12})\b').firstMatch(plant.trim());
    return m?.group(1) ?? plant;
  }

  Widget _change(SL sl, double? d, {double size = 12}) {
    if (d == null) return Text('new', style: TextStyle(color: sl.text4, fontSize: size - 1));
    final up = d >= 0.05, down = d <= -0.05;
    final c = up ? sl.greenText : (down ? sl.redText : sl.text3);
    return Row(mainAxisSize: MainAxisSize.min, children: [
      Icon(up ? Icons.arrow_upward_rounded : (down ? Icons.arrow_downward_rounded : Icons.remove_rounded),
          size: size + 1, color: c),
      Text(d.abs().toStringAsFixed(1), style: TextStyle(color: c, fontSize: size, fontWeight: FontWeight.w700)),
    ]);
  }

  // ── build ──
  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    if (_loading) return const Center(child: CircularProgressIndicator());
    final months = SpiBoard.months(_entries);
    if (months.isEmpty) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Text(
              'No SPI entries yet.\n\nOpen "Data entry", fill in a department\'s month and press '
              '"Save entry". The leaderboard and comparisons appear here as soon as entries exist.',
              textAlign: TextAlign.center,
              style: TextStyle(color: sl.text3, fontSize: 13, height: 1.5)),
        ),
      );
    }
    final b = SpiBoard.build(_entries, _month);
    final prev = SpiBoard.build(_entries, SpiBoard.previousMonth(_month));
    if (_plant.isEmpty || !b.plants.any((p) => p.plant == _plant)) {
      _plant = b.plants.isEmpty ? '' : b.plants.first.plant;
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(16), children: [
        Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1200),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              _topBar(sl, months),
              const SizedBox(height: 10),
              _howToRead(sl),
              const SizedBox(height: 12),
              _kpis(sl, b, prev),
              const SizedBox(height: 14),
              LayoutBuilder(builder: (context, box) {
                final wide = box.maxWidth >= 900;
                final plants = _plantBoard(sl, b);
                final depts = _deptBoard(sl, b);
                return wide
                    ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Expanded(child: plants),
                        const SizedBox(width: 14),
                        Expanded(child: depts),
                      ])
                    : Column(children: [plants, const SizedBox(height: 14), depts]);
              }),
              const SizedBox(height: 14),
              _drillDown(sl, b),
              const SizedBox(height: 14),
              _trend(sl),
              const SizedBox(height: 14),
              _quality(sl),
              const SizedBox(height: 10),
              Text(
                  'Testing phase — SAIL SPI Methodology v5 (SSO, Dec 2026). Figures come only '
                  'from the entries users have saved. Weights and some rules are ASSUMPTIONS '
                  'awaiting SSO approval.',
                  style: TextStyle(color: sl.text4, fontSize: 11, height: 1.4)),
            ]),
          ),
        ),
      ]),
    );
  }

  Widget _topBar(SL sl, List<String> months) => Wrap(
        spacing: 12,
        runSpacing: 8,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('SAIL Safety Performance Index',
              style: TextStyle(color: sl.text1, fontSize: 18, fontWeight: FontWeight.w800)),
          SizedBox(
            width: 150,
            child: DropdownButtonFormField<String>(
              value: _month,
              isDense: true,
              decoration: InputDecoration(
                labelText: 'Month',
                isDense: true,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
              dropdownColor: sl.card,
              style: TextStyle(color: sl.text1, fontSize: 13),
              items: [for (final m in months) DropdownMenuItem(value: m, child: Text(m))],
              onChanged: (v) => setState(() => _month = v ?? _month),
            ),
          ),
          Text(
              _updated == null
                  ? ''
                  : 'Live · updated ${_updated!.hour.toString().padLeft(2, '0')}:'
                      '${_updated!.minute.toString().padLeft(2, '0')}:'
                      '${_updated!.second.toString().padLeft(2, '0')}',
              style: TextStyle(color: sl.text3, fontSize: 11.5)),
          IconButton(
            tooltip: 'Refresh now',
            icon: Icon(Icons.refresh_rounded, color: sl.text2),
            onPressed: _load,
          ),
        ],
      );

  Widget _howToRead(SL sl) {
    Widget band(SpiBand b, String range) => Row(mainAxisSize: MainAxisSize.min, children: [
          Container(width: 10, height: 10, decoration: BoxDecoration(
              color: _bandFill(b), borderRadius: BorderRadius.circular(3))),
          const SizedBox(width: 4),
          Text('${b.label} $range', style: TextStyle(color: sl.text2, fontSize: 11.5)),
        ]);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: sl.isDark ? Colors.white.withOpacity(0.04) : const Color(0xFFF4F6FB),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: sl.border),
      ),
      child: Wrap(spacing: 16, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.help_outline_rounded, size: 15, color: sl.accentText),
          const SizedBox(width: 6),
          Text('How to read: ', style: TextStyle(color: sl.text1, fontSize: 12, fontWeight: FontWeight.w700)),
          Text('SPI out of 100 = injuries & events (40) + 10 leading controls (60) − deductions. '
              'Higher is safer.', style: TextStyle(color: sl.text2, fontSize: 11.5)),
        ]),
        band(SpiBand.green, '≥ 85'),
        band(SpiBand.yellow, '70–84.9'),
        band(SpiBand.amber, '55–69.9'),
        band(SpiBand.red, '< 55'),
        Text('Plant = man-hour weighted average of its departments, −5 per fatality · '
            'a department with a fatality is capped at 50 · arrows = change since last month',
            style: TextStyle(color: sl.text3, fontSize: 11.5)),
      ]),
    );
  }

  Widget _kpis(SL sl, SpiBoard b, SpiBoard prev) {
    Widget tile(String label, Widget value, String sub, {Color? accent}) => Container(
          width: 200,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          decoration: _card(sl, accent ?? _cPlants),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: TextStyle(color: sl.text3, fontSize: 11.5, fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            value,
            const SizedBox(height: 2),
            Text(sub, maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sl.text3, fontSize: 11)),
          ]),
        );
    final sail = b.sailSpi;
    final sailBand = sail == null ? null : SpiRules.band(sail);
    final bestPlant = b.plants.isEmpty ? null : b.plants.first;
    final bestDept = b.departments.isEmpty ? null : b.departments.first;
    final worstDept = b.departments.isEmpty ? null : b.departments.last;
    return Wrap(spacing: 10, runSpacing: 10, children: [
      tile(
        'SAIL SPI · $_month',
        Row(children: [
          Text(sail == null ? '—' : sail.toStringAsFixed(1),
              style: TextStyle(color: sailBand == null ? sl.text1 : _bandText(sl, sailBand),
                  fontSize: 26, fontWeight: FontWeight.w900)),
          const SizedBox(width: 8),
          _change(sl, sail == null || prev.sailSpi == null ? null : sail - prev.sailSpi!),
        ]),
        sailBand == null ? 'No exposure entered' : '${sailBand.label} band · man-hour weighted',
        accent: sailBand == null ? _cPlants : _bandFill(sailBand),
      ),
      tile('Reporting', Text('${b.plants.length} plants · ${b.departments.length} depts',
              style: TextStyle(color: sl.text1, fontSize: 16, fontWeight: FontWeight.w800)),
          'with a saved entry this month'),
      tile(
        'Departments by band',
        Wrap(spacing: 6, children: [
          for (final e in b.bands.entries)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(color: _bandFill(e.key).withOpacity(0.18),
                  borderRadius: BorderRadius.circular(6)),
              child: Text('${e.value}', style: TextStyle(color: _bandText(sl, e.key),
                  fontSize: 15, fontWeight: FontWeight.w900)),
            ),
        ]),
        'Green · Yellow · Amber · Red',
      ),
      if (bestPlant != null)
        tile('Leading plant', Text(bestPlant.plant, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _bandText(sl, bestPlant.band), fontSize: 15, fontWeight: FontWeight.w800)),
            'SPI ${bestPlant.spi.toStringAsFixed(1)} · ${bestPlant.group}', accent: _bandFill(bestPlant.band)),
      if (bestDept != null)
        tile('Leading department', Text(bestDept.department, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _bandText(sl, bestDept.result.band), fontSize: 15, fontWeight: FontWeight.w800)),
            '${_code(bestDept.plant)} · SPI ${bestDept.spi.toStringAsFixed(1)}',
            accent: _bandFill(bestDept.result.band)),
      if (worstDept != null && b.departments.length > 1)
        tile('Needs attention', Text(worstDept.department, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: _bandText(sl, worstDept.result.band), fontSize: 15, fontWeight: FontWeight.w800)),
            '${_code(worstDept.plant)} · SPI ${worstDept.spi.toStringAsFixed(1)} · weakest: '
            '${worstDept.weakest?.name ?? '—'}',
            accent: _bandFill(worstDept.result.band)),
    ]);
  }

  /// 0–100 bar with the band thresholds marked.
  Widget _bar(SL sl, double spi, {double height = 12}) {
    final band = SpiRules.band(spi);
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      return SizedBox(
        height: height,
        child: Stack(children: [
          Container(decoration: BoxDecoration(color: sl.border.withOpacity(0.5),
              borderRadius: BorderRadius.circular(4))),
          FractionallySizedBox(
            widthFactor: (spi / 100).clamp(0.0, 1.0),
            child: Container(decoration: BoxDecoration(color: _bandFill(band),
                borderRadius: BorderRadius.circular(4))),
          ),
          for (final t in const [55.0, 70.0, 85.0])
            Positioned(left: w * t / 100, top: 0, bottom: 0,
                child: Container(width: 1, color: sl.text4.withOpacity(0.6))),
        ]),
      );
    });
  }

  Widget _plantBoard(SL sl, SpiBoard b) {
    final groups = <String, List<SpiPlantRow>>{};
    for (final p in b.plants) {
      groups.putIfAbsent(p.group, () => []).add(p);
    }
    const order = ['Integrated steel plants', 'Special steel plants', 'Other units'];
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(sl, _cPlants),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _title(sl, Icons.factory_outlined, 'Plant leaderboard', _cPlants,
            'Ranked within each group (methodology §9). Ticks on the bar mark 55 · 70 · 85.'),
        for (final g in order)
          if (groups[g] != null) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text(g, style: TextStyle(color: sl.text2, fontSize: 12, fontWeight: FontWeight.w800)),
            ),
            for (var i = 0; i < groups[g]!.length; i++) _plantRow(sl, groups[g]![i], i + 1),
          ],
      ]),
    );
  }

  Widget _plantRow(SL sl, SpiPlantRow p, int rank) {
    const medal = [Color(0xFFD4A017), Color(0xFF9CA3AF), Color(0xFFB87333)];
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => setState(() => _plant = p.plant),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Container(
            width: 24, height: 24,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: rank <= 3 ? medal[rank - 1] : sl.border,
            ),
            child: Text('$rank', style: TextStyle(color: rank <= 3 ? Colors.white : sl.text2,
                fontSize: 11.5, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 150,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(p.plant, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: sl.text1, fontSize: 12.5, fontWeight: FontWeight.w700)),
              Text('${p.departments.length} dept${p.departments.length == 1 ? '' : 's'}'
                  '${p.fatalities > 0 ? ' · ${p.fatalities} fatality' : ''}',
                  style: TextStyle(color: p.fatalities > 0 ? sl.redText : sl.text3, fontSize: 11)),
            ]),
          ),
          Expanded(child: _bar(sl, p.spi)),
          const SizedBox(width: 8),
          SizedBox(width: 40, child: Text(p.spi.toStringAsFixed(1), textAlign: TextAlign.right,
              style: TextStyle(color: _bandText(sl, p.band), fontSize: 14, fontWeight: FontWeight.w900))),
          const SizedBox(width: 6),
          SizedBox(width: 44, child: _change(sl, p.change)),
        ]),
      ),
    );
  }

  Widget _deptBoard(SL sl, SpiBoard b) {
    final rows = b.departments;
    final top = rows.take(10).toList();
    final bottom = rows.length > 10 ? rows.reversed.take(5).toList().reversed.toList() : <SpiDeptRow>[];
    Widget row(SpiDeptRow r, int rank) {
      final w = r.weakest;
      // Entries that fail the field check are marked, not hidden.
      final errors = SpiValidator.check(r.result.input).where((i) => i.isError).length;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          SizedBox(width: 24, child: Text('$rank', style: TextStyle(color: sl.text3, fontSize: 12, fontWeight: FontWeight.w700))),
          Expanded(
            flex: 5,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(r.department, maxLines: 1, overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: sl.text1, fontSize: 12.5, fontWeight: FontWeight.w700)),
              Row(children: [
                Text(_code(r.plant), style: TextStyle(color: sl.text3, fontSize: 11)),
                if (errors > 0) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: '$errors field-check error${errors == 1 ? '' : 's'} — '
                        'score not reliable until corrected',
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(Icons.error_outline, size: 12, color: sl.redText),
                      const SizedBox(width: 2),
                      Text('check data', style: TextStyle(color: sl.redText, fontSize: 10.5,
                          fontWeight: FontWeight.w700)),
                    ]),
                  ),
                ],
              ]),
            ]),
          ),
          Expanded(
            flex: 4,
            child: Text(w == null ? '—' : 'Weakest: ${w.id} ${(w.points / w.max * 100).round()}%',
                maxLines: 2, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sl.text3, fontSize: 11)),
          ),
          Container(
            width: 56,
            padding: const EdgeInsets.symmetric(vertical: 3),
            alignment: Alignment.center,
            decoration: BoxDecoration(color: _bandFill(r.result.band).withOpacity(0.18),
                borderRadius: BorderRadius.circular(6)),
            child: Text(r.spi.toStringAsFixed(1), style: TextStyle(
                color: _bandText(sl, r.result.band), fontSize: 13, fontWeight: FontWeight.w900)),
          ),
          const SizedBox(width: 6),
          SizedBox(width: 44, child: _change(sl, r.change, size: 11)),
        ]),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(sl, _cDepts),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _title(sl, Icons.emoji_events_outlined, 'Department leaderboard — all SAIL', _cDepts,
            '"Weakest" is the parameter with the lowest achievement — where to act first.'),
        for (var i = 0; i < top.length; i++) row(top[i], i + 1),
        if (bottom.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text('Bottom 5', style: TextStyle(color: sl.redText, fontSize: 12, fontWeight: FontWeight.w800)),
          for (var i = 0; i < bottom.length; i++) row(bottom[i], rows.length - bottom.length + i + 1),
        ],
      ]),
    );
  }

  Widget _drillDown(SL sl, SpiBoard b) {
    final p = b.plants.where((x) => x.plant == _plant);
    if (p.isEmpty) return const SizedBox.shrink();
    final plant = p.first;
    const cols = ['G1', 'G2', 'L1', 'L2', 'L3', 'L4', 'L5', 'L6', 'L7', 'L8', 'L9', 'L10'];
    Color cell(double? v) {
      if (v == null) return sl.border.withOpacity(0.4);
      if (v >= 0.85) return AppColors.green.withOpacity(0.75);
      if (v >= 0.7) return const Color(0xFFEAB308).withOpacity(0.75);
      if (v >= 0.55) return AppColors.amber.withOpacity(0.8);
      return AppColors.red.withOpacity(0.8);
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(sl, _cDrill),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _title(sl, Icons.grid_view_rounded, 'Plant drill-down — departments compared', _cDrill,
            'Pick a plant (or tap one in the leaderboard). Each cell is the % of that parameter\'s '
            'points achieved; grey = not applicable this month.'),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final x in b.plants)
            ChoiceChip(
              label: Text(_code(x.plant), style: const TextStyle(fontSize: 12)),
              selected: x.plant == _plant,
              onSelected: (_) => setState(() => _plant = x.plant),
            ),
        ]),
        const SizedBox(height: 10),
        Text('${plant.plant} — SPI ${plant.spi.toStringAsFixed(1)} (${plant.band.label})',
            style: TextStyle(color: sl.text1, fontSize: 13.5, fontWeight: FontWeight.w800)),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              const SizedBox(width: 190),
              const SizedBox(width: 56),
              for (final c in cols)
                SizedBox(width: 44, child: Tooltip(
                  message: SpiRules.names[c] ?? c,
                  child: Text(c, textAlign: TextAlign.center,
                      style: TextStyle(color: sl.text3, fontSize: 11, fontWeight: FontWeight.w800)))),
            ]),
            const SizedBox(height: 4),
            for (final d in plant.departments)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(children: [
                  SizedBox(width: 190, child: Text(d.department, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: sl.text1, fontSize: 12.5, fontWeight: FontWeight.w600))),
                  SizedBox(width: 56, child: Text(d.spi.toStringAsFixed(1),
                      style: TextStyle(color: _bandText(sl, d.result.band), fontSize: 13, fontWeight: FontWeight.w900))),
                  for (final c in cols)
                    Builder(builder: (_) {
                      final v = SpiBoard.profile(d.result)[c];
                      return Container(
                        width: 40, height: 24,
                        margin: const EdgeInsets.symmetric(horizontal: 2),
                        alignment: Alignment.center,
                        decoration: BoxDecoration(color: cell(v), borderRadius: BorderRadius.circular(4)),
                        child: Text(v == null ? 'N/A' : '${(v * 100).round()}',
                            style: TextStyle(color: v == null ? sl.text4 : Colors.white,
                                fontSize: 11, fontWeight: FontWeight.w800)),
                      );
                    }),
                ]),
              ),
          ]),
        ),
      ]),
    );
  }

  Widget _trend(SL sl) {
    final sail = SpiBoard.trend(_entries);
    final plant = _plant.isEmpty ? <(String, double)>[] : SpiBoard.trend(_entries, plant: _plant);
    Widget columns(String label, List<(String, double)> pts) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: TextStyle(color: sl.text2, fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            SizedBox(
              height: 130,
              child: pts.isEmpty
                  ? Center(child: Text('No months yet', style: TextStyle(color: sl.text4, fontSize: 12)))
                  : Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                      for (final (m, v) in pts)
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 3),
                            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                              Text(v.toStringAsFixed(0), style: TextStyle(
                                  color: _bandText(sl, SpiRules.band(v)), fontSize: 10.5, fontWeight: FontWeight.w800)),
                              const SizedBox(height: 2),
                              Container(
                                height: 90 * (v / 100).clamp(0.02, 1.0),
                                decoration: BoxDecoration(color: _bandFill(SpiRules.band(v)),
                                    borderRadius: BorderRadius.circular(3)),
                              ),
                              const SizedBox(height: 3),
                              Text(m.length >= 7 ? m.substring(2) : m,
                                  style: TextStyle(color: sl.text4, fontSize: 9.5)),
                            ]),
                          ),
                        ),
                    ]),
            ),
          ],
        );
    final t = SpiCalculator.trend(sail.map((e) => e.$2).toList());
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(sl, _cTrend),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _title(sl, Icons.show_chart_rounded, 'Is the safety graph improving?', _cTrend,
            'Last 12 months. Trend = average of the last 3 months minus the 3 before: '
            '${SpiCalculator.trendLabel(t)}${t == null ? '' : ' (${t >= 0 ? '+' : ''}${t.toStringAsFixed(1)})'} for SAIL.'),
        LayoutBuilder(builder: (context, box) {
          final a = columns('SAIL', sail);
          final p = columns(_plant.isEmpty ? '' : _plant, plant);
          return box.maxWidth >= 760
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: a), const SizedBox(width: 20), Expanded(child: p)])
              : Column(children: [a, const SizedBox(height: 14), p]);
        }),
      ]),
    );
  }

  Widget _quality(SL sl) {
    final month = _entries.where((e) => e.month == _month).toList();
    final checked = [
      for (final e in month) (e, SpiValidator.check(e)),
    ];
    final bad = checked.where((c) => c.$2.isNotEmpty).toList()
      ..sort((a, b) => b.$2.where((i) => i.isError).length
          .compareTo(a.$2.where((i) => i.isError).length));
    final errs = checked.fold<int>(0, (s, c) => s + c.$2.where((i) => i.isError).length);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: _card(sl, _cQuality),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _title(sl, Icons.fact_check_outlined, 'Data quality — field check', _cQuality,
            'Every saved entry re-checked against the SPI v5 requirements. Entries with errors '
            'should be corrected in "Data entry" before their score is relied on.'),
        if (bad.isEmpty)
          Text('All ${month.length} entries for $_month pass the field check.',
              style: TextStyle(color: sl.greenText, fontSize: 12.5, fontWeight: FontWeight.w700))
        else ...[
          Text('${bad.length} of ${month.length} entries flagged · $errs error${errs == 1 ? '' : 's'}',
              style: TextStyle(color: errs > 0 ? sl.redText : sl.amberText, fontSize: 12.5,
                  fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          for (final (e, issues) in bad.take(10))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                  '${_code(e.plant)} · ${e.department}: '
                  '${issues.take(2).map((i) => '${i.isError ? '×' : '!'} ${i.message}').join('  ')}'
                  '${issues.length > 2 ? '  (+${issues.length - 2} more)' : ''}',
                  style: TextStyle(color: sl.text2, fontSize: 11.5, height: 1.35)),
            ),
        ],
      ]),
    );
  }
}
