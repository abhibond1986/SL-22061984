// lib/widgets/statutory_info.dart
//
// ★ 2026-12-22 (owner request): references shown as a compact line with an
// "i" button. HOVER (web / desktop) pops up the statutory requirement —
// document, legal force and status, the clause, its text, and what to bear in
// mind before relying on it. TAP (phones, or to keep it open) shows the same
// in a scrollable window.
//
// The details come from the hazard itself (`legalRefs`, `regulationRef`,
// written by StatutoryKb.attachLegalBasis), not from the pack on this device,
// so a report opened on another phone shows exactly what was attached when
// it was analysed.

import 'package:flutter/material.dart';

import '../main.dart';

class StatutoryInfoButton extends StatelessWidget {
  const StatutoryInfoButton({
    super.key,
    required this.refs,
    this.heading = 'Statutory requirement',
    this.subject = '',
    this.size = 15,
  });

  /// Maps produced by StatutoryPack.refDetails.
  final List<Map<String, dynamic>> refs;
  final String heading;

  /// The hazard the references are for, shown under the heading.
  final String subject;
  final double size;

  static List<Map<String, dynamic>> refsOf(dynamic v) => [
        if (v is List)
          for (final e in v)
            if (e is Map) Map<String, dynamic>.from(e),
        if (v is Map) Map<String, dynamic>.from(v),
      ];

  @override
  Widget build(BuildContext context) {
    if (refs.isEmpty) return const SizedBox.shrink();
    final sl = SL.of(context);
    return Tooltip(
      // Hover: the popup. WidgetSpan so the content can be laid out at a
      // readable width instead of one line the width of the screen.
      richMessage: WidgetSpan(
        child: SizedBox(
          width: 420,
          child: _Details(refs: refs, heading: heading, subject: subject,
              excerptChars: 360, sl: sl),
        ),
      ),
      waitDuration: const Duration(milliseconds: 250),
      showDuration: const Duration(seconds: 30),
      preferBelow: true,
      padding: const EdgeInsets.all(12),
      margin: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: sl.isDark ? const Color(0xFF1C2333) : Colors.white,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: sl.border),
        boxShadow: const [
          BoxShadow(color: Color(0x33000000), blurRadius: 14, offset: Offset(0, 4)),
        ],
      ),
      child: Semantics(
        button: true,
        label: 'Statutory details',
        child: InkResponse(
          radius: 16,
          onTap: () => _open(context),
          child: Padding(
            padding: const EdgeInsets.all(2),
            child: Icon(Icons.info_outline_rounded, size: size, color: sl.accentText),
          ),
        ),
      ),
    );
  }

  void _open(BuildContext context) {
    final sl = SL.of(context);
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: sl.isDark ? const Color(0xFF1C2333) : Colors.white,
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 640),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
                child: _Details(refs: refs, heading: heading, subject: subject,
                    excerptChars: 100000, sl: sl),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: TextButton(
                    onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Details extends StatelessWidget {
  const _Details({
    required this.refs,
    required this.heading,
    required this.subject,
    required this.excerptChars,
    required this.sl,
  });

  final List<Map<String, dynamic>> refs;
  final String heading, subject;
  final int excerptChars;
  final SL sl;

  @override
  Widget build(BuildContext context) {
    String cut(String s) =>
        s.length <= excerptChars ? s : '${s.substring(0, excerptChars)}…';
    // From the theme: inside a Tooltip overlay the app's font family is not
    // inherited, so without this the popup falls back to a different face.
    final base = Theme.of(context).textTheme.bodyMedium ?? const TextStyle();
    return DefaultTextStyle(
      style: base.copyWith(color: sl.text2, fontSize: 12, height: 1.4,
          fontWeight: FontWeight.w400, decoration: TextDecoration.none),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Icon(Icons.gavel_rounded, size: 16, color: sl.accentText),
          const SizedBox(width: 6),
          Expanded(
            child: Text(heading,
                style: TextStyle(color: sl.text1, fontSize: 13.5, fontWeight: FontWeight.w800)),
          ),
        ]),
        if (subject.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(subject, style: TextStyle(color: sl.text3, fontSize: 11.5)),
          ),
        for (var i = 0; i < refs.length; i++) ...[
          const SizedBox(height: 10),
          if (i > 0) Divider(height: 1, color: sl.border),
          if (i > 0) const SizedBox(height: 10),
          _one(refs[i], cut),
        ],
        const SizedBox(height: 10),
        Text(
            'From the Safety Lens statutory knowledge base (Safety Acts & rules). '
            'Advisory — confirm with the competent person or authority before acting.',
            style: TextStyle(color: sl.text4, fontSize: 10.5, height: 1.35)),
      ]),
    );
  }

  Widget _one(Map<String, dynamic> r, String Function(String) cut) {
    final current = r['current'] == true;
    final repealed = r['repealed'] == true;
    final tagColor = current ? sl.greenText : (repealed ? sl.amberText : sl.accentText);
    final tag = current ? 'CURRENT LAW' : (repealed ? 'REPEALED — CROSS-REF' : null);
    final page = (r['page'] is num) ? (r['page'] as num).toInt() : 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Wrap(spacing: 6, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        Text('${r['short'] ?? r['cite'] ?? ''}',
            style: TextStyle(color: sl.text1, fontSize: 13, fontWeight: FontWeight.w800)),
        if (tag != null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: tagColor.withOpacity(0.12),
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: tagColor.withOpacity(0.4)),
            ),
            child: Text(tag,
                style: TextStyle(color: tagColor, fontSize: 9.5, fontWeight: FontWeight.w800)),
          ),
      ]),
      const SizedBox(height: 2),
      Text('${r['title'] ?? ''}',
          style: TextStyle(color: sl.text2, fontSize: 12, fontWeight: FontWeight.w600)),
      Text('${r['label'] ?? ''}${page > 0 ? ' · PDF p.$page' : ''}',
          style: TextStyle(color: sl.text3, fontSize: 11)),
      if ('${r['clause'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${r['clause']}',
              style: TextStyle(color: sl.text1, fontSize: 12, fontWeight: FontWeight.w700)),
        ),
      if ('${r['excerpt'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Container(
            padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
            decoration: BoxDecoration(
              color: sl.isDark ? Colors.white.withOpacity(0.04) : const Color(0xFFF4F6FB),
              border: Border(left: BorderSide(color: sl.accentText, width: 2)),
            ),
            child: Text('"${cut('${r['excerpt']}')}"',
                style: TextStyle(color: sl.text2, fontSize: 11.5, height: 1.4,
                    fontStyle: FontStyle.italic)),
          ),
        ),
      if ('${r['caveat'] ?? ''}'.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text('${r['caveat']}',
              style: TextStyle(color: sl.amberText, fontSize: 11, height: 1.35)),
        ),
    ]);
  }
}

/// The compact "Legal basis: A · B · C (i)" line used under each hazard.
class LegalBasisLine extends StatelessWidget {
  const LegalBasisLine({super.key, required this.hazard, this.fontSize = 11});
  final Map hazard;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    final refs = StatutoryInfoButton.refsOf(hazard['legalRefs']);
    final legacy = '${hazard['legalBasis'] ?? ''}'.trim();
    if (refs.isEmpty && legacy.isEmpty) return const SizedBox.shrink();
    final shorts = refs.map((r) => '${r['repealed'] == true ? 'earlier ' : ''}${r['short'] ?? r['cite']}');
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Padding(
        padding: const EdgeInsets.only(top: 1, right: 4),
        child: Icon(Icons.menu_book_outlined, size: fontSize, color: sl.accentText),
      ),
      Expanded(
        child: Text('Legal basis: ${refs.isEmpty ? legacy : shorts.join(' · ')}',
            style: TextStyle(color: sl.text2, fontSize: fontSize, height: 1.3)),
      ),
      if (refs.isNotEmpty)
        StatutoryInfoButton(
          refs: refs,
          subject: '${hazard['name'] ?? ''}',
          size: fontSize + 4,
        ),
    ]);
  }
}

/// ★ 2026-12-22 (owner: "wrap it up so users see the regulations after
/// clicking"): ONE compact button per hazard — "Regulations (n)" with a
/// verified / to-check dot. Click opens the cited regulation, its
/// verification result and every statutory reference with its text.
class RegulationsButton extends StatelessWidget {
  const RegulationsButton({
    super.key,
    required this.hazard,
    this.verified,
    this.verifiedBy = '',
    this.issue = '',
    this.fontSize = 11,
  });

  final Map hazard;

  /// null = never checked; true / false = HazardValidator's verdict.
  final bool? verified;
  final String verifiedBy, issue;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    final reg = '${hazard['regulation'] ?? ''}'.trim();
    final refs = StatutoryInfoButton.refsOf(hazard['legalRefs']);
    final legacy = '${hazard['legalBasis'] ?? ''}'.trim();
    final n = (reg.isEmpty ? 0 : 1) + (refs.isNotEmpty ? refs.length : (legacy.isEmpty ? 0 : 1));
    if (n == 0) return const SizedBox.shrink();
    final dot = verified == null
        ? sl.text4
        : (verified! ? sl.greenText : sl.amberText);
    return InkWell(
      borderRadius: BorderRadius.circular(6),
      onTap: () => _open(context, reg, refs, legacy),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: sl.isDark ? Colors.white.withOpacity(0.05) : const Color(0xFFF0F4FF),
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: sl.border.withOpacity(0.6)),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.gavel_rounded, size: fontSize + 2, color: sl.accentText),
          const SizedBox(width: 5),
          Text('Regulations ($n)',
              style: TextStyle(color: sl.text1, fontSize: fontSize, fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
          const SizedBox(width: 2),
          Icon(Icons.chevron_right_rounded, size: fontSize + 4, color: sl.text3),
        ]),
      ),
    );
  }

  void _open(BuildContext context, String reg, List<Map<String, dynamic>> refs, String legacy) {
    final sl = SL.of(context);
    final regRef = StatutoryInfoButton.refsOf(hazard['regulationRef']);
    final status = verified == null
        ? ''
        : (verified!
            ? 'Verified against ${verifiedBy.isEmpty ? 'reference' : verifiedBy}'
            : (issue.isNotEmpty ? issue : 'Could not be verified — check before issuing'));
    showDialog<void>(
      context: context,
      builder: (ctx) => Dialog(
        backgroundColor: sl.isDark ? const Color(0xFF1C2333) : Colors.white,
        insetPadding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 660),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (reg.isNotEmpty) ...[
                    Text('CITED BY THE AI',
                        style: TextStyle(color: sl.text3, fontSize: 10.5,
                            fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                    const SizedBox(height: 4),
                    Text(reg, style: TextStyle(color: sl.text1, fontSize: 14, fontWeight: FontWeight.w800)),
                    if (status.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(status,
                            style: TextStyle(
                                color: verified == true ? sl.greenText : sl.amberText,
                                fontSize: 11.5, fontWeight: FontWeight.w600)),
                      ),
                    if (regRef.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      _Details(refs: regRef, heading: 'What it says',
                          subject: '', excerptChars: 100000, sl: sl),
                    ],
                    const SizedBox(height: 14),
                  ],
                  if (refs.isNotEmpty)
                    _Details(refs: refs, heading: 'Statutory legal basis',
                        subject: '${hazard['name'] ?? ''}', excerptChars: 100000, sl: sl)
                  else if (legacy.isNotEmpty) ...[
                    Text('STATUTORY LEGAL BASIS',
                        style: TextStyle(color: sl.text3, fontSize: 10.5,
                            fontWeight: FontWeight.w800, letterSpacing: 0.6)),
                    const SizedBox(height: 4),
                    Text(legacy, style: TextStyle(color: sl.text2, fontSize: 12, height: 1.4)),
                  ],
                ]),
              ),
            ),
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                child: TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
