import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../services/transfer_service.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/transfer_task_tile.dart';

class UploadActivityPanel extends StatelessWidget {
  const UploadActivityPanel({super.key});

  DriveUiProvider? _maybeUi(BuildContext context) {
    try {
      return context.watch<DriveUiProvider>();
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final queue = context.read<SessionProvider>().queue;
    final settings = context.watch<AppSettingsProvider>();
    final ui = _maybeUi(context);
    final expanded = ui?.uploadPanelExpanded ?? true;
    final maxAllowedWidth = math.max(220.0, MediaQuery.sizeOf(context).width - 32);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;

    return StreamBuilder<void>(
      stream: queue.changes.stream,
      builder: (context, _) {
        final uploads =
            queue.tasks.where((t) => t.kind == TransferKind.upload).toList();
        final downloads =
            queue.tasks.where((t) => t.kind == TransferKind.download).toList();
        final active = queue.tasks.where(
          (t) =>
              t.status == TransferStatus.queued ||
              t.status == TransferStatus.running,
        );
        if (queue.tasks.isEmpty) return const SizedBox.shrink();

        final title = active.isEmpty
            ? settings.t('upload_panel_title_idle', {'count': '${queue.tasks.length}'})
            : settings.t('upload_panel_title_active', {
                'active': '${active.length}',
                'total': '${queue.tasks.length}',
              });

        return DefaultTabController(
          length: 2,
          child: Material(
            elevation: 6,
            shadowColor: Colors.black.withValues(alpha: 0.25),
            color: cs.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
              side: BorderSide(
                color: cs.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(
              width: expanded
                  ? math.min(360.0, maxAllowedWidth)
                  : math.min(280.0, maxAllowedWidth),
              height: expanded ? 320 : 48,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    color: cs.surfaceContainerHigh,
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                    height: 48,
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (expanded)
                          TextButton(
                            onPressed: queue.clearFinished,
                            child: Text(settings.t('upload_clear_finished')),
                          ),
                        if (ui != null)
                          IconButton(
                            icon: Icon(
                              expanded
                                  ? Icons.keyboard_arrow_down
                                  : Icons.keyboard_arrow_up,
                              size: 20,
                            ),
                            tooltip: settings.t(
                              expanded
                                  ? 'upload_panel_collapse'
                                  : 'upload_panel_expand',
                            ),
                            visualDensity: VisualDensity.compact,
                            onPressed: ui.toggleUploadPanel,
                          ),
                      ],
                    ),
                  ),
                  if (expanded) ...[
                    TabBar(
                      labelPadding: EdgeInsets.zero,
                      tabs: [
                        Tab(
                          text:
                              '${settings.t('upload_tab_upload')} (${uploads.length})',
                        ),
                        Tab(
                          text:
                              '${settings.t('upload_tab_download')} (${downloads.length})',
                        ),
                      ],
                    ),
                    Expanded(
                      child: TabBarView(
                        children: [
                          _TaskPane(
                            tasks: uploads,
                            queue: queue,
                            settings: settings,
                          ),
                          _TaskPane(
                            tasks: downloads,
                            queue: queue,
                            settings: settings,
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _TaskPane extends StatelessWidget {
  final List<TransferTask> tasks;
  final TransferQueue queue;
  final AppSettingsProvider settings;

  const _TaskPane({
    required this.tasks,
    required this.queue,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    if (tasks.isEmpty) {
      return AppEmptyState(
        icon: Icons.swap_vert_rounded,
        title: settings.t('upload_no_tasks'),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: tasks.length,
      itemBuilder: (context, i) {
        final t = tasks[tasks.length - 1 - i];
        return TransferTaskTile(task: t, queue: queue, settings: settings);
      },
    );
  }
}
