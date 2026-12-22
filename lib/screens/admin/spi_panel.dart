// lib/screens/admin/spi_panel.dart
//
// ★ 2026-12-22 — Admin → "SPI v5 (Testing)". ADMIN-ONLY.
//
// The Safety Performance Index from the SSO methodology note v5 (Dec 2026),
// in its testing phase. It lives only inside the Admin console (which has its
// own admin sign-in), is not linked from any user screen, and its data is not
// part of the normal master-data pull — so no ordinary user can see it.
//
// Three parts:
//   1. SPI documents — the admin uploads the methodology, calculator workbook,
//      MAMR format and any revisions; they are listed here for reference.
//   2. Department calculator — every v5 input for one department-month, with
//      the live scorecard: G1/G2 lagging, L1–L10 leading (N/A scaled to 60),
//      deductions incl. the contract gap, the fatality cap and the band.
//      "Load worked example" fills in the note's A-COB case (77.3 Yellow).
//   3. Saved entries and the plant roll-up (man-hour weighted, −5 per
//      fatality) for any month that has entries.
//
// The arithmetic is in services/spi_core.dart and tested against the note's
// worked example by tools/spi_core_test.dart.

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../main.dart';
import '../../services/admin_master_data.dart';
import '../../services/spi_analytics.dart';
import '../../services/spi_service.dart';
import '../../widgets/user_picker.dart';

class SpiPanel extends StatefulWidget {
  const SpiPanel({super.key, required this.actor, this.adminMode = true});

  /// Admin username, recorded on uploaded documents.
  final String actor;

  /// ★ 2026-12-22: true inside the Admin console. A user the admin has given
  /// testing access opens the same page from Home with adminMode false: they
  /// can use the calculator, save entries and read the documents, but cannot
  /// upload/remove documents or change who has access.
  final bool adminMode;

  @override
  State<SpiPanel> createState() => _SpiPanelState();
}

/// One numeric input on the form.
class _F {
  final String key;
  final String label;
  final bool decimal;
  final bool nullable;
  const _F(this.key, this.label, {this.decimal = false, this.nullable = false});
}

class _Group {
  final String title;
  final String hint;
  final List<_F> fields;
  final List<(String, String)> toggles; // (key, label)
  const _Group(this.title, this.hint, this.fields, [this.toggles = const []]);
}

/// Full-screen SPI v5 page for a user with testing access (from Home).
class SpiScreen extends StatelessWidget {
  const SpiScreen({super.key, required this.actor});
  final String actor;

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    return Scaffold(
      backgroundColor: sl.bg,
      appBar: AppBar(
        backgroundColor: sl.card,
        foregroundColor: sl.text1,
        elevation: 0,
        title: const Text('SPI v5 (Testing)'),
      ),
      body: SpiPanel(actor: actor, adminMode: false),
    );
  }
}

class _SpiPanelState extends State<SpiPanel> {
  // ★ 2026-12-22 (owner: "make different sections in different style"):
  // one colour and icon per input group, and per card below.
  static const List<(Color, IconData)> _groupStyle = [
    (Color(0xFF4F46E5), Icons.groups_2_outlined),          // Exposure
    (Color(0xFFDC2626), Icons.personal_injury_outlined),   // G1 injuries
    (Color(0xFFEA580C), Icons.report_gmailerrorred_outlined), // G2 events
    (Color(0xFF0D9488), Icons.campaign_outlined),          // L1 · L2
    (Color(0xFF059669), Icons.place_outlined),             // L3 MAMR
    (Color(0xFFD97706), Icons.do_not_step_outlined),       // L4 Line of Fire
    (Color(0xFF7C3AED), Icons.assignment_turned_in_outlined), // L5 · L6
    (Color(0xFF2563EB), Icons.military_tech_outlined),     // L7 · L8
    (Color(0xFF0891B2), Icons.school_outlined),            // L9 · L10
    (Color(0xFFB45309), Icons.remove_circle_outline),      // Deductions
  ];
  static const _cInputs = Color(0xFF4F46E5);
  static const _cScore = Color(0xFF1D4ED8);
  static const _cEntries = Color(0xFF059669);
  static const _cDocs = Color(0xFF7C3AED);
  static const _cAccess = Color(0xFF0F766E);

  /// Fields currently filled by the auto-calculation, with the value it
  /// wrote (to notice when the user types over it) and how it was worked out.
  final Map<String, String> _autoVals = {};
  Map<String, String> _autoBasis = const {};
  bool _applying = false;

  List<String> _plantOptions = const [];
  List<String> _deptOptions = const [];
  Set<String> _access = const {};

  static const _accent = Color(0xFF1D4ED8); // blue-700 — module colour
  static const _maxUploadBytes = 20 * 1024 * 1024;

  static const _groups = <_Group>[
    _Group('Exposure — last 12 months', 'Regular + contract (W1). Persons are this month.', [
      _F('regularManHours', 'Regular man-hours', decimal: true),
      _F('contractManHours', 'Contract man-hours', decimal: true),
      _F('regularPersons', 'Regular persons'),
      _F('contractPersons', 'Contract persons'),
    ]),
    _Group('G1 · Injuries — last 12 months', 'Weights: fatal 10, reportable 5, other LTI 2. First-aid not counted.', [
      _F('fatalRegular', 'Fatal — regular'),
      _F('fatalContract', 'Fatal — contract'),
      _F('reportableRegular', 'Reportable — regular'),
      _F('reportableContract', 'Reportable — contract'),
      _F('otherLtiRegular', 'Other LTI — regular'),
      _F('otherLtiContract', 'Other LTI — contract'),
    ]),
    _Group('G2 · Serious events — last 12 months', '−5 per major (DO, HiPo 15–20, fire > ₹5 lakh), −2 per minor.', [
      _F('majorEvents', 'Major events'),
      _F('minorEvents', 'Minor events'),
    ]),
    _Group('L1 · L2 · Reporting and actions', 'L1 target 3 verified reports per 100 persons.', [
      _F('verifiedReports', 'Verified reports'),
      _F('actionsClosedOnTime', 'Actions closed on time'),
      _F('actionsDue', 'Actions due'),
    ]),
    _Group('L3 · MAMR effectiveness', 'Average of criteria 4–10 (%). HOD average capped at SED + 10. Blank = N/A.', [
      _F('mamrHodPct', 'HOD average %', decimal: true, nullable: true),
      _F('mamrSedPct', 'SED check %', decimal: true, nullable: true),
    ]),
    _Group('L4 · Line of Fire control', 'Barrier factors 1.0 / 0.8 / 0.6 / 0. Halved if a High-risk line has no barrier.', [
      _F('lofPhysical', 'Physical barricade'),
      _F('lofDigital', 'Digital barricade'),
      _F('lofGeofence', 'Geofence'),
      _F('lofNone', 'No barrier'),
      _F('lofChecksEffective', 'Checks effective'),
      _F('lofChecksPlanned', 'Checks planned'),
    ], [
      ('lofUnguardedHighRisk', 'A High-risk line of fire has no barrier'),
    ]),
    _Group('L5 · L6 · PTW / LOTO and contractors', 'L6 is N/A when the department has no contract workers.', [
      _F('ptwCompliant', 'PTW jobs compliant'),
      _F('ptwAudited', 'PTW jobs audited'),
      _F('activeContracts', 'Active contracts'),
      _F('cfsaDone', 'CFSA done'),
      _F('cfsaPlanned', 'CFSA planned'),
      _F('gatePassed', 'Gate checks passed'),
      _F('gateChecked', 'Gate checks done'),
    ]),
    _Group('L7 · L8 · Leadership, PPE & ZTR', 'Each is ½ + ½ of two ratios.', [
      _F('dicLiquidated', 'DIC/DLSIC points liquidated'),
      _F('dicDue', 'DIC/DLSIC points due'),
      _F('walksDone', 'Safety walks done'),
      _F('walksPlanned', 'Safety walks planned'),
      _F('ppeCompliant', 'Persons PPE-compliant'),
      _F('ppeObserved', 'Persons observed'),
      _F('ztrActioned', 'ZTR actioned ≤ 7 days'),
      _F('ztrFound', 'ZTR violations found'),
    ]),
    _Group('L9 · L10 · Training and audit', 'Audit % blank = never audited (N/A).', [
      _F('trainingDelivered', 'Training man-days delivered', decimal: true),
      _F('trainingPlanned', 'Training man-days planned', decimal: true),
      _F('auditPct', 'Latest audit %', decimal: true, nullable: true),
    ]),
    _Group('Deductions', '−10 per concealed injury, −5 for late data. Contract gap (−3) is automatic.', [
      _F('concealedInjuries', 'Concealed injuries found'),
    ], [
      ('dataLate', 'Data submitted late'),
    ]),
  ];

  final _plant = TextEditingController();
  final _dept = TextEditingController();
  final _month = TextEditingController();
  SpiRisk _risk = SpiRisk.b;
  final Map<String, TextEditingController> _c = {
    for (final g in _groups)
      for (final f in g.fields) f.key: TextEditingController(),
  };
  final Map<String, bool> _t = {
    for (final g in _groups)
      for (final t in g.toggles) t.$1: false,
  };

  List<SpiDoc> _docs = const [];
  List<SpiInput> _entries = const [];
  bool _loading = true;
  bool _uploading = false;
  String? _msg;
  bool _msgError = false;

  @override
  void initState() {
    super.initState();
    _month.text = DateFormat('yyyy-MM').format(DateTime.now());
    for (final c in [..._c.values, _plant, _dept, _month]) {
      c.addListener(_recalc);
    }
    _load();
  }

  @override
  void dispose() {
    for (final c in [..._c.values, _plant, _dept, _month]) {
      c.dispose();
    }
    super.dispose();
  }

  /// On every edit: (1) a field the user typed over stops being auto;
  /// (2) re-derive what follows from the entries and write it into fields that
  /// are blank or still auto. In the background, as they type.
  void _recalc() {
    if (_applying || !mounted) return;
    for (final k in [..._autoVals.keys]) {
      if (_c[k]!.text.trim() != _autoVals[k]) _autoVals.remove(k);
    }
    final x = _rawInput();
    final derived = SpiAuto.derive(x);
    _applying = true;
    for (final k in [..._autoVals.keys]) {
      if (!derived.values.containsKey(k)) {
        _c[k]!.text = '';
        _autoVals.remove(k);
      }
    }
    for (final e in derived.values.entries) {
      final ctrl = _c[e.key];
      if (ctrl == null) continue;
      final cur = ctrl.text.trim();
      final blank = cur.isEmpty || cur == '0';
      if (blank || _autoVals.containsKey(e.key)) {
        final txt = _fmt(e.value);
        if (ctrl.text != txt) ctrl.text = txt;
        _autoVals[e.key] = txt;
      }
    }
    _applying = false;
    _autoBasis = derived.basis;
    setState(() {});
  }

  static String _fmt(num v) =>
      v == v.roundToDouble() ? v.round().toString() : v.toString();

  Future<void> _load() async {
    final (docs, entries) = await SpiService.load();
    // Every plant and unit from the plant master, and the department list,
    // for the two dropdowns.
    var plants = <String>[];
    var depts = <String>[];
    try {
      plants = [
        for (final p in await AdminMasterData.getPlants())
          if ((p['code'] ?? '').toUpperCase() != 'OTHER') AdminMasterData.plantLabel(p),
      ];
      depts = [...await AdminMasterData.getDepartments()]..sort();
    } catch (_) {}
    final access = widget.adminMode ? await SpiService.getAccess() : <String>{};
    if (!mounted) return;
    setState(() {
      _docs = docs;
      _entries = entries;
      _plantOptions = plants;
      _deptOptions = depts;
      _access = access;
      _loading = false;
    });
  }

  // ── form ⇄ input ──────────────────────────────────────────────────────
  SpiInput get _input {
    final j = _rawInput().toJson();
    j['autoKeys'] = _autoVals.keys.toList()..sort();
    return SpiInput.fromJson(j);
  }

  SpiInput _rawInput() {
    final m = <String, dynamic>{
      'plant': _plant.text.trim(),
      'department': _dept.text.trim(),
      'month': _month.text.trim(),
      'risk': _risk.code,
      ..._t,
    };
    for (final g in _groups) {
      for (final f in g.fields) {
        final s = _c[f.key]!.text.trim().replaceAll(',', '');
        if (s.isEmpty) {
          m[f.key] = f.nullable ? null : 0;
        } else {
          m[f.key] = double.tryParse(s) ?? (f.nullable ? null : 0);
        }
      }
    }
    return SpiInput.fromJson(m);
  }

  void _fill(SpiInput x) {
    _applying = true;
    final j = x.toJson();
    _plant.text = x.plant;
    _dept.text = x.department;
    _month.text = x.month;
    _risk = x.risk;
    for (final g in _groups) {
      for (final f in g.fields) {
        final v = j[f.key];
        _c[f.key]!.text = v == null
            ? ''
            : (v is num && v == v.roundToDouble())
                ? v.round().toString()
                : v.toString();
      }
      for (final t in g.toggles) {
        _t[t.$1] = j[t.$1] == true;
      }
    }
    _applying = false;
    _autoVals
      ..clear()
      ..addAll({
        for (final k in x.autoKeys)
          if (_c[k] != null) k: _c[k]!.text.trim(),
      });
    _recalc();
  }

  void _clear() => _fill(SpiInput(month: _month.text.trim()));

  void _say(String m, {bool error = false}) =>
      setState(() {
        _msg = m;
        _msgError = error;
      });

  // ── actions ───────────────────────────────────────────────────────────
  List<SpiIssue> get _issues => SpiValidator.check(_input,
      plants: _plantOptions, departments: _deptOptions);

  Future<void> _saveEntry() async {
    final x = _input;
    // ★ 2026-12-22: field check — errors block the save.
    final errors = _issues.where((i) => i.isError).toList();
    if (errors.isNotEmpty) {
      _say('Cannot save: ${errors.length} field${errors.length == 1 ? '' : 's'} '
          'need correcting (see "Field check" and the fields marked in red).',
          error: true);
      return;
    }
    final list = [
      for (final e in _entries)
        if (!(e.plant == x.plant && e.department == x.department && e.month == x.month)) e,
      x,
    ]..sort((a, b) {
        final m = b.month.compareTo(a.month);
        if (m != 0) return m;
        final p = a.plant.compareTo(b.plant);
        return p != 0 ? p : a.department.compareTo(b.department);
      });
    final cloud = await SpiService.saveEntries(list);
    if (!mounted) return;
    setState(() => _entries = list);
    _say(cloud
        ? 'Saved ${x.department}, ${x.month}.'
        : 'Saved on this device. The cloud copy could not be updated — it will '
            'be sent the next time you save here while online.');
  }

  Future<void> _deleteEntry(SpiInput e) async {
    final list = [..._entries]..remove(e);
    await SpiService.saveEntries(list);
    if (mounted) setState(() => _entries = list);
  }

  Future<void> _upload() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'docx', 'doc', 'xlsx', 'xls', 'csv', 'pptx', 'ppt'],
      withData: true,
      allowMultiple: true,
    );
    if (res == null || res.files.isEmpty) return;
    setState(() => _uploading = true);
    final added = <SpiDoc>[];
    final skipped = <String>[];
    for (final f in res.files) {
      final b = f.bytes;
      if (b == null) continue;
      if (b.length > _maxUploadBytes) {
        skipped.add(f.name);
        continue;
      }
      added.add(await SpiService.upload(f.name, b, widget.actor));
    }
    final list = [...added, ..._docs];
    final cloud = await SpiService.saveDocs(list);
    if (!mounted) return;
    setState(() {
      _docs = list;
      _uploading = false;
    });
    final local = added.where((d) => d.url.isEmpty).length;
    _say([
      '${added.length} document${added.length == 1 ? '' : 's'} added.',
      if (skipped.isNotEmpty) 'Over 20 MB, not added: ${skipped.join(', ')}.',
      if (local > 0 || !cloud)
        'The cloud was not reachable, so ${local > 0 ? 'the file is listed on this device only — upload it again when online' : 'the list is saved on this device only'}.',
    ].join(' '), error: skipped.isNotEmpty || local > 0);
  }

  Future<void> _removeDoc(SpiDoc d) async {
    final list = [..._docs]..remove(d);
    await SpiService.saveDocs(list);
    if (mounted) setState(() => _docs = list);
  }

  // ── colours ───────────────────────────────────────────────────────────
  Color _bandText(SL sl, SpiBand b) => switch (b) {
        SpiBand.green => sl.greenText,
        SpiBand.yellow => sl.isDark ? const Color(0xFFFACC15) : const Color(0xFF854D0E),
        SpiBand.amber => sl.amberText,
        SpiBand.red => sl.redText,
      };
  Color _bandFill(SpiBand b) => switch (b) {
        SpiBand.green => AppColors.green,
        SpiBand.yellow => const Color(0xFFEAB308),
        SpiBand.amber => AppColors.amber,
        SpiBand.red => AppColors.red,
      };

  /// Module blue as TEXT: blue-700 is too dark on the dark card.
  Color _accentText(SL sl) => sl.isDark ? const Color(0xFF93C5FD) : _accent;

  BoxDecoration _card(SL sl, [Color? tint]) => BoxDecoration(
        color: tint == null
            ? (sl.isDark ? const Color(0xFF252840) : Colors.white)
            : Color.alphaBlend(tint.withOpacity(sl.isDark ? 0.10 : 0.04),
                sl.isDark ? const Color(0xFF252840) : Colors.white),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
            color: tint == null ? sl.border.withOpacity(0.6) : tint.withOpacity(0.45)),
      );

  /// Colour as TEXT, lifted on dark cards.
  Color _ink(SL sl, Color c) =>
      sl.isDark ? Color.lerp(c, Colors.white, 0.45)! : c;

  // ── build ─────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    final r = SpiCalculator.department(_input);
    return ListView(padding: const EdgeInsets.all(16), children: [
      Align(
        alignment: Alignment.topLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1100),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _header(sl),
            const SizedBox(height: 10),
            _testingBanner(sl),
            if (_msg != null) ...[
              const SizedBox(height: 10),
              _message(sl),
            ],
            const SizedBox(height: 14),
            LayoutBuilder(builder: (context, box) {
              final wide = box.maxWidth >= 860;
              final form = _calculator(sl);
              final result = _resultCard(sl, r);
              return wide
                  ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(flex: 6, child: form),
                      const SizedBox(width: 14),
                      Expanded(flex: 5, child: result),
                    ])
                  : Column(crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [result, const SizedBox(height: 14), form]);
            }),
            const SizedBox(height: 14),
            _entriesCard(sl),
            const SizedBox(height: 14),
            _docsCard(sl),
            if (widget.adminMode) ...[
              const SizedBox(height: 14),
              _accessCard(sl),
            ],
            const SizedBox(height: 10),
            Text(
              'Method: SAIL SPI Methodology v5 (SSO, December 2026). Weights, '
              'barrier factors, the contract-gap rule and the category ceilings '
              'are marked ASSUMPTION in the note and await SSO approval.',
              style: TextStyle(color: sl.text4, fontSize: 11, height: 1.45)),
          ]),
        ),
      ),
    ]);
  }

  Widget _header(SL sl) => Container(
        padding: const EdgeInsets.all(16),
        decoration: _card(sl),
        child: Row(children: [
          Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  color: _accent.withOpacity(0.12),
                  borderRadius: BorderRadius.circular(10)),
              child: const Icon(Icons.speed_rounded, color: _accent, size: 22)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Safety Performance Index — v5',
                  style: TextStyle(color: sl.text1, fontSize: 16, fontWeight: FontWeight.w800)),
              const SizedBox(height: 2),
              Text('Department-to-plant index: 2 lagging + 10 leading parameters, '
                  'Line of Fire and MAMR, contract workers fully counted.',
                  style: TextStyle(color: sl.text3, fontSize: 12)),
              const SizedBox(height: 8),
              // Under the text, not beside it: beside it, a phone-width header
              // squeezed the title to one word per line.
              Wrap(spacing: 6, runSpacing: 6, children: [
                _chip('TESTING', sl.amberText),
                _chip('Restricted', sl.text3),
              ]),
            ]),
          ),
        ]),
      );

  Widget _testingBanner(SL sl) => Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: AppColors.amber.withOpacity(sl.isDark ? 0.12 : 0.10),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.amber.withOpacity(0.45)),
        ),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.science_outlined, size: 18, color: sl.amberText),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
                'Testing phase. Visible only to admins and to the users given '
                'testing access below — no other screen, report or PDF shows '
                'SPI v5 scores.',
                style: TextStyle(color: sl.text2, fontSize: 12, height: 1.4)),
          ),
        ]),
      );

  Widget _message(SL sl) {
    final c = _msgError ? sl.redText : sl.greenText;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      decoration: BoxDecoration(
        color: c.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.withOpacity(0.4)),
      ),
      child: Row(children: [
        Icon(_msgError ? Icons.error_outline : Icons.check_circle_outline, size: 18, color: c),
        const SizedBox(width: 8),
        Expanded(child: Text(_msg!, style: TextStyle(color: sl.text1, fontSize: 12.5))),
        IconButton(
          tooltip: 'Dismiss',
          icon: Icon(Icons.close, size: 16, color: sl.text3),
          onPressed: () => setState(() => _msg = null),
        ),
      ]),
    );
  }

  Widget _chip(String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: c.withOpacity(0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: c.withOpacity(0.35))),
        child: Text(t, style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.w700)));

  Widget _sectionTitle(IconData icon, String t, {Widget? trailing, Color? color}) => Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(children: [
          Icon(icon, size: 16,
              color: color == null ? _accentText(SL.of(context)) : _ink(SL.of(context), color)),
          const SizedBox(width: 8),
          Expanded(
            child: Text(t.toUpperCase(),
                style: TextStyle(
                    color: color == null ? _accentText(SL.of(context)) : _ink(SL.of(context), color),
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800, letterSpacing: 0.6)),
          ),
          if (trailing != null) trailing,
        ]),
      );

  InputDecoration _dec(SL sl, String label) => InputDecoration(
        labelText: label,
        isDense: true,
        labelStyle: TextStyle(color: sl.text3, fontSize: 12),
        filled: true,
        fillColor: sl.isDark ? Colors.white.withOpacity(0.04) : const Color(0xFFF8F9FC),
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: BorderSide(color: sl.border)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
      );

  // ── calculator form ───────────────────────────────────────────────────
  Widget _calculator(SL sl) => Container(
        padding: const EdgeInsets.all(16),
        decoration: _card(sl, _cInputs),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sectionTitle(Icons.calculate_outlined, 'Department scorecard — inputs',
              color: _cInputs),
          Wrap(spacing: 10, runSpacing: 10, children: [
            // ★ 2026-12-22: every plant / unit from the plant master.
            SizedBox(width: 250, child: _pick(sl, 'Plant / unit', _plant, _plantOptions)),
            SizedBox(width: 230, child: _pick(sl, 'Department', _dept, _deptOptions)),
            SizedBox(width: 120, child: TextField(controller: _month,
                style: TextStyle(color: sl.text1, fontSize: 13), decoration: _dec(sl, 'Month (yyyy-MM)'))),
            SizedBox(
              width: 170,
              child: DropdownButtonFormField<SpiRisk>(
                value: _risk,
                isExpanded: true,
                decoration: _dec(sl, 'Risk category'),
                dropdownColor: sl.card,
                style: TextStyle(color: sl.text1, fontSize: 13),
                items: [
                  for (final k in SpiRisk.values)
                    DropdownMenuItem(value: k, child: Text(k.label)),
                ],
                onChanged: (v) => setState(() => _risk = v ?? _risk),
              ),
            ),
          ]),
          const SizedBox(height: 12),
          _checkPanel(sl),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            OutlinedButton.icon(
              onPressed: () => _fill(SpiInput.aCobExample),
              icon: const Icon(Icons.menu_book_outlined, size: 16),
              label: const Text('Load worked example (A-COB)'),
            ),
            OutlinedButton.icon(
              onPressed: _clear,
              icon: const Icon(Icons.restart_alt_rounded, size: 16),
              label: const Text('Clear'),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: _accent, foregroundColor: Colors.white),
              onPressed: _saveEntry,
              icon: const Icon(Icons.save_outlined, size: 16),
              label: const Text('Save entry'),
            ),
          ]),
          const SizedBox(height: 8),
          for (var i = 0; i < _groups.length; i++) _groupTile(sl, _groups[i], i < 2),
        ]),
      );

  /// Dropdown over [options] writing into [ctrl]. A value not in the list
  /// (the worked example's "Plant A", an older saved entry) is kept as an
  /// extra item, so loading an entry never throws.
  Widget _pick(SL sl, String label, TextEditingController ctrl, List<String> options) {
    final cur = ctrl.text.trim();
    final items = [
      if (cur.isNotEmpty && !options.contains(cur)) cur,
      ...options,
    ];
    return DropdownButtonFormField<String>(
      value: cur.isEmpty ? null : cur,
      isExpanded: true,
      decoration: _dec(sl, label),
      dropdownColor: sl.card,
      menuMaxHeight: 420,
      hint: Text('Select', style: TextStyle(color: sl.text4, fontSize: 13)),
      style: TextStyle(color: sl.text1, fontSize: 13),
      items: [
        for (final o in items)
          DropdownMenuItem(value: o, child: Text(o, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: (v) => setState(() => ctrl.text = v ?? ''),
    );
  }

  /// A numeric field with its AUTO badge (calculated from other entries) and
  /// its field-check result (red error / amber warning) underneath.
  Widget _numField(SL sl, _F f) {
    final issues = _fieldIssues[f.key] ?? const <SpiIssue>[];
    final err = issues.where((i) => i.isError).map((i) => i.message).join(' ');
    final warn = issues.where((i) => !i.isError).map((i) => i.message).join(' ');
    final auto = _autoVals.containsKey(f.key);
    final autoInk = _ink(sl, const Color(0xFF0D9488));
    return TextField(
      controller: _c[f.key],
      keyboardType: TextInputType.numberWithOptions(decimal: f.decimal),
      style: TextStyle(color: sl.text1, fontSize: 13,
          fontWeight: auto ? FontWeight.w700 : FontWeight.w400),
      decoration: _dec(sl, f.label).copyWith(
        hintText: f.nullable ? 'blank = N/A' : '0',
        hintStyle: TextStyle(color: sl.text4, fontSize: 12),
        suffixIcon: auto
            ? Tooltip(
                message: 'AUTO — ${_autoBasis[f.key] ?? 'calculated'}. Type to override.',
                child: Icon(Icons.auto_awesome, size: 16, color: autoInk))
            : null,
        errorText: err.isEmpty ? null : err,
        errorMaxLines: 3,
        helperText: err.isNotEmpty
            ? null
            : (warn.isNotEmpty ? warn : (auto ? 'AUTO · ${_autoBasis[f.key] ?? ''}' : null)),
        helperMaxLines: 3,
        helperStyle: TextStyle(
            color: warn.isNotEmpty ? sl.amberText : autoInk, fontSize: 10.5),
      ),
    );
  }

  Map<String, List<SpiIssue>> get _fieldIssues {
    final m = <String, List<SpiIssue>>{};
    for (final i in _issues) {
      m.putIfAbsent(i.field, () => []).add(i);
    }
    return m;
  }

  /// "Field check" summary above Save.
  Widget _checkPanel(SL sl) {
    final issues = _issues;
    final errors = issues.where((i) => i.isError).length;
    final warns = issues.length - errors;
    final c = errors > 0 ? sl.redText : (warns > 0 ? sl.amberText : sl.greenText);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: c.withOpacity(0.08),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.withOpacity(0.45)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(errors > 0 ? Icons.error_outline : (warns > 0 ? Icons.warning_amber_rounded : Icons.verified_outlined),
              size: 18, color: c),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
                errors == 0 && warns == 0
                    ? 'Field check: all entries consistent with the SPI v5 requirements.'
                    : 'Field check: $errors error${errors == 1 ? '' : 's'} (must fix before saving)'
                        ' · $warns warning${warns == 1 ? '' : 's'} (please confirm)',
                style: TextStyle(color: sl.text1, fontSize: 12.5, fontWeight: FontWeight.w700)),
          ),
        ]),
        for (final i in issues.take(8))
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 24),
            child: Text('${i.isError ? '×' : '!'}  ${_fieldName(i.field)}: ${i.message}',
                style: TextStyle(color: i.isError ? sl.redText : sl.amberText, fontSize: 11.5, height: 1.3)),
          ),
        if (issues.length > 8)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 24),
            child: Text('+ ${issues.length - 8} more — see the marked fields',
                style: TextStyle(color: sl.text3, fontSize: 11.5)),
          ),
        if (_autoVals.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 24),
            child: Text('${_autoVals.length} field${_autoVals.length == 1 ? '' : 's'} calculated '
                'automatically from your entries (marked AUTO).',
                style: TextStyle(color: _ink(sl, const Color(0xFF0D9488)), fontSize: 11.5)),
          ),
      ]),
    );
  }

  String _fieldName(String key) {
    if (key == 'plant') return 'Plant';
    if (key == 'department') return 'Department';
    if (key == 'month') return 'Month';
    for (final g in _groups) {
      for (final f in g.fields) {
        if (f.key == key) return f.label;
      }
      for (final t in g.toggles) {
        if (t.$1 == key) return t.$2;
      }
    }
    return key;
  }

  Widget _groupTile(SL sl, _Group g, bool open) {
    final i = _groups.indexOf(g);
    final (color, icon) = _groupStyle[i % _groupStyle.length];
    return Container(
      margin: const EdgeInsets.only(top: 8),
      decoration: BoxDecoration(
        color: color.withOpacity(sl.isDark ? 0.10 : 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          initiallyExpanded: open,
          tilePadding: EdgeInsets.zero,
          childrenPadding: const EdgeInsets.only(bottom: 10),
          iconColor: _ink(sl, color),
          collapsedIconColor: _ink(sl, color),
          leading: Container(
            width: 30, height: 30,
            decoration: BoxDecoration(
                color: color.withOpacity(0.16), borderRadius: BorderRadius.circular(8)),
            child: Icon(icon, size: 17, color: _ink(sl, color)),
          ),
          title: Text(g.title,
              style: TextStyle(color: _ink(sl, color), fontSize: 13.5, fontWeight: FontWeight.w800)),
          subtitle: Text(g.hint, style: TextStyle(color: sl.text4, fontSize: 11.5)),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          expandedAlignment: Alignment.topLeft,
          children: [
            // Top padding: room for the outlined fields' floating labels, which
            // the expansion clip otherwise cuts through on the first row.
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Wrap(spacing: 10, runSpacing: 12, children: [
              for (final f in g.fields)
                SizedBox(
                  width: f.decimal ? 190 : 165,
                  child: _numField(sl, f),
                ),
              ]),
            ),
            for (final t in g.toggles)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: _t[t.$1] ?? false,
                activeColor: color,
                title: Text(t.$2, style: TextStyle(color: sl.text1, fontSize: 12.5)),
                onChanged: (v) => setState(() => _t[t.$1] = v),
              ),
          ],
        ),
      ),
    );
  }

  // ── result ────────────────────────────────────────────────────────────
  static bool _incomplete(SpiResult r) =>
      r.input.totalManHours <= 0 || r.input.persons <= 0;

  Widget _resultCard(SL sl, SpiResult r) {
    final band = r.band;
    String f1(double v) => v.toStringAsFixed(1);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _card(sl, _cScore),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _sectionTitle(Icons.insights_rounded, 'Scorecard', color: _cScore),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          // No score until the exposure that every rate depends on is entered.
          Text(_incomplete(r) ? '—' : f1(r.spi),
              style: TextStyle(color: _incomplete(r) ? sl.text4 : _bandText(sl, band), fontSize: 44,
                  fontWeight: FontWeight.w900, height: 1)),
          const SizedBox(width: 6),
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('/ 100', style: TextStyle(color: sl.text3, fontSize: 14)),
          ),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: _bandFill(band).withOpacity(0.14),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: _bandFill(band).withOpacity(0.6)),
            ),
            child: Text(_incomplete(r) ? 'Incomplete' : band.label,
                style: TextStyle(color: _incomplete(r) ? sl.text3 : _bandText(sl, band), fontSize: 13,
                    fontWeight: FontWeight.w800)),
          ),
        ]),
        const SizedBox(height: 4),
        Text(
            [
              if (r.input.department.isNotEmpty) r.input.department,
              if (r.input.month.isNotEmpty) r.input.month,
              'Category ${r.input.risk.code}',
            ].join(' · '),
            style: TextStyle(color: sl.text3, fontSize: 12)),
        if (r.fatalityCapped) ...[
          const SizedBox(height: 6),
          Text('Capped at 50 — fatality in the last 12 months (uncapped ${f1(r.uncapped)}).',
              style: TextStyle(color: sl.redText, fontSize: 12, fontWeight: FontWeight.w700)),
        ],
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: _tile(sl, 'Lagging', '${f1(r.lagging)} / 40')),
          const SizedBox(width: 8),
          Expanded(child: _tile(sl, 'Leading', '${f1(r.leadingScore)} / 60')),
          const SizedBox(width: 8),
          Expanded(child: _tile(sl, 'Deductions', r.deductions == 0 ? '0' : '−${f1(r.deductions)}')),
        ]),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: sl.isDark ? Colors.white.withOpacity(0.03) : const Color(0xFFF8F9FC),
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: sl.border),
          ),
          child: Text(
              'Weighted injury rate ${r.wir.toStringAsFixed(2)} (ceiling ${r.ceiling.toStringAsFixed(1)}) · '
              'regular ${r.wirRegular.toStringAsFixed(2)} · contract ${r.wirContract.toStringAsFixed(2)}'
              '${r.contractGap ? ' · contract gap −3' : ''}',
              style: TextStyle(color: sl.text2, fontSize: 12, height: 1.4)),
        ),
        const SizedBox(height: 14),
        _bar(sl, r.g1),
        _bar(sl, r.g2),
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 6),
          child: Text(
              r.leadingScale == 1
                  ? 'LEADING — all ten apply'
                  : 'LEADING — N/A left out, rest × ${r.leadingScale.toStringAsFixed(2)} to reach 60',
              style: TextStyle(color: sl.text3, fontSize: 10.5,
                  fontWeight: FontWeight.w800, letterSpacing: 0.5)),
        ),
        for (final l in r.leading) _bar(sl, l),
        if (r.notes.isNotEmpty) ...[
          const SizedBox(height: 8),
          for (final n in r.notes)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(Icons.info_outline, size: 14, color: sl.amberText),
                const SizedBox(width: 6),
                Expanded(child: Text(n, style: TextStyle(color: sl.text2, fontSize: 11.5, height: 1.35))),
              ]),
            ),
        ],
      ]),
    );
  }

  Widget _tile(SL sl, String label, String value) => Container(
        padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
        decoration: BoxDecoration(
          color: _accent.withOpacity(sl.isDark ? 0.14 : 0.06),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(color: sl.text3, fontSize: 11)),
          const SizedBox(height: 2),
          Text(value, style: TextStyle(color: sl.text1, fontSize: 15, fontWeight: FontWeight.w800)),
        ]),
      );

  Widget _bar(SL sl, SpiLine l) {
    final frac = l.isNa ? 0.0 : (l.points / l.max).clamp(0.0, 1.0);
    final c = l.isNa
        ? sl.text4
        : frac >= 0.85
            ? AppColors.green
            : frac >= 0.55
                ? AppColors.amber
                : AppColors.red;
    return Tooltip(
      message: l.working,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          SizedBox(
            width: 34,
            child: Text(l.id, style: TextStyle(color: sl.text3, fontSize: 11.5, fontWeight: FontWeight.w700)),
          ),
          SizedBox(
            width: 180,
            child: Text(l.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sl.text1, fontSize: 12)),
          ),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: Stack(children: [
                Container(height: 8, color: sl.border.withOpacity(0.6)),
                FractionallySizedBox(
                  widthFactor: frac,
                  child: Container(height: 8, color: c),
                ),
              ]),
            ),
          ),
          SizedBox(
            width: 64,
            child: Text(
                l.isNa ? 'N/A' : '${l.points.toStringAsFixed(1)} / ${l.max.toStringAsFixed(0)}',
                textAlign: TextAlign.right,
                style: TextStyle(color: l.isNa ? sl.text4 : sl.text1, fontSize: 12,
                    fontWeight: FontWeight.w700)),
          ),
        ]),
      ),
    );
  }

  // ── saved entries + plant roll-up ────────────────────────────────────
  Widget _entriesCard(SL sl) {
    final months = _entries.map((e) => e.month).toSet().toList()..sort((a, b) => b.compareTo(a));
    final latest = months.isEmpty ? '' : months.first;
    final byPlant = <String, List<SpiResult>>{};
    for (final e in _entries.where((e) => e.month == latest)) {
      byPlant.putIfAbsent(e.plant, () => []).add(SpiCalculator.department(e));
    }
    final ranking = [
      for (final p in byPlant.entries)
        if (SpiCalculator.plant(p.value) != null) (p.key, SpiCalculator.plant(p.value)!, p.value.length),
    ]..sort((a, b) => b.$2.compareTo(a.$2));

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: _card(sl, _cEntries),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _sectionTitle(Icons.leaderboard_outlined, 'Saved entries and plant SPI',
            color: _cEntries),
        if (_loading)
          Text('Loading…', style: TextStyle(color: sl.text3, fontSize: 12))
        else if (_entries.isEmpty)
          Text('No entries yet. Fill in the calculator and press “Save entry”; '
              'plant SPI appears here once a month has entries.',
              style: TextStyle(color: sl.text3, fontSize: 12.5, height: 1.4))
        else ...[
          if (ranking.isNotEmpty) ...[
            Text('Plant SPI — $latest (man-hour weighted, −5 per fatality)',
                style: TextStyle(color: sl.text2, fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            for (var i = 0; i < ranking.length; i++)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  SizedBox(width: 22, child: Text('${i + 1}.', style: TextStyle(color: sl.text3, fontSize: 12.5))),
                  Expanded(child: Text('${ranking[i].$1}  (${ranking[i].$3} dept)',
                      style: TextStyle(color: sl.text1, fontSize: 12.5))),
                  Text(ranking[i].$2.toStringAsFixed(1),
                      style: TextStyle(color: _bandText(sl, SpiRules.band(ranking[i].$2)),
                          fontSize: 13, fontWeight: FontWeight.w800)),
                ]),
              ),
            const SizedBox(height: 10),
          ],
          for (final e in _entries) _entryRow(sl, e),
        ],
      ]),
    );
  }

  Widget _entryRow(SL sl, SpiInput e) {
    final r = SpiCalculator.department(e);
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => _fill(e),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Row(children: [
          SizedBox(width: 70, child: Text(e.month, style: TextStyle(color: sl.text3, fontSize: 12))),
          Expanded(
            child: Text('${e.plant} · ${e.department}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sl.text1, fontSize: 12.5)),
          ),
          Text(r.spi.toStringAsFixed(1),
              style: TextStyle(color: _bandText(sl, r.band), fontSize: 13, fontWeight: FontWeight.w800)),
          const SizedBox(width: 6),
          SizedBox(width: 52, child: Text(r.band.label, style: TextStyle(color: sl.text3, fontSize: 11.5))),
          IconButton(
            tooltip: 'Delete entry',
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline, size: 18, color: sl.text3),
            onPressed: () => _deleteEntry(e),
          ),
        ]),
      ),
    );
  }

  // ── testing access ────────────────────────────────────────────────────
  /// ★ 2026-12-22: the admin gives SPI v5 (Testing) to specific users. They
  /// see an "SPI v5 (Testing)" card on Home that opens this page.
  Widget _accessCard(SL sl) => Container(
        padding: const EdgeInsets.all(16),
        decoration: _card(sl, _cAccess),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sectionTitle(
            Icons.key_rounded,
            'Testing access',
            color: _cAccess,
            trailing: FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: _cAccess, foregroundColor: Colors.white),
              onPressed: _addAccess,
              icon: const Icon(Icons.person_add_alt_1_rounded, size: 16),
              label: const Text('Give access'),
            ),
          ),
          Text('Admins always have SPI v5. Users added here get an "SPI v5 (Testing)" '
              'card on their Home screen: they can use the calculator, save entries '
              'and read the documents, but cannot upload or remove documents.',
              style: TextStyle(color: sl.text3, fontSize: 12, height: 1.4)),
          const SizedBox(height: 10),
          if (_access.isEmpty)
            Text('No users have testing access yet.',
                style: TextStyle(color: sl.text3, fontSize: 12.5))
          else
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final u in _access.toList()..sort())
                InputChip(
                  label: Text(u, style: TextStyle(color: sl.text1, fontSize: 12)),
                  avatar: Icon(Icons.person_outline, size: 16, color: _ink(sl, _cAccess)),
                  backgroundColor: _cAccess.withOpacity(0.10),
                  side: BorderSide(color: _cAccess.withOpacity(0.4)),
                  onDeleted: () => _setAccess(u, false),
                  deleteButtonTooltipMessage: 'Remove access',
                ),
            ]),
        ]),
      );

  Future<void> _addAccess() async {
    final pick = await showUserPicker(context,
        title: 'Give SPI v5 testing access to', allowClear: false);
    final u = pick?.username ?? '';
    if (u.isEmpty) return;
    await _setAccess(u, true);
  }

  Future<void> _setAccess(String username, bool on) async {
    final ok = await SpiService.setAccess(username, on);
    final a = await SpiService.getAccess(fromServer: false);
    if (!mounted) return;
    setState(() => _access = a);
    _say(ok
        ? (on ? 'Testing access given to $username.' : 'Access removed for $username.')
        : 'Saved on this device only — the server could not be updated.',
        error: !ok);
  }

  // ── documents ─────────────────────────────────────────────────────────
  Widget _docsCard(SL sl) => Container(
        padding: const EdgeInsets.all(16),
        decoration: _card(sl, _cDocs),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _sectionTitle(
            Icons.folder_open_outlined,
            'SPI documents',
            color: _cDocs,
            trailing: !widget.adminMode ? null : FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor: _accent, foregroundColor: Colors.white),
              onPressed: _uploading ? null : _upload,
              icon: _uploading
                  ? const SizedBox(width: 14, height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.upload_file_rounded, size: 16),
              label: Text(_uploading ? 'Uploading…' : 'Upload SPI document'),
            ),
          ),
          Text('Methodology notes, the SPI calculator workbook, MAMR assessment '
              'format and revisions. PDF, Word, Excel or PowerPoint, up to 20 MB each.',
              style: TextStyle(color: sl.text3, fontSize: 12, height: 1.4)),
          const SizedBox(height: 10),
          if (!_loading && _docs.isEmpty)
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: sl.border),
              ),
              child: Row(children: [
                Icon(Icons.description_outlined, size: 20, color: sl.text4),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('No SPI documents uploaded yet.',
                      style: TextStyle(color: sl.text3, fontSize: 12.5)),
                ),
              ]),
            ),
          for (final d in _docs) _docRow(sl, d),
        ]),
      );

  Widget _docRow(SL sl, SpiDoc d) {
    final icon = switch (d.kind) {
      'PDF' => Icons.picture_as_pdf_outlined,
      'Excel' => Icons.table_chart_outlined,
      'PowerPoint' => Icons.slideshow_outlined,
      _ => Icons.description_outlined,
    };
    final when = DateTime.tryParse(d.uploadedAt);
    final size = d.size >= 1024 * 1024
        ? '${(d.size / 1024 / 1024).toStringAsFixed(1)} MB'
        : '${(d.size / 1024).toStringAsFixed(0)} KB';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Icon(icon, size: 20, color: _accent),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(d.name, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(color: sl.text1, fontSize: 13, fontWeight: FontWeight.w600)),
            Text(
                [
                  d.kind,
                  size,
                  if (when != null) DateFormat('d MMM yyyy').format(when.toLocal()),
                  if (d.uploadedBy.isNotEmpty) d.uploadedBy,
                  if (d.url.isEmpty) 'this device only',
                ].join(' · '),
                style: TextStyle(color: d.url.isEmpty ? sl.amberText : sl.text3, fontSize: 11.5)),
          ]),
        ),
        if (d.url.isNotEmpty)
          IconButton(
            tooltip: 'Open',
            icon: Icon(Icons.open_in_new_rounded, size: 18, color: sl.text2),
            onPressed: () => launchUrl(Uri.parse(d.url), mode: LaunchMode.externalApplication),
          ),
        IconButton(
          tooltip: 'Remove from list',
          icon: Icon(Icons.delete_outline, size: 18, color: sl.text3),
          onPressed: widget.adminMode ? () => _removeDoc(d) : null,
        ),
      ]),
    );
  }
}
