import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// Salted PBKDF2-HMAC-SHA256 verifier for a TV's 4-digit PIN.
///
/// The plaintext PIN is never persisted on either mobile or TV.
final class TvPinHash {
  const TvPinHash({
    required this.saltBase64,
    required this.iterations,
    required this.hashBase64,
  });

  final String saltBase64;
  final int iterations;
  final String hashBase64;

  static const int defaultIterations = 100000;
  static const int _saltBytes = 16;
  static const int _keyBits = 256;

  static bool isValidPinFormat(String pin) =>
      RegExp(r'^\d{4}$').hasMatch(pin.trim());

  static Future<TvPinHash> create(
    String pin, {
    int iterations = defaultIterations,
    Uint8List? saltOverride,
  }) async {
    final normalized = pin.trim();
    if (!isValidPinFormat(normalized)) {
      throw ArgumentError('PIN must be exactly 4 digits');
    }
    final salt = saltOverride ?? TvCrypto.randomBytes(_saltBytes);
    final derived = await _derive(normalized, salt, iterations);
    return TvPinHash(
      saltBase64: base64Encode(salt),
      iterations: iterations,
      hashBase64: base64Encode(derived),
    );
  }

  Future<bool> verify(String candidatePin) async {
    final normalized = candidatePin.trim();
    if (!isValidPinFormat(normalized)) return false;
    try {
      final salt = base64Decode(saltBase64);
      final expected = base64Decode(hashBase64);
      final actual = await _derive(normalized, salt, iterations);
      return TvCrypto.constantTimeEquals(expected, actual);
    } catch (_) {
      return false;
    }
  }

  static Future<Uint8List> _derive(
    String pin,
    Uint8List salt,
    int iterations,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: iterations,
      bits: _keyBits,
    );
    final secretKey = await pbkdf2.deriveKeyFromPassword(
      password: pin,
      nonce: salt,
    );
    final bytes = await secretKey.extractBytes();
    return Uint8List.fromList(bytes);
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'salt': saltBase64,
        'iterations': iterations,
        'hash': hashBase64,
      };

  static TvPinHash? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final salt = raw['salt'];
    final iterations = raw['iterations'];
    final hash = raw['hash'];
    if (salt is! String || salt.isEmpty) return null;
    if (iterations is! num || iterations.toInt() < 1000) return null;
    if (hash is! String || hash.isEmpty) return null;
    return TvPinHash(
      saltBase64: salt,
      iterations: iterations.toInt(),
      hashBase64: hash,
    );
  }
}

/// Serialized Ed25519 key pair used for mutual authentication between
/// the managing mobile device and a paired Android TV.
final class TvEd25519KeyPair {
  const TvEd25519KeyPair({
    required this.privateKeySeedBase64,
    required this.publicKeyBase64,
  });

  final String privateKeySeedBase64;
  final String publicKeyBase64;

  String get keyId => TvCrypto.sha256Hex(base64Decode(publicKeyBase64))
      .substring(0, 16);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'priv': privateKeySeedBase64,
        'pub': publicKeyBase64,
      };

  static TvEd25519KeyPair? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final priv = raw['priv'];
    final pub = raw['pub'];
    if (priv is! String || priv.isEmpty || pub is! String || pub.isEmpty) {
      return null;
    }
    return TvEd25519KeyPair(
      privateKeySeedBase64: priv,
      publicKeyBase64: pub,
    );
  }
}

/// Cryptographic primitives for TeleVault TV pairing and LAN control.
final class TvCrypto {
  TvCrypto._();

  static final Ed25519 _ed25519 = Ed25519();
  static final Random _secureRandom = Random.secure();

  static Uint8List randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _secureRandom.nextInt(256);
    }
    return out;
  }

  static String randomTokenBase64Url([int byteLength = 24]) =>
      base64UrlEncode(randomBytes(byteLength)).replaceAll('=', '');

  static String sha256Hex(List<int> bytes) =>
      crypto.sha256.convert(bytes).toString().toLowerCase();

  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static Future<TvEd25519KeyPair> generateEd25519KeyPair() async {
    final kp = await _ed25519.newKeyPair();
    final seed = await kp.extractPrivateKeyBytes();
    final pub = await kp.extractPublicKey();
    return TvEd25519KeyPair(
      privateKeySeedBase64: base64Encode(seed),
      publicKeyBase64: base64Encode(pub.bytes),
    );
  }

  static Uint8List canonicalPayload({
    required String method,
    required String path,
    required int timestampMs,
    required String nonce,
    required List<int> bodyBytes,
  }) {
    final bodyHash = sha256Hex(bodyBytes);
    final canonical =
        '${method.toUpperCase()}\n$path\n$timestampMs\n$nonce\n$bodyHash';
    return Uint8List.fromList(utf8.encode(canonical));
  }

  static Future<String> signBase64({
    required TvEd25519KeyPair keyPair,
    required List<int> message,
  }) async {
    final seed = base64Decode(keyPair.privateKeySeedBase64);
    final kp = await _ed25519.newKeyPairFromSeed(seed);
    final sig = await _ed25519.sign(message, keyPair: kp);
    return base64Encode(sig.bytes);
  }

  static Future<bool> verifyBase64({
    required String publicKeyBase64,
    required List<int> message,
    required String signatureBase64,
  }) async {
    try {
      final pubBytes = base64Decode(publicKeyBase64);
      final sigBytes = base64Decode(signatureBase64);
      final pub = SimplePublicKey(pubBytes, type: KeyPairType.ed25519);
      final sig = Signature(sigBytes, publicKey: pub);
      return await _ed25519.verify(message, signature: sig);
    } catch (_) {
      return false;
    }
  }

  /// Derives a deterministic 6-digit visual pairing verification code
  /// shared by both TV and mobile during pairing confirmation.
  static String deriveVerificationCode({
    required String tvCertFingerprint,
    required String challenge,
    required String controllerPublicKeyBase64,
  }) {
    final input =
        '${tvCertFingerprint.toLowerCase()}|$challenge|$controllerPublicKeyBase64';
    final digest = crypto.sha256.convert(utf8.encode(input)).bytes;
    final value = ((digest[0] & 0x7f) << 24) |
        (digest[1] << 16) |
        (digest[2] << 8) |
        digest[3];
    return (value % 1000000).toString().padLeft(6, '0');
  }
}

/// Bounded LRU nonce tracker rejecting replayed signed LAN requests.
final class TvReplayNonceCache {
  TvReplayNonceCache({
    this.maxEntries = 512,
    this.maxSkew = const Duration(seconds: 60),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final int maxEntries;
  final Duration maxSkew;
  final DateTime Function() _now;
  final LinkedHashMap<String, int> _seen = LinkedHashMap<String, int>();

  /// Returns `true` if timestamp is within [maxSkew] and [nonce] is fresh.
  bool checkAndRecord({
    required int timestampMs,
    required String nonce,
  }) {
    final trimmed = nonce.trim();
    if (trimmed.isEmpty || trimmed.length > 128) return false;
    final nowMs = _now().millisecondsSinceEpoch;
    final skewMs = (nowMs - timestampMs).abs();
    if (skewMs > maxSkew.inMilliseconds) return false;

    final cutoffMs = nowMs - (maxSkew.inMilliseconds * 2);
    while (_seen.isNotEmpty) {
      final firstKey = _seen.keys.first;
      final firstTs = _seen[firstKey]!;
      if (firstTs < cutoffMs || _seen.length >= maxEntries) {
        _seen.remove(firstKey);
      } else {
        break;
      }
    }
    if (_seen.containsKey(trimmed)) return false;
    _seen[trimmed] = timestampMs;
    return true;
  }
}
