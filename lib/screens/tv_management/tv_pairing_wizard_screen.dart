import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:provider/provider.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/shared_vault_provider.dart';
import '../../services/telegram/telegram_api_credentials_store.dart';
import '../../services/tv/tv_crypto.dart';
import '../../services/tv/tv_lan_client.dart';
import '../../services/tv/tv_paired_devices_store.dart';
import '../../services/tv/tv_pairing_models.dart';
import '../../widgets/app_ui_components.dart';
import 'tv_vault_discovery.dart';

enum _WizardStep { scan, verify, configure, approveLogin }

/// Guided mobile wizard to pair a new Android TV over Wi-Fi.
class TvPairingWizardScreen extends StatefulWidget {
  const TvPairingWizardScreen({
    super.key,
    required this.store,
    required this.client,
    this.sharedVaultProvider,
  });

  final TvPairedDevicesStore store;
  final TvLanClient client;
  final SharedVaultProvider? sharedVaultProvider;

  @override
  State<TvPairingWizardScreen> createState() => _TvPairingWizardScreenState();
}

class _TvPairingWizardScreenState extends State<TvPairingWizardScreen> {
  _WizardStep _step = _WizardStep.scan;
  bool _busy = false;
  String? _error;

  TvPairingQrPayload? _qr;
  TvEd25519KeyPair? _controllerKeyPair;
  String? _tvDeviceId;
  String? _tvPublicKey;
  String? _verificationCode;

  final _manualQrCtrl = TextEditingController();
  final _tvNameCtrl = TextEditingController(text: 'Android TV');
  final _apiIdCtrl = TextEditingController();
  final _apiHashCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  final _pinConfirmCtrl = TextEditingController();
  bool _useCustomApiCreds = false;

  List<TvSelectableVault> _availableVaults = const <TvSelectableVault>[];
  bool _loadingVaults = false;
  final Map<int, TvVaultAccessLevel> _vaultLevels = <int, TvVaultAccessLevel>{};
  int? _accountId;

  String _tdlibAuthState = 'starting';
  String? _lastConfirmedLink;
  int _lastLinkSeq = 0;
  Timer? _pollTimer;
  bool _approvalPollInFlight = false;
  bool _tdlibPollInFlight = false;
  bool _completingPairing = false;
  String? _lastFailedQr;
  DateTime? _lastScanErrorAt;

  @override
  void initState() {
    super.initState();
    unawaited(_loadMobileContext());
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _manualQrCtrl.dispose();
    _tvNameCtrl.dispose();
    _apiIdCtrl.dispose();
    _apiHashCtrl.dispose();
    _pinCtrl.dispose();
    _pinConfirmCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadMobileContext() async {
    final session = context.read<SessionProvider>();
    final stored = await TelegramApiCredentialsStore().load();
    if (stored != null && mounted) {
      _apiIdCtrl.text = '${stored.apiId}';
      _apiHashCtrl.text = stored.apiHash;
    }
    if (session.hasBoot) {
      try {
        final me = await session.boot.td.send({'@type': 'getMe'});
        _accountId = (me['id'] as num?)?.toInt();
      } catch (_) {}
    }
    await _refreshVaults();
  }

  Future<void> _refreshVaults() async {
    if (!mounted) return;
    final session = context.read<SessionProvider>();
    setState(() => _loadingVaults = true);
    final vaults = await loadMobileSelectableVaults(
      context,
      session,
      sharedVaultProvider: widget.sharedVaultProvider,
    );
    if (!mounted) return;
    final primaryId = session.primaryVaultChatId;
    setState(() {
      _availableVaults = vaults;
      _loadingVaults = false;
      for (final v in vaults) {
        _vaultLevels.putIfAbsent(
          v.chatId,
          () => v.chatId == primaryId
              ? TvVaultAccessLevel.open
              : TvVaultAccessLevel.hidden,
        );
      }
    });
  }

  Future<void> _handleQrScanned(String raw) async {
    if (_busy || _step != _WizardStep.scan) return;
    final now = DateTime.now();
    if (_lastFailedQr == raw &&
        _lastScanErrorAt != null &&
        now.difference(_lastScanErrorAt!) < const Duration(seconds: 2)) {
      return;
    }
    final parsed = TvPairingQrPayload.tryParse(raw);
    if (parsed == null) {
      _lastFailedQr = raw;
      _lastScanErrorAt = now;
      setState(() => _error = 'Mã QR không hợp lệ hoặc không thuộc mạng Wi-Fi nội bộ.');
      return;
    }
    if (parsed.isExpired()) {
      _lastFailedQr = raw;
      _lastScanErrorAt = now;
      setState(() => _error = 'Mã QR trên TV đã hết hạn. Hãy bấm Tạo lại mã trên TV.');
      return;
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final kp = await TvCrypto.generateEd25519KeyPair();
      final hello = await widget.client.pairHello(
        qr: parsed,
        controllerKeyPair: kp,
        phoneName: 'TeleVault Mobile',
      );
      if (!mounted) return;
      _lastFailedQr = null;
      _lastScanErrorAt = null;
      setState(() {
        _qr = parsed;
        _controllerKeyPair = kp;
        _tvDeviceId = hello.tvDeviceId;
        _tvPublicKey = hello.tvPublicKeyBase64;
        _verificationCode = hello.verificationCode;
        _tvNameCtrl.text = hello.tvName;
        _step = _WizardStep.verify;
        _busy = false;
      });
      _startApprovalPolling();
    } catch (e) {
      if (!mounted) return;
      _lastFailedQr = raw;
      _lastScanErrorAt = DateTime.now();
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  void _startApprovalPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted || _step != _WizardStep.verify || _approvalPollInFlight) {
        return;
      }
      _approvalPollInFlight = true;
      try {
        final status = await widget.client.pairStatus(
          qr: _qr!,
          controllerKeyPair: _controllerKeyPair!,
          tvPublicKeyBase64: _tvPublicKey!,
        );
        if (!mounted || _step != _WizardStep.verify) return;
        if (status == 'approved') {
          _pollTimer?.cancel();
          setState(() => _step = _WizardStep.configure);
        } else if (status == 'rejected') {
          _pollTimer?.cancel();
          setState(() {
            _error = 'TV đã từ chối yêu cầu ghép cặp.';
            _step = _WizardStep.scan;
          });
        }
      } catch (_) {
      } finally {
        _approvalPollInFlight = false;
      }
    });
  }

  Future<void> _commitConfigAndStartQrLogin() async {
    final apiId = int.tryParse(_apiIdCtrl.text.trim()) ?? 0;
    final apiHash = _apiHashCtrl.text.trim();
    if (apiId <= 0 || apiHash.isEmpty) {
      setState(() => _error = 'Vui lòng nhập API ID và API Hash hợp lệ cho TV.');
      return;
    }
    final hasLocked = _vaultLevels.values.contains(TvVaultAccessLevel.pinLocked);
    if (hasLocked) {
      final p1 = _pinCtrl.text.trim();
      final p2 = _pinConfirmCtrl.text.trim();
      if (!TvPinHash.isValidPinFormat(p1) || p1 != p2) {
        setState(() => _error = 'Mã PIN phải gồm đúng 4 chữ số và khớp nhau.');
        return;
      }
    }

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.client.pairCommit(
        qr: _qr!,
        controllerKeyPair: _controllerKeyPair!,
        tvPublicKeyBase64: _tvPublicKey!,
        apiId: apiId,
        apiHash: apiHash,
      );
      if (!mounted) return;
      setState(() {
        _step = _WizardStep.approveLogin;
        _busy = false;
      });
      _startTdlibLinkPolling();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _busy = false;
      });
    }
  }

  void _startTdlibLinkPolling() {
    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
      if (!mounted ||
          _step != _WizardStep.approveLogin ||
          _tdlibPollInFlight ||
          _completingPairing) {
        return;
      }
      _tdlibPollInFlight = true;
      try {
        final state = await widget.client.fetchTdlibPairState(
          qr: _qr!,
          controllerKeyPair: _controllerKeyPair!,
          tvPublicKeyBase64: _tvPublicKey!,
        );
        if (!mounted || _step != _WizardStep.approveLogin) return;
        setState(() => _tdlibAuthState = state.authState);

        if (state.authState == 'waitOtherDeviceConfirmation' &&
            state.qrLink != null &&
            state.linkSequence > _lastLinkSeq &&
            state.qrLink != _lastConfirmedLink) {
          _lastLinkSeq = state.linkSequence;
          _lastConfirmedLink = state.qrLink;
          _pollTimer?.cancel();
          await _confirmLinkOnMobile(state.qrLink!);
        } else if (state.authState == 'waitPassword') {
          _pollTimer?.cancel();
          await _promptAndSend2fa();
        } else if (state.authState == 'ready') {
          _pollTimer?.cancel();
          await _completePairing();
        } else if (state.authState == 'error') {
          _pollTimer?.cancel();
          setState(() => _error = state.error ?? 'Lỗi đăng nhập Telegram trên TV.');
        }
      } catch (_) {
      } finally {
        _tdlibPollInFlight = false;
      }
    });
  }

  Future<void> _confirmLinkOnMobile(String link) async {
    final session = context.read<SessionProvider>();
    final approve = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Duyệt đăng nhập TV'),
        content: Text(
          'Cho phép "${_tvNameCtrl.text.trim()}" đăng nhập vào tài khoản Telegram hiện tại của bạn?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Từ chối'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Cho phép'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (approve != true) {
      setState(() {
        _lastConfirmedLink = null;
        _lastLinkSeq = 0;
        _step = _WizardStep.configure;
        _error = 'Đã hủy duyệt đăng nhập TV.';
      });
      return;
    }
    try {
      await session.boot.auth.confirmQrCodeAuthentication(link);
    } catch (e) {
      if (mounted) {
        setState(() => _error = 'Không thể duyệt liên kết Telegram: $e');
      }
    }
    if (mounted && _step == _WizardStep.approveLogin) {
      _startTdlibLinkPolling();
    }
  }

  Future<void> _promptAndSend2fa() async {
    final pwCtrl = TextEditingController();
    final submitted = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Mật khẩu 2FA Telegram'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Mật khẩu được gửi một lần qua kênh Wi-Fi mã hóa trực tiếp tới TDLib trên TV và không bao giờ được lưu lại.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pwCtrl,
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Mật khẩu 2FA',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(pwCtrl.text),
            child: const Text('Gửi'),
          ),
        ],
      ),
    );
    pwCtrl.clear();
    pwCtrl.dispose();
    if (submitted == null || submitted.isEmpty || !mounted) return;
    final res = await widget.client.submitPairing2fa(
      qr: _qr!,
      controllerKeyPair: _controllerKeyPair!,
      tvPublicKeyBase64: _tvPublicKey!,
      password: submitted,
    );
    if (!mounted) return;
    if (!res.ok) {
      setState(() => _error = res.error ?? 'Mật khẩu 2FA không đúng.');
    }
    _startTdlibLinkPolling();
  }

  Future<void> _completePairing() async {
    if (_completingPairing) return;
    _completingPairing = true;
    if (_accountId == null || _accountId! <= 0) {
      final session = context.read<SessionProvider>();
      if (session.hasBoot) {
        try {
          final me = await session.boot.td.send({'@type': 'getMe'});
          _accountId = (me['id'] as num?)?.toInt();
        } catch (_) {}
      }
    }
    if (!mounted) {
      _completingPairing = false;
      return;
    }
    if (_accountId == null || _accountId! <= 0) {
      _completingPairing = false;
      setState(() => _error = 'Không xác định được ID tài khoản Telegram.');
      return;
    }
    setState(() => _busy = true);
    try {
      final allowed = <int>{};
      final locked = <int>{};
      _vaultLevels.forEach((id, lvl) {
        if (lvl != TvVaultAccessLevel.hidden) allowed.add(id);
        if (lvl == TvVaultAccessLevel.pinLocked) locked.add(id);
      });
      final pinText = _pinCtrl.text.trim();
      final pinHash = pinText.isNotEmpty ? await TvPinHash.create(pinText) : null;
      _pinCtrl.clear();
      _pinConfirmCtrl.clear();

      final policy = TvVaultPolicy(
        accountId: _accountId!,
        tvDeviceId: _tvDeviceId!,
        tvName: _tvNameCtrl.text.trim().isEmpty
            ? 'Android TV'
            : _tvNameCtrl.text.trim(),
        version: 1,
        allowedVaultIds: allowed,
        lockedVaultIds: locked,
        pinHash: pinHash,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );

      await widget.client.pairComplete(
        qr: _qr!,
        controllerKeyPair: _controllerKeyPair!,
        tvPublicKeyBase64: _tvPublicKey!,
        expectedAccountId: _accountId!,
        policy: policy,
      );

      final record = PairedTvRecord(
        tvDeviceId: _tvDeviceId!,
        name: policy.tvName,
        lastHost: _qr!.host,
        lastPort: _qr!.port,
        tvCertFingerprint: _qr!.certFingerprint,
        tvPublicKeyBase64: _tvPublicKey!,
        controllerPublicKeyBase64: _controllerKeyPair!.publicKeyBase64,
        controllerKeyId: _controllerKeyPair!.keyId,
        accountId: _accountId!,
        policy: policy,
        lastSeenAtMs: DateTime.now().millisecondsSinceEpoch,
        online: true,
      );
      await widget.store.saveControllerKeyPair(record.tvDeviceId, _controllerKeyPair!);
      await widget.store.upsert(record);

      if (mounted) Navigator.of(context).pop(record);
    } catch (e) {
      _completingPairing = false;
      if (mounted) {
        setState(() {
          _error = e.toString();
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final stepIndex = _step.index;
    final hintKey = 'tv_wizard_hint_${stepIndex + 1}';

    return Scaffold(
      appBar: AppBar(title: Text(settings.t('tv_devices_add'))),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildStepperHeader(settings, theme, cs, stepIndex),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.22),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      stepIndex == 1 ? Icons.tv_rounded : Icons.smartphone_rounded,
                      size: 18,
                      color: cs.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        settings.t(hintKey),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurface,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              if (_error != null) ...[
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: cs.errorContainer.withValues(alpha: 0.5),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    _error!,
                    style: TextStyle(
                      color: cs.onErrorContainer,
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              Expanded(child: _buildStepBody(settings)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStepperHeader(
    AppSettingsProvider settings,
    ThemeData theme,
    ColorScheme cs,
    int currentIndex,
  ) {
    final labels = [
      settings.t('tv_wizard_step_1'),
      settings.t('tv_wizard_step_2'),
      settings.t('tv_wizard_step_3'),
      settings.t('tv_wizard_step_4'),
    ];
    return Row(
      children: [
        for (var i = 0; i < labels.length; i++) ...[
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 26,
                  height: 26,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i <= currentIndex
                        ? cs.primary
                        : cs.surfaceContainerHighest,
                  ),
                  child: i < currentIndex
                      ? Icon(Icons.check_rounded, size: 15, color: cs.onPrimary)
                      : Text(
                          '${i + 1}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: i == currentIndex
                                ? cs.onPrimary
                                : cs.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                ),
                const SizedBox(height: 4),
                Text(
                  labels[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: i == currentIndex ? cs.primary : cs.onSurfaceVariant,
                    fontWeight:
                        i == currentIndex ? FontWeight.w700 : FontWeight.w500,
                  ),
                ),
              ],
            ),
          ),
          if (i < labels.length - 1)
            Container(
              width: 14,
              height: 2,
              margin: const EdgeInsets.only(bottom: 18),
              color: i < currentIndex
                  ? cs.primary
                  : cs.surfaceContainerHighest,
            ),
        ],
      ],
    );
  }

  Widget _buildStepBody(AppSettingsProvider settings) => switch (_step) {
        _WizardStep.scan => _buildScanStep(),
        _WizardStep.verify => _buildVerifyStep(settings),
        _WizardStep.configure => _buildConfigureStep(settings),
        _WizardStep.approveLogin => _buildApproveLoginStep(),
      };

  Widget _buildScanStep() {
    final canScanCamera = Platform.isAndroid || Platform.isIOS;
    return ListView(
      children: [
        if (canScanCamera)
          ClipRRect(
            borderRadius: BorderRadius.circular(16),
            child: SizedBox(
              height: 260,
              child: MobileScanner(
                errorBuilder: (_, error, __) => Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(
                      'Không mở được camera (${error.errorCode.name}). Hãy dán mã ghép cặp bên dưới.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ),
                onDetect: (capture) {
                  for (final barcode in capture.barcodes) {
                    final raw = barcode.rawValue;
                    if (raw != null && raw.isNotEmpty) {
                      unawaited(_handleQrScanned(raw));
                      break;
                    }
                  }
                },
              ),
            ),
          ),
        const SizedBox(height: 16),
        TextField(
          controller: _manualQrCtrl,
          decoration: const InputDecoration(
            labelText: 'Hoặc dán mã ghép cặp từ TV (televault-tv://...)',
            border: OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _busy ? null : () => _handleQrScanned(_manualQrCtrl.text),
          icon: const Icon(Icons.qr_code_rounded),
          label: const Text('Kết nối TV'),
        ),
      ],
    );
  }

  Widget _buildVerifyStep(AppSettingsProvider settings) => Center(
        child: AppSurfaceCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.verified_user_outlined, size: 48),
              const SizedBox(height: 12),
              Text(
                _verificationCode ?? '------',
                style: Theme.of(context).textTheme.displaySmall?.copyWith(
                      fontWeight: FontWeight.w800,
                      letterSpacing: 6,
                    ),
              ),
              const SizedBox(height: 12),
              Text(
                settings.t('tv_pairing_confirm_body'),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              Text(
                settings.t('tv_trust_boundary'),
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 16),
              const LinearProgressIndicator(),
            ],
          ),
        ),
      );

  Widget _buildConfigureStep(AppSettingsProvider settings) => ListView(
        children: [
          TextField(
            controller: _tvNameCtrl,
            decoration: const InputDecoration(
              labelText: 'Tên TV',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Dùng API ID / API Hash khác cho TV'),
            subtitle: const Text('Không ghi đè cấu hình của điện thoại.'),
            value: _useCustomApiCreds,
            onChanged: (v) => setState(() => _useCustomApiCreds = v),
          ),
          if (_useCustomApiCreds) ...[
            TextField(
              controller: _apiIdCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'API ID cho TV',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _apiHashCtrl,
              decoration: const InputDecoration(
                labelText: 'API Hash cho TV',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
          ],
          const Divider(),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Chọn Vault hiển thị trên TV (${_availableVaults.length})',
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                ),
              ),
              TextButton.icon(
                onPressed: _loadingVaults ? null : _refreshVaults,
                icon: _loadingVaults
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Quét lại'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final v in _availableVaults) ...[
            Row(
              children: [
                Expanded(
                  child: Text(
                    v.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  v.groupBadge,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            SegmentedButton<TvVaultAccessLevel>(
              segments: const [
                ButtonSegment(value: TvVaultAccessLevel.hidden, label: Text('Ẩn')),
                ButtonSegment(value: TvVaultAccessLevel.open, label: Text('Mở')),
                ButtonSegment(
                  value: TvVaultAccessLevel.pinLocked,
                  label: Text('PIN'),
                ),
              ],
              selected: {_vaultLevels[v.chatId] ?? TvVaultAccessLevel.hidden},
              onSelectionChanged: (sel) =>
                  setState(() => _vaultLevels[v.chatId] = sel.first),
            ),
            const SizedBox(height: 10),
          ],
          if (_vaultLevels.values.contains(TvVaultAccessLevel.pinLocked)) ...[
            const Divider(),
            TextField(
              controller: _pinCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Mã PIN 4 số cho Vault khóa',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _pinConfirmCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Nhập lại PIN để xác nhận',
                border: OutlineInputBorder(),
              ),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _busy ? null : _commitConfigAndStartQrLogin,
            child: const Text('Tiếp tục đăng nhập TV'),
          ),
        ],
      );

  Widget _buildApproveLoginStep() => Center(
        child: AppSurfaceCard(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(
                'Đang chờ đăng nhập Telegram trên TV ($_tdlibAuthState)...',
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      );
}
