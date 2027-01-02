import 'dart:convert';

import '../app_secure_storage.dart';
import 'tv_crypto.dart';
import 'tv_pairing_models.dart';

/// Persists paired Android TV records and per-TV controller Ed25519 keys
/// in [AppSecureStorage]. Each TV is isolated by its `tvDeviceId`.
final class TvPairedDevicesStore {
  TvPairedDevicesStore({AppSecureStorage? storage})
      : _storage = storage ?? AppSecureStorage();

  final AppSecureStorage _storage;

  static const String _indexKey = 'televault_tv_paired_devices_v1';
  static String _controllerKeyFor(String tvDeviceId) =>
      'televault_tv_ctrl_key_$tvDeviceId';

  Future<List<PairedTvRecord>> loadAll() async {
    final raw = await _storage.read(_indexKey);
    if (raw == null || raw.isEmpty) return <PairedTvRecord>[];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return <PairedTvRecord>[];
      final out = <PairedTvRecord>[];
      for (final item in decoded) {
        final rec = PairedTvRecord.fromJson(item);
        if (rec != null) out.add(rec);
      }
      return out;
    } catch (_) {
      return <PairedTvRecord>[];
    }
  }

  Future<void> upsert(PairedTvRecord record) async {
    final list = List<PairedTvRecord>.of(await loadAll());
    final idx = list.indexWhere((r) => r.tvDeviceId == record.tvDeviceId);
    if (idx >= 0) {
      list[idx] = record;
    } else {
      list.add(record);
    }
    await _saveAll(list);
  }

  Future<void> remove(String tvDeviceId) async {
    final list = List<PairedTvRecord>.of(await loadAll());
    list.removeWhere((r) => r.tvDeviceId == tvDeviceId);
    await _saveAll(list);
    await _storage.delete(_controllerKeyFor(tvDeviceId));
  }

  Future<void> saveControllerKeyPair(
    String tvDeviceId,
    TvEd25519KeyPair keyPair,
  ) async {
    await _storage.write(
      _controllerKeyFor(tvDeviceId),
      jsonEncode(keyPair.toJson()),
    );
  }

  Future<TvEd25519KeyPair?> loadControllerKeyPair(String tvDeviceId) async {
    final raw = await _storage.read(_controllerKeyFor(tvDeviceId));
    if (raw == null || raw.isEmpty) return null;
    try {
      return TvEd25519KeyPair.fromJson(jsonDecode(raw));
    } catch (_) {
      return null;
    }
  }

  Future<void> _saveAll(List<PairedTvRecord> records) async {
    await _storage.write(
      _indexKey,
      jsonEncode(records.map((r) => r.toJson()).toList()),
    );
  }
}
