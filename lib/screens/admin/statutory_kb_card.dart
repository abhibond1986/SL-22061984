// lib/screens/admin/statutory_kb_card.dart
//
// ★ 2026-12-22 — Admin → Knowledge Base → "Statutory knowledge base" card.
//
// Shows the permanent knowledge pack built from the "Safety Acts & rules"
// folder (which pack is active, how many documents and clauses), lists every
// document with its legal force and status, lets the admin TRY a question to
// see exactly which clauses the AI will be given, and publishes a newer pack
// (built with tools/kb/build_statutory_kb.py) to every device.

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../../main.dart';
import '../../services/statutory_kb.dart';

class StatutoryKbCard extends StatefulWidget {
  const StatutoryKbCard({super.key, required this.actor});
  final String actor;

  @override
  State<StatutoryKbCard> createState() => _StatutoryKbCardState();
}

class _StatutoryKbCardState extends State<StatutoryKbCard> {
  static const _accent = Color(0xFF1565C0);
  final _q = TextEditingController();
  List<SkbHit> _hits = const [];
  bool _busy = false;
  bool _showDocs = false;
  String? _msg;
  bool _msgError = false;

  @override
  void initState() {
    super.initState();
    StatutoryKb.revision.addListener(_refresh);
    StatutoryKb.ensureLoaded().then((_) => _refresh());
  }

  @override
  void dispose() {
    StatutoryKb.revision.removeListener(_refresh);
    _q.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  Future<void> _try() async {
    final hits = await StatutoryKb.search(_q.text, limit: 6);
    if (mounted) setState(() => _hits = hits);
  }

  Future<void> _publish() async {
    final res = await FilePicker.platform.pickFiles(
        type: FileType.custom, allowedExtensions: const ['json'], withData: true);
    final bytes = res?.files.firstOrNull?.bytes;
    if (bytes == null) return;
    setState(() {
      _busy = true;
      _msg = null;
    });
    final err = await StatutoryKb.publish(bytes, widget.actor);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _msg = err ??
          'Published pack ${StatutoryKb.loaded?.version}. Phones download it once '
              'and keep it offline; browsers use it whenever online.';
      _msgError = err != null;
    });
  }

  Future<void> _builtIn() async {
    setState(() => _busy = true);
    await StatutoryKb.useBuiltIn();
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final sl = SL.of(context);
    final p = StatutoryKb.loaded;
    return Container(
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: sl.isDark ? const Color(0xFF252840) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _accent.withOpacity(0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.gavel_rounded, color: sl.isDark ? const Color(0xFF93C5FD) : _accent, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text('Statutory knowledge base — Safety Acts & rules',
                style: TextStyle(color: sl.text1, fontSize: 13.5, fontWeight: FontWeight.w800)),
          ),
          _chip(sl, p == null ? 'Loading…' : (StatutoryKb.origin == 'published' ? 'Published' : 'Built-in'),
              p == null ? sl.text3 : sl.greenText),
        ]),
        const SizedBox(height: 6),
        Text(
            'Permanent knowledge used by Ask AI, the photo hazard scan (legal basis '
            'per hazard) and Near Miss — on the device, so it works offline. '
            'Current law (OSH Code 2020, OSHWC Rules 2026) is cited first; the '
            'Factories Act 1948 only as a cross-reference.',
            style: TextStyle(color: sl.text3, fontSize: 12, height: 1.4)),
        const SizedBox(height: 12),
        if (p != null)
          Wrap(spacing: 8, runSpacing: 8, children: [
            _stat(sl, 'Documents', '${p.docCount}'),
            _stat(sl, 'Clauses indexed', '${p.chunkCount}'),
            _stat(sl, 'Pack version', p.version),
            _stat(sl, 'Built into app', StatutoryKb.builtInVersion),
          ]),
        const SizedBox(height: 12),
        // ── Try a question ──
        Row(children: [
          Expanded(
            child: TextField(
              controller: _q,
              onSubmitted: (_) => _try(),
              style: TextStyle(color: sl.text1, fontSize: 13),
              decoration: InputDecoration(
                isDense: true,
                hintText: 'Try it: e.g. "confined space entry gas test"',
                hintStyle: TextStyle(color: sl.text4, fontSize: 12.5),
                prefixIcon: const Icon(Icons.search, size: 18),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
              ),
            ),
          ),
          const SizedBox(width: 8),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: _accent, foregroundColor: Colors.white),
            onPressed: _try,
            child: const Text('Search'),
          ),
        ]),
        for (final h in _hits)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(h.citation,
                  style: TextStyle(color: sl.text1, fontSize: 12.5, fontWeight: FontWeight.w700)),
              Text('${h.doc.title} · ${h.doc.label}',
                  style: TextStyle(color: sl.text3, fontSize: 11.5)),
              Text(StatutoryPack.excerpt(h.text, _q.text, 260),
                  style: TextStyle(color: sl.text2, fontSize: 12, height: 1.35)),
            ]),
          ),
        if (_hits.isEmpty && _q.text.trim().isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('No matching clause.', style: TextStyle(color: sl.text3, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        // ── Documents ──
        InkWell(
          onTap: () => setState(() => _showDocs = !_showDocs),
          child: Row(children: [
            Icon(_showDocs ? Icons.expand_less : Icons.expand_more, size: 18, color: sl.text3),
            const SizedBox(width: 4),
            Text(_showDocs ? 'Hide documents' : 'Show all ${p?.docCount ?? ''} documents',
                style: TextStyle(color: sl.text2, fontSize: 12.5, fontWeight: FontWeight.w600)),
          ]),
        ),
        if (_showDocs && p != null)
          for (final d in [...p.docs]..sort((a, b) {
              final t = a.tier.compareTo(b.tier);
              return t != 0 ? t : a.id.compareTo(b.id);
            }))
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                SizedBox(
                  width: 128,
                  child: Text(d.id,
                      style: TextStyle(color: sl.text1, fontSize: 11.5, fontWeight: FontWeight.w700)),
                ),
                Expanded(
                  child: Text('${d.title}\n${d.label}${d.noisy ? ' · OCR text' : ''}',
                      style: TextStyle(color: sl.text3, fontSize: 11.5, height: 1.3)),
                ),
              ]),
            ),
        const SizedBox(height: 12),
        // ── Publish ──
        Wrap(spacing: 8, runSpacing: 8, children: [
          OutlinedButton.icon(
            onPressed: _busy ? null : _publish,
            icon: _busy
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.cloud_upload_outlined, size: 16),
            label: const Text('Publish newer pack'),
          ),
          if (StatutoryKb.origin == 'published')
            TextButton(
              onPressed: _busy ? null : _builtIn,
              child: const Text('Use built-in pack on this device'),
            ),
        ]),
        const SizedBox(height: 6),
        Text(
            'To update: add or replace files in the Safety Acts & rules folder, rebuild '
            'its _SkillIndex, run tools/kb/build_statutory_kb.py, then publish the '
            'resulting statutory_kb.json here (or ship it in the next release).',
            style: TextStyle(color: sl.text4, fontSize: 11, height: 1.4)),
        if (_msg != null) ...[
          const SizedBox(height: 8),
          Text(_msg!,
              style: TextStyle(
                  color: _msgError ? sl.redText : sl.greenText,
                  fontSize: 12, fontWeight: FontWeight.w600)),
        ],
      ]),
    );
  }

  Widget _chip(SL sl, String t, Color c) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(
            color: c.withOpacity(0.10),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: c.withOpacity(0.35))),
        child: Text(t, style: TextStyle(color: c, fontSize: 10.5, fontWeight: FontWeight.w700)));

  Widget _stat(SL sl, String label, String value) => Container(
        padding: const EdgeInsets.fromLTRB(10, 7, 10, 7),
        decoration: BoxDecoration(
          color: _accent.withOpacity(sl.isDark ? 0.16 : 0.06),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: TextStyle(color: sl.text3, fontSize: 11)),
          Text(value, style: TextStyle(color: sl.text1, fontSize: 13.5, fontWeight: FontWeight.w800)),
        ]),
      );
}
