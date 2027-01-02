import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import 'tv_crypto.dart';

/// Generated self-signed ECDSA P-256 TLS certificate used by a TV LAN server.
///
/// Mobile pins [sha256Fingerprint] directly from the QR pairing payload on the
/// very first connection (`badCertificateCallback`).
final class TvTlsIdentity {
  const TvTlsIdentity({
    required this.certDer,
    required this.certPem,
    required this.privateKeyPem,
    required this.sha256Fingerprint,
  });

  final Uint8List certDer;
  final String certPem;
  final String privateKeyPem;
  final String sha256Fingerprint;

  SecurityContext toSecurityContext() {
    final ctx = SecurityContext(withTrustedRoots: false);
    ctx.useCertificateChainBytes(utf8.encode(certPem));
    ctx.usePrivateKeyBytes(utf8.encode(privateKeyPem));
    return ctx;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'certDer': base64Encode(certDer),
        'privPem': privateKeyPem,
        'fingerprint': sha256Fingerprint,
      };

  static TvTlsIdentity? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final certB64 = raw['certDer'];
    final privPem = raw['privPem'];
    if (certB64 is! String || certB64.isEmpty) return null;
    if (privPem is! String || privPem.isEmpty) return null;
    try {
      final der = Uint8List.fromList(base64Decode(certB64));
      return TvTlsIdentity(
        certDer: der,
        certPem: _pemEncode('CERTIFICATE', der),
        privateKeyPem: privPem,
        sha256Fingerprint: TvCrypto.sha256Hex(der),
      );
    } catch (_) {
      return null;
    }
  }

  static Future<TvTlsIdentity> generate({
    String commonName = 'TeleVault TV',
    DateTime? now,
    Duration validity = const Duration(days: 3650),
  }) async {
    final params = ECDomainParameters('secp256r1');
    final rng = FortunaRandom()..seed(KeyParameter(TvCrypto.randomBytes(32)));
    final gen = ECKeyGenerator()
      ..init(ParametersWithRandom(ECKeyGeneratorParameters(params), rng));
    final pair = gen.generateKeyPair();
    final priv = pair.privateKey;
    final pub = pair.publicKey;
    final d = _bigIntToFixedBytes(priv.d!, 32);
    final uncompressedPub = pub.Q!.getEncoded(false);

    final issuedAt = (now ?? DateTime.now().toUtc()).toUtc();
    final notBefore = issuedAt.subtract(const Duration(minutes: 5));
    final notAfter = issuedAt.add(validity);
    final serial = TvCrypto.randomBytes(16)..[0] &= 0x7f;
    if (serial[0] == 0) serial[0] = 1;

    // RFC 5280 / X9.62 OIDs
    const oidEcPublicKey = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01];
    const oidPrime256v1 = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07];
    const oidEcdsaWithSha256 = [0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02];
    const oidCommonName = [0x55, 0x04, 0x03];

    final sigAlgId = _seq([_oid(oidEcdsaWithSha256)]);
    final name = _seq([
      _set([
        _seq([_oid(oidCommonName), _utf8String(commonName)]),
      ]),
    ]);
    final validitySeq = _seq([_utcTime(notBefore), _utcTime(notAfter)]);
    final spki = _seq([
      _seq([_oid(oidEcPublicKey), _oid(oidPrime256v1)]),
      _bitString(uncompressedPub),
    ]);

    final tbsCert = _seq([
      _contextTag(0, _integer([0x02])), // v3
      _integer(serial),
      sigAlgId,
      name,
      validitySeq,
      name,
      spki,
    ]);

    final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
      ..init(true, PrivateKeyParameter<ECPrivateKey>(priv));
    final sig = signer.generateSignature(tbsCert) as ECSignature;
    final sigDer = _seq([
      _integer(_bigIntToUnsignedBytes(sig.r)),
      _integer(_bigIntToUnsignedBytes(sig.s)),
    ]);

    final certDer = _seq([
      tbsCert,
      sigAlgId,
      _bitString(sigDer),
    ]);

    // PKCS#8 PrivateKeyInfo wrapping RFC 5915 ECPrivateKey
    final ecPrivateKey = _seq([
      _integer([0x01]),
      _octetString(d),
      _contextTag(0, _oid(oidPrime256v1)),
      _contextTag(1, _bitString(uncompressedPub)),
    ]);
    final pkcs8 = _seq([
      _integer([0x00]),
      _seq([_oid(oidEcPublicKey), _oid(oidPrime256v1)]),
      _octetString(ecPrivateKey),
    ]);

    return TvTlsIdentity(
      certDer: certDer,
      certPem: _pemEncode('CERTIFICATE', certDer),
      privateKeyPem: _pemEncode('PRIVATE KEY', pkcs8),
      sha256Fingerprint: TvCrypto.sha256Hex(certDer),
    );
  }

  static Uint8List _bigIntToUnsignedBytes(BigInt value) {
    if (value == BigInt.zero) return Uint8List.fromList(const [0]);
    var hex = value.toRadixString(16);
    if (hex.length.isOdd) hex = '0$hex';
    final out = Uint8List(hex.length ~/ 2);
    for (var i = 0; i < out.length; i++) {
      out[i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return out;
  }

  static Uint8List _bigIntToFixedBytes(BigInt value, int targetLen) =>
      _padFixed(_bigIntToUnsignedBytes(value), targetLen);

  static Uint8List _padFixed(List<int> bytes, int targetLen) {
    if (bytes.length == targetLen) return Uint8List.fromList(bytes);
    final out = Uint8List(targetLen);
    if (bytes.length > targetLen) {
      out.setRange(0, targetLen, bytes.sublist(bytes.length - targetLen));
    } else {
      out.setRange(targetLen - bytes.length, targetLen, bytes);
    }
    return out;
  }

  static Uint8List _encodeLength(int length) {
    if (length < 0x80) return Uint8List.fromList([length]);
    final bytes = <int>[];
    var v = length;
    while (v > 0) {
      bytes.insert(0, v & 0xff);
      v >>= 8;
    }
    return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
  }

  static Uint8List _tlv(int tag, List<int> content) {
    final len = _encodeLength(content.length);
    final out = BytesBuilder(copy: false)
      ..addByte(tag)
      ..add(len)
      ..add(content);
    return out.toBytes();
  }

  static Uint8List _concat(List<Uint8List> parts) {
    final out = BytesBuilder(copy: false);
    for (final p in parts) {
      out.add(p);
    }
    return out.toBytes();
  }

  static Uint8List _seq(List<Uint8List> parts) => _tlv(0x30, _concat(parts));
  static Uint8List _set(List<Uint8List> parts) => _tlv(0x31, _concat(parts));
  static Uint8List _oid(List<int> encoded) => _tlv(0x06, encoded);
  static Uint8List _octetString(List<int> bytes) => _tlv(0x04, bytes);
  static Uint8List _utf8String(String s) => _tlv(0x0c, utf8.encode(s));
  static Uint8List _contextTag(int tagNum, Uint8List inner) =>
      _tlv(0xa0 | tagNum, inner);

  static Uint8List _bitString(List<int> bytes) =>
      _tlv(0x03, [0x00, ...bytes]);

  static Uint8List _integer(List<int> raw) {
    var start = 0;
    while (start < raw.length - 1 && raw[start] == 0) {
      start++;
    }
    final trimmed = raw.sublist(start);
    if ((trimmed[0] & 0x80) != 0) {
      return _tlv(0x02, [0x00, ...trimmed]);
    }
    return _tlv(0x02, trimmed);
  }

  static Uint8List _utcTime(DateTime dt) {
    final utc = dt.toUtc();
    String p2(int n) => n.toString().padLeft(2, '0');
    final yy = p2(utc.year % 100);
    final formatted =
        '$yy${p2(utc.month)}${p2(utc.day)}${p2(utc.hour)}${p2(utc.minute)}${p2(utc.second)}Z';
    return _tlv(0x17, ascii.encode(formatted));
  }

  static String _pemEncode(String label, List<int> der) {
    final b64 = base64Encode(der);
    final buf = StringBuffer('-----BEGIN $label-----\n');
    for (var i = 0; i < b64.length; i += 64) {
      final end = (i + 64 < b64.length) ? i + 64 : b64.length;
      buf.writeln(b64.substring(i, end));
    }
    buf.write('-----END $label-----\n');
    return buf.toString();
  }
}

/// Strictly validates that [host] is a private RFC1918 LAN IPv4 address.
///
/// Rejects public IPs, hostnames, multicast/link-local addresses, and
/// (unless [allowLoopbackForTests] is true) loopback addresses.
bool isValidPrivateLanHost(
  String host, {
  bool allowLoopbackForTests = false,
}) {
  final trimmed = host.trim();
  if (trimmed.isEmpty) return false;
  final addr = InternetAddress.tryParse(trimmed);
  if (addr == null || addr.type != InternetAddressType.IPv4) return false;
  final octets = addr.rawAddress;
  if (octets.length != 4) return false;
  final a = octets[0];
  final b = octets[1];
  if (allowLoopbackForTests && a == 127) return true;
  if (a == 10) return true;
  if (a == 172 && b >= 16 && b <= 31) return true;
  if (a == 192 && b == 168) return true;
  return false;
}

/// Picks the device's primary private LAN IPv4 address, if connected to Wi-Fi/LAN.
Future<String?> findLocalLanIpv4Address() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
      includeLinkLocal: false,
    );
    for (final iface in interfaces) {
      for (final addr in iface.addresses) {
        if (isValidPrivateLanHost(addr.address)) {
          return addr.address;
        }
      }
    }
  } catch (_) {}
  return null;
}
