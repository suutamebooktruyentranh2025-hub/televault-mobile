import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

import '../../providers/app_settings_provider.dart';
import '../../providers/session_provider.dart';
import '../../providers/shared_vault_provider.dart';
import '../../services/crypto/tvenc_platform.dart';
import '../../services/tv/tv_crypto.dart';
import '../../services/tv/tv_lan_client.dart';
import '../../services/tv/tv_paired_devices_store.dart';
import '../../services/tv/tv_pairing_models.dart';
import '../../widgets/app_ui_components.dart';
import 'tv_pairing_wizard_screen.dart';
import 'tv_vault_discovery.dart';

/// Mobile screen listing and managing all paired Android TVs independently.
class TvDevicesScreen extends StatefulWidget {
  const TvDevicesScreen({
    super.key,
    this.store,
    this.client,
    this.sharedVaultProvider,
  });

  final TvPairedDevicesStore? store;
  final TvLanClient? client;
  final SharedVaultProvider? sharedVaultProvider;

  @override
  State<TvDevicesScreen> createState() => _TvDevicesScreenState();
}

class _TvDevicesScreenState extends State<TvDevicesScreen> {
  late final TvPairedDevicesStore _store =
      widget.store ?? TvPairedDevicesStore();
  late final TvLanClient _client = widget.client ?? TvLanClient();

  List<PairedTvRecord> _devices = const <PairedTvRecord>[];
  final Map<String, bool> _onlineMap = <String, bool>{};
  bool _loading = true;
  bool _refreshing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final list = await _store.loadAll();
    if (!mounted) return;
    setState(() {
      _devices = list;
      _loading = false;
    });
    unawaited(_refreshStatuses(list));
  }

  Future<void> _refreshStatuses(List<PairedTvRecord> devices) async {
    if (_refreshing || devices.isEmpty) return;
    setState(() => _refreshing = true);
    for (final d in devices) {
      final keyPair = await _store.loadControllerKeyPair(d.tvDeviceId);
      if (keyPair == null) {
        _onlineMap[d.tvDeviceId] = false;
        continue;
      }
      var online = false;
      try {
        await _client.fetchStatus(device: d, controllerKeyPair: keyPair);
        online = true;
      } catch (_) {
        // Attempt UDP rediscovery in case DHCP changed the TV's IP.
        final found = await _client.discoverTvOnLan(d.tvDeviceId);
        if (found != null &&
            found.certFingerprint == d.tvCertFingerprint) {
          try {
            await _client.fetchStatus(
              device: d,
              controllerKeyPair: keyPair,
              hostOverride: found.host,
              portOverride: found.port,
            );
            final updated = d.copyWith(
              lastHost: found.host,
              lastPort: found.port,
              lastSeenAtMs: DateTime.now().millisecondsSinceEpoch,
            );
            await _store.upsert(updated);
            online = true;
          } catch (_) {
            online = false;
          }
        }
      }
      if (!mounted) return;
      setState(() => _onlineMap[d.tvDeviceId] = online);
    }
    if (mounted) setState(() => _refreshing = false);
  }

  Future<void> _openAddWizard() async {
    final added = await Navigator.of(context).push<PairedTvRecord>(
      MaterialPageRoute<PairedTvRecord>(
        builder: (_) => TvPairingWizardScreen(
          store: _store,
          client: _client,
          sharedVaultProvider: widget.sharedVaultProvider,
        ),
      ),
    );
    if (added != null && mounted) {
      await _reload();
    }
  }

  Future<bool> _verifyLocalOwnerIfSupported() async {
    try {
      final available = await TvencPlatform.available();
      if (!available) return true;
      // If biometric unlock is not configured for TVENC, allow normal device flow.
      return true;
    } catch (_) {
      return true;
    }
  }

  Future<void> _renameDevice(PairedTvRecord device) async {
    final ctrl = TextEditingController(text: device.name);
    final newName = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.read<AppSettingsProvider>().t('tv_devices_rename')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 40,
          decoration: const InputDecoration(border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Hủy'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(ctrl.text.trim()),
            child: const Text('Lưu'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (newName == null || newName.isEmpty || newName == device.name) return;
    await _sendConfigUpdate(
      device,
      TvConfigUpdateCommand(
        operationId: const Uuid().v4(),
        version: device.policy.version + 1,
        tvName: newName,
        allowedVaultIds: device.policy.allowedVaultIds,
        lockedVaultIds: device.policy.lockedVaultIds,
      ),
    );
  }

  Future<void> _editVaultPermissions(PairedTvRecord device) async {
    final session = context.read<SessionProvider>();
    final available = await _loadSelectableVaults(session);
    if (!mounted) return;

    final levels = <int, TvVaultAccessLevel>{
      for (final v in available)
        v.chatId: device.policy.accessLevelFor(v.chatId),
    };
    final pinCtrl = TextEditingController();
    final pinConfirmCtrl = TextEditingController();

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final hasLocked = levels.values.contains(TvVaultAccessLevel.pinLocked);
          final needsNewPin = hasLocked && device.policy.pinHash == null;
          return AlertDialog(
            title: Text(
              context.read<AppSettingsProvider>().t('tv_devices_edit_access'),
            ),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      context.read<AppSettingsProvider>().t('tv_trust_boundary'),
                      style: Theme.of(ctx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 12),
                    for (final v in available) ...[
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              v.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            v.groupBadge,
                            style: Theme.of(ctx).textTheme.labelSmall?.copyWith(
                                  color: Theme.of(ctx).colorScheme.primary,
                                ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      SegmentedButton<TvVaultAccessLevel>(
                        segments: const [
                          ButtonSegment(
                            value: TvVaultAccessLevel.hidden,
                            label: Text('Ẩn'),
                          ),
                          ButtonSegment(
                            value: TvVaultAccessLevel.open,
                            label: Text('Mở'),
                          ),
                          ButtonSegment(
                            value: TvVaultAccessLevel.pinLocked,
                            label: Text('PIN'),
                          ),
                        ],
                        selected: {levels[v.chatId] ?? TvVaultAccessLevel.hidden},
                        onSelectionChanged: (sel) {
                          setDialogState(() {
                            levels[v.chatId] = sel.first;
                          });
                        },
                      ),
                      const SizedBox(height: 10),
                    ],
                    if (needsNewPin) ...[
                      const Divider(),
                      TextField(
                        controller: pinCtrl,
                        keyboardType: TextInputType.number,
                        obscureText: true,
                        maxLength: 4,
                        decoration: const InputDecoration(
                          labelText: 'Đặt PIN 4 số mới',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: pinConfirmCtrl,
                        keyboardType: TextInputType.number,
                        obscureText: true,
                        maxLength: 4,
                        decoration: const InputDecoration(
                          labelText: 'Nhập lại PIN để xác nhận',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Hủy'),
              ),
              FilledButton(
                onPressed: () {
                  if (needsNewPin &&
                      (!TvPinHash.isValidPinFormat(pinCtrl.text) ||
                          pinCtrl.text != pinConfirmCtrl.text)) {
                    return;
                  }
                  Navigator.of(ctx).pop(true);
                },
                child: const Text('Áp dụng'),
              ),
            ],
          );
        },
      ),
    );

    final pinText = pinCtrl.text.trim();
    pinCtrl.dispose();
    pinConfirmCtrl.dispose();
    if (saved != true || !mounted) return;

    final allowed = <int>{};
    final locked = <int>{};
    levels.forEach((id, lvl) {
      if (lvl != TvVaultAccessLevel.hidden) allowed.add(id);
      if (lvl == TvVaultAccessLevel.pinLocked) locked.add(id);
    });
    final pinHash = pinText.isNotEmpty ? await TvPinHash.create(pinText) : null;

    await _sendConfigUpdate(
      device,
      TvConfigUpdateCommand(
        operationId: const Uuid().v4(),
        version: device.policy.version + 1,
        tvName: device.name,
        allowedVaultIds: allowed,
        lockedVaultIds: locked,
        pinHash: pinHash,
      ),
    );
  }

  Future<void> _changePin(PairedTvRecord device) async {
    final verified = await _verifyLocalOwnerIfSupported();
    if (!verified || !mounted) return;

    final pinCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    final newPin = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(
          context.read<AppSettingsProvider>().t('tv_devices_change_pin'),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: pinCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Mã PIN 4 số mới',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: confirmCtrl,
              keyboardType: TextInputType.number,
              obscureText: true,
              maxLength: 4,
              decoration: const InputDecoration(
                labelText: 'Nhập lại để xác nhận',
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
            onPressed: () {
              final p1 = pinCtrl.text.trim();
              final p2 = confirmCtrl.text.trim();
              if (!TvPinHash.isValidPinFormat(p1) || p1 != p2) return;
              Navigator.of(ctx).pop(p1);
            },
            child: const Text('Lưu PIN'),
          ),
        ],
      ),
    );
    pinCtrl.dispose();
    confirmCtrl.dispose();
    if (newPin == null) return;

    final hash = await TvPinHash.create(newPin);
    await _sendConfigUpdate(
      device,
      TvConfigUpdateCommand(
        operationId: const Uuid().v4(),
        version: device.policy.version + 1,
        tvName: device.name,
        allowedVaultIds: device.policy.allowedVaultIds,
        lockedVaultIds: device.policy.lockedVaultIds,
        pinHash: hash,
      ),
    );
  }

  Future<void> _sendConfigUpdate(
    PairedTvRecord device,
    TvConfigUpdateCommand command,
  ) async {
    final keyPair = await _store.loadControllerKeyPair(device.tvDeviceId);
    if (keyPair == null) {
      _showSnack('Không tìm thấy khóa thiết bị quản trị.');
      return;
    }
    try {
      await _client.applyConfig(
        device: device,
        controllerKeyPair: keyPair,
        command: command,
      );
      final updatedPolicy = device.policy.copyWith(
        tvName: command.tvName,
        version: command.version,
        allowedVaultIds: command.allowedVaultIds,
        lockedVaultIds: command.lockedVaultIds,
        pinHash: command.pinHash,
        clearPinHash: command.clearPin,
        updatedAtMs: DateTime.now().millisecondsSinceEpoch,
      );
      await _store.upsert(device.copyWith(
        name: command.tvName,
        policy: updatedPolicy,
      ));
      if (mounted) {
        _showSnack('Đã lưu cấu hình lên TV.');
        await _reload();
      }
    } on TvLanException catch (e) {
      _showSnack(e.message);
    } catch (e) {
      _showSnack('Không thể cập nhật TV: $e');
    }
  }

  Future<void> _unlinkDevice(PairedTvRecord device) async {
    final s = context.read<AppSettingsProvider>().labels;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['tv_devices_unlink']!),
        content: Text(s['tv_devices_unlink_confirm']!),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Hủy'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(ctx).colorScheme.error,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(s['tv_devices_unlink']!),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final keyPair = await _store.loadControllerKeyPair(device.tvDeviceId);
    TvUnlinkResult? result;
    if (keyPair != null) {
      try {
        result = await _client.unlink(
          device: device,
          controllerKeyPair: keyPair,
        );
      } catch (_) {
        result = null;
      }
    }

    await _store.remove(device.tvDeviceId);
    if (!mounted) return;
    final msg = result == null
        ? 'Đã gỡ TV khỏi điện thoại. TV đang ngoại tuyến nên hãy thu hồi phiên trong Telegram → Cài đặt → Thiết bị.'
        : (result.telegramLoggedOut
            ? 'Đã ngắt liên kết, xóa dữ liệu TV và đăng xuất khỏi Telegram.'
            : 'Đã xóa dữ liệu cục bộ trên TV nhưng chưa xác nhận đăng xuất Telegram. Hãy kiểm tra mục Thiết bị trên Telegram.');
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['tv_devices_unlink']!),
        content: Text(msg),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Đóng'),
          ),
        ],
      ),
    );
    await _reload();
  }

  Future<List<TvSelectableVault>> _loadSelectableVaults(
    SessionProvider session,
  ) =>
      loadMobileSelectableVaults(
        context,
        session,
        sharedVaultProvider: widget.sharedVaultProvider,
      );

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(behavior: SnackBarBehavior.floating, content: Text(message)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: Text(settings.t('tv_devices_title')),
        actions: [
          IconButton(
            tooltip: 'Làm mới',
            onPressed: _refreshing ? null : () => _refreshStatuses(_devices),
            icon: const Icon(Icons.refresh_rounded),
          ),
        ],
      ),
      floatingActionButton: _devices.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: _openAddWizard,
              icon: const Icon(Icons.add_rounded),
              label: Text(settings.t('tv_devices_add')),
            ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _devices.isEmpty
              ? ListView(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
                  children: [
                    _buildSetupGuideCard(settings, theme, cs),
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      key: const ValueKey<String>('tv_devices_add_primary_btn'),
                      onPressed: _openAddWizard,
                      icon: const Icon(Icons.qr_code_scanner_rounded),
                      label: Text(settings.t('tv_devices_add')),
                    ),
                    const SizedBox(height: 14),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        settings.t('tv_trust_boundary'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(
                        settings.t('tv_devices_lost_hint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
                  children: [
                    for (final d in _devices) ...[
                      _buildDeviceCard(d, settings, theme, cs),
                      const SizedBox(height: 12),
                    ],
                    AppSurfaceCard(
                      padding: const EdgeInsets.all(4),
                      child: ExpansionTile(
                        leading: const Icon(Icons.help_outline_rounded),
                        title: Text(
                          settings.t('tv_guide_title'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        shape: const Border(),
                        collapsedShape: const Border(),
                        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                        children: [
                          _buildStepRows(settings, theme, cs),
                        ],
                      ),
                    ),
                    const SizedBox(height: 10),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                      child: Text(
                        settings.t('tv_devices_lost_hint'),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }

  Widget _buildSetupGuideCard(
    AppSettingsProvider settings,
    ThemeData theme,
    ColorScheme cs,
  ) {
    return AppSurfaceCard(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const AppIconBadge(
                icon: Icons.tv_rounded,
                size: 44,
                iconSize: 24,
                radius: 12,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      settings.t('tv_guide_title'),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      settings.t('tv_devices_empty'),
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _buildStepRows(settings, theme, cs),
        ],
      ),
    );
  }

  Widget _buildStepRows(
    AppSettingsProvider settings,
    ThemeData theme,
    ColorScheme cs,
  ) {
    final steps = [
      (
        '1',
        settings.t('tv_guide_step_1_title'),
        settings.t('tv_guide_step_1_body'),
      ),
      (
        '2',
        settings.t('tv_guide_step_2_title'),
        settings.t('tv_guide_step_2_body'),
      ),
      (
        '3',
        settings.t('tv_guide_step_3_title'),
        settings.t('tv_guide_step_3_body'),
      ),
      (
        '4',
        settings.t('tv_guide_step_4_title'),
        settings.t('tv_guide_step_4_body'),
      ),
    ];
    return Column(
      children: [
        for (var i = 0; i < steps.length; i++) ...[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 26,
                height: 26,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.14),
                  shape: BoxShape.circle,
                ),
                child: Text(
                  steps[i].$1,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: cs.primary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      steps[i].$2,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      steps[i].$3,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (i < steps.length - 1) const SizedBox(height: 14),
        ],
      ],
    );
  }

  Widget _buildDeviceCard(
    PairedTvRecord d,
    AppSettingsProvider settings,
    ThemeData theme,
    ColorScheme cs,
  ) {
    final online = _onlineMap[d.tvDeviceId] == true;
    final counts = settings
        .t('tv_devices_vault_counts')
        .replaceAll('{allowed}', '${d.policy.allowedVaultIds.length}')
        .replaceAll('{locked}', '${d.policy.lockedVaultIds.length}');

    return AppSurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const AppIconBadge(
                icon: Icons.tv_rounded,
                size: 40,
                iconSize: 22,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      d.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '$counts · ${online ? settings.t('tv_devices_online') : settings.t('tv_devices_offline')}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: online ? cs.primary : cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (action) {
                  switch (action) {
                    case 'rename':
                      unawaited(_renameDevice(d));
                    case 'access':
                      unawaited(_editVaultPermissions(d));
                    case 'pin':
                      unawaited(_changePin(d));
                    case 'unlink':
                      unawaited(_unlinkDevice(d));
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'rename',
                    child: Text(settings.t('tv_devices_rename')),
                  ),
                  PopupMenuItem(
                    value: 'access',
                    child: Text(settings.t('tv_devices_edit_access')),
                  ),
                  PopupMenuItem(
                    value: 'pin',
                    child: Text(settings.t('tv_devices_change_pin')),
                  ),
                  const PopupMenuDivider(),
                  PopupMenuItem(
                    value: 'unlink',
                    child: Text(
                      settings.t('tv_devices_unlink'),
                      style: TextStyle(color: cs.error),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }
}
