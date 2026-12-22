// lib/services/statutory_kb.dart
//
// ★ 2026-12-22 — PERMANENT STATUTORY KNOWLEDGE BASE (owner request).
//
// Every Act, rule, BIS standard, Ministry of Steel guideline and SAIL document
// in the "Safety Acts & rules" folder (50 documents), available to Ask AI, the
// photo hazard scan and Near Miss — OFFLINE and online.
//
// WHERE IT COMES FROM
//   Built-in   assets/kb/statutory_kb.json, shipped inside the app (APK and
//              web build). Always present, so the knowledge works with no
//              network at all. Rebuilt from the folder with
//              tools/kb/build_statutory_kb.py.
//   Published  An admin can publish a newer pack from Admin → Knowledge Base
//              without an app release. It goes to Supabase storage and its
//              version to master_data `statutory_kb_pack`. Phones (Android)
//              download it ONCE and keep it as a file, so it is offline too.
//              Web browsers cannot keep a 13 MB file in local storage (the
//              QuotaExceeded trap this app already hit), so on web the newer
//              pack is used whenever the device is online and the built-in
//              pack is the offline fallback.
//
// Searching is pure (statutory_kb_core.dart, tested on the VM). This file only
// loads, keeps and publishes the pack, and renders prompt context.

import 'dart:convert';
import 'dart:io' show File;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'admin_master_data.dart';
import 'statutory_kb_core.dart';
import 'supabase_service.dart';

export 'statutory_kb_core.dart';

class StatutoryKb {
  const StatutoryKb._();

  static const String asset = 'assets/kb/statutory_kb.json';
  static const String kMasterKey = 'statutory_kb_pack';
  static const String _kPrefsVersion = 'statutory_kb_published_version';
  static const String _kPrefsUrl = 'statutory_kb_published_url';
  static const String _fileName = 'statutory_kb_published.json';
  static const String _bucket = 'doc-library';

  static StatutoryPack? _pack;
  static Future<StatutoryPack?>? _loading;

  /// 'built-in' or 'published'. Shown in the admin panel.
  static String origin = '';

  /// Bumped whenever a different pack is loaded.
  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static StatutoryPack? get loaded => _pack;

  /// Load once; every caller shares the same future. Never throws — a failure
  /// to load leaves the AI features working without statutory context.
  static Future<StatutoryPack?> ensureLoaded() =>
      _pack != null ? Future.value(_pack) : (_loading ??= _load());

  /// Version of the pack shipped in this build ('2026.12.22-1').
  static String builtInVersion = '';

  static String _versionOf(String raw) =>
      RegExp(r'"version"\s*:\s*"([^"]+)"')
          .firstMatch(raw.length > 600 ? raw.substring(0, 600) : raw)
          ?.group(1) ??
      '';

  static Future<StatutoryPack?> _load() async {
    try {
      final builtRaw = await rootBundle.loadString(asset);
      builtInVersion = _versionOf(builtRaw);
      final prefs = await SharedPreferences.getInstance();
      final pubVer = prefs.getString(_kPrefsVersion) ?? '';
      // A published pack is used only while it is NEWER than the one in this
      // build — a later app release must not be shadowed by an old download.
      final published = pubVer.compareTo(builtInVersion) > 0
          ? await _loadPublished()
          : null;
      if (published != null) {
        _pack = published;
        origin = 'published';
      } else {
        _pack = await _parse(builtRaw);
        origin = 'built-in';
      }
      revision.value++;
      debugPrint('StatutoryKb: loaded $origin pack ${_pack!.version} — '
          '${_pack!.docCount} documents, ${_pack!.chunkCount} clauses');
    } catch (e) {
      debugPrint('StatutoryKb: load failed -> $e');
    } finally {
      _loading = null;
    }
    return _pack;
  }

  /// JSON parse off the UI thread on phones; web has no isolates.
  static Future<StatutoryPack> _parse(String raw) async {
    final map = kIsWeb
        ? jsonDecode(raw) as Map<String, dynamic>
        : await compute(_decode, raw);
    return StatutoryPack.fromJson(map);
  }

  static Map<String, dynamic> _decode(String raw) =>
      jsonDecode(raw) as Map<String, dynamic>;

  static Future<StatutoryPack?> _loadPublished() async {
    final prefs = await SharedPreferences.getInstance();
    final url = prefs.getString(_kPrefsUrl) ?? '';
    if (url.isEmpty) return null;
    try {
      String? raw;
      if (kIsWeb) {
        final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 25));
        if (r.statusCode == 200) raw = utf8.decode(r.bodyBytes);
      } else {
        final f = File('${(await getApplicationDocumentsDirectory()).path}/$_fileName');
        if (await f.exists()) raw = await f.readAsString();
      }
      if (raw == null) return null;
      return await _parse(raw);
    } catch (e) {
      debugPrint('StatutoryKb: published pack unavailable, using built-in -> $e');
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  //  CONTEXT FOR THE AI FEATURES
  // ═══════════════════════════════════════════════════════════════════════

  /// The user's plant state ('Jharkhand') from the plant master, so their own
  /// state Factories Rules rank first. '' for org-level users.
  static Future<String> stateFor(Map<String, dynamic>? user) async {
    if (user == null) return '';
    try {
      final plants = await AdminMasterData.getPlants();
      for (final key in ['plant', 'unit']) {
        final raw = (user[key]?.toString() ?? '').trim();
        if (raw.isEmpty) continue;
        final e = AdminMasterData.plantEntryFor(raw, plants);
        final st = (e?['state'] ?? '').trim();
        if (st.isNotEmpty && st != '—') return st;
      }
    } catch (_) {}
    return '';
  }

  static Future<List<SkbHit>> search(String query,
      {Map<String, dynamic>? user, int limit = 6}) async {
    final p = await ensureLoaded();
    if (p == null || query.trim().isEmpty) return const [];
    return p.search(query, state: await stateFor(user), limit: limit);
  }

  /// The prompt block (rules + topic guide + cited extracts), or '' when the
  /// pack is unavailable or nothing matches. [maxChars] is per extract.
  static Future<String> contextFor(
    String query, {
    Map<String, dynamic>? user,
    int limit = 6,
    int maxChars = 700,
    bool withTopics = true,
  }) async {
    try {
      final p = await ensureLoaded()
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
      if (p == null || query.trim().isEmpty) return '';
      final state = await stateFor(user);
      final hits = p.search(query, state: state, limit: limit);
      return p.render(hits,
          query: query, state: state, maxChars: maxChars, withTopics: withTopics);
    } catch (e) {
      debugPrint('StatutoryKb: context failed -> $e');
      return '';
    }
  }

  /// ★ Photo scan: after the AI has returned its hazards, attach to each one a
  /// `legalBasis` line from the pack — current law first, then the matching
  /// standard / guideline, the Factories Act as "earlier" cross-reference.
  /// Runs on the device, so it works for offline and cached results too, and
  /// it never changes the model's own `regulation` field (which the validator
  /// and RegulationCatalog still judge). Idempotent.
  static Future<void> attachLegalBasis(Map<String, dynamic> result,
      {String plant = ''}) async {
    try {
      final p = await ensureLoaded()
          .timeout(const Duration(seconds: 8), onTimeout: () => null);
      final hazards = result['hazards'];
      if (p == null || hazards is! List || hazards.isEmpty) return;
      final state = plant.isEmpty ? '' : await stateFor({'plant': plant});
      for (final raw in hazards) {
        if (raw is! Map) continue;
        // `legalRefs` (the popup details) is the marker: older results that
        // carry only the one-line `legalBasis` are enriched again.
        if (raw['legalRefs'] is List) continue;
        final name = '${raw['name'] ?? ''}';
        final text = '$name ${raw['description'] ?? ''} '
            '${raw['type'] ?? ''} ${raw['correctiveAction'] ?? ''}';
        final hits = p.legalBasisFor(text, name: name, state: state);
        raw['legalBasis'] = StatutoryPack.legalBasisLine(hits);
        raw['legalRefs'] = [
          for (final h in hits) StatutoryPack.refDetails(h, query: text),
        ];
        // The AI's own citation (e.g. "FA 1948 S14"), resolved to its clause
        // in the pack so the "i" next to it can show the actual text.
        final reg = '${raw['regulation'] ?? ''}'.trim();
        final regHit = reg.isEmpty ? null : p.lookupCitation(reg);
        if (regHit != null) {
          raw['regulationRef'] = StatutoryPack.refDetails(regHit, query: text);
        }
      }
    } catch (e) {
      debugPrint('StatutoryKb: legal basis skipped -> $e');
    }
  }

  /// One search, both uses: the prompt block and the hits (for on-screen
  /// sources and the offline answer). Ask AI calls this once per question.
  static Future<(String, List<SkbHit>)> lookup(
    String query, {
    Map<String, dynamic>? user,
    int limit = 6,
    int maxChars = 650,
  }) async {
    try {
      final p = await ensureLoaded()
          .timeout(const Duration(seconds: 12), onTimeout: () => null);
      if (p == null || query.trim().isEmpty) return ('', const <SkbHit>[]);
      final state = await stateFor(user);
      final hits = p.search(query, state: state, limit: limit);
      return (p.render(hits, query: query, state: state, maxChars: maxChars), hits);
    } catch (_) {
      return ('', const <SkbHit>[]);
    }
  }

  /// A plain-language answer built only from the pack, for when no AI model
  /// can be reached (offline). Lists the governing extracts with citations.
  static String offlineAnswer(String query, List<SkbHit> hits,
      {int maxItems = 4}) {
    if (hits.isEmpty) return '';
    // Shown to the user as fact with no model in between, so weak matches
    // (< 40% of the best) are left out entirely.
    final top = hits.map((h) => h.score).reduce((a, b) => a > b ? a : b);
    final ordered =
        StatutoryPack.ordered(hits.where((h) => h.score >= top * 0.4).toList());
    // Answer-first: the clause text, then its short reference. No banner,
    // no document titles or legal-force labels (those are in Sources).
    final b = StringBuffer();
    for (var i = 0; i < ordered.length && i < maxItems; i++) {
      final h = ordered[i];
      b
        ..writeln(StatutoryPack.excerpt(h.text, query, 300))
        ..writeln('[${StatutoryPack.shortCitation(h)}]\n');
    }
    if (ordered.any((h) => h.doc.isRepealedAct)) {
      b.writeln('Note: the Factories Act 1948 was repealed on 21-11-2025 by the '
          'OSH Code 2020; its sections are shown for cross-reference.');
    }
    return b.toString();
  }

  /// Source rows in the shape the chat's "Based on … sources" list renders.
  static List<Map<String, dynamic>> asSources(List<SkbHit> hits) => [
        for (final h in hits)
          {
            'title': h.doc.title,
            'sopNumber': h.citation,
            'source': 'statutory_kb',
            'snippet': StatutoryPack.excerpt(h.text, '', 200),
          },
      ];

  // ═══════════════════════════════════════════════════════════════════════
  //  PUBLISHED UPDATES
  // ═══════════════════════════════════════════════════════════════════════

  /// Background check at start-up: if the admin has published a newer pack,
  /// fetch it (and on phones keep it as a file), then switch to it.
  static Future<void> checkForUpdate() async {
    if (!SupabaseService.isReady) return;
    try {
      final row = await Supabase.instance.client
          .from('master_data')
          .select('value')
          .eq('key', kMasterKey)
          .maybeSingle();
      final v = row?['value'];
      final meta = v is String ? jsonDecode(v) : v;
      if (meta is! Map) return;
      final version = '${meta['version'] ?? ''}';
      final url = '${meta['url'] ?? ''}';
      if (version.isEmpty || url.isEmpty) return;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(_kPrefsVersion) == version &&
          origin == 'published') {
        return;
      }
      await ensureLoaded();
      if (version.compareTo(builtInVersion) <= 0) {
        return; // this build already carries the same or a newer pack
      }
      if (!kIsWeb) {
        final r = await http.get(Uri.parse(url)).timeout(const Duration(seconds: 90));
        if (r.statusCode != 200) return;
        final raw = utf8.decode(r.bodyBytes);
        await _parse(raw); // validate before keeping it
        final f = File('${(await getApplicationDocumentsDirectory()).path}/$_fileName');
        await f.writeAsString(raw, flush: true);
      }
      await prefs.setString(_kPrefsUrl, url);
      await prefs.setString(_kPrefsVersion, version);
      _pack = null;
      await ensureLoaded();
    } catch (e) {
      debugPrint('StatutoryKb: update check failed -> $e');
    }
  }

  /// Validate a pack file and publish it to every device. Returns null on
  /// success, or the reason it was refused.
  static Future<String?> publish(Uint8List bytes, String actor) async {
    StatutoryPack pack;
    try {
      pack = StatutoryPack.fromJson(
          jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>);
    } catch (e) {
      return 'This file is not a Safety Lens knowledge pack '
          '(build it with tools/kb/build_statutory_kb.py). $e';
    }
    if (!SupabaseService.isReady) {
      return 'The cloud is not reachable, so the pack cannot be published now.';
    }
    await ensureLoaded();
    if (pack.version.compareTo(builtInVersion) <= 0) {
      return 'This pack (${pack.version}) is not newer than the one built into '
          'the app ($builtInVersion). Rebuild it from the folder first.';
    }
    try {
      final path = 'kb/statutory_kb_${pack.version}_'
          '${DateTime.now().millisecondsSinceEpoch}.json';
      final st = Supabase.instance.client.storage.from(_bucket);
      await st.uploadBinary(path, bytes,
          fileOptions: const FileOptions(
              upsert: true, contentType: 'application/json'));
      final url = st.getPublicUrl(path);
      final ok = await SupabaseService.setMasterData(kMasterKey, {
        'version': pack.version,
        'url': url,
        'size': bytes.length,
        'docs': pack.docCount,
        'chunks': pack.chunkCount,
        'publishedBy': actor,
        'publishedAt': DateTime.now().toIso8601String(),
      });
      if (!ok) return 'Uploaded, but the version record could not be saved.';
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_kPrefsVersion);
      await checkForUpdate();
      return null;
    } catch (e) {
      return 'Upload failed: $e';
    }
  }

  /// Back to the pack shipped with the app (this device only).
  static Future<void> useBuiltIn() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPrefsUrl);
    await prefs.remove(_kPrefsVersion);
    if (!kIsWeb) {
      try {
        final f = File('${(await getApplicationDocumentsDirectory()).path}/$_fileName');
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
    _pack = null;
    await ensureLoaded();
  }
}
