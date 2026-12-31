import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_entry.dart';
import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../services/cover_cache_service.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_skeleton.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/drive_breadcrumb.dart';
import '../widgets/paginated_vault_grid.dart';
import '../widgets/vault_browser_views.dart';
import '../widgets/vault_menu_items.dart';

class SharedVaultScreen extends StatelessWidget {
  final Future<void> Function(int chatId, VaultEntry entry) onDownload;
  final void Function(int chatId, VaultEntry entry) onPreview;
  final VoidCallback? onCreateFolder;
  final VoidCallback? onUploadFiles;
  final VoidCallback? onUploadFolder;
  final bool showHeader;

  const SharedVaultScreen({
    super.key,
    required this.onDownload,
    required this.onPreview,
    this.onCreateFolder,
    this.onUploadFiles,
    this.onUploadFolder,
    this.showHeader = true,
  });

  List<AppSheetOption<String>> _readOnlyFileMenu(BuildContext context) {
    final s = context.read<AppSettingsProvider>().labels;
    return [
      AppSheetOption<String>(
        value: 'preview',
        icon: Icons.visibility_outlined,
        label: s['action_preview']!,
      ),
      AppSheetOption<String>(
        value: 'save',
        icon: Icons.download_outlined,
        label: s['action_download']!,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final sv = context.watch<SharedVaultProvider>();
    final ui = context.watch<DriveUiProvider>();

    if (sv.activeVaultId == null) {
      return _buildVaultList(context, sv);
    }
    return _buildBrowser(context, sv, ui);
  }

  Widget _buildVaultList(BuildContext context, SharedVaultProvider sv) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final pagePad = AppBreakpoints.pagePadding(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (showHeader)
          AppSectionHeader(
            icon: Icons.people_rounded,
            title: s['shared_vault_title'] ?? 'Shared Vaults',
            badge: sv.vaults.isNotEmpty
                ? AppStatusBadge(label: '${sv.vaults.length}')
                : null,
            trailing: sv.vaults.isNotEmpty
                ? FilledButton.tonalIcon(
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(0, 32),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      visualDensity: VisualDensity.compact,
                    ),
                    icon: sv.scanning
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: cs.primary,
                            ),
                          )
                        : const Icon(Icons.refresh_rounded, size: 16),
                    label: Text(s['shared_vault_scan'] ?? 'Scan'),
                    onPressed: sv.scanning ? null : () => sv.discover(),
                  )
                : null,
          ),
        if (sv.error != null)
          _ErrorBanner(
            message: settings.t('shared_vault_error', {'error': sv.error!}),
            retryLabel: s['transfer_retry'] ?? 'Retry',
            onRetry: sv.scanning ? null : () => sv.discover(),
          ),
        if (sv.vaults.isEmpty && sv.hiddenVaults.isEmpty)
          Expanded(
            child: AppEmptyState(
              icon: Icons.folder_shared_outlined,
              title: s['shared_vaults_empty'] ?? 'No shared vaults found.',
              subtitle: s['shared_vaults_empty_hint'],
              action: FilledButton.tonalIcon(
                onPressed: sv.scanning ? null : () => sv.discover(),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: Text(s['shared_vault_scan'] ?? 'Scan'),
              ),
            ),
          )
        else
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(
                pagePad.left,
                12,
                pagePad.right,
                24,
              ),
              children: [
                if (sv.vaults.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: AppEmptyState(
                      icon: Icons.folder_shared_outlined,
                      title: s['shared_vaults_empty'] ?? 'No shared vaults found.',
                      action: FilledButton.tonalIcon(
                        onPressed: sv.scanning ? null : () => sv.discover(),
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(s['shared_vault_scan'] ?? 'Scan'),
                      ),
                    ),
                  )
                else
                  for (var i = 0; i < sv.vaults.length; i++) ...[
                    if (i > 0) const SizedBox(height: 10),
                    Builder(
                      builder: (ctx) {
                        final v = sv.vaults[i];
                        return Card(
                          child: ListTile(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            leading: const AppIconBadge(
                              icon: Icons.folder_shared_rounded,
                              size: 40,
                              iconSize: 20,
                              radius: AppUiTokens.badgeRadius,
                            ),
                            title: Text(
                              v.title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            subtitle: Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  AppStatusBadge(
                                    label: settings.t(
                                      'shared_vault_id',
                                      {'id': '${v.chatId}'},
                                    ),
                                  ),
                                  AppStatusBadge(
                                    label: v.canWrite
                                        ? (s['shared_vault_can_upload'] ?? 'Can upload')
                                        : (s['shared_vault_read_only'] ?? 'Read-only'),
                                  ),
                                ],
                              ),
                            ),
                            trailing: VaultMenuButton<String>(
                              title: v.title,
                              icon: Icon(
                                Icons.more_vert_rounded,
                                color: cs.onSurfaceVariant,
                              ),
                              onSelected: (action) {
                                if (action == 'hide') sv.hideVault(v.chatId);
                              },
                              itemBuilder: (_) => [
                                AppSheetOption<String>(
                                  value: 'hide',
                                  icon: Icons.visibility_off_outlined,
                                  label: s['shared_vault_hide'] ?? 'Hide vault',
                                ),
                              ],
                            ),
                            onTap: () => sv.openVault(v.chatId),
                          ),
                        );
                      },
                    ),
                  ],
                if (sv.hiddenVaults.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Card(
                    child: ExpansionTile(
                      shape: const Border(),
                      leading: Icon(
                        Icons.visibility_off_outlined,
                        size: 20,
                        color: cs.onSurfaceVariant,
                      ),
                      title: Text(
                        settings.t(
                          'shared_vault_hidden_section',
                          {'count': '${sv.hiddenVaults.length}'},
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      children: [
                        for (final hv in sv.hiddenVaults)
                          ListTile(
                            dense: true,
                            title: Text(
                              hv.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            trailing: TextButton(
                              onPressed: () => sv.unhideVault(hv.chatId),
                              child: Text(s['shared_vault_unhide'] ?? 'Show'),
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildBrowser(
    BuildContext context,
    SharedVaultProvider sv,
    DriveUiProvider ui,
  ) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final chatId = sv.activeVaultId!;
    final defaultDate = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
    final compact = AppBreakpoints.isCompact(context);
    final hPad = AppBreakpoints.horizontalInset(context);
    final totalCount = sv.folders.length + sv.files.length;

    final canWrite = sv.activeVault?.canWrite == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Material(
          color: cs.surface,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: AppUiTokens.subHeaderHeight,
            ),
            child: Row(
              children: [
                const SizedBox(width: 6),
                IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 36,
                    height: 36,
                  ),
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                  icon: const Icon(Icons.arrow_back_rounded),
                  onPressed: () {
                    if (sv.currentFolder == '/') {
                      sv.closeVault();
                    } else {
                      sv.goUp();
                    }
                  },
                ),
                Expanded(
                  child: VaultBreadcrumbBar(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 6,
                    ),
                    overflowTooltip: s['breadcrumb_more_folders'],
                    items: [
                      for (var i = 0; i < sv.breadcrumbs.length; i++)
                        VaultBreadcrumbItem(
                          label: sv.breadcrumbs[i]['label']!,
                          path: sv.breadcrumbs[i]['path']!,
                          icon: i == 0 ? Icons.folder_shared_outlined : null,
                          activeIcon:
                              i == 0 ? Icons.folder_shared_rounded : null,
                        ),
                    ],
                    onSelectPath: sv.goTo,
                  ),
                ),
                if (canWrite && !compact) ...[
                  AppStatusBadge(
                    label: s['shared_vault_can_upload'] ?? 'Can upload',
                  ),
                  const SizedBox(width: 4),
                ],
                IconButton(
                  constraints: const BoxConstraints.tightFor(
                    width: 36,
                    height: 36,
                  ),
                  padding: EdgeInsets.zero,
                  iconSize: 20,
                  icon: sv.scanning
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync_rounded),
                  tooltip: s['rescan_vault'] ?? 'Rescan Vault',
                  onPressed: sv.scanning
                      ? null
                      : () async {
                          final confirm = await showDialog<bool>(
                            context: context,
                            builder: (ctx) => AlertDialog(
                              title: Text(s['rescan_vault'] ?? 'Rescan Vault'),
                              content: Text(
                                s['rescan_vault_confirm'] ??
                                    'Rescan entire Telegram history to update the file catalog?',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(ctx, false),
                                  child: Text(s['action_cancel'] ?? 'Cancel'),
                                ),
                                FilledButton(
                                  onPressed: () => Navigator.pop(ctx, true),
                                  child: Text(s['action_ok'] ?? 'OK'),
                                ),
                              ],
                            ),
                          );
                          if (confirm == true) {
                            await sv.rescanActiveVault();
                          }
                        },
                ),
                if (showHeader) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 36,
                    ),
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    tooltip: ui.viewMode == VaultViewMode.list
                        ? s['view_grid_tooltip']
                        : s['view_list_tooltip'],
                    icon: Icon(
                      ui.viewMode == VaultViewMode.list
                          ? Icons.grid_view_rounded
                          : Icons.view_list_rounded,
                    ),
                    onPressed: ui.toggleViewMode,
                  ),
                ],
                const SizedBox(width: 10),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        if (sv.loading && (sv.folders.isNotEmpty || sv.files.isNotEmpty))
          const LinearProgressIndicator(),
        if (sv.error != null)
          _ErrorBanner(
            message: settings.t('shared_vault_error', {'error': sv.error!}),
            retryLabel: s['transfer_retry'] ?? 'Retry',
            onRetry: sv.scanning ? null : () => sv.rescanActiveVault(),
          ),
        Expanded(
          child: sv.loading && sv.folders.isEmpty && sv.files.isEmpty
              ? const AppListSkeleton()
              : (sv.folders.isEmpty && sv.files.isEmpty
                  ? AppEmptyState(
                      icon: Icons.folder_open_rounded,
                      title: s['empty_folder'] ?? 'Folder is empty',
                      subtitle: canWrite ? s['shared_vault_upload_hint'] : null,
                      action: canWrite && onUploadFiles != null
                          ? Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              alignment: WrapAlignment.center,
                              children: [
                                if (onCreateFolder != null)
                                  OutlinedButton.icon(
                                    onPressed: onCreateFolder,
                                    icon: const Icon(Icons.create_new_folder_outlined, size: 18),
                                    label: Text(s['ctx_new_folder'] ?? 'New folder'),
                                  ),
                                FilledButton.tonalIcon(
                                  onPressed: onUploadFiles,
                                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                                  label: Text(s['ctx_upload_file'] ?? 'Upload file'),
                                ),
                              ],
                            )
                          : null,
                    )
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (compact)
                          VaultCompactSortBar(
                            totalCount: totalCount,
                            sortField: sv.sortField,
                            sortDirection: sv.sortDirection,
                            onSort: sv.toggleSort,
                            labels: s,
                          )
                        else
                          VaultListHeader(
                            sortField: sv.sortField,
                            sortDirection: sv.sortDirection,
                            onSort: sv.toggleSort,
                            labels: s,
                          ),
                        const Divider(height: 1),
                        Expanded(
                          child: ui.viewMode == VaultViewMode.list
                              ? ListView.builder(
                                  padding: const EdgeInsets.only(bottom: 24),
                                  itemCount: totalCount,
                                  itemBuilder: (context, i) {
                                    if (i < sv.folders.length) {
                                      final folder = sv.folders[i];
                                      final stats = sv.folderStats[folder];
                                      return VaultFolderListRow(
                                        name: folder,
                                        counts: folderItemCount(stats, s),
                                        mtime: stats?.mtime ?? defaultDate,
                                        size: stats?.size ?? 0,
                                        onOpen: () => sv.goTo(
                                          '${sv.currentFolder}$folder/',
                                        ),
                                      );
                                    }
                                    final file =
                                        sv.files[i - sv.folders.length];
                                    return VaultFileListRow(
                                      entry: file,
                                      selected: false,
                                      onTap: () => onPreview(chatId, file),
                                      onDoubleTap: () =>
                                          onPreview(chatId, file),
                                      onSecondaryTapUp: (details) =>
                                          _showFileAction(
                                        context,
                                        chatId,
                                        file,
                                        details,
                                      ),
                                      menuBuilder: _readOnlyFileMenu,
                                      onAction: (action) {
                                        if (action == 'preview') {
                                          onPreview(chatId, file);
                                        } else if (action == 'save' ||
                                            action == 'download') {
                                          onDownload(chatId, file);
                                        }
                                      },
                                    );
                                  },
                                )
                              : Builder(
                                  builder: (context) {
                                    final covers = sv.gridCovers;
                                    final hasCovers = covers.values.any(
                                      (m) => m.hasCover || m.hasFormats,
                                    );
                                    CoverCacheService? coverService;
                                    try {
                                      coverService = context.read<CoverCacheService>();
                                    } catch (_) {}
                                    final scaled =
                                        MediaQuery.textScalerOf(context).scale(14);
                                    return PaginatedVaultGrid(
                                      resetKey: (chatId, sv.currentFolder),
                                      totalCount: totalCount,
                                      padding: EdgeInsets.fromLTRB(
                                        hPad,
                                        12,
                                        hPad,
                                        24,
                                      ),
                                      gridDelegate:
                                          SliverGridDelegateWithMaxCrossAxisExtent(
                                        maxCrossAxisExtent:
                                            compact ? 176.0 : 180.0,
                                        mainAxisSpacing: 12,
                                        crossAxisSpacing: 12,
                                        mainAxisExtent: hasCovers
                                            ? math.max(216.0, 170.0 + scaled * 3.0)
                                            : math.max(152.0, 110.0 + scaled * 3.0),
                                      ),
                                      labels: s,
                                      itemBuilder: (context, i) {
                                        if (i < sv.folders.length) {
                                          final folder = sv.folders[i];
                                          final meta = covers[folder];
                                          return VaultFolderGridTile(
                                            name: folder,
                                            counts: folderItemCount(sv.folderStats[folder], s),
                                            chatId: chatId,
                                            coverMessageId: meta?.coverMessageId,
                                            coverLocalPath: meta?.coverLocalPath,
                                            formats: meta?.formats ?? const [],
                                            coverService: coverService,
                                            onOpen: () => sv.goTo(
                                              '${sv.currentFolder}$folder/',
                                            ),
                                          );
                                        }
                                        final file =
                                            sv.files[i - sv.folders.length];
                                        return VaultFileGridTile(
                                          entry: file,
                                          chatId: chatId,
                                          coverService: coverService,
                                          selected: false,
                                          onTap: () => onPreview(chatId, file),
                                          onDoubleTap: () =>
                                              onPreview(chatId, file),
                                          onSecondaryTapUp: (details) =>
                                              _showFileAction(
                                            context,
                                            chatId,
                                            file,
                                            details,
                                          ),
                                          menuBuilder: _readOnlyFileMenu,
                                          onAction: (action) {
                                            if (action == 'preview') {
                                              onPreview(chatId, file);
                                            } else if (action == 'save' ||
                                            action == 'download') {
                                              onDownload(chatId, file);
                                            }
                                          },
                                        );
                                      },
                                    );
                                  },
                                ),
                        ),
                      ],
                    )),
        ),
      ],
    );
  }

  Future<void> _showFileAction(
    BuildContext context,
    int chatId,
    VaultEntry entry,
    TapUpDetails details,
  ) async {
    final s = context.read<AppSettingsProvider>().labels;
    final action = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(
        details.globalPosition.dx,
        details.globalPosition.dy,
        details.globalPosition.dx + 1,
        details.globalPosition.dy + 1,
      ),
      items: [
        vaultPopupMenuItem(
          value: 'preview',
          icon: Icons.visibility_outlined,
          label: s['action_preview']!,
        ),
        vaultPopupMenuItem(
          value: 'download',
          icon: Icons.download_outlined,
          label: s['action_download']!,
        ),
      ],
    );
    if (action == 'preview') {
      onPreview(chatId, entry);
    } else if (action == 'download') {
      onDownload(chatId, entry);
    }
  }
}

final class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({
    required this.message,
    required this.retryLabel,
    this.onRetry,
  });

  final String message;
  final String retryLabel;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Material(
        color: cs.errorContainer.withValues(alpha: 0.9),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: cs.error.withValues(alpha: 0.35)),
        ),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Icon(Icons.error_outline, color: cs.onErrorContainer),
          title: Text(
            message,
            style: TextStyle(color: cs.onErrorContainer),
          ),
          trailing: TextButton(
            style: TextButton.styleFrom(
              foregroundColor: cs.onErrorContainer,
            ),
            onPressed: onRetry,
            child: Text(retryLabel),
          ),
        ),
      ),
    );
  }
}
