import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'tv_crypto.dart';
import 'tv_lan_server.dart';
import 'tv_pairing_models.dart';
import 'tv_tls_cert.dart';

/// Typed exception raised by [TvLanClient] for transport or auth failures.
final class TvLanException implements Exception {
  const TvLanException(this.code, this.message, {this.statusCode});

  final String code;
  final String message;
  final int? statusCode;

  @override
  String toString() => 'TvLanException($code): $message';
}

/// Discovery reply from a TV on the same Wi-Fi LAN.
final class TvDiscoveredEndpoint {
  const TvDiscoveredEndpoint({
    required this.deviceId,
    required this.name,
    required this.host,
    required this.port,
    required this.certFingerprint,
    required this.paired,
  });

  final String deviceId;
  final String name;
  final String host;
  final int port;
  final String certFingerprint;
  final bool paired;
}

/// Mobile HTTPS client for direct Wi-Fi communication with Android TV.
///
/// Strictly enforces:
/// - RFC1918 private IPv4 targets only (no public IPs, no redirects)
/// - Certificate SHA-256 fingerprint pinning from the very first connection
/// - Mutual Ed25519 request/response signing for authenticated calls
final class TvLanClient {
  TvLanClient({
    this.timeout = const Duration(seconds: 8),
    this.allowLoopbackForTests = false,
  });

  final Duration timeout;
  final bool allowLoopbackForTests;

  HttpClient _buildPinnedClient(String expectedFingerprint) {
    final expected = expectedFingerprint.trim().toLowerCase();
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..idleTimeout = const Duration(seconds: 5);
    client.badCertificateCallback = (X509Certificate cert, String host, int port) {
      if (!isValidPrivateLanHost(
        host,
        allowLoopbackForTests: allowLoopbackForTests,
      )) {
        return false;
      }
      final actual = TvCrypto.sha256Hex(cert.der);
      return TvCrypto.constantTimeEquals(
        utf8.encode(actual),
        utf8.encode(expected),
      );
    };
    return client;
  }

  Future<Map<String, dynamic>> _request({
    required String host,
    required int port,
    required String expectedFingerprint,
    required String method,
    required String path,
    Map<String, dynamic>? body,
    TvEd25519KeyPair? signWithKeyPair,
    String? verifyTvPublicKey,
  }) async {
    if (!isValidPrivateLanHost(
      host,
      allowLoopbackForTests: allowLoopbackForTests,
    )) {
      throw const TvLanException(
        'invalid_lan_host',
        'Chỉ chấp nhận địa chỉ Wi-Fi nội bộ hợp lệ.',
      );
    }
    final client = _buildPinnedClient(expectedFingerprint);
    try {
      final uri = Uri(scheme: 'https', host: host, port: port, path: path);
      final req = await client.openUrl(method, uri).timeout(timeout);
      req.followRedirects = false;
      final bodyBytes = body == null
          ? const <int>[]
          : utf8.encode(jsonEncode(body));
      final nonce = TvCrypto.randomTokenBase64Url(12);
      final ts = DateTime.now().millisecondsSinceEpoch;
      if (signWithKeyPair != null) {
        final payload = TvCrypto.canonicalPayload(
          method: method,
          path: path,
          timestampMs: ts,
          nonce: nonce,
          bodyBytes: bodyBytes,
        );
        final sig = await TvCrypto.signBase64(
          keyPair: signWithKeyPair,
          message: payload,
        );
        req.headers.set('x-tv-timestamp', '$ts');
        req.headers.set('x-tv-nonce', nonce);
        req.headers.set('x-tv-signature', sig);
      }
      if (bodyBytes.isNotEmpty) {
        req.headers.contentType = ContentType.json;
        req.add(bodyBytes);
      }
      final resp = await req.close().timeout(timeout);
      final respBytes = await resp
          .fold<List<int>>(<int>[], (acc, chunk) => acc..addAll(chunk))
          .timeout(timeout);

      Map<String, dynamic> json;
      try {
        final decoded = jsonDecode(utf8.decode(respBytes));
        json = decoded is Map
            ? Map<String, dynamic>.from(decoded)
            : <String, dynamic>{};
      } catch (_) {
        json = <String, dynamic>{};
      }

      if (resp.statusCode >= 300 && resp.statusCode < 400) {
        throw TvLanException(
          'redirect_rejected',
          'Từ chối chuyển hướng từ TV.',
          statusCode: resp.statusCode,
        );
      }

      if (resp.statusCode >= 400) {
        final code = json['error']?.toString() ?? 'http_${resp.statusCode}';
        throw TvLanException(
          code,
          _errorMessageForCode(code),
          statusCode: resp.statusCode,
        );
      }

      if (verifyTvPublicKey != null && verifyTvPublicKey.isNotEmpty) {
        final respTsRaw = resp.headers.value('x-tv-timestamp');
        final respNonce = resp.headers.value('x-tv-nonce');
        final respSig = resp.headers.value('x-tv-signature');
        final respTs = int.tryParse(respTsRaw ?? '');
        if (respTs == null || respNonce == null || respSig == null) {
          throw const TvLanException(
            'missing_tv_signature',
            'TV không ký phản hồi xác thực.',
          );
        }
        final respPayload = TvCrypto.canonicalPayload(
          method: 'RESP',
          path: path,
          timestampMs: respTs,
          nonce: respNonce,
          bodyBytes: respBytes,
        );
        final ok = await TvCrypto.verifyBase64(
          publicKeyBase64: verifyTvPublicKey,
          message: respPayload,
          signatureBase64: respSig,
        );
        if (!ok) {
          throw const TvLanException(
            'invalid_tv_signature',
            'Chữ ký xác thực từ TV không hợp lệ.',
          );
        }
      }

      return json;
    } on TvLanException {
      rethrow;
    } on HandshakeException catch (e) {
      throw TvLanException(
        'tls_pin_failed',
        'Không thể xác minh chứng chỉ bảo mật của TV: ${e.message}',
      );
    } on SocketException {
      throw const TvLanException(
        'network_unreachable',
        'Không kết nối được TV. Hãy kiểm tra cùng mạng Wi-Fi hoặc tắt chế độ cách ly thiết bị trên router.',
      );
    } on TimeoutException {
      throw const TvLanException(
        'timeout',
        'TV không phản hồi kịp thời.',
      );
    } finally {
      client.close(force: true);
    }
  }

  /// Step 1 of pairing: initiate handshake and receive TV public key + 6-digit code.
  Future<({
    String tvDeviceId,
    String tvName,
    String tvPublicKeyBase64,
    String verificationCode,
    String status,
  })> pairHello({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String phoneName,
  }) async {
    final json = await _request(
      host: qr.host,
      port: qr.port,
      expectedFingerprint: qr.certFingerprint,
      method: 'POST',
      path: '/pair/hello',
      body: <String, dynamic>{
        'sessionId': qr.sessionId,
        'challenge': qr.challenge,
        'controllerPublicKey': controllerKeyPair.publicKeyBase64,
        'phoneName': phoneName,
      },
    );
    final tvPub = json['tvPublicKey']?.toString() ?? '';
    final tvId = json['tvDeviceId']?.toString() ?? '';
    final tvName = json['tvName']?.toString() ?? qr.tvName;
    final code = json['verificationCode']?.toString() ?? '';
    final status = json['status']?.toString() ?? 'pending';
    return (
      tvDeviceId: tvId,
      tvName: tvName,
      tvPublicKeyBase64: tvPub,
      verificationCode: code,
      status: status,
    );
  }

  /// Step 2 of pairing: poll whether TV user accepted or rejected the pairing.
  Future<String> pairStatus({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String tvPublicKeyBase64,
  }) async {
    final json = await _request(
      host: qr.host,
      port: qr.port,
      expectedFingerprint: qr.certFingerprint,
      method: 'POST',
      path: '/pair/status',
      body: <String, dynamic>{
        'sessionId': qr.sessionId,
        'controllerPublicKey': controllerKeyPair.publicKeyBase64,
      },
      verifyTvPublicKey: tvPublicKeyBase64,
    );
    return json['status']?.toString() ?? 'pending';
  }

  /// Step 3 of pairing: send Telegram API credentials for TV only and start TDLib QR login.
  Future<void> pairCommit({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String tvPublicKeyBase64,
    required int apiId,
    required String apiHash,
  }) async {
    await _request(
      host: qr.host,
      port: qr.port,
      expectedFingerprint: qr.certFingerprint,
      method: 'POST',
      path: '/pair/commit',
      body: <String, dynamic>{
        'apiId': apiId,
        'apiHash': apiHash,
      },
      signWithKeyPair: controllerKeyPair,
      verifyTvPublicKey: tvPublicKeyBase64,
    );
  }

  /// Step 4 of pairing: poll TV's TDLib QR link / auth state.
  Future<TvTdlibPairState> fetchTdlibPairState({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String tvPublicKeyBase64,
  }) async {
    final json = await _request(
      host: qr.host,
      port: qr.port,
      expectedFingerprint: qr.certFingerprint,
      method: 'GET',
      path: '/pair/tdlib-link',
      signWithKeyPair: controllerKeyPair,
      verifyTvPublicKey: tvPublicKeyBase64,
    );
    return TvTdlibPairState(
      authState: json['authState']?.toString() ?? 'starting',
      qrLink: json['qrLink']?.toString(),
      linkSequence: (json['linkSequence'] as num?)?.toInt() ?? 0,
      linkExpiresAtEpochMs: (json['linkExpiresAtEpochMs'] as num?)?.toInt(),
      error: json['error']?.toString(),
    );
  }

  /// Optional 2FA step: send password once over TLS+signed channel; never stored.
  Future<({bool ok, String? error})> submitPairing2fa({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String tvPublicKeyBase64,
    required String password,
  }) async {
    try {
      await _request(
        host: qr.host,
        port: qr.port,
        expectedFingerprint: qr.certFingerprint,
        method: 'POST',
        path: '/pair/2fa',
        body: <String, dynamic>{'password': password},
        signWithKeyPair: controllerKeyPair,
        verifyTvPublicKey: tvPublicKeyBase64,
      );
      return (ok: true, error: null);
    } on TvLanException catch (e) {
      return (ok: false, error: e.message);
    }
  }

  /// Step 5 of pairing: verify account match and atomically commit policy on TV.
  Future<void> pairComplete({
    required TvPairingQrPayload qr,
    required TvEd25519KeyPair controllerKeyPair,
    required String tvPublicKeyBase64,
    required int expectedAccountId,
    required TvVaultPolicy policy,
  }) async {
    await _request(
      host: qr.host,
      port: qr.port,
      expectedFingerprint: qr.certFingerprint,
      method: 'POST',
      path: '/pair/complete',
      body: <String, dynamic>{
        'expectedAccountId': expectedAccountId,
        'policy': policy.toJson(),
      },
      signWithKeyPair: controllerKeyPair,
      verifyTvPublicKey: tvPublicKeyBase64,
    );
  }

  Future<TvRemoteStatus> fetchStatus({
    required PairedTvRecord device,
    required TvEd25519KeyPair controllerKeyPair,
    String? hostOverride,
    int? portOverride,
  }) async {
    final host = hostOverride ?? device.lastHost;
    final port = portOverride ?? device.lastPort;
    final json = await _request(
      host: host,
      port: port,
      expectedFingerprint: device.tvCertFingerprint,
      method: 'GET',
      path: '/manage/status',
      signWithKeyPair: controllerKeyPair,
      verifyTvPublicKey: device.tvPublicKeyBase64,
    );
    final status = TvRemoteStatus.fromJson(json);
    if (status == null) {
      throw const TvLanException('invalid_status', 'Phản hồi trạng thái TV không hợp lệ.');
    }
    return TvRemoteStatus(
      tvDeviceId: status.tvDeviceId,
      tvName: status.tvName,
      accountId: status.accountId,
      policyVersion: status.policyVersion,
      allowedCount: status.allowedCount,
      lockedCount: status.lockedCount,
      ready: status.ready,
      host: host,
      port: port,
    );
  }

  Future<TvRemoteStatus> applyConfig({
    required PairedTvRecord device,
    required TvEd25519KeyPair controllerKeyPair,
    required TvConfigUpdateCommand command,
  }) async {
    try {
      final json = await _request(
        host: device.lastHost,
        port: device.lastPort,
        expectedFingerprint: device.tvCertFingerprint,
        method: 'POST',
        path: '/manage/config',
        body: command.toJson(),
        signWithKeyPair: controllerKeyPair,
        verifyTvPublicKey: device.tvPublicKeyBase64,
      );
      final status = TvRemoteStatus.fromJson(json);
      if (status == null) {
        throw const TvLanException('invalid_status', 'Phản hồi cấu hình TV không hợp lệ.');
      }
      return status;
    } on TvLanException catch (e) {
      if (e.code == 'timeout') {
        // Re-read TV state after timeout before claiming success or failure.
        final verified = await fetchStatus(
          device: device,
          controllerKeyPair: controllerKeyPair,
        );
        if (verified.policyVersion >= command.version) {
          return verified;
        }
      }
      rethrow;
    }
  }

  Future<TvUnlinkResult> unlink({
    required PairedTvRecord device,
    required TvEd25519KeyPair controllerKeyPair,
  }) async {
    final json = await _request(
      host: device.lastHost,
      port: device.lastPort,
      expectedFingerprint: device.tvCertFingerprint,
      method: 'POST',
      path: '/manage/unlink',
      body: const <String, dynamic>{},
      signWithKeyPair: controllerKeyPair,
      verifyTvPublicKey: device.tvPublicKeyBase64,
    );
    return TvUnlinkResult(
      localWiped: json['localWiped'] == true,
      telegramLoggedOut: json['telegramLoggedOut'] == true,
      message: json['message']?.toString(),
    );
  }

  /// Broadcasts a UDP probe on the local LAN to locate a paired TV after IP change.
  Future<TvDiscoveredEndpoint?> discoverTvOnLan(
    String tvDeviceId, {
    Duration wait = const Duration(seconds: 2),
  }) async {
    RawDatagramSocket? sock;
    try {
      sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      sock.broadcastEnabled = true;
      final completer = Completer<TvDiscoveredEndpoint?>();
      final sub = sock.listen((event) {
        if (event != RawSocketEvent.read || completer.isCompleted) return;
        final dg = sock!.receive();
        if (dg == null) return;
        try {
          final json = jsonDecode(utf8.decode(dg.data));
          if (json is! Map) return;
          if (json['type'] != 'TELEVAULT_TV_ANNOUNCE_V1') return;
          if (json['deviceId']?.toString() != tvDeviceId) return;
          final port = (json['port'] as num?)?.toInt() ?? 0;
          final fp = json['certFingerprint']?.toString().toLowerCase() ?? '';
          final host = dg.address.address;
          if (port > 0 &&
              fp.length == 64 &&
              isValidPrivateLanHost(
                host,
                allowLoopbackForTests: allowLoopbackForTests,
              )) {
            completer.complete(TvDiscoveredEndpoint(
              deviceId: tvDeviceId,
              name: json['name']?.toString() ?? 'Android TV',
              host: host,
              port: port,
              certFingerprint: fp,
              paired: json['paired'] == true,
            ));
          }
        } catch (_) {}
      });
      final probe = utf8.encode('$kTvDiscoveryProbe:$tvDeviceId');
      sock.send(probe, InternetAddress('255.255.255.255'), kTvDiscoveryPort);
      final result = await completer.future.timeout(
        wait,
        onTimeout: () => null,
      );
      await sub.cancel();
      return result;
    } catch (_) {
      return null;
    } finally {
      sock?.close();
    }
  }

  static String _errorMessageForCode(String code) => switch (code) {
        'qr_expired' => 'Mã QR trên TV đã hết hạn. Hãy tạo mã mới.',
        'already_paired' => 'TV này đã được ghép cặp.',
        'pairing_in_progress' => 'TV đang ghép cặp với một điện thoại khác.',
        'invalid_challenge' => 'Mã QR không hợp lệ hoặc đã bị thay đổi.',
        'pairing_not_approved' => 'TV chưa xác nhận ghép cặp.',
        'replayed_or_expired_request' => 'Yêu cầu hết hạn hoặc bị lặp lại.',
        'invalid_signature' => 'Xác thực thiết bị quản trị thất bại.',
        _ => 'Lỗi giao tiếp với TV ($code).',
      };
}
