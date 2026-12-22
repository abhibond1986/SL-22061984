// Plain-VM tests for lib/services/spi_core.dart (SPI methodology v5).
//
// Run with:  dart run tools/spi_core_test.dart
//
// The anchor is the methodology note's own worked example (Section 8, A-COB,
// November 2026): G1 17.5, G2 6.0, leading 56.9, contract gap −3, SPI 77.3
// Yellow. If any constant or rule drifts from the note, this fails.

import '../lib/services/spi_core.dart';

int _pass = 0, _fail = 0;
void ok(bool c, String what) {
  if (c) {
    _pass++;
  } else {
    _fail++;
    print('FAIL: $what');
  }
}

bool near(double a, double b, [double tol = 0.05]) => (a - b).abs() <= tol;
String r1(double v) => v.toStringAsFixed(1);

void main() {
  // ── Worked example, Section 8 ──
  final r = SpiCalculator.department(SpiInput.aCobExample);
  final byId = {for (final l in r.leading) l.id: l};
  ok(near(r.wir, 4.64, 0.01), 'WIR 4.64 (got ${r.wir})');
  ok(r1(r.g1.points) == '17.5', 'G1 17.5 (got ${r.g1.points})');
  ok(r1(r.g2.points) == '6.0', 'G2 6.0');
  ok(r1(byId['L1']!.points) == '4.5', 'L1 4.5 (got ${byId['L1']!.points})');
  ok(r1(byId['L2']!.points) == '6.0', 'L2 6.0');
  ok(r1(byId['L3']!.points) == '7.6', 'L3 7.6 (got ${byId['L3']!.points})');
  ok(r1(byId['L4']!.points) == '7.2', 'L4 7.2 (got ${byId['L4']!.points})');
  for (final id in ['L5', 'L6']) {
    ok(r1(byId[id]!.points) == '6.0', '$id 6.0');
  }
  for (final id in ['L7', 'L8', 'L9']) {
    ok(r1(byId[id]!.points) == '5.0', '$id 5.0');
  }
  ok(r1(byId['L10']!.points) == '4.5', 'L10 4.5');
  ok(r1(r.leadingScore) == '56.9', 'leading 56.9 (got ${r.leadingScore})');
  ok(r.leadingScale == 1.0, 'all ten apply: no scaling');
  ok(r.contractGap && r.deductions == 3, 'contract gap −3');
  // The note prints contract WIR 6.61; its exact regular/contract split is not
  // stated ("70%"), so the 30:70 split used here gives 6.63.
  ok(near(r.wirContract, 6.61, 0.05), 'contract WIR ≈ 6.61 (got ${r.wirContract})');
  ok(r.wirRegular == 0, 'regular WIR 0');
  ok(r1(r.spi) == '77.3', 'SPI 77.3 (got ${r.spi})');
  ok(r.band == SpiBand.yellow, 'band Yellow');
  ok(!r.fatalityCapped, 'no fatality cap');

  // ── Bands ──
  ok(SpiRules.band(85) == SpiBand.green, '85 green');
  ok(SpiRules.band(84.9) == SpiBand.yellow, '84.9 yellow');
  ok(SpiRules.band(70) == SpiBand.yellow, '70 yellow');
  ok(SpiRules.band(69.9) == SpiBand.amber, '69.9 amber');
  ok(SpiRules.band(55) == SpiBand.amber, '55 amber');
  ok(SpiRules.band(54.9) == SpiBand.red, '54.9 red');

  // ── Fatality cap ──
  final perfect = SpiInput.aCobExample;
  final fatal = SpiCalculator.department(SpiInput.fromJson(
      {...perfect.toJson(), 'fatalContract': 1, 'reportableContract': 0, 'otherLtiContract': 0}));
  ok(fatal.spi <= 50, 'fatality caps SPI at 50 (got ${fatal.spi})');

  // ── N/A scaling (Tata normalisation) ──
  final na = SpiCalculator.department(SpiInput.fromJson(
      {...perfect.toJson(), 'auditPct': null, 'trainingPlanned': 0}));
  ok(na.leading.where((l) => l.isNa).length == 2, 'L9 and L10 N/A');
  ok(near(na.leadingScale, 60 / 50), 'scaled 60 ÷ 50');
  ok(na.leadingScore <= 60.0001, 'scaled leading never above 60');

  // ── L3 SED cap ──
  final sed = SpiCalculator.department(SpiInput.fromJson(
      {...perfect.toJson(), 'mamrHodPct': 95.6, 'mamrSedPct': 70}));
  ok(near(sed.leading.firstWhere((l) => l.id == 'L3').points, 8 * 0.80, 0.001),
      'HOD 95.6% capped at SED 70 + 10 = 80%');

  // ── L4 rules ──
  final unguarded = SpiCalculator.department(SpiInput.fromJson(
      {...perfect.toJson(), 'lofUnguardedHighRisk': true}));
  ok(r1(unguarded.leading.firstWhere((l) => l.id == 'L4').points) == '3.6',
      'unguarded High-risk line of fire halves L4');
  final emptyReg = SpiCalculator.department(SpiInput.fromJson({...perfect.toJson(),
      'lofPhysical': 0, 'lofDigital': 0, 'lofGeofence': 0, 'lofNone': 0}));
  ok(emptyReg.leading.firstWhere((l) => l.id == 'L4').points == 0 &&
      !emptyReg.leading.firstWhere((l) => l.id == 'L4').isNa,
      'empty register scores 0 (not N/A) outside Category D');
  final office = SpiCalculator.department(SpiInput.fromJson({...perfect.toJson(),
      'risk': 'D', 'lofPhysical': 0, 'lofDigital': 0, 'lofGeofence': 0, 'lofNone': 0}));
  ok(office.leading.firstWhere((l) => l.id == 'L4').isNa, 'Category D, no lines: N/A');

  // ── G2 floor ──
  final events = SpiCalculator.department(
      SpiInput.fromJson({...perfect.toJson(), 'majorEvents': 3}));
  ok(events.g2.points == 0, 'G2 never below 0');

  // ── Deductions ──
  final late = SpiCalculator.department(SpiInput.fromJson(
      {...perfect.toJson(), 'dataLate': true, 'concealedInjuries': 1}));
  ok(near(late.deductions, 3 + 5 + 10, 0.0001), 'late −5, concealed −10, gap −3');

  // ── L6 N/A without contract workers; contract-gap needs both exposures ──
  final noCon = SpiCalculator.department(SpiInput.fromJson({...perfect.toJson(),
      'contractPersons': 0, 'contractManHours': 0,
      'reportableContract': 0, 'otherLtiContract': 0}));
  ok(noCon.leading.firstWhere((l) => l.id == 'L6').isNa, 'L6 N/A with no contract workers');
  ok(!noCon.contractGap, 'no contract gap without contract exposure');

  // ── Round-trip ──
  final rt = SpiInput.fromJson(perfect.toJson());
  ok(r1(SpiCalculator.department(rt).spi) == '77.3', 'toJson/fromJson round-trip');

  // ── Plant SPI and trend ──
  final p = SpiCalculator.plant([r, office]);
  ok(p != null && p > 0, 'plant SPI computed');
  final pf = SpiCalculator.plant([fatal]);
  ok(pf != null && near(pf, fatal.spi - 5, 0.0001), 'plant −5 per fatality');
  ok(SpiCalculator.trend([70, 70, 70, 74, 74, 74]) == 4, 'trend +4');
  ok(SpiCalculator.trendLabel(4) == 'Improving', 'Improving ≥ +3');
  ok(SpiCalculator.trendLabel(-3) == 'Deteriorating', 'Deteriorating ≤ −3');
  ok(SpiCalculator.trendLabel(1) == 'Stable', 'Stable otherwise');
  ok(SpiCalculator.trend([1, 2, 3]) == null, 'trend needs 6 months');

  print('spi_core: $_pass passed, $_fail failed');
  if (_fail > 0) throw StateError('$_fail failures');
}
