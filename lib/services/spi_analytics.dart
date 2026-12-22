// lib/services/spi_analytics.dart
//
// ★ 2026-12-22 — SPI v5 (Testing): three pure pieces on top of spi_core.dart.
//
//   SpiValidator  FIELD CHECK. Every input against the methodology's own
//                 requirements: parts can never exceed wholes, percentages
//                 stay in range, exposure must exist for injury rates, an
//                 unguarded High-risk line of fire must be in the register …
//                 Errors block saving; warnings are shown but allowed.
//   SpiAuto       AUTO-CALCULATION of the fields that follow from what the
//                 user entered (man-hours from persons, LOF checks from guarded
//                 lines, CFSA plan from active contracts). Nothing is fetched
//                 from other app data — owner decision.
//   SpiBoard      DASHBOARD figures: plant leaderboard (man-hour weighted,
//                 −5 per fatality), department leaderboard with each
//                 department's weakest parameter, SAIL SPI, band counts and
//                 month-on-month movement.
//
// No Flutter imports — tested on the plain VM (tools/spi_analytics_test.dart).

import 'dart:math' as math;

import 'spi_core.dart';

export 'spi_core.dart';

// ═══════════════════════════════════════════════════════════════════════════
//  FIELD CHECK
// ═══════════════════════════════════════════════════════════════════════════

enum SpiIssueLevel { error, warning }

class SpiIssue {
  /// SpiInput json key the issue belongs to ('' = the entry as a whole).
  final String field;
  final SpiIssueLevel level;
  final String message;
  const SpiIssue(this.field, this.level, this.message);
  bool get isError => level == SpiIssueLevel.error;
  @override
  String toString() => '${isError ? 'ERROR' : 'WARN'} $field: $message';
}

class SpiValidator {
  const SpiValidator._();

  /// Hours per person per month the methodology assumes when man-hours are
  /// not recorded (Section 10, Assumptions).
  static const double hoursPerMonth = 208;

  static List<SpiIssue> check(
    SpiInput x, {
    List<String> plants = const [],
    List<String> departments = const [],
    DateTime? now,
  }) {
    final out = <SpiIssue>[];
    void err(String f, String m) => out.add(SpiIssue(f, SpiIssueLevel.error, m));
    void warn(String f, String m) => out.add(SpiIssue(f, SpiIssueLevel.warning, m));
    final j = x.toJson();

    // ── Identity ──
    if (x.plant.trim().isEmpty) err('plant', 'Select the plant / unit.');
    if (x.department.trim().isEmpty) err('department', 'Select the department.');
    if (plants.isNotEmpty && x.plant.isNotEmpty && !plants.contains(x.plant)) {
      warn('plant', 'Not in the plant master — check the name.');
    }
    if (departments.isNotEmpty && x.department.isNotEmpty &&
        !departments.contains(x.department)) {
      warn('department', 'Not in the department master — check the name.');
    }
    final mm = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(x.month);
    if (mm == null || int.parse(mm.group(2)!) < 1 || int.parse(mm.group(2)!) > 12) {
      err('month', 'Month must be yyyy-MM, e.g. 2026-11.');
    } else {
      final n = now ?? DateTime.now();
      final y = int.parse(mm.group(1)!), m = int.parse(mm.group(2)!);
      final idx = y * 12 + m, cur = n.year * 12 + n.month;
      if (idx > cur) err('month', 'A future month cannot be scored.');
      if (cur - idx > 36) warn('month', 'More than 3 years old.');
    }

    // ── No negative numbers anywhere ──
    for (final e in j.entries) {
      final v = e.value;
      if (v is num && v < 0) err(e.key, 'Cannot be negative.');
    }

    // ── Exposure (W1) ──
    if (x.persons <= 0) {
      err('regularPersons', 'Enter the number of persons (regular + contract) — L1 needs it.');
    }
    if (x.totalManHours <= 0) {
      err('regularManHours', '12-month man-hours are required for the injury rate (G1).');
    }
    if (x.regularPersons > 0 && x.regularManHours <= 0) {
      err('regularManHours', 'Regular persons entered but no regular man-hours.');
    }
    if (x.contractPersons > 0 && x.contractManHours <= 0) {
      err('contractManHours', 'Contract persons entered but no contract man-hours.');
    }
    if (x.contractManHours > 0 && x.contractPersons <= 0) {
      warn('contractPersons', 'Contract man-hours entered but no contract persons.');
    }
    void perPerson(String key, double mh, int persons) {
      if (mh <= 0 || persons <= 0) return;
      final per = mh / persons;
      const expected = hoursPerMonth * 12; // 2,496
      if (per < expected * 0.4 || per > expected * 1.5) {
        warn(key,
            '${per.round()} h per person in 12 months — expected about ${expected.round()} '
            '(208 h a month). Check the man-hours or the headcount.');
      }
    }
    perPerson('regularManHours', x.regularManHours, x.regularPersons);
    perPerson('contractManHours', x.contractManHours, x.contractPersons);
    if (x.totalManHours > 0 && x.totalManHours < SpiRules.smallExposureManHours) {
      warn('regularManHours',
          'Under 0.2 million man-hours: the method merges such departments (W6).');
    }

    // ── Injuries / events ──
    final injuries = x.fatalities + x.reportableRegular + x.reportableContract +
        x.otherLtiRegular + x.otherLtiContract;
    if (x.persons > 0 && injuries > x.persons) {
      err('reportableRegular', 'More injuries than persons — check the counts.');
    }
    if (x.fatalRegular > x.regularPersons && x.regularPersons > 0) {
      err('fatalRegular', 'More regular fatalities than regular persons.');
    }
    if (x.fatalContract > x.contractPersons && x.contractPersons > 0) {
      err('fatalContract', 'More contract fatalities than contract persons.');
    }
    if (x.concealedInjuries > 0 && injuries < x.concealedInjuries) {
      err('concealedInjuries',
          'A concealed injury found later must ALSO be counted in the G1 injuries.');
    }

    // ── Parts never exceed wholes ──
    void part(String pk, num p, String wk, num w, String what) {
      if (p > w) err(pk, '$what cannot exceed ${_label(wk)} ($w).');
    }
    part('actionsClosedOnTime', x.actionsClosedOnTime, 'actionsDue', x.actionsDue,
        'Actions closed on time');
    part('lofChecksEffective', x.lofChecksEffective, 'lofChecksPlanned',
        x.lofChecksPlanned, 'Effective checks');
    part('ptwCompliant', x.ptwCompliant, 'ptwAudited', x.ptwAudited, 'Compliant jobs');
    part('gatePassed', x.gatePassed, 'gateChecked', x.gateChecked, 'Gate checks passed');
    part('dicLiquidated', x.dicLiquidated, 'dicDue', x.dicDue, 'Points liquidated');
    part('ppeCompliant', x.ppeCompliant, 'ppeObserved', x.ppeObserved, 'Compliant persons');
    part('ztrActioned', x.ztrActioned, 'ztrFound', x.ztrFound, 'Violations actioned');

    // ── Done beyond plan: allowed, capped at 100 % ──
    void beyond(String k, num done, num plan, String what) {
      if (plan > 0 && done > plan) warn(k, '$what exceeds plan — counted as 100 %.');
      if (plan <= 0 && done > 0) warn(k, '$what entered with nothing planned — N/A unless a plan is entered.');
    }
    beyond('cfsaDone', x.cfsaDone, x.cfsaPlanned, 'CFSA done');
    beyond('walksDone', x.walksDone, x.walksPlanned, 'Safety walks');
    beyond('trainingDelivered', x.trainingDelivered, x.trainingPlanned, 'Training delivered');

    // ── Percentages ──
    void pct(String k, double? v, {double min = 0}) {
      if (v == null) return;
      if (v < 0 || v > 100) {
        err(k, 'Must be a percentage between 0 and 100.');
      } else if (v < min) {
        warn(k, 'Below ${min.round()} % — the lowest MAMR rating (1) is 40 %.');
      }
    }
    pct('mamrHodPct', x.mamrHodPct, min: 40);
    pct('mamrSedPct', x.mamrSedPct, min: 40);
    pct('auditPct', x.auditPct);
    if (x.mamrSedPct != null && x.mamrHodPct == null) {
      err('mamrHodPct', 'SED check entered without the HOD average.');
    }

    // ── L1 flooding ──
    if (x.persons > 0 && x.verifiedReports > x.persons * 5) {
      warn('verifiedReports',
          'More than 5 reports per person in a month — only VERIFIED reports count.');
    }

    // ── Line of Fire register (Section 5) ──
    final guarded = x.lofPhysical + x.lofDigital + x.lofGeofence;
    final lofTotal = guarded + x.lofNone;
    if (x.lofUnguardedHighRisk && x.lofNone == 0) {
      err('lofNone',
          'An unguarded High-risk line of fire is ticked, so it must be counted under "No barrier".');
    }
    if (lofTotal > 0 && x.lofChecksPlanned < guarded) {
      warn('lofChecksPlanned',
          'Every guarded line of fire must be checked at least monthly ($guarded guarded).');
    }
    if (lofTotal == 0 && x.risk != SpiRisk.d) {
      warn('lofPhysical',
          'Empty Line of Fire register — L4 scores 0 until the register is created.');
    }

    if (x.activeContracts > 0 && x.contractPersons == 0) {
      warn('contractPersons', 'Active contracts entered but no contract persons.');
    }
    // ── Contractor block present when contractors work there ──

    if (x.contractPersons > 0 && x.cfsaPlanned == 0 && x.gateChecked == 0) {
      warn('cfsaPlanned', 'Contract workers present but no CFSA or gate checks — L6 scores 0.');
    }
    return out;
  }

  static String _label(String k) => const {
        'actionsDue': 'actions due',
        'lofChecksPlanned': 'checks planned',
        'ptwAudited': 'jobs audited',
        'gateChecked': 'gate checks done',
        'dicDue': 'points due',
        'ppeObserved': 'persons observed',
        'ztrFound': 'violations found',
      }[k] ??
      k;
}

// ═══════════════════════════════════════════════════════════════════════════
//  AUTO-CALCULATION FROM THE USER'S OWN ENTRIES
// ═══════════════════════════════════════════════════════════════════════════
//
// Owner decision (2026-12-22): NOTHING is fetched from other Safety Lens data
// — the user enters the data, and only fields that FOLLOW from what they
// entered are calculated for them:
//   • regular / contract man-hours = persons × 208 h × 12 months, when not
//     recorded (methodology Section 10 assumption);
//   • Line of Fire checks planned = every guarded line of fire, once a month
//     (Section 5: "every guarded line of fire is checked at least monthly");
//   • CFSA planned = active contracts ÷ 3 per month, rounded up (Section 7,
//     SAIL plant practice).
// A calculated field is used only while it is blank or still auto; the moment
// the user types their own value it wins and is never overwritten.

class SpiAutoResult {
  /// SpiInput json key → value.
  final Map<String, num> values;

  /// SpiInput json key → how it was calculated (shown beside the field).
  final Map<String, String> basis;
  const SpiAutoResult(this.values, this.basis);
  bool get isEmpty => values.isEmpty;
}

class SpiAuto {
  const SpiAuto._();

  /// What can be calculated from [x] itself.
  static SpiAutoResult derive(SpiInput x) {
    final values = <String, num>{};
    final basis = <String, String>{};
    const h = SpiValidator.hoursPerMonth * 12;
    if (x.regularPersons > 0) {
      values['regularManHours'] = x.regularPersons * h;
      basis['regularManHours'] =
          '${x.regularPersons} regular persons × 208 h × 12 months';
    }
    if (x.contractPersons > 0) {
      values['contractManHours'] = x.contractPersons * h;
      basis['contractManHours'] =
          '${x.contractPersons} contract persons × 208 h × 12 months';
    }
    final guarded = x.lofPhysical + x.lofDigital + x.lofGeofence;
    if (guarded > 0) {
      values['lofChecksPlanned'] = guarded;
      basis['lofChecksPlanned'] = '$guarded guarded lines of fire × 1 check a month';
    }
    if (x.activeContracts > 0) {
      values['cfsaPlanned'] = (x.activeContracts / 3).ceil();
      basis['cfsaPlanned'] = '${x.activeContracts} active contracts ÷ 3 a month';
    }
    return SpiAutoResult(values, basis);
  }

  /// [x] with [a] applied — only to fields that are blank/zero or were
  /// calculated before (never over a typed value). Records autoKeys; a key
  /// whose source has gone (e.g. persons cleared) is cleared too.
  static SpiInput apply(SpiInput x, SpiAutoResult a) {
    final j = x.toJson();
    final keys = {...x.autoKeys};
    for (final k in [...keys]) {
      if (!a.values.containsKey(k)) {
        j[k] = 0;
        keys.remove(k);
      }
    }
    for (final e in a.values.entries) {
      final cur = j[e.key];
      final blank = cur == null || (cur is num && cur == 0);
      if (blank || keys.contains(e.key)) {
        j[e.key] = e.value;
        keys.add(e.key);
      }
    }
    j['autoKeys'] = keys.toList()..sort();
    return SpiInput.fromJson(j);
  }
}

// ═══════════════════════════════════════════════════════════════════════════
//  DASHBOARD
// ═══════════════════════════════════════════════════════════════════════════

class SpiDeptRow {
  final SpiResult result;
  final double? previous; // last month's SPI for the same plant + department
  const SpiDeptRow(this.result, this.previous);
  String get plant => result.input.plant;
  String get department => result.input.department;
  double get spi => result.spi;
  double? get change => previous == null ? null : spi - previous!;

  /// The leading parameter with the lowest achievement — "where to act".
  SpiLine? get weakest {
    SpiLine? w;
    for (final l in result.leading) {
      if (l.isNa) continue;
      if (w == null || (l.points / l.max) < (w.points / w.max)) w = l;
    }
    final g1 = result.g1;
    if (w == null || g1.points / g1.max < w.points / w.max) return g1;
    return w;
  }
}

class SpiPlantRow {
  final String plant;
  final double spi;
  final double? previous;
  final List<SpiDeptRow> departments; // best first
  final double manHours;
  final int fatalities;
  const SpiPlantRow(this.plant, this.spi, this.previous, this.departments,
      this.manHours, this.fatalities);
  double? get change => previous == null ? null : spi - previous!;
  SpiBand get band => SpiRules.band(spi);

  /// Methodology Section 9: plants are ranked within their group.
  String get group => SpiBoard.groupOf(plant);
}

class SpiBoard {
  final String month;
  final List<SpiPlantRow> plants; // best first
  final List<SpiDeptRow> departments; // all, best first
  final double? sailSpi;
  final Map<SpiBand, int> bands;
  const SpiBoard(this.month, this.plants, this.departments, this.sailSpi, this.bands);

  static const _integrated = ['BSP', 'DSP', 'RSP', 'BSL', 'ISP'];
  static const _special = ['ASP', 'SSP', 'VISL'];

  static String groupOf(String plant) {
    final p = plant.toUpperCase();
    bool has(String c) => RegExp('\\b$c\\b').hasMatch(p);
    if (_integrated.any(has)) return 'Integrated steel plants';
    if (_special.any(has)) return 'Special steel plants';
    return 'Other units';
  }

  /// Months with entries, newest first.
  static List<String> months(List<SpiInput> entries) =>
      entries.map((e) => e.month).where((m) => m.isNotEmpty).toSet().toList()
        ..sort((a, b) => b.compareTo(a));

  static String previousMonth(String month) {
    final m = RegExp(r'^(\d{4})-(\d{2})$').firstMatch(month);
    if (m == null) return '';
    var y = int.parse(m.group(1)!), mo = int.parse(m.group(2)!) - 1;
    if (mo == 0) {
      mo = 12;
      y--;
    }
    return '$y-${mo.toString().padLeft(2, '0')}';
  }

  static SpiBoard build(List<SpiInput> entries, String month) {
    final prevMonth = previousMonth(month);
    final prev = <String, double>{};
    final prevByPlant = <String, List<SpiResult>>{};
    for (final e in entries.where((e) => e.month == prevMonth)) {
      final r = SpiCalculator.department(e);
      prev['${e.plant}|${e.department}'] = r.spi;
      prevByPlant.putIfAbsent(e.plant, () => []).add(r);
    }
    final rows = [
      for (final e in entries.where((e) => e.month == month))
        SpiDeptRow(SpiCalculator.department(e), prev['${e.plant}|${e.department}']),
    ]..sort((a, b) => b.spi.compareTo(a.spi));

    final byPlant = <String, List<SpiDeptRow>>{};
    for (final r in rows) {
      byPlant.putIfAbsent(r.plant, () => []).add(r);
    }
    final plants = <SpiPlantRow>[];
    for (final e in byPlant.entries) {
      final results = e.value.map((r) => r.result).toList();
      final spi = SpiCalculator.plant(results);
      if (spi == null) continue;
      final pr = prevByPlant[e.key];
      plants.add(SpiPlantRow(
        e.key,
        spi,
        pr == null ? null : SpiCalculator.plant(pr),
        e.value,
        results.fold<double>(0, (s, r) => s + r.input.totalManHours),
        results.fold<int>(0, (s, r) => s + r.input.fatalities),
      ));
    }
    plants.sort((a, b) {
      final c = b.spi.compareTo(a.spi);
      return c != 0 ? c : a.fatalities.compareTo(b.fatalities); // ties: fewer fatalities
    });
    final mh = plants.fold<double>(0, (s, p) => s + p.manHours);
    final sail = mh <= 0
        ? null
        : plants.fold<double>(0, (s, p) => s + p.spi * p.manHours) / mh;
    final bands = {for (final b in SpiBand.values) b: 0};
    for (final r in rows) {
      bands[r.result.band] = bands[r.result.band]! + 1;
    }
    return SpiBoard(month, plants, rows, sail, bands);
  }

  /// SPI per month (oldest → newest) for one plant, or SAIL when [plant] is ''.
  static List<(String, double)> trend(List<SpiInput> entries, {String plant = '', int last = 12}) {
    final ms = months(entries).take(last).toList().reversed;
    final out = <(String, double)>[];
    for (final m in ms) {
      final b = build(entries, m);
      if (plant.isEmpty) {
        if (b.sailSpi != null) out.add((m, b.sailSpi!));
      } else {
        final p = b.plants.where((x) => x.plant == plant);
        if (p.isNotEmpty) out.add((m, p.first.spi));
      }
    }
    return out;
  }

  /// Achievement (0–1, or null = N/A) per parameter, for the heat-map.
  static Map<String, double?> profile(SpiResult r) => {
        'G1': r.g1.points / r.g1.max,
        'G2': r.g2.points / r.g2.max,
        for (final l in r.leading) l.id: l.isNa ? null : l.points / l.max,
      };

  static double clamp01(double v) => math.max(0, math.min(1, v));
}
