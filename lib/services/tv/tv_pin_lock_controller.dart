import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../app_secure_storage.dart';
import 'tv_crypto.dart';

/// Result of attempting to verify a 4-digit PIN on TV.
enum TvPinVerifyStatus {
  unlocked,
  wrongPin,
  lockedOut,
  noPinConfigured,
}

final class TvPinVerifyResult {
  const TvPinVerifyResult({
    required this.status,
    this.remainingAttempts = 0,
    this.lockoutRemaining = Duration.zero,
  });

  final TvPinVerifyStatus status;
  final int remainingAttempts;
  final Duration lockoutRemaining;
}

/// Manages per-TV PIN verification, transient unlock state (single vault),
/// and persisted brute-force lockout across TV restarts.
final class TvPinLockController extends ChangeNotifier {
  TvPinLockController({
    required this.tvDeviceId,
    AppSecureStorage? storage,
    DateTime Function()? now,
  })  : _storage = storage ?? AppSecureStorage(),
        _now = now ?? DateTime.now;

  static const int maxAttemptsBeforeLockout = 5;
  static const int baseLockoutSeconds = 30;
  static const int maxLockoutSeconds = 300;

  final String tvDeviceId;
  final AppSecureStorage _storage;
  final DateTime Function() _now;

  int? _unlockedVaultChatId;
  int _failedAttempts = 0;
  int _lockoutLevel = 0;
  int _lockedUntilEpochMs = 0;
  bool _loaded = false;

  String get _stateKey => 'televault_tv_pin_lock_$tvDeviceId';

  int? get unlockedVaultChatId => _unlockedVaultChatId;
  int get failedAttempts => _failedAttempts;
  int get lockoutLevel => _lockoutLevel;

  bool isVaultUnlocked(int chatId) => _unlockedVaultChatId == chatId;

  Duration get remainingLockout {
    final nowMs = _now().millisecondsSinceEpoch;
    final diff = _lockedUntilEpochMs - nowMs;
    if (diff <= 0) return Duration.zero;
    return Duration(milliseconds: diff);
  }

  bool get isLockedOut => remainingLockout > Duration.zero;

  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    final raw = await _storage.read(_stateKey);
    if (raw == null || raw.isEmpty) return;
    try {
      final map = jsonDecode(raw);
      if (map is! Map) return;
      _failedAttempts = (map['failedAttempts'] as num?)?.toInt() ?? 0;
      _lockoutLevel = (map['lockoutLevel'] as num?)?.toInt() ?? 0;
      _lockedUntilEpochMs = (map['lockedUntilEpochMs'] as num?)?.toInt() ?? 0;
    } catch (_) {}
    notifyListeners();
  }

  /// Immediately clears any unlocked vault (called on vault switch, background,
  /// exit, PIN change, or policy change).
  void lockAll() {
    if (_unlockedVaultChatId == null) return;
    _unlockedVaultChatId = null;
    notifyListeners();
  }

  /// Resets lockout state after the managing mobile changes/resets the PIN.
  Future<void> resetForPinChange() async {
    _unlockedVaultChatId = null;
    _failedAttempts = 0;
    _lockoutLevel = 0;
    _lockedUntilEpochMs = 0;
    await _storage.delete(_stateKey);
    notifyListeners();
  }

  Future<TvPinVerifyResult> verifyAndUnlock({
    required int chatId,
    required String candidatePin,
    required TvPinHash? pinHash,
  }) async {
    await load();
    if (isLockedOut) {
      return TvPinVerifyResult(
        status: TvPinVerifyStatus.lockedOut,
        lockoutRemaining: remainingLockout,
      );
    }
    if (pinHash == null) {
      return const TvPinVerifyResult(
        status: TvPinVerifyStatus.noPinConfigured,
      );
    }
    final ok = await pinHash.verify(candidatePin);
    if (ok) {
      _failedAttempts = 0;
      _lockoutLevel = 0;
      _lockedUntilEpochMs = 0;
      _unlockedVaultChatId = chatId;
      await _storage.delete(_stateKey);
      notifyListeners();
      return const TvPinVerifyResult(status: TvPinVerifyStatus.unlocked);
    }

    _failedAttempts++;
    if (_failedAttempts >= maxAttemptsBeforeLockout) {
      final multiplier = 1 << _lockoutLevel.clamp(0, 4);
      final seconds = (baseLockoutSeconds * multiplier).clamp(
        baseLockoutSeconds,
        maxLockoutSeconds,
      );
      _failedAttempts = 0;
      _lockoutLevel++;
      _lockedUntilEpochMs =
          _now().add(Duration(seconds: seconds)).millisecondsSinceEpoch;
      await _persist();
      notifyListeners();
      return TvPinVerifyResult(
        status: TvPinVerifyStatus.lockedOut,
        lockoutRemaining: Duration(seconds: seconds),
      );
    }

    await _persist();
    notifyListeners();
    return TvPinVerifyResult(
      status: TvPinVerifyStatus.wrongPin,
      remainingAttempts: maxAttemptsBeforeLockout - _failedAttempts,
    );
  }

  Future<void> _persist() async {
    await _storage.write(
      _stateKey,
      jsonEncode(<String, dynamic>{
        'failedAttempts': _failedAttempts,
        'lockoutLevel': _lockoutLevel,
        'lockedUntilEpochMs': _lockedUntilEpochMs,
      }),
    );
  }
}
