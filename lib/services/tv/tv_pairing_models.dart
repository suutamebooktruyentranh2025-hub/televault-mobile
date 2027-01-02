import 'dart:convert';

import 'tv_crypto.dart';
import 'tv_tls_cert.dart';

/// Access level for a vault on a specific Android TV.
enum TvVaultAccessLevel {
  hidden,
  open,
  pinLocked,
}

/// QR payload rendered on an unpaired TV. Never contains Telegram secrets.
final class TvPairingQrPayload {
  const TvPairingQrPayload({
    required this.version,
    required this.host,
    required this.port,
    required this.sessionId,
    required this.certFingerprint,
    required this.challenge,
    required this.expiresAtEpochMs,
    this.tvName = 'Android TV',
  });

  static const int currentVersion = 1;
  static const int defaultTtlSeconds = 120;
  static const String scheme = 'televault-tv';

  final int version;
  final String host;
  final int port;
  final String sessionId;
  final String certFingerprint;
  final String challenge;
  final int expiresAtEpochMs;
  final String tvName;

  bool isExpired({DateTime? now}) {
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    return nowMs >= expiresAtEpochMs;
  }

  int remainingSeconds({DateTime? now}) {
    final nowMs = (now ?? DateTime.now()).millisecondsSinceEpoch;
    final diff = expiresAtEpochMs - nowMs;
    if (diff <= 0) return 0;
    return (diff / 1000).ceil();
  }

  String toQrString() {
    final uri = Uri(
      scheme: scheme,
      host: 'pair',
      queryParameters: <String, String>{
        'v': '$version',
        'h': host,
        'p': '$port',
        's': sessionId,
        'f': certFingerprint.toLowerCase(),
        'c': challenge,
        'e': '$expiresAtEpochMs',
        'n': tvName,
      },
    );
    return uri.toString();
  }

  static TvPairingQrPayload? tryParse(
    String raw, {
    bool allowLoopbackForTests = false,
  }) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    if (trimmed.startsWith('{')) {
      try {
        return _fromMap(
          jsonDecode(trimmed),
          allowLoopbackForTests: allowLoopbackForTests,
        );
      } catch (_) {
        return null;
      }
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != scheme || uri.host != 'pair') {
      return null;
    }
    final q = uri.queryParameters;
    final v = int.tryParse(q['v'] ?? '');
    final h = (q['h'] ?? '').trim();
    final p = int.tryParse(q['p'] ?? '');
    final s = (q['s'] ?? '').trim();
    final f = (q['f'] ?? '').trim().toLowerCase();
    final c = (q['c'] ?? '').trim();
    final e = int.tryParse(q['e'] ?? '');
    final n = (q['n'] ?? 'Android TV').trim();
    return _validate(
      version: v,
      host: h,
      port: p,
      sessionId: s,
      certFingerprint: f,
      challenge: c,
      expiresAtEpochMs: e,
      tvName: n.isEmpty ? 'Android TV' : n,
      allowLoopbackForTests: allowLoopbackForTests,
    );
  }

  static TvPairingQrPayload? _fromMap(
    Object? raw, {
    required bool allowLoopbackForTests,
  }) {
    if (raw is! Map) return null;
    return _validate(
      version: (raw['v'] as num?)?.toInt(),
      host: raw['h']?.toString().trim() ?? '',
      port: (raw['p'] as num?)?.toInt(),
      sessionId: raw['s']?.toString().trim() ?? '',
      certFingerprint: raw['f']?.toString().trim().toLowerCase() ?? '',
      challenge: raw['c']?.toString().trim() ?? '',
      expiresAtEpochMs: (raw['e'] as num?)?.toInt(),
      tvName: (raw['n']?.toString().trim().isNotEmpty ?? false)
          ? raw['n'].toString().trim()
          : 'Android TV',
      allowLoopbackForTests: allowLoopbackForTests,
    );
  }

  static TvPairingQrPayload? _validate({
    required int? version,
    required String host,
    required int? port,
    required String sessionId,
    required String certFingerprint,
    required String challenge,
    required int? expiresAtEpochMs,
    required String tvName,
    required bool allowLoopbackForTests,
  }) {
    if (version != currentVersion) return null;
    if (!isValidPrivateLanHost(
      host,
      allowLoopbackForTests: allowLoopbackForTests,
    )) {
      return null;
    }
    if (port == null || port <= 0 || port > 65535) return null;
    if (sessionId.length < 8) return null;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(certFingerprint)) return null;
    if (challenge.length < 16) return null;
    if (expiresAtEpochMs == null || expiresAtEpochMs <= 0) return null;
    return TvPairingQrPayload(
      version: version!,
      host: host,
      port: port,
      sessionId: sessionId,
      certFingerprint: certFingerprint,
      challenge: challenge,
      expiresAtEpochMs: expiresAtEpochMs,
      tvName: tvName,
    );
  }
}

/// Authorized vault policy enforced locally on a single Android TV.
final class TvVaultPolicy {
  TvVaultPolicy({
    required this.accountId,
    required this.tvDeviceId,
    required this.tvName,
    required this.version,
    required Set<int> allowedVaultIds,
    required Set<int> lockedVaultIds,
    this.pinHash,
    this.updatedAtMs = 0,
  })  : allowedVaultIds = Set<int>.unmodifiable(allowedVaultIds),
        lockedVaultIds = Set<int>.unmodifiable(
          lockedVaultIds.where(allowedVaultIds.contains),
        );

  final int accountId;
  final String tvDeviceId;
  final String tvName;
  final int version;
  final Set<int> allowedVaultIds;
  final Set<int> lockedVaultIds;
  final TvPinHash? pinHash;
  final int updatedAtMs;

  TvVaultAccessLevel accessLevelFor(int chatId) {
    if (!allowedVaultIds.contains(chatId)) return TvVaultAccessLevel.hidden;
    if (lockedVaultIds.contains(chatId)) return TvVaultAccessLevel.pinLocked;
    return TvVaultAccessLevel.open;
  }

  TvVaultPolicy copyWith({
    String? tvName,
    int? version,
    Set<int>? allowedVaultIds,
    Set<int>? lockedVaultIds,
    TvPinHash? pinHash,
    bool clearPinHash = false,
    int? updatedAtMs,
  }) {
    final nextAllowed = allowedVaultIds ?? this.allowedVaultIds;
    final nextLocked = (lockedVaultIds ?? this.lockedVaultIds)
        .where(nextAllowed.contains)
        .toSet();
    return TvVaultPolicy(
      accountId: accountId,
      tvDeviceId: tvDeviceId,
      tvName: tvName ?? this.tvName,
      version: version ?? this.version,
      allowedVaultIds: nextAllowed,
      lockedVaultIds: nextLocked,
      pinHash: clearPinHash ? null : (pinHash ?? this.pinHash),
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'accountId': accountId,
        'tvDeviceId': tvDeviceId,
        'tvName': tvName,
        'version': version,
        'allowedVaultIds': allowedVaultIds.toList()..sort(),
        'lockedVaultIds': lockedVaultIds.toList()..sort(),
        if (pinHash != null) 'pinHash': pinHash!.toJson(),
        'updatedAtMs': updatedAtMs,
      };

  static TvVaultPolicy? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final accountId = (raw['accountId'] as num?)?.toInt();
    final tvDeviceId = raw['tvDeviceId']?.toString().trim() ?? '';
    final tvName = raw['tvName']?.toString().trim() ?? 'Android TV';
    final version = (raw['version'] as num?)?.toInt();
    if (accountId == null || tvDeviceId.isEmpty || version == null) {
      return null;
    }
    final allowed = <int>{
      for (final x in (raw['allowedVaultIds'] as List? ?? const []))
        if (x is num) x.toInt(),
    };
    final locked = <int>{
      for (final x in (raw['lockedVaultIds'] as List? ?? const []))
        if (x is num) x.toInt(),
    };
    return TvVaultPolicy(
      accountId: accountId,
      tvDeviceId: tvDeviceId,
      tvName: tvName.isEmpty ? 'Android TV' : tvName,
      version: version,
      allowedVaultIds: allowed,
      lockedVaultIds: locked,
      pinHash: TvPinHash.fromJson(raw['pinHash']),
      updatedAtMs: (raw['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Independent record of one paired Android TV stored on the managing phone.
final class PairedTvRecord {
  const PairedTvRecord({
    required this.tvDeviceId,
    required this.name,
    required this.lastHost,
    required this.lastPort,
    required this.tvCertFingerprint,
    required this.tvPublicKeyBase64,
    required this.controllerPublicKeyBase64,
    required this.controllerKeyId,
    required this.accountId,
    required this.policy,
    this.lastSeenAtMs = 0,
    this.online = false,
  });

  final String tvDeviceId;
  final String name;
  final String lastHost;
  final int lastPort;
  final String tvCertFingerprint;
  final String tvPublicKeyBase64;
  final String controllerPublicKeyBase64;
  final String controllerKeyId;
  final int accountId;
  final TvVaultPolicy policy;
  final int lastSeenAtMs;
  final bool online;

  PairedTvRecord copyWith({
    String? name,
    String? lastHost,
    int? lastPort,
    TvVaultPolicy? policy,
    int? lastSeenAtMs,
    bool? online,
  }) =>
      PairedTvRecord(
        tvDeviceId: tvDeviceId,
        name: name ?? this.name,
        lastHost: lastHost ?? this.lastHost,
        lastPort: lastPort ?? this.lastPort,
        tvCertFingerprint: tvCertFingerprint,
        tvPublicKeyBase64: tvPublicKeyBase64,
        controllerPublicKeyBase64: controllerPublicKeyBase64,
        controllerKeyId: controllerKeyId,
        accountId: accountId,
        policy: policy ?? this.policy,
        lastSeenAtMs: lastSeenAtMs ?? this.lastSeenAtMs,
        online: online ?? this.online,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'tvDeviceId': tvDeviceId,
        'name': name,
        'lastHost': lastHost,
        'lastPort': lastPort,
        'tvCertFingerprint': tvCertFingerprint,
        'tvPublicKeyBase64': tvPublicKeyBase64,
        'controllerPublicKeyBase64': controllerPublicKeyBase64,
        'controllerKeyId': controllerKeyId,
        'accountId': accountId,
        'policy': policy.toJson(),
        'lastSeenAtMs': lastSeenAtMs,
      };

  static PairedTvRecord? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final tvDeviceId = raw['tvDeviceId']?.toString().trim() ?? '';
    final policy = TvVaultPolicy.fromJson(raw['policy']);
    final lastHost = raw['lastHost']?.toString().trim() ?? '';
    final lastPort = (raw['lastPort'] as num?)?.toInt() ?? 0;
    final fp = raw['tvCertFingerprint']?.toString().trim().toLowerCase() ?? '';
    final tvPub = raw['tvPublicKeyBase64']?.toString().trim() ?? '';
    final ctrlPub = raw['controllerPublicKeyBase64']?.toString().trim() ?? '';
    final ctrlKeyId = raw['controllerKeyId']?.toString().trim() ?? '';
    final accountId = (raw['accountId'] as num?)?.toInt();
    if (tvDeviceId.isEmpty ||
        policy == null ||
        lastHost.isEmpty ||
        lastPort <= 0 ||
        fp.isEmpty ||
        tvPub.isEmpty ||
        ctrlPub.isEmpty ||
        accountId == null) {
      return null;
    }
    return PairedTvRecord(
      tvDeviceId: tvDeviceId,
      name: (raw['name']?.toString().trim().isNotEmpty ?? false)
          ? raw['name'].toString().trim()
          : policy.tvName,
      lastHost: lastHost,
      lastPort: lastPort,
      tvCertFingerprint: fp,
      tvPublicKeyBase64: tvPub,
      controllerPublicKeyBase64: ctrlPub,
      controllerKeyId: ctrlKeyId,
      accountId: accountId,
      policy: policy,
      lastSeenAtMs: (raw['lastSeenAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}

/// Versioned, idempotent configuration update command sent from mobile to TV.
final class TvConfigUpdateCommand {
  const TvConfigUpdateCommand({
    required this.operationId,
    required this.version,
    required this.tvName,
    required this.allowedVaultIds,
    required this.lockedVaultIds,
    this.pinHash,
    this.clearPin = false,
  });

  final String operationId;
  final int version;
  final String tvName;
  final Set<int> allowedVaultIds;
  final Set<int> lockedVaultIds;
  final TvPinHash? pinHash;
  final bool clearPin;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'operationId': operationId,
        'version': version,
        'tvName': tvName,
        'allowedVaultIds': allowedVaultIds.toList()..sort(),
        'lockedVaultIds': lockedVaultIds.where(allowedVaultIds.contains).toList()
          ..sort(),
        if (pinHash != null) 'pinHash': pinHash!.toJson(),
        'clearPin': clearPin,
      };

  static TvConfigUpdateCommand? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final opId = raw['operationId']?.toString().trim() ?? '';
    final version = (raw['version'] as num?)?.toInt();
    final tvName = raw['tvName']?.toString().trim() ?? '';
    if (opId.isEmpty || version == null || version <= 0 || tvName.isEmpty) {
      return null;
    }
    final allowed = <int>{
      for (final x in (raw['allowedVaultIds'] as List? ?? const []))
        if (x is num) x.toInt(),
    };
    final locked = <int>{
      for (final x in (raw['lockedVaultIds'] as List? ?? const []))
        if (x is num) x.toInt(),
    }..removeWhere((id) => !allowed.contains(id));
    return TvConfigUpdateCommand(
      operationId: opId,
      version: version,
      tvName: tvName,
      allowedVaultIds: allowed,
      lockedVaultIds: locked,
      pinHash: TvPinHash.fromJson(raw['pinHash']),
      clearPin: raw['clearPin'] == true,
    );
  }
}

/// Live status snapshot reported by a paired TV.
final class TvRemoteStatus {
  const TvRemoteStatus({
    required this.tvDeviceId,
    required this.tvName,
    required this.accountId,
    required this.policyVersion,
    required this.allowedCount,
    required this.lockedCount,
    required this.ready,
    this.host,
    this.port,
  });

  final String tvDeviceId;
  final String tvName;
  final int accountId;
  final int policyVersion;
  final int allowedCount;
  final int lockedCount;
  final bool ready;
  final String? host;
  final int? port;

  static TvRemoteStatus? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final tvDeviceId = raw['tvDeviceId']?.toString().trim() ?? '';
    if (tvDeviceId.isEmpty) return null;
    return TvRemoteStatus(
      tvDeviceId: tvDeviceId,
      tvName: raw['tvName']?.toString().trim() ?? 'Android TV',
      accountId: (raw['accountId'] as num?)?.toInt() ?? 0,
      policyVersion: (raw['policyVersion'] as num?)?.toInt() ?? 0,
      allowedCount: (raw['allowedCount'] as num?)?.toInt() ?? 0,
      lockedCount: (raw['lockedCount'] as num?)?.toInt() ?? 0,
      ready: raw['ready'] == true,
    );
  }
}

/// Result of unlinking a TV, keeping local wipe and Telegram logout distinct.
final class TvUnlinkResult {
  const TvUnlinkResult({
    required this.localWiped,
    required this.telegramLoggedOut,
    this.message,
  });

  final bool localWiped;
  final bool telegramLoggedOut;
  final String? message;
}
