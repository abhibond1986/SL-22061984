// Plain-VM tests for lib/services/statutory_kb_core.dart against the REAL
// pack (assets/kb/statutory_kb.json).
//
// Run with:  dart run tools/statutory_kb_test.dart
//
// Covers: tokenizer parity with tools/kb/build_statutory_kb.py (fixture
// generated from the Python builder), that real safety questions retrieve
// the right documents, the plant-state rule, the current-law guarantee, the
// citation format, and the published-pack validation.

import 'dart:convert';
import 'dart:io';

import '../lib/services/statutory_kb_core.dart';

int _pass = 0, _fail = 0;
void ok(bool c, String what) {
  if (c) {
    _pass++;
  } else {
    _fail++;
    print('FAIL: $what');
  }
}

void main() {
  // ── Tokenizer parity (expected list produced by the Python builder) ──
  const s = 'Fencing of machinery: every moving part of a prime mover, flywheels, '
      'LOTOTO isolations; O2 cylinders stored 6m apart (IS 2190:1992), workers '
      'wearing harnesses at 1.8 m heights, 15000 kN.';
  const py = ['fenc', 'machinery', 'mov', 'part', 'prime', 'mover', 'flywheel',
    'lototo', 'isolation', 'o2', 'cylinder', 'stor', '6m', 'apart', '2190', '1992',
    'worker', 'wear', 'harnesse', 'height', 'kn'];
  final dt = SkbText.tokens(s);
  ok(dt.join(' ') == py.join(' '), 'tokenizer matches Python builder\n  dart: $dt');

  // ── Load the real pack ──
  final sw = Stopwatch()..start();
  final raw = File('assets/kb/statutory_kb.json').readAsStringSync();
  final pack = StatutoryPack.fromJson(jsonDecode(raw) as Map<String, dynamic>);
  print('loaded ${pack.docCount} docs / ${pack.chunkCount} chunks in ${sw.elapsedMilliseconds} ms');
  ok(pack.docCount == 50, 'all 50 documents present');
  ok(pack.chunkCount > 5000, 'clause-level chunks');

  Set<String> ids(List<SkbHit> h) => h.map((x) => x.doc.id).toSet();
  List<SkbHit> q(String text, {String state = 'Jharkhand'}) {
    final t = Stopwatch()..start();
    final r = pack.search(text, state: state);
    if (t.elapsedMilliseconds > 400) print('  slow query (${t.elapsedMilliseconds} ms): $text');
    return r;
  }

  void show(String text, List<SkbHit> h) {
    print('Q: $text');
    for (final x in h) {
      print('   ${x.score.toStringAsFixed(1).padLeft(5)}  ${x.citation}');
    }
  }

  // ── Real questions retrieve the right sources ──
  final guard = q('unguarded conveyor tail pulley nip point no fencing of machinery');
  show('conveyor guarding', guard);
  ok(ids(guard).intersection({'FA-1948', 'IS9474-1980', 'CP003-BELT', 'MOS-SG-2019', 'WSNZ-CONV', 'BFR-1950'}).isNotEmpty,
      'guarding query finds guarding sources');

  final cs = q('confined space entry gas testing permit rescue');
  show('confined space', cs);
  ok(cs.any((h) => h.doc.id == 'MOS-SG-2019' && h.ref.contains('SG-03')) ||
      ids(cs).contains('RSP-PTW'), 'confined space finds SG-03 or the RSP permit');

  final cyl = q('oxygen and acetylene gas cylinders stored together without chain');
  show('cylinders', cyl);
  ok(ids(cyl).intersection({'GCR-2016', 'SMPV-2016', 'IS15201-2002', 'AP-SG33-O2', 'MOS-SG-2019'}).isNotEmpty,
      'cylinder query finds GCR/SMPV/gas sources');

  final el = q('electrical panel earthing missing exposed live cable');
  show('electrical', el);
  ok(ids(el).intersection({'CEA-2023', 'IS3043-1987'}).isNotEmpty, 'electrical finds CEA-2023 / IS 3043');

  final ht = q('worker at height without full body harness scaffold');
  show('height', ht);
  ok(ht.any((h) => h.ref.startsWith('SG-02')), 'height query finds SG-02 (working at height)');

  final so = q('appointment of safety officer qualification duties');
  show('safety officer', so);
  ok(so.any((h) => h.doc.isCurrentLaw), 'current law (OSH Code / OSHWC Rules) always included');

  // ── Plant state rule ──
  final tn = pack.search('fencing of machinery transmission', state: 'Tamil Nadu', limit: 8);
  final others = {'BFR-1950', 'WBFR-1958', 'MPFR-1962', 'MHFR-1963'};
  ok(ids(tn).intersection(others).isEmpty,
      'Tamil Nadu user is not shown other states\' rules (got ${ids(tn)})');
  ok(pack.rulesForState('Jharkhand') == 'BFR-1950', 'Jharkhand → Bihar rules');
  ok(pack.rulesForState('Chhattisgarh') == 'MPFR-1962', 'Chhattisgarh → MP rules');
  ok(pack.rulesForState('Odisha') == '', 'Odisha rules not in folder → none');

  // ── Citation format and render ──
  final c = guard.first.citation;
  ok(RegExp(r'^\[[A-Z0-9-]+(, .+)?(, PDF p\.\d+)?\]$').hasMatch(c), 'citation format $c');
  ok(so.where((h) => h.doc.isCurrentLaw).every((h) => !h.citation.contains('PDF p.')),
      'text-version current law cites no false page');
  final block = pack.render(so, query: 'safety officer', state: 'Jharkhand');
  ok(block.contains('CURRENT') && block.contains('OSH-2020'), 'render states the OSH-first rule');
  final firstExtract = block.split('EXTRACTS:')[1];
  ok(firstExtract.indexOf('OSH') >= 0 &&
      (firstExtract.indexOf('FA-1948') < 0 || firstExtract.indexOf('OSH') < firstExtract.indexOf('FA-1948')),
      'current law listed before the repealed Act');
  // A weak current-law match must not be put first.
  final cylOrdered = StatutoryPack.ordered(cyl);
  final topScore = cyl.map((h) => h.score).reduce((a, b) => a > b ? a : b);
  ok(!cylOrdered.first.doc.isCurrentLaw || cylOrdered.first.score >= topScore * 0.5,
      'weak OSH match is not listed first');
  ok(block.contains('TOPIC GUIDE'), 'topic map row included');
  ok(block.length < 9000, 'block size bounded (${block.length} chars)');

  // ── Legal basis for a scan hazard ──
  final lb = pack.legalBasisFor(
      'Unguarded conveyor tail pulley — nip point exposed, no fencing of machinery',
      name: 'Unguarded conveyor tail pulley', state: 'Jharkhand');
  final line = StatutoryPack.legalBasisLine(lb);
  print('legal basis: $line');
  ok(lb.isNotEmpty && lb.length <= 3, 'legal basis has 1–3 references');
  ok(lb.every((h) => h.doc.force != 'F' && h.doc.status != 'superseded'),
      'legal basis never cites foreign or superseded documents');
  ok(!line.contains('FA-1948') || line.contains('earlier [FA-1948'),
      'Factories Act shown only as "earlier" cross-reference');
  final lb2 = pack.legalBasisFor('Worker on scaffold at height without full body harness',
      name: 'Worker at height without harness');
  print('legal basis: ${StatutoryPack.legalBasisLine(lb2)}');
  ok(lb2.any((h) => h.ref.startsWith('SG-02') || h.ref.startsWith('SG-21') || h.ref.startsWith('SG-11')),
      'height hazard → MoS working-at-height guideline');

  // ── 2026-12-22: the screenshot's two rows ──
  final corr = pack.legalBasisFor(
      'Structural corrosion on beams Visible: Rust and deterioration on elevated '
      'conveyor gallery beams. Risk of structural failure or collapse. Inspect and '
      'repair corroded members; apply protective coatings.',
      name: 'Structural corrosion on beams', state: 'West Bengal');
  print('corrosion: ${StatutoryPack.legalBasisLine(corr)}');
  ok(corr.every((h) => !h.ref.contains('Notice of accidents')),
      'corrosion: no "notice of accidents" rule');
  ok(corr.every((h) => h.doc.id != 'IPSS-DEMO-2017'),
      'corrosion: no demolition guideline');
  final dust = pack.legalBasisFor(
      'Fugitive dust emission Visible: Grey dust plume rising from background stacks. '
      'Inhalation hazard. Install exhaust ventilation at transfer points.',
      name: 'Fugitive dust emission', state: 'West Bengal');
  print('dust: ${StatutoryPack.legalBasisLine(dust)}');
  ok(dust.isNotEmpty, 'dust: references found');
  ok(dust.every((h) => h.doc.id != 'OISD-180'),
      'dust: lightning guideline not cited for a dust plume');

  // ── lookupCitation for the "i" beside the AI's own citation ──
  final s14 = pack.lookupCitation('FA 1948 S14');
  ok(s14 != null && s14.doc.id == 'FA-1948' && s14.ref.startsWith('s.14'),
      'FA 1948 S14 resolves to FA-1948 s.14 (${s14?.citation})');
  final s7a = pack.lookupCitation('FA 1948 S7A(2)(d)');
  ok(s7a != null && s7a.ref.startsWith('s.7A'), 'S7A(2)(d) resolves to s.7A');
  ok(pack.lookupCitation('FA 1948') == null, 'no clause → no lookup');
  ok(StatutoryPack.shortClause('r.23 Ventilation, temperature and humidity') == 'r.23',
      'short clause r.23');
  ok(StatutoryPack.shortClause('SG-32 cl.4.0 PROCESS HAZARD ANALYSIS') == 'SG-32 cl.4.0',
      'short clause SG-32 cl.4.0');
  final det = StatutoryPack.refDetails(s14!, query: 'dust');
  ok('${det['caveat']}'.contains('repealed'), 'FA reference carries the repeal caveat');
  ok('${det['excerpt']}'.isNotEmpty && det['short'] == 'FA-1948 s.14', 'details for popup');

  // ── Citation existence check (used by the hazard validator) ──
  ok(pack.containsCitation('FA 1948 s.21'), 'FA-1948 s.21 exists');
  ok(pack.containsCitation('[CEA-2023, reg.47 Inter-locks]'), 'CEA-2023 reg.47 exists');
  ok(pack.containsCitation('MOS-SG-2019 SG-03 cl.3.2'), 'SG-03 cl.3.2 exists');
  ok(pack.containsCitation('IS 9474 cl.3.2'), 'IS 9474 cl.3.2 exists');
  ok(!pack.containsCitation('FA-1948 s.999'), 'non-existent section rejected');
  ok(!pack.containsCitation('OSH-2020'), 'document id alone is not a citation');
  ok(!pack.containsCitation('ISO 45001 cl.6'), 'document not in folder rejected');

  // ── Empty / junk queries ──
  ok(pack.search('').isEmpty && pack.search('the of and').isEmpty, 'stop-word query returns nothing');

  // ── Published-pack validation ──
  var threw = false;
  try {
    StatutoryPack.fromJson({'format': 2});
  } on FormatException {
    threw = true;
  }
  ok(threw, 'wrong-format file is rejected');

  print('statutory_kb: $_pass passed, $_fail failed');
  if (_fail > 0) throw StateError('$_fail failures');
}
