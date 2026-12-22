// lib/services/spi_core.dart
//
// SAIL SAFETY PERFORMANCE INDEX — METHODOLOGY v5 (December 2026).
// ★ Added 2026-12-22 as an ADMIN-ONLY TESTING feature (Admin → SPI v5).
//
// Source: "SAIL_SPI_Methodology_v5_Dec2026.docx" (SSO methodology note). Every
// constant below is traceable to a section of that note; the section is named
// beside it. Pure Dart, no Flutter, so it runs on the plain VM
// (tools/spi_core_test.dart reproduces the note's worked example exactly).
//
//   Department SPI = Lagging (40) + Leading (60) − Deductions,
//   capped at 50 if the department had a fatality in the last 12 months.
//
//   Lagging  G1 Injury score 30 · G2 Serious events 10
//   Leading  L1 Near-miss 6 · L2 Actions 6 · L3 MAMR 8 · L4 Line of Fire 8 ·
//            L5 PTW/LOTO 6 · L6 Contractor 6 · L7 Leadership 5 · L8 PPE&ZTR 5 ·
//            L9 Training 5 · L10 Audit 5
//   Each leading parameter: points = max × achievement (never above max).
//   N/A parameters are left out and the rest are scaled up to 60.
//
// Choices the note leaves open are marked ASSUMPTION here and surfaced in the
// result's `notes`, so the screen never presents a guess as the method.

import 'dart:math' as math;

/// Risk category of a department (Section 3, "Hazard level").
enum SpiRisk { a, b, c, d }

extension SpiRiskLabel on SpiRisk {
  String get code => const ['A', 'B', 'C', 'D'][index];
  String get label =>
      const ['A — very high', 'B — high', 'C — medium', 'D — low'][index];
}

/// Colour band (Section 1, "Bands").
enum SpiBand { green, yellow, amber, red }

extension SpiBandLabel on SpiBand {
  String get label => const ['Green', 'Yellow', 'Amber', 'Red'][index];
}

class SpiRules {
  const SpiRules._();

  // ── Section 1: weights ────────────────────────────────────────────────
  static const double g1Max = 30, g2Max = 10;
  static const Map<String, double> leadingMax = {
    'L1': 6, 'L2': 6, 'L3': 8, 'L4': 8, 'L5': 6,
    'L6': 6, 'L7': 5, 'L8': 5, 'L9': 5, 'L10': 5,
  };
  static const double leadingTotal = 60;

  static const Map<String, String> names = {
    'G1': 'Injury score',
    'G2': 'Serious events',
    'L1': 'Near-miss & hazard reporting',
    'L2': 'Actions closed on time',
    'L3': 'MAMR effectiveness',
    'L4': 'Line of Fire control',
    'L5': 'PTW / LOTO field compliance',
    'L6': 'Contractor safety (CSM)',
    'L7': 'Leadership',
    'L8': 'PPE & ZTR',
    'L9': 'Training',
    'L10': 'Independent audit score',
  };

  // ── Section 3: G1 weights and illustrative ceilings ──────────────────
  static const double wFatal = 10, wReportable = 5, wOtherLti = 2;

  /// Illustrative ceilings (2 × pooled 3-year category WIR). The note says
  /// they are recomputed yearly from the Baseline sheet, so they are inputs
  /// to [SpiCalculator.department], not hard-wired.
  static const Map<SpiRisk, double> defaultCeilings = {
    SpiRisk.a: 11.1, SpiRisk.b: 8, SpiRisk.c: 5.3, SpiRisk.d: 2,
  };

  // ── Section 3: G2 ────────────────────────────────────────────────────
  static const double majorEventPenalty = 5, minorEventPenalty = 2;

  // ── Section 7: L1 target ─────────────────────────────────────────────
  static const double nearMissTargetPer100 = 3;

  // ── Section 6: L3 SED cap ────────────────────────────────────────────
  static const double mamrSedCapMargin = 10;

  // ── Section 5: L4 barrier factors (ASSUMPTION in the note) ───────────
  static const double fPhysical = 1.0, fDigital = 0.8, fGeofence = 0.6;

  // ── Section 1 / 4: deductions ────────────────────────────────────────
  static const double concealedPenalty = 10, lateDataPenalty = 5;
  static const double contractGapPenalty = 3;
  static const double contractGapMinManHours = 250000; // W3
  static const double smallExposureManHours = 200000;  // W6

  // ── Section 1: fatality cap, bands, trend ────────────────────────────
  static const double fatalityCap = 50;
  static const double plantFatalityDeduction = 5, plantFatalityMax = 20;
  static const double trendThreshold = 3;

  static SpiBand band(double spi) => spi >= 85
      ? SpiBand.green
      : spi >= 70
          ? SpiBand.yellow
          : spi >= 55
              ? SpiBand.amber
              : SpiBand.red;
}

/// One department, one month. Field names follow the note's wording; every
/// count is "last 12 months" where the note says so (injuries, events,
/// man-hours) and "this month" otherwise.
class SpiInput {
  final String plant;
  final String department;
  final String month; // yyyy-MM
  final SpiRisk risk;

  // Exposure, last 12 months (W1).
  final double regularManHours;
  final double contractManHours;

  // People this month (L1, L6, W4).
  final int regularPersons;
  final int contractPersons;

  // G1 — injuries, last 12 months, split regular / contract (W1, W2).
  final int fatalRegular, fatalContract;
  final int reportableRegular, reportableContract;
  final int otherLtiRegular, otherLtiContract;

  // G2 — events, last 12 months.
  final int majorEvents, minorEvents;

  // L1
  final int verifiedReports;
  // L2
  final int actionsClosedOnTime, actionsDue;
  // L3 — department average of owners' criteria 4–10 %, HOD-rated; SED check.
  final double? mamrHodPct;
  final double? mamrSedPct;
  // L4 — Line of Fire register and monitoring.
  final int lofPhysical, lofDigital, lofGeofence, lofNone;
  final int lofChecksEffective, lofChecksPlanned;
  final bool lofUnguardedHighRisk;
  // L5
  final int ptwCompliant, ptwAudited;
  // L6 — activeContracts only feeds the auto CFSA plan (÷ 3 a month).
  final int activeContracts;
  final int cfsaDone, cfsaPlanned, gatePassed, gateChecked;
  // L7
  final int dicLiquidated, dicDue, walksDone, walksPlanned;
  // L8
  final int ppeCompliant, ppeObserved, ztrActioned, ztrFound;
  // L9 (man-days, regular + contract)
  final double trainingDelivered, trainingPlanned;
  // L10 — latest SED/SSO/NSC audit %, null = never audited.
  final double? auditPct;

  // Deductions
  final int concealedInjuries;
  final bool dataLate;

  /// ★ 2026-12-22: fields filled automatically from Safety Lens data (see
  /// spi_analytics.dart → SpiAuto). Only these are refreshed in the
  /// background; anything the user typed is never overwritten.
  final List<String> autoKeys;

  const SpiInput({
    this.plant = '',
    this.department = '',
    this.month = '',
    this.risk = SpiRisk.b,
    this.regularManHours = 0,
    this.contractManHours = 0,
    this.regularPersons = 0,
    this.contractPersons = 0,
    this.fatalRegular = 0,
    this.fatalContract = 0,
    this.reportableRegular = 0,
    this.reportableContract = 0,
    this.otherLtiRegular = 0,
    this.otherLtiContract = 0,
    this.majorEvents = 0,
    this.minorEvents = 0,
    this.verifiedReports = 0,
    this.actionsClosedOnTime = 0,
    this.actionsDue = 0,
    this.mamrHodPct,
    this.mamrSedPct,
    this.lofPhysical = 0,
    this.lofDigital = 0,
    this.lofGeofence = 0,
    this.lofNone = 0,
    this.lofChecksEffective = 0,
    this.lofChecksPlanned = 0,
    this.lofUnguardedHighRisk = false,
    this.ptwCompliant = 0,
    this.ptwAudited = 0,
    this.activeContracts = 0,
    this.cfsaDone = 0,
    this.cfsaPlanned = 0,
    this.gatePassed = 0,
    this.gateChecked = 0,
    this.dicLiquidated = 0,
    this.dicDue = 0,
    this.walksDone = 0,
    this.walksPlanned = 0,
    this.ppeCompliant = 0,
    this.ppeObserved = 0,
    this.ztrActioned = 0,
    this.ztrFound = 0,
    this.trainingDelivered = 0,
    this.trainingPlanned = 0,
    this.auditPct,
    this.concealedInjuries = 0,
    this.dataLate = false,
    this.autoKeys = const [],
  });

  double get totalManHours => regularManHours + contractManHours;
  int get persons => regularPersons + contractPersons;
  int get fatalities => fatalRegular + fatalContract;

  /// The note's worked example (Section 8): A-COB, Plant A, November 2026,
  /// Category A. Regular/contract split of man-hours is 30 : 70 of 75,42,568
  /// ("70% … were contract"); every injury was to a contract worker.
  static const SpiInput aCobExample = SpiInput(
    plant: 'Plant A',
    department: 'A-COB (Coke ovens)',
    month: '2026-11',
    risk: SpiRisk.a,
    regularManHours: 2262770,
    contractManHours: 5279798,
    regularPersons: 905,
    contractPersons: 2066,
    reportableContract: 5,
    otherLtiContract: 5,
    minorEvents: 2,
    verifiedReports: 67,
    actionsClosedOnTime: 38,
    actionsDue: 38,
    mamrHodPct: 95.6,
    lofPhysical: 22,
    lofDigital: 4,
    lofGeofence: 3,
    lofNone: 1,
    lofChecksEffective: 29,
    lofChecksPlanned: 29,
    ptwCompliant: 11,
    ptwAudited: 11,
    cfsaDone: 13,
    cfsaPlanned: 13,
    gatePassed: 40,
    gateChecked: 40,
    dicLiquidated: 14,
    dicDue: 14,
    walksDone: 8,
    walksPlanned: 8,
    ppeCompliant: 40,
    ppeObserved: 40,
    ztrActioned: 4,
    ztrFound: 4,
    trainingDelivered: 279,
    trainingPlanned: 279,
    auditPct: 90,
  );

  Map<String, dynamic> toJson() => {
        'plant': plant, 'department': department, 'month': month,
        'risk': risk.code,
        'regularManHours': regularManHours, 'contractManHours': contractManHours,
        'regularPersons': regularPersons, 'contractPersons': contractPersons,
        'fatalRegular': fatalRegular, 'fatalContract': fatalContract,
        'reportableRegular': reportableRegular,
        'reportableContract': reportableContract,
        'otherLtiRegular': otherLtiRegular, 'otherLtiContract': otherLtiContract,
        'majorEvents': majorEvents, 'minorEvents': minorEvents,
        'verifiedReports': verifiedReports,
        'actionsClosedOnTime': actionsClosedOnTime, 'actionsDue': actionsDue,
        'mamrHodPct': mamrHodPct, 'mamrSedPct': mamrSedPct,
        'lofPhysical': lofPhysical, 'lofDigital': lofDigital,
        'lofGeofence': lofGeofence, 'lofNone': lofNone,
        'lofChecksEffective': lofChecksEffective,
        'lofChecksPlanned': lofChecksPlanned,
        'lofUnguardedHighRisk': lofUnguardedHighRisk,
        'ptwCompliant': ptwCompliant, 'ptwAudited': ptwAudited,
        'activeContracts': activeContracts,
        'cfsaDone': cfsaDone, 'cfsaPlanned': cfsaPlanned,
        'gatePassed': gatePassed, 'gateChecked': gateChecked,
        'dicLiquidated': dicLiquidated, 'dicDue': dicDue,
        'walksDone': walksDone, 'walksPlanned': walksPlanned,
        'ppeCompliant': ppeCompliant, 'ppeObserved': ppeObserved,
        'ztrActioned': ztrActioned, 'ztrFound': ztrFound,
        'trainingDelivered': trainingDelivered,
        'trainingPlanned': trainingPlanned,
        'auditPct': auditPct,
        'concealedInjuries': concealedInjuries, 'dataLate': dataLate,
        if (autoKeys.isNotEmpty) 'autoKeys': autoKeys,
      };

  static SpiInput fromJson(Map m) {
    int i(String k) => (m[k] is num) ? (m[k] as num).round() : int.tryParse('${m[k]}') ?? 0;
    double d(String k) => (m[k] is num) ? (m[k] as num).toDouble() : double.tryParse('${m[k]}') ?? 0;
    double? n(String k) => m[k] == null ? null : (m[k] is num ? (m[k] as num).toDouble() : double.tryParse('${m[k]}'));
    final r = '${m['risk'] ?? 'B'}'.toUpperCase();
    return SpiInput(
      plant: '${m['plant'] ?? ''}', department: '${m['department'] ?? ''}',
      month: '${m['month'] ?? ''}',
      risk: SpiRisk.values.firstWhere((x) => x.code == r, orElse: () => SpiRisk.b),
      regularManHours: d('regularManHours'), contractManHours: d('contractManHours'),
      regularPersons: i('regularPersons'), contractPersons: i('contractPersons'),
      fatalRegular: i('fatalRegular'), fatalContract: i('fatalContract'),
      reportableRegular: i('reportableRegular'), reportableContract: i('reportableContract'),
      otherLtiRegular: i('otherLtiRegular'), otherLtiContract: i('otherLtiContract'),
      majorEvents: i('majorEvents'), minorEvents: i('minorEvents'),
      verifiedReports: i('verifiedReports'),
      actionsClosedOnTime: i('actionsClosedOnTime'), actionsDue: i('actionsDue'),
      mamrHodPct: n('mamrHodPct'), mamrSedPct: n('mamrSedPct'),
      lofPhysical: i('lofPhysical'), lofDigital: i('lofDigital'),
      lofGeofence: i('lofGeofence'), lofNone: i('lofNone'),
      lofChecksEffective: i('lofChecksEffective'), lofChecksPlanned: i('lofChecksPlanned'),
      lofUnguardedHighRisk: m['lofUnguardedHighRisk'] == true,
      ptwCompliant: i('ptwCompliant'), ptwAudited: i('ptwAudited'),
      activeContracts: i('activeContracts'),
      cfsaDone: i('cfsaDone'), cfsaPlanned: i('cfsaPlanned'),
      gatePassed: i('gatePassed'), gateChecked: i('gateChecked'),
      dicLiquidated: i('dicLiquidated'), dicDue: i('dicDue'),
      walksDone: i('walksDone'), walksPlanned: i('walksPlanned'),
      ppeCompliant: i('ppeCompliant'), ppeObserved: i('ppeObserved'),
      ztrActioned: i('ztrActioned'), ztrFound: i('ztrFound'),
      trainingDelivered: d('trainingDelivered'), trainingPlanned: d('trainingPlanned'),
      auditPct: n('auditPct'),
      concealedInjuries: i('concealedInjuries'), dataLate: m['dataLate'] == true,
      autoKeys: ((m['autoKeys'] as List?) ?? const []).map((e) => '$e').toList(),
    );
  }
}

/// One parameter's line on the scorecard.
class SpiLine {
  final String id;
  final double max;

  /// null = N/A this month (left out, others scaled up to 60).
  final double? achievement;

  /// Points before the N/A scaling (max × achievement).
  final double points;
  final String working;
  const SpiLine(this.id, this.max, this.achievement, this.points, this.working);

  bool get isNa => achievement == null;
  String get name => SpiRules.names[id] ?? id;
}

class SpiResult {
  final SpiInput input;
  final double ceiling;
  final double wir, wirRegular, wirContract;
  final SpiLine g1, g2;
  final List<SpiLine> leading;

  /// Σ points of applicable leading parameters, scaled to 60.
  final double leadingScore;
  final double leadingScale;
  final double deductions;
  final bool contractGap;
  final double uncapped;
  final bool fatalityCapped;
  final double spi;
  final List<String> notes;

  const SpiResult({
    required this.input,
    required this.ceiling,
    required this.wir,
    required this.wirRegular,
    required this.wirContract,
    required this.g1,
    required this.g2,
    required this.leading,
    required this.leadingScore,
    required this.leadingScale,
    required this.deductions,
    required this.contractGap,
    required this.uncapped,
    required this.fatalityCapped,
    required this.spi,
    required this.notes,
  });

  double get lagging => g1.points + g2.points;
  SpiBand get band => SpiRules.band(spi);
}

class SpiCalculator {
  const SpiCalculator._();

  static double _wir(double weighted, double mh) =>
      mh <= 0 ? 0 : weighted * 1e6 / mh;

  static double _ratio(num a, num b) => b <= 0 ? 0 : math.min(1, a / b);

  /// ½ + ½ of two ratios. A half whose denominator is zero is left out and
  /// the other half counts fully; both missing → null.
  /// ASSUMPTION — the note does not say what a half with nothing due means.
  static double? _halves(num a1, num b1, num a2, num b2) {
    final h1 = b1 > 0, h2 = b2 > 0;
    if (!h1 && !h2) return null;
    if (h1 && h2) return 0.5 * _ratio(a1, b1) + 0.5 * _ratio(a2, b2);
    return h1 ? _ratio(a1, b1) : _ratio(a2, b2);
  }

  static String _f(num v, [int dp = 1]) => v.toStringAsFixed(dp);

  static SpiResult department(SpiInput x,
      {Map<SpiRisk, double> ceilings = SpiRules.defaultCeilings}) {
    final notes = <String>[];
    final ceiling = ceilings[x.risk] ?? SpiRules.defaultCeilings[x.risk]!;

    // ── G1 ── (W1: regular + contract in numerator and denominator)
    double weighted(int f, int r, int o) =>
        SpiRules.wFatal * f + SpiRules.wReportable * r + SpiRules.wOtherLti * o;
    final wReg = weighted(x.fatalRegular, x.reportableRegular, x.otherLtiRegular);
    final wCon = weighted(x.fatalContract, x.reportableContract, x.otherLtiContract);
    final wir = _wir(wReg + wCon, x.totalManHours);
    final wirReg = _wir(wReg, x.regularManHours);
    final wirCon = _wir(wCon, x.contractManHours);
    double g1Pts;
    String g1Work;
    if (x.totalManHours <= 0) {
      g1Pts = 0;
      g1Work = 'No man-hours entered — G1 cannot be computed';
      notes.add('Enter 12-month man-hours (regular + contract); G1 scored 0.');
    } else {
      g1Pts = math.max(0, SpiRules.g1Max * (1 - wir / ceiling));
      g1Work = 'Weighted ${_f(wReg + wCon, 0)} × 10⁶ ÷ '
          '${_f(x.totalManHours, 0)} MH = WIR ${_f(wir, 2)}; '
          '30 × (1 − ${_f(wir, 2)} ÷ ${_f(ceiling, 1)})';
    }
    if (x.totalManHours > 0 &&
        x.totalManHours < SpiRules.smallExposureManHours) {
      notes.add('Under 0.2 million man-hours: the note (W6) merges such '
          'departments with a neighbour — rates are unreliable here.');
    }
    final g1 = SpiLine('G1', SpiRules.g1Max,
        x.totalManHours <= 0 ? 0 : g1Pts / SpiRules.g1Max, g1Pts, g1Work);

    // ── G2 ──
    final g2Pts = math.max(
        0.0,
        SpiRules.g2Max -
            SpiRules.majorEventPenalty * x.majorEvents -
            SpiRules.minorEventPenalty * x.minorEvents);
    final g2 = SpiLine('G2', SpiRules.g2Max, g2Pts / SpiRules.g2Max, g2Pts,
        '10 − 5 × ${x.majorEvents} major − 2 × ${x.minorEvents} minor');

    // ── Leading ──
    final lines = <SpiLine>[];
    void add(String id, double? a, String work) {
      final max = SpiRules.leadingMax[id]!;
      final clamped = a == null ? null : a.clamp(0.0, 1.0).toDouble();
      lines.add(SpiLine(id, max, clamped, clamped == null ? 0 : max * clamped, work));
    }

    // L1 — never N/A.
    if (x.persons <= 0) {
      add('L1', 0, 'No persons entered');
      notes.add('L1 needs the number of persons (regular + contract).');
    } else {
      final per100 = x.verifiedReports / x.persons * 100;
      add('L1', math.min(1, per100 / SpiRules.nearMissTargetPer100),
          '${x.verifiedReports} ÷ ${x.persons} × 100 = ${_f(per100, 2)} per 100 vs target 3');
    }
    // L2
    add('L2', x.actionsDue > 0 ? x.actionsClosedOnTime / x.actionsDue : null,
        x.actionsDue > 0 ? '${x.actionsClosedOnTime} ÷ ${x.actionsDue}' : 'No actions due — N/A');
    // L3
    if (x.mamrHodPct == null) {
      add('L3', null, 'No MAMR owners rated — N/A');
    } else {
      var pct = x.mamrHodPct!;
      var work = 'HOD average ${_f(pct)}%';
      if (x.mamrSedPct != null &&
          pct > x.mamrSedPct! + SpiRules.mamrSedCapMargin) {
        pct = x.mamrSedPct! + SpiRules.mamrSedCapMargin;
        work += ' capped at SED ${_f(x.mamrSedPct!)}% + 10 = ${_f(pct)}%';
      } else if (x.mamrSedPct == null) {
        work += ' (no SED check this month)';
      }
      add('L3', pct / 100, work);
    }
    // L4
    final lofTotal = x.lofPhysical + x.lofDigital + x.lofGeofence + x.lofNone;
    if (lofTotal == 0) {
      if (x.risk == SpiRisk.d) {
        add('L4', null, 'Category D with no lines of fire — N/A');
      } else {
        add('L4', 0, 'Empty Line of Fire register — scores 0 until created');
      }
    } else {
      final coverage = (SpiRules.fPhysical * x.lofPhysical +
              SpiRules.fDigital * x.lofDigital +
              SpiRules.fGeofence * x.lofGeofence) /
          lofTotal;
      final monitoring = x.lofChecksPlanned > 0
          ? _ratio(x.lofChecksEffective, x.lofChecksPlanned)
          : 0.0;
      var a = coverage * monitoring;
      var work = 'coverage ${_f(coverage * 100, 0)}% × monitoring '
          '${_f(monitoring * 100, 0)}%';
      if (x.lofUnguardedHighRisk) {
        a *= 0.5;
        work += ' × 0.5 (unguarded High-risk line of fire)';
      }
      add('L4', a, work);
    }
    // L5
    add('L5', x.ptwAudited > 0 ? x.ptwCompliant / x.ptwAudited : null,
        x.ptwAudited > 0 ? '${x.ptwCompliant} ÷ ${x.ptwAudited} jobs' : 'No field audit — N/A');
    // L6
    if (x.contractPersons <= 0 && x.contractManHours <= 0) {
      add('L6', null, 'No contract workers — N/A');
    } else {
      final a = _halves(x.cfsaDone, x.cfsaPlanned, x.gatePassed, x.gateChecked);
      add('L6', a ?? 0,
          'CFSA ${x.cfsaDone} ÷ ${x.cfsaPlanned}; gate ${x.gatePassed} ÷ ${x.gateChecked}');
    }
    // L7 — never N/A.
    add('L7', _halves(x.dicLiquidated, x.dicDue, x.walksDone, x.walksPlanned) ?? 0,
        'DIC ${x.dicLiquidated} ÷ ${x.dicDue}; walks ${x.walksDone} ÷ ${x.walksPlanned}');
    // L8
    final l8 = _halves(x.ppeCompliant, x.ppeObserved, x.ztrActioned, x.ztrFound);
    add('L8', l8,
        l8 == null ? 'No survey and no violation — N/A'
            : 'PPE ${x.ppeCompliant} ÷ ${x.ppeObserved}; ZTR ${x.ztrActioned} ÷ ${x.ztrFound}');
    // L9
    add('L9', x.trainingPlanned > 0 ? x.trainingDelivered / x.trainingPlanned : null,
        x.trainingPlanned > 0
            ? '${_f(x.trainingDelivered, 0)} ÷ ${_f(x.trainingPlanned, 0)} man-days'
            : 'No training planned — N/A');
    // L10
    add('L10', x.auditPct == null ? null : x.auditPct! / 100,
        x.auditPct == null ? 'Never audited — N/A' : '${_f(x.auditPct!, 0)}% × 5');

    final applicable = lines.where((l) => !l.isNa);
    final maxApplicable = applicable.fold<double>(0, (s, l) => s + l.max);
    final raw = applicable.fold<double>(0, (s, l) => s + l.points);
    final scale = maxApplicable <= 0 ? 0.0 : SpiRules.leadingTotal / maxApplicable;
    final leadingScore = raw * scale;
    if (maxApplicable <= 0) notes.add('Every leading parameter is N/A.');

    // ── Deductions ── (Section 1; W3 contract gap)
    var ded = 0.0;
    ded += SpiRules.concealedPenalty * x.concealedInjuries;
    if (x.dataLate) ded += SpiRules.lateDataPenalty;
    final gap = x.regularManHours >= SpiRules.contractGapMinManHours &&
        x.contractManHours >= SpiRules.contractGapMinManHours &&
        wirCon > 2 * wirReg &&
        wirCon > ceiling / 4;
    if (gap) ded += SpiRules.contractGapPenalty;

    final uncapped =
        (g1.points + g2.points + leadingScore - ded).clamp(0.0, 100.0).toDouble();
    final capped = x.fatalities > 0 && uncapped > SpiRules.fatalityCap;
    final spi = capped ? SpiRules.fatalityCap : uncapped;
    if (x.fatalities > 0) {
      notes.add('Fatality in the last 12 months: SPI cannot exceed 50.');
    }

    return SpiResult(
      input: x,
      ceiling: ceiling,
      wir: wir,
      wirRegular: wirReg,
      wirContract: wirCon,
      g1: g1,
      g2: g2,
      leading: lines,
      leadingScore: leadingScore,
      leadingScale: scale,
      deductions: ded,
      contractGap: gap,
      uncapped: uncapped,
      fatalityCapped: capped,
      spi: spi,
      notes: notes,
    );
  }

  /// Section 9: man-hour-weighted average of department SPIs, minus 5 per
  /// plant fatality in the last 12 months (at most 20). null if no exposure.
  static double? plant(List<SpiResult> departments) {
    final mh = departments.fold<double>(0, (s, r) => s + r.input.totalManHours);
    if (mh <= 0) return null;
    final weighted = departments.fold<double>(
        0, (s, r) => s + r.spi * r.input.totalManHours);
    final fatal = departments.fold<int>(0, (s, r) => s + r.input.fatalities);
    final ded = math.min(SpiRules.plantFatalityMax,
        SpiRules.plantFatalityDeduction * fatal);
    return math.max(0, weighted / mh - ded);
  }

  /// Section 1 "Trend": average of the last 3 months minus the 3 before.
  /// [monthly] oldest → newest. Returns null with fewer than 6 values.
  static double? trend(List<double> monthly) {
    if (monthly.length < 6) return null;
    final n = monthly.length;
    double avg(Iterable<double> v) => v.reduce((a, b) => a + b) / v.length;
    return avg(monthly.sublist(n - 3)) - avg(monthly.sublist(n - 6, n - 3));
  }

  static String trendLabel(double? t) => t == null
      ? 'Not enough months'
      : t >= SpiRules.trendThreshold
          ? 'Improving'
          : t <= -SpiRules.trendThreshold
              ? 'Deteriorating'
              : 'Stable';
}
