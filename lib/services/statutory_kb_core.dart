// lib/services/statutory_kb_core.dart
//
// ★ 2026-12-22 — STATUTORY KNOWLEDGE PACK: the pure search engine.
//
// The pack (assets/kb/statutory_kb.json, built by
// tools/kb/build_statutory_kb.py from the "Safety Acts & rules" folder) holds
// all 50 documents of that folder split clause by clause, with each document's
// legal force and status, the folder's topic map and precedence rules, and a
// BM25 inverted index. This file searches it. No Flutter imports, so the
// plain-VM test (tools/statutory_kb_test.dart) runs it against the real pack.
//
// CITATION POLICY (owner decision 2026-12-22): the OSH Code 2020 and the
// OSHWC (Central) Rules 2026 are cited FIRST as the current law; the repealed
// Factories Act 1948 is shown only as a cross-reference ("earlier FA 1948
// s.x"). Search therefore guarantees a current-law extract when one is
// relevant, and the rendered block lists current law before legacy.
//
// PLANT AWARENESS: state Factories Rules are boosted for the user's own state
// (Bokaro → Bihar rules, Bhilai → MP rules …) and pushed down for other
// states, so a Salem user is not told what the West Bengal rules say.

import 'dart:math' as math;

/// Tokenizer. MUST match `tokens()` in tools/kb/build_statutory_kb.py, or the
/// query terms will not meet the index terms. Checked by the VM test.
class SkbText {
  const SkbText._();

  static const Set<String> stop = {
    'a', 'an', 'the', 'and', 'or', 'of', 'to', 'in', 'on', 'for', 'by', 'with',
    'from', 'at', 'as', 'is', 'are', 'was', 'were', 'be', 'been', 'being',
    'this', 'that', 'these', 'those', 'it', 'its', 'shall', 'may', 'any',
    'such', 'which', 'who', 'whom', 'whose', 'than', 'then', 'there', 'their',
    'them', 'they', 'he', 'she', 'his', 'her', 'not', 'no', 'nor', 'but', 'if',
    'so', 'into', 'upon', 'under', 'over', 'also', 'other', 'all', 'each',
    'every', 'within', 'without', 'where', 'when', 'what', 'how', 'per', 'etc',
    'said', 'made', 'make', 'same', 'case', 'cases', 'section', 'sections',
    'rule', 'rules', 'clause', 'sub', 'provided', 'provision', 'provisions',
    'thereof', 'therein', 'hereby', 'herein', 'whereas', 'namely', 'including',
    'include', 'includes', 'order', 'act',
  };

  static String stem(String t) {
    if (t.length > 4 && t.endsWith('ies')) return '${t.substring(0, t.length - 3)}y';
    if (t.length > 5 && t.endsWith('ing')) return t.substring(0, t.length - 3);
    if (t.length > 4 && t.endsWith('ed')) return t.substring(0, t.length - 2);
    if (t.length > 3 && t.endsWith('s') && !t.endsWith('ss')) {
      return t.substring(0, t.length - 1);
    }
    return t;
  }

  static final RegExp _tok = RegExp(r'[a-z0-9]+');
  static final RegExp _digits = RegExp(r'^[0-9]+$');

  static List<String> tokens(String s) {
    final out = <String>[];
    for (final m in _tok.allMatches(s.toLowerCase())) {
      final t = m.group(0)!;
      if (t.length < 2 || stop.contains(t)) continue;
      if (t.length > 4 && _digits.hasMatch(t)) continue;
      out.add(stem(t));
    }
    return out;
  }
}

class SkbDoc {
  final String id, title, issuer, version, force, status, quality, notes;
  const SkbDoc({
    required this.id,
    required this.title,
    this.issuer = '',
    this.version = '',
    this.force = '',
    this.status = 'current',
    this.quality = '',
    this.notes = '',
  });

  factory SkbDoc.fromJson(Map m) => SkbDoc(
        id: '${m['id'] ?? ''}',
        title: '${m['title'] ?? ''}',
        issuer: '${m['issuer'] ?? ''}',
        version: '${m['version'] ?? ''}',
        force: '${m['force'] ?? ''}',
        status: '${m['status'] ?? 'current'}',
        quality: '${m['quality'] ?? ''}',
        notes: '${m['notes'] ?? ''}',
      );

  bool get isCurrentLaw => id == 'OSH-2020' || id == 'OSHWC-CR-2026';
  bool get isRepealedAct => id == 'FA-1948' || id == 'FA-1948-B';
  bool get noisy => quality.toLowerCase().contains('noisy') ||
      quality.toLowerCase().contains('scanned') ||
      quality.toLowerCase().contains('fair ocr');

  /// Order in which extracts are listed for the model (current law first).
  int get tier {
    if (isCurrentLaw) return 0;
    if (force == 'S' && status != 'repealed' && status != 'superseded') return 1;
    if (isRepealedAct) return 2;
    if (force == 'B') return 3;
    if (force == 'G' || force == 'M') return 4;
    if (force == 'C') return 5;
    return 6;
  }

  /// Short legal-force label shown beside each extract.
  String get label {
    final f = switch (force) {
      'S' => 'statute / statutory rules',
      'M' => 'model rules (not binding by itself)',
      'B' => 'BIS standard',
      'G' => 'Government / sector guideline',
      'C' => 'SAIL / plant document',
      'T' => 'training material (informative)',
      'F' => 'foreign reference (informative)',
      _ => 'reference',
    };
    final s = switch (status) {
      'repealed' => isRepealedAct
          ? 'REPEALED 21-11-2025 by OSH Code 2020 — legacy cross-reference only'
          : 'repealed',
      'superseded' => 'SUPERSEDED — historical comparison only',
      'saved' => 'saved only where not contrary to the OSH Code',
      _ => 'current',
    };
    return '$f; $s';
  }
}

class SkbTopic {
  final String topic, statutory, standards;
  final List<String> keys;
  const SkbTopic(this.topic, this.statutory, this.standards, this.keys);
}

class SkbHit {
  final SkbDoc doc;
  final String ref;
  final int page;
  final String text;
  final double score;
  const SkbHit(this.doc, this.ref, this.page, this.text, this.score);

  /// The clause part of the reference without the "(contd.)" marker.
  String get clause => ref.replaceAll(' (contd.)', '').trim();

  /// `[DOC-ID, clause, PDF p.n]` — the folder's citation format.
  /// Page 0 = a text version with no PDF pages (OSH Code, OSHWC Rules).
  String get citation => '[${doc.id}'
      '${clause.isEmpty ? '' : ', ${_shortClause(clause)}'}'
      '${page > 0 ? ', PDF p.$page' : ''}]';

  /// Diversity key: one Ministry of Steel book holds 25 or 16 separate
  /// guidelines, so each SG-xx counts as its own document.
  String get diversityKey {
    final sg = RegExp(r'^SG-\d{2}').firstMatch(ref);
    return sg == null ? doc.id : '${doc.id}/${sg.group(0)}';
  }

  static String _shortClause(String c) {
    // "s.21 Fencing of machinery" → keep; trim very long OCR headings.
    return c.length <= 70 ? c : '${c.substring(0, 67)}…';
  }
}

class StatutoryPack {
  final int format;
  final String version, built, source, precedence;
  final List<SkbDoc> docs;
  final List<SkbTopic> topics;
  final Map<String, String> stateToRules;
  final Set<String> stateRules;
  final Map<String, double> forceWeight;
  final List<List<dynamic>> _chunks; // [docIdx, ref, page, text]
  final List<int> _lens;
  final Map<String, String> _index; // term -> "d[:tf],d[:tf]…" (delta-coded)
  final Map<String, List<int>> _decoded = {};
  late final double _avgLen;

  StatutoryPack._({
    required this.format,
    required this.version,
    required this.built,
    required this.source,
    required this.precedence,
    required this.docs,
    required this.topics,
    required this.stateToRules,
    required this.stateRules,
    required this.forceWeight,
    required List<List<dynamic>> chunks,
    required List<int> lens,
    required Map<String, String> index,
  })  : _chunks = chunks,
        _lens = lens,
        _index = index {
    _avgLen = _lens.isEmpty
        ? 1
        : _lens.fold<int>(0, (s, l) => s + l) / _lens.length;
  }

  /// Throws [FormatException] on anything that is not a format-1 pack, so a
  /// wrong file can never replace a working pack (Admin → publish validates
  /// with this before uploading).
  factory StatutoryPack.fromJson(Map<String, dynamic> m) {
    if (m['format'] != 1) {
      throw const FormatException('Not a Safety Lens knowledge pack (format 1).');
    }
    final chunks = (m['chunks'] as List).cast<List<dynamic>>();
    final lens = (m['lens'] as List).map((e) => (e as num).toInt()).toList();
    if (chunks.isEmpty || chunks.length != lens.length) {
      throw const FormatException('Knowledge pack is empty or damaged.');
    }
    return StatutoryPack._(
      format: 1,
      version: '${m['version'] ?? ''}',
      built: '${m['built'] ?? ''}',
      source: '${m['source'] ?? ''}',
      precedence: '${m['precedence'] ?? ''}',
      docs: (m['docs'] as List).map((d) => SkbDoc.fromJson(d as Map)).toList(),
      topics: ((m['topics'] as List?) ?? const [])
          .map((t) => SkbTopic(
                '${t['topic']}',
                '${t['statutory']}',
                '${t['standards']}',
                ((t['keys'] as List?) ?? const []).map((e) => '$e').toList(),
              ))
          .toList(),
      stateToRules: ((m['stateToRules'] as Map?) ?? const {})
          .map((k, v) => MapEntry('$k'.toLowerCase(), '$v')),
      stateRules: ((m['stateRules'] as List?) ?? const []).map((e) => '$e').toSet(),
      forceWeight: ((m['forceWeight'] as Map?) ?? const {})
          .map((k, v) => MapEntry('$k', (v as num).toDouble())),
      chunks: chunks,
      lens: lens,
      index: ((m['index'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', '$v')),
    );
  }

  int get chunkCount => _chunks.length;
  int get docCount => docs.length;

  /// Saved state Factories Rules for a state name ('Jharkhand' → 'BFR-1950').
  String rulesForState(String state) {
    final s = state.trim().toLowerCase();
    for (final e in stateToRules.entries) {
      if (s.contains(e.key)) return e.value;
    }
    return '';
  }

  List<int> _postings(String term) => _decoded.putIfAbsent(term, () {
        final raw = _index[term];
        if (raw == null || raw.isEmpty) return const [];
        final out = <int>[];
        var prev = 0;
        for (final part in raw.split(',')) {
          final c = part.indexOf(':');
          final d = int.parse(c < 0 ? part : part.substring(0, c));
          final tf = c < 0 ? 1 : int.parse(part.substring(c + 1));
          prev += d;
          out..add(prev)..add(tf);
        }
        return out;
      });

  double _docWeight(SkbDoc d, String ownStateRules) {
    var w = forceWeight[d.force] ?? 0.6;
    if (d.status == 'superseded') w *= 0.5;
    if (d.id == 'FA-1948-B') w *= 0.5; // older duplicate edition of FA-1948
    if (d.isRepealedAct) w *= 0.8;
    if (d.isCurrentLaw) w *= 1.1;
    if (d.noisy) w *= 0.85;
    if (stateRules.contains(d.id)) {
      if (ownStateRules.isEmpty) {
        w *= 0.55;
      } else {
        w *= d.id == ownStateRules ? 1.15 : 0.3;
      }
    }
    return w;
  }

  /// BM25 search.
  ///
  /// [state] is the user's plant state ('Jharkhand'); '' for org-level.
  /// At most [perDoc] extracts per document, so one long rulebook cannot
  /// fill every slot. When [ensureCurrentLaw] and a relevant OSH Code /
  /// OSHWC Rules extract exists, one is always included.
  List<SkbHit> search(
    String query, {
    String state = '',
    int limit = 6,
    int perDoc = 2,
    bool ensureCurrentLaw = true,
  }) {
    final q = SkbText.tokens(query).toSet().toList();
    if (q.isEmpty) return const [];
    final n = _chunks.length;
    final own = rulesForState(state);
    final scores = <int, double>{};
    const k1 = 1.2, b = 0.75;
    for (final t in q) {
      final p = _postings(t);
      if (p.isEmpty) continue;
      final df = p.length ~/ 2;
      final idf = math.log(1 + (n - df + 0.5) / (df + 0.5));
      for (var i = 0; i < p.length; i += 2) {
        final ci = p[i], tf = p[i + 1];
        final norm = tf * (k1 + 1) / (tf + k1 * (1 - b + b * _lens[ci] / _avgLen));
        scores[ci] = (scores[ci] ?? 0) + idf * norm;
      }
    }
    if (scores.isEmpty) return const [];
    // The folder's topic map says where to look first (height → SG-02/SG-11,
    // electrical → CEA-2023/IS3043 …); sources it names for a matching topic
    // get a lift.
    final favoured = <String>{};
    for (final t in topicsFor(query)) {
      final txt = '${t.statutory} ${t.standards}';
      for (final m in RegExp(r'SG-\d{2}').allMatches(txt)) {
        favoured.add(m.group(0)!);
      }
      for (final d in docs) {
        if (txt.contains(d.id)) favoured.add(d.id);
      }
    }
    // Coverage + reference bonus + legal weight.
    final ranked = <MapEntry<int, double>>[];
    for (final e in scores.entries) {
      final c = _chunks[e.key];
      final doc = docs[(c[0] as num).toInt()];
      final refToks = SkbText.tokens('${c[1]}').toSet();
      final refHits = q.where(refToks.contains).length;
      var s = e.value * _docWeight(doc, own);
      if (refHits > 0) s *= 1 + 0.25 * refHits;
      if (favoured.isNotEmpty) {
        final sg = RegExp(r'^SG-\d{2}').firstMatch('${c[1]}')?.group(0);
        if ((sg != null && favoured.contains(sg)) ||
            (sg == null && favoured.contains(doc.id))) {
          s *= 1.35;
        }
      }
      ranked.add(MapEntry(e.key, s));
    }
    ranked.sort((a, b) => b.value.compareTo(a.value));

    final perDocCount = <String, int>{};
    final picked = <MapEntry<int, double>>[];
    for (final e in ranked) {
      final di = (_chunks[e.key][0] as num).toInt();
      final sg = RegExp(r'^SG-\d{2}').firstMatch('${_chunks[e.key][1]}');
      final key = sg == null ? '$di' : '$di/${sg.group(0)}';
      if ((perDocCount[key] ?? 0) >= perDoc) continue;
      perDocCount[key] = (perDocCount[key] ?? 0) + 1;
      picked.add(e);
      if (picked.length >= limit) break;
    }
    if (ensureCurrentLaw && picked.isNotEmpty &&
        !picked.any((e) => docs[(_chunks[e.key][0] as num).toInt()].isCurrentLaw)) {
      final top = picked.first.value;
      for (final e in ranked) {
        final d = docs[(_chunks[e.key][0] as num).toInt()];
        if (!d.isCurrentLaw) continue;
        if (e.value >= top * 0.35) {
          if (picked.length >= limit) picked.removeLast();
          picked.add(e);
        }
        break;
      }
    }
    return [
      for (final e in picked)
        SkbHit(
          docs[(_chunks[e.key][0] as num).toInt()],
          '${_chunks[e.key][1]}',
          (_chunks[e.key][2] as num).toInt(),
          '${_chunks[e.key][3]}',
          e.value,
        ),
    ];
  }

  /// Legal basis for ONE hazard, for the scan report: at most [limit]
  /// extracts that match the hazard strongly (≥ 45% of the best score), in the
  /// owner's citation order — current law (OSH Code / OSHWC Rules) first, then
  /// other statute, standards and guidelines, and the repealed Factories Act
  /// last as a cross-reference. Weak matches are dropped rather than shown:
  /// this line is displayed as fact, not handed to a model to judge.
  List<SkbHit> legalBasisFor(String hazardText,
      {String state = '', int limit = 3}) {
    final hits = search(hazardText, state: state, limit: 8, perDoc: 1);
    if (hits.isEmpty) return const [];
    final top = hits.map((h) => h.score).reduce(math.max);
    // Current law first, then by relevance, the repealed Act last. Sorting
    // by legal rank alone put an unrelated statute ahead of the right guideline.
    int band(SkbHit h) => h.doc.isCurrentLaw ? 0 : (h.doc.isRepealedAct ? 2 : 1);
    final strong = hits
        .where((h) => h.score >= top * 0.55)
        .where((h) => h.doc.force != 'F' && h.doc.force != 'T')
        .where((h) => h.doc.status != 'superseded')
        .toList()
      ..sort((a, b) {
        final t = band(a).compareTo(band(b));
        return t != 0 ? t : b.score.compareTo(a.score);
      });
    final out = <SkbHit>[];
    for (final h in strong) {
      if (h.doc.id == 'FA-1948-B') continue;
      out.add(h);
      if (out.length >= limit) break;
    }
    return out;
  }

  /// One-line rendering of [legalBasisFor] for the report / PDF.
  static String legalBasisLine(List<SkbHit> hits) => hits
      .map((h) => h.doc.isRepealedAct ? 'earlier ${h.citation}' : h.citation)
      .join(' · ');

  /// Whether [citation] names a document in the pack AND a clause that exists
  /// in it ("OSH-2020 s.22", "[MOS-SG-2019, SG-02 cl.3.4]", "CEA-2023 reg.43",
  /// "IS 9474 cl.3.2"). A document id alone is not enough.
  bool containsCitation(String citation) {
    final c = citation.toUpperCase().replaceAll(RegExp(r'\s+'), ' ');
    SkbDoc? doc;
    var di = -1;
    for (var i = 0; i < docs.length; i++) {
      final id = docs[i].id;
      final loose = id.replaceAll('-', ' ');
      if ((c.contains(id) || c.contains(loose)) &&
          (doc == null || id.length > doc.id.length)) {
        doc = docs[i];
        di = i;
      }
    }
    if (doc == null) {
      // "IS 9474" / "IS9474:1980" → IS9474-1980
      final m = RegExp(r'IS\s*:?\s*(\d{3,5})').firstMatch(c);
      if (m != null) {
        for (var i = 0; i < docs.length; i++) {
          if (docs[i].id.startsWith('IS${m.group(1)}')) {
            doc = docs[i];
            di = i;
            break;
          }
        }
      }
    }
    if (doc == null) return false;
    // Parse the clause from what is left once the document id is removed —
    // otherwise "MOS-SG-2019" reads as guideline SG-20.
    final rest = c
        .replaceAll(doc.id, ' ')
        .replaceAll(doc.id.replaceAll('-', ' '), ' ')
        .replaceAll(RegExp(r'IS\s*:?\s*\d{3,5}(\s*[:(]\s*\d{4}\)?)?'), ' ');
    final sg = RegExp(r'SG[-/ ]?(\d{2})').firstMatch(rest)?.group(1);
    final cl = RegExp(r'\b(S|R|REG|CL|SEC|SECTION|RULE|CLAUSE)\.?\s*(\d+[A-Z]?(?:\.\d+)*)')
        .firstMatch(rest);
    final want = cl?.group(2);
    if (sg == null && want == null) return false;
    for (final ch in _chunks) {
      if ((ch[0] as num).toInt() != di) continue;
      final ref = '${ch[1]}'.toUpperCase();
      if (sg != null && !ref.startsWith('SG-$sg')) continue;
      if (want == null) return true;
      if (RegExp('(S|R|REG|CL)\\.${RegExp.escape(want)}(\\b|\\s|\$|\\.)').hasMatch(ref)) {
        return true;
      }
    }
    return false;
  }

  /// Topic-map rows ("where to look first") that match the query.
  List<SkbTopic> topicsFor(String query, {int limit = 2}) {
    final q = SkbText.tokens(query).toSet();
    final scored = <(SkbTopic, int)>[];
    for (final t in topics) {
      final h = t.keys.toSet().where(q.contains).length;
      if (h > 0) scored.add((t, h));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored.take(limit).map((e) => e.$1).toList();
  }

  /// The best [maxChars] window of [text] for [query]: the window starting a
  /// little before the first occurrence of the query's rarest matching term.
  static String excerpt(String text, String query, int maxChars) {
    final flat = text.replaceAll(RegExp(r'\s*\n\s*'), ' ').trim();
    if (flat.length <= maxChars) return flat;
    final lower = flat.toLowerCase();
    var at = -1;
    for (final t in SkbText.tokens(query)) {
      final i = lower.indexOf(t);
      if (i >= 0 && (at < 0 || i < at)) at = i;
    }
    var start = at < 0 ? 0 : math.max(0, at - maxChars ~/ 4);
    if (start + maxChars > flat.length) start = math.max(0, flat.length - maxChars);
    final s = flat.substring(start, start + maxChars);
    return '${start > 0 ? '…' : ''}$s…';
  }

  /// Display / prompt order (owner's citation rule): current law first WHEN it
  /// matches well (≥ 50% of the best score), then by relevance, the repealed
  /// Factories Act last. A weakly-matching OSH Code extract is kept for the
  /// model to weigh but not put at the top as if it governed.
  static List<SkbHit> ordered(List<SkbHit> hits) {
    if (hits.isEmpty) return hits;
    final top = hits.map((h) => h.score).reduce(math.max);
    int band(SkbHit h) => h.doc.isCurrentLaw && h.score >= top * 0.5
        ? 0
        : (h.doc.isRepealedAct ? 2 : 1);
    return [...hits]..sort((a, b) {
        final t = band(a).compareTo(band(b));
        return t != 0 ? t : b.score.compareTo(a.score);
      });
  }

  /// The block injected into an AI prompt.
  String render(
    List<SkbHit> hits, {
    required String query,
    String state = '',
    int maxChars = 700,
    bool withTopics = true,
  }) {
    if (hits.isEmpty) return '';
    final sorted = StatutoryPack.ordered(hits);
    final own = rulesForState(state);
    final b = StringBuffer()
      ..writeln('═══ STATUTORY KNOWLEDGE BASE — Safety Acts & rules '
          '(${docs.length} documents, pack $version) ═══')
      ..writeln('CITATION RULES:')
      ..writeln('• Cite in the form [DOC-ID, clause, PDF p.n] using ONLY the extracts below '
          'for legal references. If none applies, say the point is not covered by the '
          'knowledge base rather than inventing a section number.')
      ..writeln('• The OSH Code 2020 (OSH-2020) and OSHWC (Central) Rules 2026 are the CURRENT '
          'law (in force 21-11-2025). Cite them FIRST. The Factories Act 1948 is repealed: '
          'mention it only as a cross-reference, e.g. "OSH-2020 s.x (earlier FA 1948 s.y)".')
      ..writeln('• State Factories Rules are saved only where not contrary to the OSH Code'
          '${own.isEmpty ? '' : '; the user\'s state rules are $own'}.')
      ..writeln('• Precedence: ${precedence}');
    if (withTopics) {
      final tps = topicsFor(query);
      if (tps.isNotEmpty) {
        b.writeln('TOPIC GUIDE (where the folder says to look first):');
        for (final t in tps) {
          b.writeln('• ${t.topic}: statutory — ${_plain(t.statutory)}; '
              'standards/guidelines — ${_plain(t.standards)}');
        }
      }
    }
    b.writeln('EXTRACTS:');
    for (var i = 0; i < sorted.length; i++) {
      final h = sorted[i];
      b
        ..writeln('[${i + 1}] ${h.citation} — ${h.doc.title} (${h.doc.label}'
            '${h.doc.noisy ? '; OCR text — verify numbers' : ''})')
        ..writeln('    "${excerpt(h.text, query, maxChars)}"');
    }
    b.writeln('═══ END STATUTORY KNOWLEDGE BASE ═══');
    return b.toString();
  }

  static String _plain(String s) => s.replaceAll('**', '').trim();
}
