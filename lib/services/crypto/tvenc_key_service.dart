import 'dart:convert';
import 'dart:isolate';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../app_secure_storage.dart';
import 'tvenc_format.dart';
import 'tvenc_platform.dart';

export 'tvenc_format.dart'
    show TvencAuthenticationException, TvencFormatException;

/// Thrown when a supplied passphrase does not match a file's `keyVerificationTag`.
class TvencWrongPassphraseException implements Exception {
  const TvencWrongPassphraseException();

  @override
  String toString() =>
      'TvencWrongPassphraseException: passphrase does not match TVENC1 header';
}

/// Per-file AES-256-GCM key and public verification tag derived via HKDF-SHA256.
class TvencDerivedFileKey {
  const TvencDerivedFileKey({
    required this.aesKeyBytes,
    required this.verificationTag,
  });

  final Uint8List aesKeyBytes;
  final Uint8List verificationTag;
}

/// Controls how long a `TVENC1` unlock session remains active.
///
/// Timed policies ([immediate], [after1Min], [after5Min], [after15Min],
/// [after30Min]) keep the passphrase and master secrets strictly in RAM so
/// killing the app immediately locks access. Only [never] persists secrets
/// in [AppSecureStorage] (Keychain / EncryptedSharedPreferences).
enum TvencAutoLockPolicy {
  immediate('immediate', Duration.zero),
  after1Min('after_1m', Duration(minutes: 1)),
  after5Min('after_5m', Duration(minutes: 5)),
  after15Min('after_15m', Duration(minutes: 15)),
  after30Min('after_30m', Duration(minutes: 30)),
  never('never', null);

  const TvencAutoLockPolicy(this.storageKey, this.timeoutDuration);

  final String storageKey;
  final Duration? timeoutDuration;

  /// Whether unlocked secrets may be persisted in Keychain/SecureStorage.
  bool get persistsInKeychain => this == TvencAutoLockPolicy.never;

  static TvencAutoLockPolicy fromStorageKey(
    String? raw, {
    TvencAutoLockPolicy fallback = TvencAutoLockPolicy.never,
  }) {
    if (raw == null || raw.isEmpty) return fallback;
    for (final value in TvencAutoLockPolicy.values) {
      if (value.storageKey == raw) return value;
    }
    return fallback;
  }
}

/// Manages `TVENC1` vault passphrases, PBKDF2 master secrets, and HKDF file keys.
class TvencKeyService {
  TvencKeyService({
    required AppSecureStorage storage,
    required String accountKeyScope,
    this.pbkdf2Iterations = defaultPbkdf2Iterations,
    this.defaultPolicy = TvencAutoLockPolicy.never,
    DateTime Function()? clock,
  })  : _storage = storage,
        _accountKeyScope = accountKeyScope,
        _clock = clock ?? _defaultUtcClock {
    if (pbkdf2Iterations < 1) {
      throw ArgumentError.value(
        pbkdf2Iterations,
        'pbkdf2Iterations',
        'Must be at least 1',
      );
    }
  }

  static const int defaultPbkdf2Iterations = 600000;
  static const String _scopePrefix = 'TeleVault-TVENC1-Scope:';

  static DateTime _defaultUtcClock() => DateTime.now().toUtc();

  String biometricReason = 'Unlock encrypted video';
  String biometricEnrollment = 'Enable biometric video unlock';
  String biometricCancel = 'Cancel';
  final _staleBiometrics = <int>{};
  final AppSecureStorage _storage;
  final String _accountKeyScope;
  final int pbkdf2Iterations;
  final TvencAutoLockPolicy defaultPolicy;
  final DateTime Function() _clock;

  final Map<int, Uint8List> _masterSecretCache = <int, Uint8List>{};
  String? _ramPassphrase;
  DateTime? _backgroundedAt;
  TvencAutoLockPolicy? _cachedPolicy;
  int _lockEpoch = 0;
  int get lockEpoch => _lockEpoch;

  // Block reads while device credentials are being deleted, even if cleanup fails.
  bool _deviceLocked = false;
  bool get isDeviceLocked => _deviceLocked;
  int _lifecycleEpoch = 0;
  int _autoLockSuppressionDepth = 0;

  /// Suppresses lifecycle-driven auto-lock while a system dialog (file picker,
  /// biometric prompt, share sheet) temporarily pauses the app.
  Future<T> runWithoutAutoLock<T>(Future<T> Function() action) async {
    _autoLockSuppressionDepth++;
    try {
      return await action();
    } finally {
      _autoLockSuppressionDepth--;
    }
  }

  /// Incremented whenever the unlock session state may have changed.
  final ValueNotifier<int> sessionRevision = ValueNotifier<int>(0);

  void _notifySessionChanged() {
    sessionRevision.value++;
  }

  /// Releases notifier resources.
  void dispose() {
    _lockEpoch++;
    _ramPassphrase = null;
    _clearRamCache();
    sessionRevision.dispose();
  }

  String get _passphraseKey => 'tvenc_passphrase_v1_$_accountKeyScope';
  String get _verifierKey => 'tvenc_verifier_v1_$_accountKeyScope';
  String get _masterChatIndexKey => 'tvenc_master_chats_v1_$_accountKeyScope';
  String get _autoLockPolicyKey => 'tvenc_autolock_policy_v1_$_accountKeyScope';
  String _masterSecretKey(int chatId) =>
      'tvenc_master_v1_${_accountKeyScope}_$chatId';

  String get _bioKey => 'tvenc_bio_v1_$_accountKeyScope';
  String _bioId(int chat) => 'tvenc.bio.$_accountKeyScope.$chat';

  // Absent = off. An empty list means enrollment awaits a verified password.
  Future<Set<int>?> _enrolled() async {
    final value = await _storage.read(_bioKey);
    if (value == null) return null;
    return (jsonDecode(value) as List).cast<int>().toSet();
  }

  Future<bool> biometricsEnabled() async {
    try {
      return await _enrolled() != null;
    } on Exception {
      // Password entry remains available if the biometric index is inaccessible.
      return false;
    }
  }

  Future<void> setBiometricsEnabled(bool enabled) async {
    if (enabled) {
      if (!await TvencPlatform.available()) throw StateError('Biometrics unavailable');
      if (await _enrolled() != null) return;
      final policy = await getAutoLockPolicy();
      await setAutoLockPolicy(policy.persistsInKeychain ? TvencAutoLockPolicy.after5Min : policy);
      await _storage.write(_bioKey, '[]');
      lockSession();
    } else {
      final chats = await _enrolled();
      if (chats == null) return;
      lockSession();
      for (final chat in chats) {
        await TvencPlatform.remove(_bioId(chat));
      }
      await _storage.delete(_bioKey);
      _staleBiometrics.clear();
    }
  }

  Future<void> _enroll(int chat, Uint8List master, int epoch) async {
    final id = _bioId(chat);
    try {
      final chats = await _enrolled();
      if (chats == null || epoch != _lockEpoch) return;
      if (chats.contains(chat) && !_staleBiometrics.contains(chat)) return;
      if (!await TvencPlatform.store(id, master, biometricEnrollment, biometricCancel)) return;
      if (epoch != _lockEpoch) {
        await TvencPlatform.remove(id);
        return;
      }
      _staleBiometrics.remove(chat);
      chats.add(chat);
      await _storage.write(_bioKey, jsonEncode(chats.toList()));
    } on Exception {
      // A cancelled or unavailable enrollment must not block password access.
    }
  }

  /// Interactive only. Background thumbnails never request authentication.
  Future<TvencDerivedFileKey?> unlockWithBiometrics(TvencHeader header) async {
    final epoch = _lockEpoch;
    final chat = header.originChatId;
    Uint8List? master;
    try {
      final chats = await _enrolled();
      if (chats == null || !chats.contains(chat) || epoch != _lockEpoch) return null;
      final id = _bioId(chat);
      try {
        master = await TvencPlatform.read(id, biometricReason, biometricCancel);
      } on PlatformException catch (e) {
        if (e.code == 'invalidated' && epoch == _lockEpoch) {
          _staleBiometrics.add(chat);
        }
        return null;
      }
      if (master == null || master.length != 32 || epoch != _lockEpoch) return null;
      final key = await deriveFileKeyFromMaster(master, header.fileSalt);
      await _enforceBackgroundTimeoutIfNeeded();
      if (epoch != _lockEpoch || !_constantTimeEquals(key.verificationTag, header.keyVerificationTag)) {
        if (epoch == _lockEpoch) _staleBiometrics.add(chat);
        _zeroBytes(key.aesKeyBytes);
        return null;
      }
      _staleBiometrics.remove(chat);
      _storeRamMaster(chat, Uint8List.fromList(master));
      _notifySessionChanged();
      return key;
    } on Exception {
      return null;
    } finally {
      if (master != null) _zeroBytes(master);
    }
  }

  /// Reads the saved auto-lock policy, falling back to [defaultPolicy].
  Future<TvencAutoLockPolicy> getAutoLockPolicy() async {
    final cached = _cachedPolicy;
    if (cached != null) return cached;
    final raw = await _storage.read(_autoLockPolicyKey);
    final policy = TvencAutoLockPolicy.fromStorageKey(
      raw,
      fallback: defaultPolicy,
    );
    _cachedPolicy = policy;
    return policy;
  }

  /// Persists [policy] and reconciles Keychain vs RAM-only secret storage.
  ///
  /// - Switching from [TvencAutoLockPolicy.never] to a timed policy immediately
  ///   purges persisted Keychain secrets while keeping the active RAM session.
  /// - Switching from a timed policy to [TvencAutoLockPolicy.never] while an
  ///   in-memory passphrase is active persists it to secure storage.
  Future<void> setAutoLockPolicy(TvencAutoLockPolicy policy) async {
    final epoch = _lockEpoch;
    if (policy.persistsInKeychain && await _enrolled() != null) {
      throw StateError('Disable biometrics before enabling always remember');
    }
    _cachedPolicy = policy;
    await _storage.write(_autoLockPolicyKey, policy.storageKey);

    if (!policy.persistsInKeychain) {
      // Preserve active RAM session if currently unlocked from Keychain.
      if (!_deviceLocked && _ramPassphrase == null) {
        final existing = await _readSavedPassphrase();
        if (_lockEpoch == epoch && existing != null && existing.isNotEmpty) {
          _ramPassphrase = existing;
        }
      }
      await _deletePersistedSecrets();
      _notifySessionChanged();
      return;
    }

    // policy == never: persist active RAM session if unlocked.
    final ramPass = _ramPassphrase;
    if (_lockEpoch == epoch && ramPass != null && ramPass.isNotEmpty) {
      final firstEntry = _masterSecretCache.entries.firstOrNull;
      if (firstEntry != null) {
        await _replacePersistedPassphrase(
          passphrase: ramPass,
          chatId: firstEntry.key,
          masterSecret: Uint8List.fromList(firstEntry.value),
          epoch: epoch,
        );
      } else {
        await _storage.write(_passphraseKey, _encodePassphrase(ramPass));
        if (_lockEpoch != epoch) {
          await _storage.delete(_passphraseKey);
        }
      }
    }
    _backgroundedAt = null;
    _notifySessionChanged();
  }

  /// Returns whether a vault passphrase is saved in secure storage for this account.
  Future<bool> hasSavedPassphrase() async {
    final saved = await _readSavedPassphrase();
    return saved != null && saved.isNotEmpty;
  }

  /// Returns whether encrypted videos can currently be unlocked without prompting.
  Future<bool> isUnlocked() async {
    await _enforceBackgroundTimeoutIfNeeded();
    if (_deviceLocked) return false;
    if (_ramPassphrase != null && _ramPassphrase!.isNotEmpty) return true;
    if (_masterSecretCache.isNotEmpty) return true;
    final epoch = _lockEpoch;
    return await hasSavedPassphrase() && epoch == _lockEpoch;
  }

  /// Returns whether a master secret can be resolved for [chatId] without
  /// prompting the user (RAM master secret, RAM passphrase, saved master
  /// secret for [chatId], or saved passphrase).
  Future<bool> isUnlockedForChat(int chatId) async {
    await _enforceBackgroundTimeoutIfNeeded();
    if (_deviceLocked) return false;
    if (_masterSecretCache.containsKey(chatId)) return true;
    if (_ramPassphrase != null && _ramPassphrase!.isNotEmpty) return true;
    final epoch = _lockEpoch;
    final storedMasterB64 = await _storage.read(_masterSecretKey(chatId));
    if (epoch != _lockEpoch) return false;
    if (storedMasterB64 != null && storedMasterB64.isNotEmpty) return true;
    return await hasSavedPassphrase() && epoch == _lockEpoch;
  }

  /// Clears the in-memory unlock session without touching saved policy or Keychain.
  void lockSession() {
    _lockEpoch++;
    _ramPassphrase = null;
    _backgroundedAt = null;
    _clearRamCache();
    _notifySessionChanged();
  }

  /// Handles app moving to background (`paused` / `hidden` / `detached`).
  Future<void> onAppBackgrounded() async {
    if (_autoLockSuppressionDepth > 0) return;
    final lcEpoch = ++_lifecycleEpoch;
    final policy = await getAutoLockPolicy();
    if (_lifecycleEpoch != lcEpoch || _autoLockSuppressionDepth > 0) return;
    final timeout = policy.timeoutDuration;
    if (timeout == null) return;
    if (timeout == Duration.zero) {
      lockSession();
      return;
    }
    _backgroundedAt ??= _clock();
  }

  /// Handles app returning to foreground (`resumed`).
  ///
  /// Returns `true` if the session was locked due to timeout expiration.
  Future<bool> onAppResumed() async {
    _lifecycleEpoch++;
    final bgAt = _backgroundedAt;
    _backgroundedAt = null;
    if (_autoLockSuppressionDepth > 0) return false;
    if (bgAt == null) return false;

    final policy = await getAutoLockPolicy();
    final timeout = policy.timeoutDuration;
    if (timeout == null) return false;

    final elapsed = _clock().difference(bgAt);
    if (elapsed >= timeout) {
      lockSession();
      return true;
    }
    return false;
  }

  Future<void> _enforceBackgroundTimeoutIfNeeded() async {
    final bgAt = _backgroundedAt;
    if (bgAt == null) return;
    final policy = await getAutoLockPolicy();
    final timeout = policy.timeoutDuration;
    if (timeout == null) {
      _backgroundedAt = null;
      return;
    }
    if (_clock().difference(bgAt) >= timeout) {
      lockSession();
    }
  }

  Future<void> _writeVerifier(int chatId, Uint8List masterSecret) async {
    final rng = Random.secure();
    final salt = Uint8List.fromList(
      List<int>.generate(16, (_) => rng.nextInt(256)),
    );
    final derived = await deriveFileKeyFromMaster(masterSecret, salt);
    try {
      await _storage.write(
        _verifierKey,
        jsonEncode({
          'chatId': chatId,
          'salt': base64Encode(salt),
          'tag': base64Encode(derived.verificationTag),
        }),
      );
    } finally {
      _zeroBytes(derived.aesKeyBytes);
    }
  }

  Future<({int chatId, Uint8List salt, Uint8List tag})?> _readVerifier() async {
    final raw = await _storage.read(_verifierKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return null;
      final chatId = decoded['chatId'];
      final saltB64 = decoded['salt'];
      final tagB64 = decoded['tag'];
      if (chatId is! int || saltB64 is! String || tagB64 is! String) {
        return null;
      }
      final salt = base64Decode(saltB64);
      final tag = base64Decode(tagB64);
      if (salt.isEmpty || tag.isEmpty) return null;
      return (chatId: chatId, salt: salt, tag: tag);
    } on FormatException {
      return null;
    }
  }

  /// Returns whether a vault passphrase has been configured (unlocked or saved verifier).
  Future<bool> hasConfiguredPassphrase() async {
    if (await isUnlocked()) return true;
    return (await _readVerifier()) != null;
  }

  /// Unlocks the vault session using the configured passphrase verifier.
  ///
  /// Throws [TvencWrongPassphraseException] if a verifier exists and does not match.
  Future<bool> unlockVaultWithPassphrase(
    String passphrase, {
    required int primaryChatId,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(passphrase, 'passphrase', 'Must not be empty');
    }
    final epoch = _lockEpoch;
    final verifier = await _readVerifier();
    final masterSecret = await deriveMasterSecret(
      passphrase,
      originChatId: primaryChatId,
    );

    if (verifier != null) {
      final verifyMaster = verifier.chatId == primaryChatId
          ? masterSecret
          : await deriveMasterSecret(passphrase, originChatId: verifier.chatId);
      TvencDerivedFileKey? check;
      try {
        check = await deriveFileKeyFromMaster(verifyMaster, verifier.salt);
        if (!_constantTimeEquals(check.verificationTag, verifier.tag)) {
          _zeroBytes(masterSecret);
          throw const TvencWrongPassphraseException();
        }
      } finally {
        if (check != null) _zeroBytes(check.aesKeyBytes);
        if (!identical(verifyMaster, masterSecret)) _zeroBytes(verifyMaster);
      }
    } else {
      await _writeVerifier(primaryChatId, masterSecret);
    }

    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return false;
    }

    _deviceLocked = false;
    final policy = await getAutoLockPolicy();
    if (!policy.persistsInKeychain) {
      _storeRamSession(passphrase, primaryChatId, masterSecret);
      await _deletePersistedSecrets();
      if (await _enrolled() != null) {
        await _enroll(primaryChatId, Uint8List.fromList(masterSecret), epoch);
      }
      _notifySessionChanged();
      return true;
    }

    await _replacePersistedPassphrase(
      passphrase: passphrase,
      chatId: primaryChatId,
      masterSecret: masterSecret,
      epoch: epoch,
    );
    if (await _enrolled() != null) {
      await _enroll(primaryChatId, Uint8List.fromList(masterSecret), epoch);
    }
    _notifySessionChanged();
    return true;
  }

  /// Unlocks the vault session via biometrics for [primaryChatId] when enrolled.
  Future<bool> unlockVaultWithBiometrics({required int primaryChatId}) async {
    final epoch = _lockEpoch;
    Uint8List? master;
    try {
      final chats = await _enrolled();
      if (chats == null || !chats.contains(primaryChatId) || epoch != _lockEpoch) {
        return false;
      }
      final id = _bioId(primaryChatId);
      try {
        master = await TvencPlatform.read(id, biometricReason, biometricCancel);
      } on PlatformException catch (e) {
        if (e.code == 'invalidated' && epoch == _lockEpoch) {
          _staleBiometrics.add(primaryChatId);
        }
        return false;
      }
      if (master == null || master.length != 32 || epoch != _lockEpoch) {
        return false;
      }
      final verifier = await _readVerifier();
      if (verifier != null && verifier.chatId == primaryChatId) {
        final check = await deriveFileKeyFromMaster(master, verifier.salt);
        try {
          if (epoch != _lockEpoch ||
              !_constantTimeEquals(check.verificationTag, verifier.tag)) {
            if (epoch == _lockEpoch) _staleBiometrics.add(primaryChatId);
            return false;
          }
        } finally {
          _zeroBytes(check.aesKeyBytes);
        }
      }
      _staleBiometrics.remove(primaryChatId);
      _deviceLocked = false;
      _storeRamMaster(primaryChatId, Uint8List.fromList(master));
      _notifySessionChanged();
      return true;
    } on Exception {
      return false;
    } finally {
      if (master != null) _zeroBytes(master);
    }
  }

  /// Persists [passphrase] (in Keychain only when policy is [TvencAutoLockPolicy.never],
  /// otherwise RAM-only) and caches its derived master secret for [primaryChatId].
  Future<void> savePassphrase(
    String passphrase, {
    required int primaryChatId,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(passphrase, 'passphrase', 'Must not be empty');
    }

    final epoch = _lockEpoch;
    final policy = await getAutoLockPolicy();
    final masterSecret = await deriveMasterSecret(
      passphrase,
      originChatId: primaryChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    _deviceLocked = false;
    await _writeVerifier(primaryChatId, masterSecret);
    if (!policy.persistsInKeychain) {
      _storeRamSession(passphrase, primaryChatId, masterSecret);
      await _deletePersistedSecrets();
      if (await _enrolled() != null) {
        await _enroll(primaryChatId, Uint8List.fromList(masterSecret), epoch);
      }
      _notifySessionChanged();
      return;
    }
    await _replacePersistedPassphrase(
      passphrase: passphrase,
      chatId: primaryChatId,
      masterSecret: masterSecret,
      epoch: epoch,
    );
    if (await _enrolled() != null) {
      await _enroll(primaryChatId, Uint8List.fromList(masterSecret), epoch);
    }
    _notifySessionChanged();
  }

  /// Deletes the saved passphrase and all cached master secrets from storage and RAM.
  ///
  /// Preserves the user's configured [TvencAutoLockPolicy].
  Future<void> lockDevice() async {
    _deviceLocked = true;
    lockSession();
    await _deletePersistedSecrets();
  }

  Future<void> _deletePersistedSecrets() async {
    final chatIds = await _readTrackedChatIds();
    chatIds.addAll(_masterSecretCache.keys);
    for (final chatId in chatIds) {
      await _storage.delete(_masterSecretKey(chatId));
    }
    await _storage.delete(_masterChatIndexKey);
    await _storage.delete(_passphraseKey);
  }

  // Platform messages may be read-only views. Own the session buffer so
  // locking can erase it without retaining the original channel message.
  @visibleForTesting
  static Uint8List takeNativeKey(Uint8List native) {
    final owned = Uint8List.fromList(native);
    _zeroBytes(native);
    return owned;
  }

  /// Derives a 32-byte `VaultMasterSecret` using native PBKDF2-HMAC-SHA256 or a Dart isolate.
  Future<Uint8List> deriveMasterSecret(
    String passphrase, {
    required int originChatId,
  }) async {
    final iterations = pbkdf2Iterations;
    final scopeInput = '$_scopePrefix$originChatId';
    final saltHash = await Sha256().hash(utf8.encode(scopeInput));
    final salt = Uint8List.fromList(saltHash.bytes);
    final native = await TvencPlatform.derive(passphrase, salt, iterations);
    if (native != null) return takeNativeKey(native);
    return Isolate.run<Uint8List>(() async {
      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: iterations,
        bits: 256,
      );
      final secretKey = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(passphrase)),
        nonce: salt,
      );
      final bytes = await secretKey.extractBytes();
      return Uint8List.fromList(bytes);
    });
  }

  /// Derives the per-file AES-256-GCM key and 8-byte verification tag via HKDF-SHA256.
  Future<TvencDerivedFileKey> deriveFileKeyFromMaster(
    Uint8List masterSecret,
    Uint8List fileSalt,
  ) async {
    final derived = await deriveTvencFileKey(masterSecret, fileSalt);
    return TvencDerivedFileKey(
      aesKeyBytes: derived.aesKeyBytes,
      verificationTag: derived.verificationTag,
    );
  }

  /// Resolves a fresh copy of the 32-byte `VaultMasterSecret` for [originChatId].
  ///
  /// Callers should zeroize the returned buffer when done. Returns `null` if no
  /// cached master secret or saved passphrase is available for this device.
  Future<Uint8List?> tryResolveMasterSecretForChat(int originChatId) async {
    await _enforceBackgroundTimeoutIfNeeded();
    if (_deviceLocked) return null;
    final epoch = _lockEpoch;

    final ramMaster = _masterSecretCache[originChatId];
    if (ramMaster != null) {
      return Uint8List.fromList(ramMaster);
    }

    final ramPassphrase = _ramPassphrase;
    if (ramPassphrase != null && ramPassphrase.isNotEmpty) {
      final derivedMaster = await deriveMasterSecret(
        ramPassphrase,
        originChatId: originChatId,
      );
      if (_lockEpoch != epoch) {
        _zeroBytes(derivedMaster);
        return null;
      }
      _storeRamMaster(originChatId, derivedMaster);
      return Uint8List.fromList(derivedMaster);
    }

    final storedMasterB64 = await _storage.read(_masterSecretKey(originChatId));
    if (_lockEpoch != epoch) return null;
    if (storedMasterB64 != null && storedMasterB64.isNotEmpty) {
      try {
        final decoded = base64Decode(storedMasterB64);
        if (decoded.length == 32) {
          final storedMaster = Uint8List.fromList(decoded);
          _storeRamMaster(originChatId, storedMaster);
          return Uint8List.fromList(storedMaster);
        }
      } on FormatException {
        // Fall through to passphrase derivation.
      }
    }

    final savedPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch ||
        savedPassphrase == null ||
        savedPassphrase.isEmpty) {
      return null;
    }

    final derivedMaster = await deriveMasterSecret(
      savedPassphrase,
      originChatId: originChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      return null;
    }
    await _persistMasterSecret(originChatId, derivedMaster, epoch: epoch);
    if (_lockEpoch != epoch) return null;
    return Uint8List.fromList(derivedMaster);
  }

  /// Attempts to resolve a matching file key from RAM cache, stored master secret,
  /// or saved passphrase (re-deriving for [header.originChatId] across vaults).
  Future<TvencDerivedFileKey?> tryResolveFileKeyForHeader(
    TvencHeader header,
  ) async {
    await _enforceBackgroundTimeoutIfNeeded();
    if (_deviceLocked) return null;
    final epoch = _lockEpoch;

    final ramMaster = _masterSecretCache[header.originChatId];
    if (ramMaster != null) {
      final derived = await deriveFileKeyFromMaster(ramMaster, header.fileSalt);
      if (_lockEpoch != epoch) {
        _zeroBytes(derived.aesKeyBytes);
        return null;
      }
      if (_constantTimeEquals(
        derived.verificationTag,
        header.keyVerificationTag,
      )) {
        return derived;
      }
      _zeroBytes(derived.aesKeyBytes);
    }

    final ramPassphrase = _ramPassphrase;
    if (ramPassphrase != null && ramPassphrase.isNotEmpty) {
      final derivedMaster = await deriveMasterSecret(
        ramPassphrase,
        originChatId: header.originChatId,
      );
      if (_lockEpoch != epoch) {
        _zeroBytes(derivedMaster);
        return null;
      }
      final derived = await deriveFileKeyFromMaster(
        derivedMaster,
        header.fileSalt,
      );
      if (_lockEpoch != epoch) {
        _zeroBytes(derivedMaster);
        _zeroBytes(derived.aesKeyBytes);
        return null;
      }
      if (_constantTimeEquals(
        derived.verificationTag,
        header.keyVerificationTag,
      )) {
        _storeRamMaster(header.originChatId, derivedMaster);
        return derived;
      }
      _zeroBytes(derivedMaster);
      _zeroBytes(derived.aesKeyBytes);
    }

    final storedMasterB64 =
        await _storage.read(_masterSecretKey(header.originChatId));
    if (_lockEpoch != epoch) {
      return null;
    }
    if (storedMasterB64 != null && storedMasterB64.isNotEmpty) {
      Uint8List? storedMaster;
      try {
        final decoded = base64Decode(storedMasterB64);
        if (decoded.length == 32) {
          storedMaster = Uint8List.fromList(decoded);
        }
      } on FormatException {
        storedMaster = null;
      }
      if (storedMaster != null) {
        final derived = await deriveFileKeyFromMaster(
          storedMaster,
          header.fileSalt,
        );
        if (_lockEpoch != epoch) {
          _zeroBytes(storedMaster);
          _zeroBytes(derived.aesKeyBytes);
          return null;
        }
        if (_constantTimeEquals(
          derived.verificationTag,
          header.keyVerificationTag,
        )) {
          _storeRamMaster(header.originChatId, storedMaster);
          return derived;
        }
        _zeroBytes(storedMaster);
        _zeroBytes(derived.aesKeyBytes);
      }
    }

    final savedPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch ||
        savedPassphrase == null ||
        savedPassphrase.isEmpty) {
      return null;
    }

    final derivedMaster = await deriveMasterSecret(
      savedPassphrase,
      originChatId: header.originChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      return null;
    }
    final derived = await deriveFileKeyFromMaster(
      derivedMaster,
      header.fileSalt,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      _zeroBytes(derived.aesKeyBytes);
      return null;
    }
    if (_constantTimeEquals(
      derived.verificationTag,
      header.keyVerificationTag,
    )) {
      await _persistMasterSecret(
        header.originChatId,
        derivedMaster,
        epoch: epoch,
      );
      if (_lockEpoch != epoch) {
        _zeroBytes(derived.aesKeyBytes);
        return null;
      }
      return derived;
    }

    _zeroBytes(derivedMaster);
    _zeroBytes(derived.aesKeyBytes);
    return null;
  }

  /// Verifies [passphrase] against [header.keyVerificationTag] and optionally
  /// saves it in secure storage without disturbing existing secrets on mismatch.
  Future<TvencDerivedFileKey> unlockHeaderWithPassphrase(
    TvencHeader header,
    String passphrase, {
    required bool rememberInKeychain,
    TvencAutoLockPolicy? policyOverride,
  }) async {
    final epoch = _lockEpoch;
    final masterSecret = await deriveMasterSecret(
      passphrase,
      originChatId: header.originChatId,
    );
    final derived = await deriveFileKeyFromMaster(
      masterSecret,
      header.fileSalt,
    );

    if (!_constantTimeEquals(
      derived.verificationTag,
      header.keyVerificationTag,
    )) {
      _zeroBytes(masterSecret);
      _zeroBytes(derived.aesKeyBytes);
      throw const TvencWrongPassphraseException();
    }

    if (rememberInKeychain && _lockEpoch == epoch) {
      final selected = policyOverride ?? await getAutoLockPolicy();
      final policy = selected.persistsInKeychain && await biometricsEnabled()
          ? TvencAutoLockPolicy.after5Min : selected;
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
      } else {
        if (policyOverride != null) {
          _cachedPolicy = policy;
          await _storage.write(_autoLockPolicyKey, policy.storageKey);
        }
        if (_lockEpoch != epoch) {
          _zeroBytes(masterSecret);
        } else if (!policy.persistsInKeychain) {
          await _enroll(header.originChatId, masterSecret, epoch);
          await _enforceBackgroundTimeoutIfNeeded();
          if (_lockEpoch != epoch) {
            _zeroBytes(masterSecret);
            _zeroBytes(derived.aesKeyBytes);
            throw StateError('Unlock session expired');
          }
          _storeRamSession(passphrase, header.originChatId, masterSecret);
          await _deletePersistedSecrets();
          _notifySessionChanged();
        } else {
          await _replacePersistedPassphrase(
            passphrase: passphrase,
            chatId: header.originChatId,
            masterSecret: masterSecret,
            epoch: epoch,
          );
          _notifySessionChanged();
        }
      }
    } else {
      _zeroBytes(masterSecret);
    }

    return derived;
  }

  Future<String?> _readSavedPassphrase() async {
    final raw = await _storage.read(_passphraseKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(raw));
    } on FormatException {
      return null;
    }
  }

  static String _encodePassphrase(String passphrase) {
    return base64Encode(utf8.encode(passphrase));
  }

  Future<void> _replacePersistedPassphrase({
    required String passphrase,
    required int chatId,
    required Uint8List masterSecret,
    required int epoch,
  }) async {
    final existingPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    if (existingPassphrase != passphrase) {
      final staleChats = await _readTrackedChatIds();
      staleChats.addAll(_masterSecretCache.keys);
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        return;
      }
      _clearRamCache();
      for (final staleChatId in staleChats) {
        if (staleChatId != chatId) {
          await _storage.delete(_masterSecretKey(staleChatId));
        }
      }
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        return;
      }
      await _storage.write(_passphraseKey, _encodePassphrase(passphrase));
      await _storage.write(
        _masterSecretKey(chatId),
        base64Encode(masterSecret),
      );
      await _writeTrackedChatIds(<int>{chatId});
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        await _storage.delete(_masterSecretKey(chatId));
        await _storage.delete(_masterChatIndexKey);
        await _storage.delete(_passphraseKey);
        return;
      }
      _storeRamMaster(chatId, masterSecret);
      return;
    }

    await _persistMasterSecret(chatId, masterSecret, epoch: epoch);
  }

  Future<void> _persistMasterSecret(
    int chatId,
    Uint8List masterSecret, {
    required int epoch,
  }) async {
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    _storeRamMaster(chatId, masterSecret);
    await _storage.write(_masterSecretKey(chatId), base64Encode(masterSecret));
    final chatIds = await _readTrackedChatIds();
    if (chatIds.add(chatId)) {
      await _writeTrackedChatIds(chatIds);
    }
    if (_lockEpoch != epoch) {
      _clearRamCache();
      await _storage.delete(_masterSecretKey(chatId));
      await _storage.delete(_masterChatIndexKey);
    }
  }

  void _storeRamSession(
    String passphrase,
    int chatId,
    Uint8List masterSecret,
  ) {
    if (_ramPassphrase != null && _ramPassphrase != passphrase) {
      _clearRamCache();
    }
    _ramPassphrase = passphrase;
    _storeRamMaster(chatId, masterSecret);
  }

  void _storeRamMaster(int chatId, Uint8List masterSecret) {
    _deviceLocked = false;
    final previous = _masterSecretCache[chatId];
    if (previous != null && !identical(previous, masterSecret)) {
      _zeroBytes(previous);
    }
    _masterSecretCache[chatId] = masterSecret;
  }

  void _clearRamCache() {
    for (final secret in _masterSecretCache.values) {
      _zeroBytes(secret);
    }
    _masterSecretCache.clear();
  }

  Future<Set<int>> _readTrackedChatIds() async {
    final raw = await _storage.read(_masterChatIndexKey);
    if (raw == null || raw.isEmpty) return <int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<int>().toSet();
      }
    } on FormatException {
      // Ignore corrupted index; individual entries will be overwritten.
    }
    return <int>{};
  }

  Future<void> _writeTrackedChatIds(Set<int> chatIds) async {
    final sorted = chatIds.toList()..sort();
    await _storage.write(_masterChatIndexKey, jsonEncode(sorted));
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static void _zeroBytes(Uint8List bytes) {
    try {
      bytes.fillRange(0, bytes.length, 0);
    } on UnsupportedError {
      // Flutter owns read-only channel buffers. Releasing the reference must
      // still allow session revocation, cache clearing and listener updates.
    }
  }
}
