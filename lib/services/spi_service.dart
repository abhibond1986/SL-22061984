// lib/services/spi_service.dart
//
// ★ 2026-12-22 — storage for the ADMIN-ONLY SPI v5 testing module.
//
// Two things are kept, both in master_data so they follow the admin across
// devices with no new table or migration (the same reason MAMR uses it):
//
//   spi_v5_docs     list of SPI documents the admin has uploaded (methodology,
//                   calculator workbook, MAMR format …). The FILE goes to the
//                   existing `doc-library` storage bucket under `spi/`; only
//                   its name, size, link and uploader are in master_data.
//   spi_v5_entries  department-month scorecards saved from the calculator.
//
// NOT pulled by the normal master-data sync on purpose: this is a testing
// feature for admins, so ordinary devices never download it. The panel reads
// the server copy itself when it opens ([load]).
//
// The calculation is in spi_core.dart (pure, tested).

import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'spi_core.dart';
import 'supabase_service.dart';

export 'spi_core.dart';

class SpiDoc {
  final String name;
  final int size;
  final String url;
  final String path;
  final String uploadedBy;
  final String uploadedAt;
  const SpiDoc({
    required this.name,
    required this.size,
    this.url = '',
    this.path = '',
    this.uploadedBy = '',
    this.uploadedAt = '',
  });

  String get kind {
    final n = name.toLowerCase();
    if (n.endsWith('.pdf')) return 'PDF';
    if (n.endsWith('.docx') || n.endsWith('.doc')) return 'Word';
    if (n.endsWith('.xlsx') || n.endsWith('.xls') || n.endsWith('.csv')) return 'Excel';
    if (n.endsWith('.pptx') || n.endsWith('.ppt')) return 'PowerPoint';
    return 'File';
  }

  Map<String, dynamic> toJson() => {
        'name': name, 'size': size, 'url': url, 'path': path,
        'uploadedBy': uploadedBy, 'uploadedAt': uploadedAt,
      };
  static SpiDoc fromJson(Map m) => SpiDoc(
        name: '${m['name'] ?? ''}',
        size: (m['size'] is num) ? (m['size'] as num).round() : 0,
        url: '${m['url'] ?? ''}',
        path: '${m['path'] ?? ''}',
        uploadedBy: '${m['uploadedBy'] ?? ''}',
        uploadedAt: '${m['uploadedAt'] ?? ''}',
      );
}

class SpiService {
  const SpiService._();

  static const String kDocsKey = 'spi_v5_docs';
  static const String kEntriesKey = 'spi_v5_entries';
  static const String _bucket = 'doc-library';

  static List<T> _decodeList<T>(dynamic raw, T Function(Map) f) {
    try {
      final v = raw is String ? jsonDecode(raw) : raw;
      if (v is! List) return <T>[];
      return v.whereType<Map>().map(f).toList();
    } catch (_) {
      return <T>[];
    }
  }

  /// Local copy first; then the server copy, which wins when it exists.
  static Future<(List<SpiDoc>, List<SpiInput>)> load() async {
    final prefs = await SharedPreferences.getInstance();
    var docs = _decodeList(prefs.getString(kDocsKey), SpiDoc.fromJson);
    var entries = _decodeList(prefs.getString(kEntriesKey), SpiInput.fromJson);
    if (SupabaseService.isReady) {
      try {
        final remote = await SupabaseService.fetchMasterData();
        if (remote.containsKey(kDocsKey)) {
          docs = _decodeList(remote[kDocsKey], SpiDoc.fromJson);
          await prefs.setString(kDocsKey, jsonEncode(docs.map((d) => d.toJson()).toList()));
        }
        if (remote.containsKey(kEntriesKey)) {
          entries = _decodeList(remote[kEntriesKey], SpiInput.fromJson);
          await prefs.setString(kEntriesKey, jsonEncode(entries.map((e) => e.toJson()).toList()));
        }
      } catch (_) {}
    }
    return (docs, entries);
  }

  static Future<bool> _save(String key, List<Map<String, dynamic>> value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(value));
    if (!SupabaseService.isReady) return false;
    try {
      return await SupabaseService.setMasterData(key, value);
    } catch (_) {
      return false;
    }
  }

  static Future<bool> saveDocs(List<SpiDoc> docs) =>
      _save(kDocsKey, docs.map((d) => d.toJson()).toList());

  static Future<bool> saveEntries(List<SpiInput> entries) =>
      _save(kEntriesKey, entries.map((e) => e.toJson()).toList());

  // ═══════════════════════════════════════════════════════════════════════
  //  TESTING ACCESS (2026-12-22) — the admin gives SPI v5 to specific users
  // ═══════════════════════════════════════════════════════════════════════
  // master_data `spi_access` = ["username", …]. Admins always have it (they
  // reach SPI from the Admin console). A granted user gets an "SPI v5
  // (Testing)" card on Home. Read straight from the server (one row) and
  // cached, because this key is deliberately not in the normal pull.

  static const String kAccessKey = 'spi_access';
  static const String _kPrefsAccess = 'spi_access_cache';

  static Set<String> _decodeAccess(dynamic raw) {
    try {
      final v = raw is String ? jsonDecode(raw) : raw;
      if (v is! List) return <String>{};
      return v.map((e) => '$e'.trim().toLowerCase()).where((e) => e.isNotEmpty).toSet();
    } catch (_) {
      return <String>{};
    }
  }

  static Future<Set<String>> getAccess({bool fromServer = true}) async {
    final prefs = await SharedPreferences.getInstance();
    var set = _decodeAccess(prefs.getString(_kPrefsAccess));
    if (fromServer && SupabaseService.isReady) {
      try {
        final row = await Supabase.instance.client
            .from('master_data')
            .select('value')
            .eq('key', kAccessKey)
            .maybeSingle();
        if (row != null) {
          set = _decodeAccess(row['value']);
          await prefs.setString(_kPrefsAccess, jsonEncode(set.toList()..sort()));
        }
      } catch (_) {}
    }
    return set;
  }

  static Future<bool> setAccess(String username, bool on) async {
    final set = await getAccess();
    final u = username.trim().toLowerCase();
    if (u.isEmpty) return false;
    on ? set.add(u) : set.remove(u);
    final list = set.toList()..sort();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPrefsAccess, jsonEncode(list));
    if (!SupabaseService.isReady) return false;
    try {
      return await SupabaseService.setMasterData(kAccessKey, list);
    } catch (_) {
      return false;
    }
  }

  /// Whether [user] may open SPI v5 outside the Admin console.
  static Future<bool> isGranted(Map<String, dynamic>? user) async {
    if (user == null) return false;
    final ids = {
      for (final k in const ['username', 'pno'])
        '${user[k] ?? ''}'.trim().toLowerCase(),
    }..remove('');
    if (ids.isEmpty) return false;
    final access = await getAccess();
    return ids.any(access.contains);
  }

  /// Upload one document's bytes. Returns the stored record, or one with an
  /// empty url when the cloud is unavailable (kept on this device only, so
  /// the admin still sees what they added and can re-upload later).
  static Future<SpiDoc> upload(
      String fileName, Uint8List bytes, String actor) async {
    final now = DateTime.now();
    final safe = fileName
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_{2,}'), '_');
    final path = 'spi/${now.millisecondsSinceEpoch}_$safe';
    var url = '';
    if (SupabaseService.isReady) {
      try {
        final st = Supabase.instance.client.storage.from(_bucket);
        await st.uploadBinary(path, bytes,
            fileOptions: const FileOptions(upsert: true));
        url = st.getPublicUrl(path);
      } catch (_) {
        url = '';
      }
    }
    return SpiDoc(
      name: fileName,
      size: bytes.length,
      url: url,
      path: url.isEmpty ? '' : path,
      uploadedBy: actor,
      uploadedAt: now.toIso8601String(),
    );
  }
}
