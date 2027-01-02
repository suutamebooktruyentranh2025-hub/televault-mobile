import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tv_crypto.dart';
import 'tv_pairing_models.dart';
import 'tv_tls_cert.dart';

/// UDP discovery port used by mobile to find paired TVs after DHCP IP changes.
const int kTvDiscoveryPort = 47821;
const String kTvDiscoveryProbe = 'TELEVAULT_TV_DISCOVER_V1';

/// Pending pairing request presented to the TV user for physical confirmation.
final class TvIncomingPairingRequest {
  const TvIncomingPairingRequest({
    required this.sessionId,
    required this.phoneName,
    required this.verificationCode,
    required this.controllerPublicKeyBase64,
  });

  final String sessionId;
  final String phoneName;
  final String verificationCode;
  final String controllerPublicKeyBase64;
}

/// Callback snapshot exposed by the TV runtime to `/pair/tdlib-link`.
final class TvTdlibPairState {
  const TvTdlibPairState({
    required this.authState,
    this.qrLink,
    this.linkSequence = 0,
    this.linkExpiresAtEpochMs,
    this.error,
  });

  final String authState;
  final String? qrLink;
  final int linkSequence;
  final int? linkExpiresAtEpochMs;
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'authState': authState,
        if (qrLink != null) 'qrLink': qrLink,
        'linkSequence': linkSequence,
        if (linkExpiresAtEpochMs != null)
          'linkExpiresAtEpochMs': linkExpiresAtEpochMs,
        if (error != null) 'error': error,
      };
}

/// Delegate implemented by `TvSessionProvider` to handle pairing, policy
/// updates, and unlink operations atomically.
abstract interface class TvLanServerDelegate {
  String get tvDeviceId;
  String get tvName;
  bool get isPaired;
  bool get isReady;
  TvVaultPolicy? get currentPolicy;
  String? get authorizedControllerPublicKey;
  TvTdlibPairState get tdlibPairState;

  void onPairingRequest(TvIncomingPairingRequest request);
  void onPairingCancelled(String sessionId);

  Future<void> onPairingCommit({
    required String controllerPublicKeyBase64,
    required int apiId,
    required String apiHash,
  });

  Future<String?> onPairing2faPassword(String password);

  /// Verifies TDLib is ready & account matches [expectedAccountId], then
  /// atomically saves [policy] and marks the TV paired.
  Future<({bool ok, String? error})> onPairingComplete({
    required TvVaultPolicy policy,
    required int expectedAccountId,
  });

  /// Applies a versioned, idempotent config update.
  Future<TvRemoteStatus> onApplyConfig(TvConfigUpdateCommand command);

  /// Immediately locks UI, logs out TDLib (best-effort), wipes local TV data,
  /// and returns to unpaired QR state.
  Future<TvUnlinkResult> onUnlink();
}

/// Foreground-only HTTPS LAN server on Android TV with certificate pinning
/// and mutual Ed25519 request/response signing.
final class TvLanServer {
  TvLanServer({
    required this.tlsIdentity,
    required this.tvKeyPair,
    required this.delegate,
    this.bindAddress,
    this.port = 0,
    this.enableDiscovery = true,
    this.allowLoopbackForTests = false,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final TvTlsIdentity tlsIdentity;
  final TvEd25519KeyPair tvKeyPair;
  final TvLanServerDelegate delegate;
  final InternetAddress? bindAddress;
  final int port;
  final bool enableDiscovery;
  final bool allowLoopbackForTests;
  final DateTime Function() _now;

  final TvReplayNonceCache _nonces = TvReplayNonceCache();
  HttpServer? _server;
  RawDatagramSocket? _discoverySocket;

  TvPairingQrPayload? _activeQr;
  String? _activePairingSessionId;
  String? _pendingControllerPubKey;
  String? _pendingVerificationCode;
  String _pairingApprovalStatus = 'idle'; // idle | pending | approved | rejected
  bool _pairingCommitted = false;

  int get boundPort => _server?.port ?? 0;
  bool get isRunning => _server != null;
  TvPairingQrPayload? get activeQr => _activeQr;

  Future<int> start() async {
    if (_server != null) return _server!.port;
    final ctx = tlsIdentity.toSecurityContext();
    final server = await HttpServer.bindSecure(
      bindAddress ?? InternetAddress.anyIPv4,
      port,
      ctx,
      shared: false,
    );
    _server = server;
    unawaited(_serve(server));
    if (enableDiscovery) {
      await _startDiscoveryResponder();
    }
    return server.port;
  }

  Future<void> _startDiscoveryResponder() async {
    try {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        kTvDiscoveryPort,
        reuseAddress: true,
      );
      _discoverySocket = sock;
      sock.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = sock.receive();
        if (dg == null) return;
        final msg = utf8.decode(dg.data, allowMalformed: true).trim();
        if (!msg.startsWith(kTvDiscoveryProbe)) return;
        final parts = msg.split(':');
        final targetId = parts.length > 1 ? parts[1].trim() : '';
        if (targetId.isNotEmpty && targetId != delegate.tvDeviceId) return;
        final reply = jsonEncode(<String, dynamic>{
          'type': 'TELEVAULT_TV_ANNOUNCE_V1',
          'deviceId': delegate.tvDeviceId,
          'name': delegate.tvName,
          'port': boundPort,
          'certFingerprint': tlsIdentity.sha256Fingerprint,
          'paired': delegate.isPaired,
        });
        sock.send(utf8.encode(reply), dg.address, dg.port);
      });
    } catch (_) {
      // Best-effort discovery; direct IP pairing still works if UDP blocked.
    }
  }

  Future<void> stop() async {
    _discoverySocket?.close();
    _discoverySocket = null;
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }

  /// Generates a fresh 120-second pairing QR payload and invalidates any old one.
  TvPairingQrPayload generateQrPayload({
    required String host,
    Duration ttl = const Duration(seconds: TvPairingQrPayload.defaultTtlSeconds),
  }) {
    final sessionId = TvCrypto.randomTokenBase64Url(12);
    final challenge = TvCrypto.randomTokenBase64Url(24);
    final expiresAt = _now().add(ttl).millisecondsSinceEpoch;
    final payload = TvPairingQrPayload(
      version: TvPairingQrPayload.currentVersion,
      host: host,
      port: boundPort,
      sessionId: sessionId,
      certFingerprint: tlsIdentity.sha256Fingerprint,
      challenge: challenge,
      expiresAtEpochMs: expiresAt,
      tvName: delegate.tvName,
    );
    _activeQr = payload;
    _activePairingSessionId = null;
    _pendingControllerPubKey = null;
    _pendingVerificationCode = null;
    _pairingApprovalStatus = 'idle';
    _pairingCommitted = false;
    return payload;
  }

  void approvePendingPairing() {
    if (_pairingApprovalStatus == 'pending') {
      _pairingApprovalStatus = 'approved';
    }
  }

  void rejectPendingPairing() {
    final sid = _activePairingSessionId;
    _pairingApprovalStatus = 'rejected';
    _activePairingSessionId = null;
    _pendingControllerPubKey = null;
    _pendingVerificationCode = null;
    _pairingCommitted = false;
    if (sid != null) delegate.onPairingCancelled(sid);
  }

  void resetPairingTransaction() {
    _activePairingSessionId = null;
    _pendingControllerPubKey = null;
    _pendingVerificationCode = null;
    _pairingApprovalStatus = 'idle';
    _pairingCommitted = false;
  }

  Future<void> _serve(HttpServer server) async {
    await for (final req in server) {
      unawaited(_handleRequest(req));
    }
  }

  Future<void> _handleRequest(HttpRequest req) async {
    try {
      final path = req.uri.path;
      final method = req.method.toUpperCase();
      final bodyBytes = await _readBodyBounded(req, maxBytes: 128 * 1024);
      if (bodyBytes == null) {
        await _sendJson(req, 413, {'error': 'payload_too_large'});
        return;
      }

      if (path == '/pair/hello' && method == 'POST') {
        await _handlePairHello(req, bodyBytes);
        return;
      }
      if (path == '/pair/status' && method == 'POST') {
        await _handlePairStatus(req, bodyBytes);
        return;
      }
      if (path == '/pair/commit' && method == 'POST') {
        await _handlePairCommit(req, bodyBytes);
        return;
      }
      if (path == '/pair/tdlib-link' && method == 'GET') {
        if (!await _verifyControllerAuth(
          req,
          bodyBytes,
          expectedPubKey: _pendingControllerPubKey,
        )) {
          return;
        }
        await _sendSignedJson(req, 200, delegate.tdlibPairState.toJson());
        return;
      }
      if (path == '/pair/2fa' && method == 'POST') {
        if (!await _verifyControllerAuth(
          req,
          bodyBytes,
          expectedPubKey: _pendingControllerPubKey,
        )) {
          return;
        }
        await _handlePair2fa(req, bodyBytes);
        return;
      }
      if (path == '/pair/complete' && method == 'POST') {
        if (!await _verifyControllerAuth(
          req,
          bodyBytes,
          expectedPubKey: _pendingControllerPubKey,
        )) {
          return;
        }
        await _handlePairComplete(req, bodyBytes);
        return;
      }

      // Management endpoints require the permanently paired controller key.
      if (path.startsWith('/manage/')) {
        final ctrlKey = delegate.authorizedControllerPublicKey;
        if (!delegate.isPaired || ctrlKey == null || ctrlKey.isEmpty) {
          await _sendJson(req, 401, {'error': 'not_paired'});
          return;
        }
        if (!await _verifyControllerAuth(
          req,
          bodyBytes,
          expectedPubKey: ctrlKey,
        )) {
          return;
        }
        if (path == '/manage/status' && method == 'GET') {
          final policy = delegate.currentPolicy;
          await _sendSignedJson(req, 200, <String, dynamic>{
            'tvDeviceId': delegate.tvDeviceId,
            'tvName': delegate.tvName,
            'accountId': policy?.accountId ?? 0,
            'policyVersion': policy?.version ?? 0,
            'allowedCount': policy?.allowedVaultIds.length ?? 0,
            'lockedCount': policy?.lockedVaultIds.length ?? 0,
            'ready': delegate.isReady,
          });
          return;
        }
        if (path == '/manage/config' && method == 'POST') {
          final decoded = _tryDecodeJson(bodyBytes);
          final cmd = TvConfigUpdateCommand.fromJson(decoded);
          if (cmd == null) {
            await _sendSignedJson(req, 400, {'error': 'invalid_config_command'});
            return;
          }
          final status = await delegate.onApplyConfig(cmd);
          await _sendSignedJson(req, 200, <String, dynamic>{
            'tvDeviceId': status.tvDeviceId,
            'tvName': status.tvName,
            'accountId': status.accountId,
            'policyVersion': status.policyVersion,
            'allowedCount': status.allowedCount,
            'lockedCount': status.lockedCount,
            'ready': status.ready,
          });
          return;
        }
        if (path == '/manage/unlink' && method == 'POST') {
          final result = await delegate.onUnlink();
          await _sendSignedJson(req, 200, <String, dynamic>{
            'localWiped': result.localWiped,
            'telegramLoggedOut': result.telegramLoggedOut,
            if (result.message != null) 'message': result.message,
          });
          return;
        }
      }

      await _sendJson(req, 404, {'error': 'not_found'});
    } catch (_) {
      try {
        await _sendJson(req, 500, {'error': 'internal_error'});
      } catch (_) {}
    }
  }

  Future<void> _handlePairHello(HttpRequest req, List<int> bodyBytes) async {
    if (delegate.isPaired) {
      await _sendJson(req, 409, {'error': 'already_paired'});
      return;
    }
    final qr = _activeQr;
    if (qr == null) {
      await _sendJson(req, 400, {'error': 'no_active_qr'});
      return;
    }
    if (qr.isExpired(now: _now())) {
      await _sendJson(req, 410, {'error': 'qr_expired'});
      return;
    }
    final body = _tryDecodeJson(bodyBytes);
    if (body is! Map) {
      await _sendJson(req, 400, {'error': 'invalid_json'});
      return;
    }
    final sessionId = body['sessionId']?.toString().trim() ?? '';
    final challenge = body['challenge']?.toString().trim() ?? '';
    final ctrlPub = body['controllerPublicKey']?.toString().trim() ?? '';
    final phoneName = body['phoneName']?.toString().trim() ?? 'Mobile';
    if (sessionId != qr.sessionId ||
        challenge != qr.challenge ||
        ctrlPub.isEmpty) {
      await _sendJson(req, 403, {'error': 'invalid_challenge'});
      return;
    }
    if (_activePairingSessionId != null &&
        _pendingControllerPubKey != null &&
        _pendingControllerPubKey != ctrlPub) {
      await _sendJson(req, 409, {'error': 'pairing_in_progress'});
      return;
    }

    final verificationCode = TvCrypto.deriveVerificationCode(
      tvCertFingerprint: tlsIdentity.sha256Fingerprint,
      challenge: challenge,
      controllerPublicKeyBase64: ctrlPub,
    );
    _activePairingSessionId = sessionId;
    _pendingControllerPubKey = ctrlPub;
    _pendingVerificationCode = verificationCode;
    _pairingApprovalStatus = 'pending';
    _pairingCommitted = false;

    delegate.onPairingRequest(TvIncomingPairingRequest(
      sessionId: sessionId,
      phoneName: phoneName.isEmpty ? 'Mobile' : phoneName,
      verificationCode: verificationCode,
      controllerPublicKeyBase64: ctrlPub,
    ));

    await _sendSignedJson(req, 200, <String, dynamic>{
      'tvDeviceId': delegate.tvDeviceId,
      'tvName': delegate.tvName,
      'tvPublicKey': tvKeyPair.publicKeyBase64,
      'verificationCode': verificationCode,
      'status': _pairingApprovalStatus,
    });
  }

  Future<void> _handlePairStatus(HttpRequest req, List<int> bodyBytes) async {
    final body = _tryDecodeJson(bodyBytes);
    if (body is! Map) {
      await _sendJson(req, 400, {'error': 'invalid_json'});
      return;
    }
    final sessionId = body['sessionId']?.toString().trim() ?? '';
    final ctrlPub = body['controllerPublicKey']?.toString().trim() ?? '';
    if (sessionId.isEmpty ||
        sessionId != _activeQr?.sessionId ||
        (_pendingControllerPubKey != null &&
            ctrlPub != _pendingControllerPubKey)) {
      await _sendJson(req, 403, {'error': 'invalid_session'});
      return;
    }
    await _sendSignedJson(req, 200, <String, dynamic>{
      'status': _pairingApprovalStatus,
      if (_pendingVerificationCode != null)
        'verificationCode': _pendingVerificationCode,
    });
  }

  Future<void> _handlePairCommit(HttpRequest req, List<int> bodyBytes) async {
    if (_pairingApprovalStatus != 'approved' ||
        _pendingControllerPubKey == null) {
      await _sendJson(req, 403, {'error': 'pairing_not_approved'});
      return;
    }
    if (!await _verifyControllerAuth(
      req,
      bodyBytes,
      expectedPubKey: _pendingControllerPubKey,
    )) {
      return;
    }
    if (_pairingCommitted) {
      await _sendSignedJson(req, 200, {'ok': true, 'alreadyCommitted': true});
      return;
    }
    final body = _tryDecodeJson(bodyBytes);
    if (body is! Map) {
      await _sendSignedJson(req, 400, {'error': 'invalid_json'});
      return;
    }
    final apiId = (body['apiId'] as num?)?.toInt() ?? 0;
    final apiHash = body['apiHash']?.toString().trim() ?? '';
    if (apiId <= 0 || apiHash.isEmpty) {
      await _sendSignedJson(req, 400, {'error': 'invalid_api_credentials'});
      return;
    }
    _pairingCommitted = true;
    await delegate.onPairingCommit(
      controllerPublicKeyBase64: _pendingControllerPubKey!,
      apiId: apiId,
      apiHash: apiHash,
    );
    await _sendSignedJson(req, 200, {'ok': true});
  }

  Future<void> _handlePair2fa(HttpRequest req, List<int> bodyBytes) async {
    final body = _tryDecodeJson(bodyBytes);
    if (body is! Map) {
      await _sendSignedJson(req, 400, {'error': 'invalid_json'});
      return;
    }
    final password = body['password']?.toString() ?? '';
    if (password.isEmpty) {
      await _sendSignedJson(req, 400, {'error': 'empty_password'});
      return;
    }
    // Pass straight to TDLib; never log or persist.
    final error = await delegate.onPairing2faPassword(password);
    if (error != null) {
      await _sendSignedJson(req, 400, {'ok': false, 'error': error});
      return;
    }
    await _sendSignedJson(req, 200, {'ok': true});
  }

  Future<void> _handlePairComplete(HttpRequest req, List<int> bodyBytes) async {
    final body = _tryDecodeJson(bodyBytes);
    if (body is! Map) {
      await _sendSignedJson(req, 400, {'error': 'invalid_json'});
      return;
    }
    final expectedAccountId = (body['expectedAccountId'] as num?)?.toInt();
    final policy = TvVaultPolicy.fromJson(body['policy']);
    if (expectedAccountId == null || expectedAccountId <= 0 || policy == null) {
      await _sendSignedJson(req, 400, {'error': 'invalid_policy'});
      return;
    }
    final result = await delegate.onPairingComplete(
      policy: policy,
      expectedAccountId: expectedAccountId,
    );
    if (!result.ok) {
      resetPairingTransaction();
      await _sendSignedJson(req, 409, {
        'ok': false,
        'error': result.error ?? 'pairing_complete_failed',
      });
      return;
    }
    _activeQr = null;
    resetPairingTransaction();
    await _sendSignedJson(req, 200, {'ok': true});
  }

  Future<bool> _verifyControllerAuth(
    HttpRequest req,
    List<int> bodyBytes, {
    required String? expectedPubKey,
  }) async {
    if (expectedPubKey == null || expectedPubKey.isEmpty) {
      await _sendJson(req, 401, {'error': 'unauthorized'});
      return false;
    }
    final tsRaw = req.headers.value('x-tv-timestamp');
    final nonce = req.headers.value('x-tv-nonce');
    final sig = req.headers.value('x-tv-signature');
    final ts = int.tryParse(tsRaw ?? '');
    if (ts == null || nonce == null || sig == null) {
      await _sendJson(req, 401, {'error': 'missing_auth_headers'});
      return false;
    }
    if (!_nonces.checkAndRecord(timestampMs: ts, nonce: nonce)) {
      await _sendJson(req, 401, {'error': 'replayed_or_expired_request'});
      return false;
    }
    final payload = TvCrypto.canonicalPayload(
      method: req.method,
      path: req.uri.path,
      timestampMs: ts,
      nonce: nonce,
      bodyBytes: bodyBytes,
    );
    final valid = await TvCrypto.verifyBase64(
      publicKeyBase64: expectedPubKey,
      message: payload,
      signatureBase64: sig,
    );
    if (!valid) {
      await _sendJson(req, 401, {'error': 'invalid_signature'});
      return false;
    }
    return true;
  }

  Future<void> _sendSignedJson(
    HttpRequest req,
    int statusCode,
    Map<String, dynamic> data,
  ) async {
    final bytes = utf8.encode(jsonEncode(data));
    final ts = _now().millisecondsSinceEpoch;
    final nonce = req.headers.value('x-tv-nonce') ??
        TvCrypto.randomTokenBase64Url(12);
    final payload = TvCrypto.canonicalPayload(
      method: 'RESP',
      path: req.uri.path,
      timestampMs: ts,
      nonce: nonce,
      bodyBytes: bytes,
    );
    final sig = await TvCrypto.signBase64(
      keyPair: tvKeyPair,
      message: payload,
    );
    req.response.statusCode = statusCode;
    req.response.headers.contentType = ContentType.json;
    req.response.headers.set('x-tv-timestamp', '$ts');
    req.response.headers.set('x-tv-nonce', nonce);
    req.response.headers.set('x-tv-signature', sig);
    req.response.add(bytes);
    await req.response.close();
  }

  Future<void> _sendJson(
    HttpRequest req,
    int statusCode,
    Map<String, dynamic> data,
  ) async {
    final bytes = utf8.encode(jsonEncode(data));
    req.response.statusCode = statusCode;
    req.response.headers.contentType = ContentType.json;
    req.response.add(bytes);
    await req.response.close();
  }

  Future<List<int>?> _readBodyBounded(
    HttpRequest req, {
    required int maxBytes,
  }) async {
    final chunks = <int>[];
    await for (final chunk in req) {
      chunks.addAll(chunk);
      if (chunks.length > maxBytes) return null;
    }
    return chunks;
  }

  Object? _tryDecodeJson(List<int> bytes) {
    if (bytes.isEmpty) return null;
    try {
      return jsonDecode(utf8.decode(bytes));
    } catch (_) {
      return null;
    }
  }
}
