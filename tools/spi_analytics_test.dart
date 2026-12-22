// Plain-VM tests for lib/services/spi_analytics.dart (SPI v5 field check,
// auto-calculation, dashboard). Run:  dart run tools/spi_analytics_test.dart
import '../lib/services/spi_analytics.dart';

int _pass = 0, _fail = 0;
void ok(bool c, String what) {
  if (c) { _pass++; } else { _fail++; print('FAIL: $what'); }
}

SpiInput mod(Map<String, dynamic> m) =>
    SpiInput.fromJson({...SpiInput.aCobExample.toJson(), ...m});
bool has(List<SpiIssue> l, String field, {bool error = true}) =>
    l.any((i) => i.field == field && i.isError == error);

void main() {
  final now = DateTime(2026, 12, 22);
  // ── The worked example is clean ──
  final clean = SpiValidator.check(SpiInput.aCobExample, now: now);
  ok(clean.where((i) => i.isError).isEmpty, 'worked example has no errors: $clean');

  // ── Errors ──
  ok(has(SpiValidator.check(mod({'plant': ''}), now: now), 'plant'), 'plant required');
  ok(has(SpiValidator.check(mod({'month': '2026-13'}), now: now), 'month'), 'bad month');
  ok(has(SpiValidator.check(mod({'month': '2027-01'}), now: now), 'month'), 'future month');
  ok(has(SpiValidator.check(mod({'actionsClosedOnTime': 40, 'actionsDue': 38}), now: now),
      'actionsClosedOnTime'), 'closed > due');
  ok(has(SpiValidator.check(mod({'ppeCompliant': 41}), now: now), 'ppeCompliant'), 'compliant > observed');
  ok(has(SpiValidator.check(mod({'auditPct': 120}), now: now), 'auditPct'), 'audit % > 100');
  ok(has(SpiValidator.check(mod({'lofUnguardedHighRisk': true, 'lofNone': 0}), now: now), 'lofNone'),
      'unguarded high-risk must be in "no barrier"');
  ok(has(SpiValidator.check(mod({'regularManHours': 0, 'contractManHours': 0}), now: now),
      'regularManHours'), 'man-hours required');
  ok(has(SpiValidator.check(mod({'contractManHours': 0}), now: now), 'contractManHours'),
      'contract persons without man-hours');
  ok(has(SpiValidator.check(mod({'concealedInjuries': 20}), now: now), 'concealedInjuries'),
      'concealed injury must be counted');
  ok(has(SpiValidator.check(mod({'minorEvents': -1}), now: now), 'minorEvents'), 'negative rejected');
  ok(has(SpiValidator.check(mod({'mamrHodPct': null, 'mamrSedPct': 80}), now: now), 'mamrHodPct'),
      'SED without HOD');

  // ── Warnings ──
  ok(has(SpiValidator.check(mod({'regularManHours': 100000}), now: now), 'regularManHours', error: false),
      'implausible hours per person');
  ok(has(SpiValidator.check(mod({'mamrHodPct': 30}), now: now), 'mamrHodPct', error: false),
      'MAMR below 40 % warned');
  ok(has(SpiValidator.check(mod({'walksDone': 10}), now: now), 'walksDone', error: false),
      'done beyond plan warned');
  ok(has(SpiValidator.check(mod({'plant': 'Plant Z'}), plants: ['BSP — Bhilai Steel Plant'], now: now),
      'plant', error: false), 'plant not in master warned');
  ok(has(SpiValidator.check(mod({'lofChecksPlanned': 5}), now: now), 'lofChecksPlanned', error: false),
      'fewer checks than guarded lines warned');

  // ── Auto-calculation from the user's own entries ──
  final blank = SpiInput(plant: 'BSL', department: 'Coke Ovens', month: '2026-11',
      regularPersons: 100, contractPersons: 50, lofPhysical: 10, lofDigital: 2,
      activeContracts: 10);
  final a = SpiAuto.derive(blank);
  ok(a.values['regularManHours'] == 100 * 208 * 12, 'regular man-hours = persons × 208 × 12');
  ok(a.values['contractManHours'] == 50 * 208 * 12, 'contract man-hours');
  ok(a.values['lofChecksPlanned'] == 12, 'LOF checks = guarded lines');
  ok(a.values['cfsaPlanned'] == 4, 'CFSA plan = ceil(10 / 3)');
  final applied = SpiAuto.apply(blank, a);
  ok(applied.regularManHours == 249600 && applied.autoKeys.contains('regularManHours'),
      'applied to blank field and marked auto');
  final typed = SpiAuto.apply(
      SpiInput.fromJson({...blank.toJson(), 'regularManHours': 230000}), a);
  ok(typed.regularManHours == 230000 && !typed.autoKeys.contains('regularManHours'),
      'typed value never overwritten');
  final more = SpiAuto.apply(
      SpiInput.fromJson({...applied.toJson(), 'regularPersons': 120}),
      SpiAuto.derive(SpiInput.fromJson({...applied.toJson(), 'regularPersons': 120})));
  ok(more.regularManHours == 120 * 208 * 12, 'auto value follows the persons it came from');
  final cleared = SpiInput.fromJson({...applied.toJson(), 'regularPersons': 0});
  final gone = SpiAuto.apply(cleared, SpiAuto.derive(cleared));
  ok(gone.regularManHours == 0 && !gone.autoKeys.contains('regularManHours'),
      'auto value cleared when its source is cleared');
  ok(SpiInput.fromJson(applied.toJson()).autoKeys.contains('lofChecksPlanned'),
      'autoKeys survive toJson/fromJson');

  // ── Dashboard ──
  SpiInput d(String plant, String dept, String month, {int rep = 5, int fatal = 0, double audit = 90}) =>
      mod({'plant': plant, 'department': dept, 'month': month,
           'reportableContract': rep, 'fatalContract': fatal, 'auditPct': audit});
  final entries = [
    d('BSP — Bhilai Steel Plant', 'SMS-2', '2026-11', rep: 1),
    d('BSP — Bhilai Steel Plant', 'Coke Ovens', '2026-11', rep: 5),
    d('ASP — Alloy Steels Plant', 'SMS', '2026-11', rep: 0),
    d('RSP — Rourkela Steel Plant', 'Blast Furnace', '2026-11', fatal: 1),
    d('BSP — Bhilai Steel Plant', 'SMS-2', '2026-10', rep: 4),
  ];
  final b = SpiBoard.build(entries, '2026-11');
  ok(b.plants.length == 3 && b.departments.length == 4, 'plants and departments counted');
  ok(b.plants.first.spi >= b.plants.last.spi, 'plants ranked best first');
  ok(b.departments.first.spi >= b.departments.last.spi, 'departments ranked best first');
  final rsp = b.plants.firstWhere((p) => p.plant.startsWith('RSP'));
  ok(rsp.departments.first.spi <= 50 && rsp.fatalities == 1, 'fatality: dept capped at 50');
  ok(rsp.spi <= rsp.departments.first.spi - 5 + 0.001, 'fatality: plant −5');
  final sms = b.departments.firstWhere((r) => r.department == 'SMS-2');
  ok(sms.previous != null && sms.change! > 0, 'month-on-month change for SMS-2 (${sms.change})');
  ok(sms.weakest != null, 'weakest parameter identified (${sms.weakest?.id})');
  ok(b.bands.values.fold<int>(0, (s, v) => s + v) == 4, 'band counts add up');
  ok(b.sailSpi != null && b.sailSpi! > 0, 'SAIL SPI computed');
  ok(SpiBoard.groupOf('BSP — Bhilai Steel Plant') == 'Integrated steel plants', 'BSP integrated');
  ok(SpiBoard.groupOf('ASP — Alloy Steels Plant') == 'Special steel plants', 'ASP special');
  ok(SpiBoard.groupOf('SSO Ranchi') == 'Other units', 'SSO other');
  ok(SpiBoard.previousMonth('2026-01') == '2025-12', 'previous month wraps year');
  ok(SpiBoard.months(entries).first == '2026-11', 'latest month first');
  final tr = SpiBoard.trend(entries, plant: 'BSP — Bhilai Steel Plant');
  ok(tr.length == 2 && tr.first.$1 == '2026-10', 'plant trend oldest → newest');

  print('spi_analytics: $_pass passed, $_fail failed');
  if (_fail > 0) throw StateError('$_fail failures');
}
