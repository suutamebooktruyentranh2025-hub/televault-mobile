import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../update/app_changelog_parser.dart';
import '../update/github_release_config.dart';
import '../update/version_check_result.dart';

/// Opens the `crawler_mobile`-style App Update Modal.
Future<void> showAppUpdateModal({
  required BuildContext context,
  required VersionCheckResult result,
  required Map<String, String> labels,
  bool isVietnamese = true,
  Future<void> Function(String version)? onSkipVersion,
  VoidCallback? onRemindLater,
  Future<void> Function(Uri url)? onLaunchUrl,
}) async {
  await showDialog<void>(
    context: context,
    barrierDismissible: true,
    builder: (BuildContext ctx) {
      return Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
        child: AppUpdateModalContent(
          result: result,
          labels: labels,
          isVietnamese: isVietnamese,
          onSkipVersion: onSkipVersion,
          onRemindLater: onRemindLater,
          onLaunchUrl: onLaunchUrl,
        ),
      );
    },
  );
}

/// Inner content widget for the App Update Modal.
final class AppUpdateModalContent extends StatefulWidget {
  const AppUpdateModalContent({
    super.key,
    required this.result,
    required this.labels,
    this.isVietnamese = true,
    this.onSkipVersion,
    this.onRemindLater,
    this.onLaunchUrl,
  });

  final VersionCheckResult result;
  final Map<String, String> labels;
  final bool isVietnamese;
  final Future<void> Function(String version)? onSkipVersion;
  final VoidCallback? onRemindLater;
  final Future<void> Function(Uri url)? onLaunchUrl;

  @override
  State<AppUpdateModalContent> createState() => _AppUpdateModalContentState();
}

final class _AppUpdateModalContentState extends State<AppUpdateModalContent>
    with SingleTickerProviderStateMixin {
  bool _confirmSkip = false;
  bool _busy = false;
  final ScrollController _changelogScrollController = ScrollController();
  late final AnimationController _pulseController;
  late final Animation<double> _pulseAnimation;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _pulseAnimation = Tween<double>(begin: 0.85, end: 1.15).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (Platform.environment.containsKey('FLUTTER_TEST') ||
        MediaQuery.disableAnimationsOf(context)) {
      _pulseController.stop();
      _pulseController.value = 1.0;
    } else if (!_pulseController.isAnimating) {
      _pulseController.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _changelogScrollController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  String _t(String key, [String fallback = '']) =>
      widget.labels[key] ?? fallback;

  String? _formatAssetSize(int? bytes) {
    if (bytes == null || bytes <= 0) return null;
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 680 || size.width < 360;
    final maxHeight = size.height * 0.66;

    final rawNotes = widget.result.noteForLocale(widget.isVietnamese) ??
        widget.result.noteForLocale(!widget.isVietnamese);
    final changelogItems = AppChangelogParser.parse(
      rawNotes,
      isVietnamese: widget.isVietnamese,
    );
    final releaseDate = widget.result.releaseDate;
    final assetSize = _formatAssetSize(widget.result.assetSizeBytes);

    return Center(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: maxHeight,
        ),
        child: Container(
          decoration: BoxDecoration(
            color: cs.surfaceContainerLowest,
            borderRadius: BorderRadius.circular(24),
            border: Border.all(
              color: cs.outlineVariant.withValues(alpha: 0.35),
              width: 1,
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.5 : 0.14),
                blurRadius: 28,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          padding: EdgeInsets.all(compact ? 14 : 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Fixed header
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: compact ? 38 : 44,
                    height: compact ? 38 : 44,
                    decoration: BoxDecoration(
                      color: cs.primary.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: cs.primary.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Icon(
                      Icons.rocket_launch_rounded,
                      size: compact ? 20 : 23,
                      color: cs.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _t('update_dialog_title', 'Có phiên bản mới'),
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _t(
                            'update_dialog_subtitle',
                            'Đã có phiên bản mới với nhiều cải tiến và sửa lỗi.',
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    constraints: const BoxConstraints.tightFor(
                      width: 34,
                      height: 34,
                    ),
                    padding: EdgeInsets.zero,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                    color: cs.onSurfaceVariant,
                    onPressed: _busy
                        ? null
                        : () {
                            widget.onRemindLater?.call();
                            if (Navigator.of(context).canPop()) {
                              Navigator.of(context).pop();
                            }
                          },
                  ),
                ],
              ),
              SizedBox(height: compact ? 8 : 12),

              // Version & metadata pills
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerHigh.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: cs.outlineVariant.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            'v${widget.result.currentVersion}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.arrow_forward_rounded,
                          size: 13,
                          color: cs.onSurfaceVariant.withValues(alpha: 0.5),
                        ),
                        const SizedBox(width: 6),
                        ScaleTransition(
                          scale: _pulseAnimation,
                          child: Container(
                            width: 7,
                            height: 7,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: cs.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            'v${widget.result.remoteVersion}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (releaseDate != null && releaseDate.isNotEmpty)
                    _MetaPill(
                      icon: Icons.calendar_today_rounded,
                      label: releaseDate,
                    ),
                  if (assetSize != null)
                    _MetaPill(
                      icon: Icons.download_for_offline_outlined,
                      label: assetSize,
                    ),
                ],
              ),
              SizedBox(height: compact ? 8 : 12),

              // Changelog header
              Row(
                children: [
                  Icon(Icons.auto_awesome_rounded, size: 14, color: cs.primary),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _t('update_whats_new', 'NỘI DUNG NÂNG CẤP'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.6,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ),
                  if (changelogItems.isNotEmpty) ...[
                    const SizedBox(width: 8),
                    Text(
                      _t('update_item_count', '{count} mục')
                          .replaceAll('{count}', '${changelogItems.length}'),
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                        color: cs.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 6),

              // Scrollable changelog region — keeps header & footer pinned
              Flexible(
                child: Container(
                  constraints: const BoxConstraints(
                    minHeight: 0,
                    maxHeight: 200,
                  ),
                  decoration: BoxDecoration(
                    color: cs.surfaceContainerLow.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: cs.outlineVariant.withValues(alpha: 0.25),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: changelogItems.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(14),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.verified_rounded,
                                  size: 22,
                                  color: cs.onSurfaceVariant
                                      .withValues(alpha: 0.45),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _t(
                                    'update_no_changelog',
                                    'Bản cập nhật tối ưu hóa hiệu năng và sửa lỗi tổng thể.',
                                  ),
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : Scrollbar(
                          controller: _changelogScrollController,
                          thumbVisibility: true,
                          child: ListView.separated(
                            controller: _changelogScrollController,
                            shrinkWrap: true,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 8,
                            ),
                            itemCount: changelogItems.length,
                            separatorBuilder: (_, __) =>
                                const SizedBox(height: 6),
                            itemBuilder: (_, index) => _buildChangelogRow(
                              changelogItems[index],
                              cs,
                              isDark,
                            ),
                          ),
                        ),
                ),
              ),
              SizedBox(height: compact ? 10 : 14),

              // Fixed footer
              if (_confirmSkip)
                _buildSkipConfirmationCard(cs, compact: compact)
              else
                _buildActionButtons(cs, compact: compact),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildChangelogRow(
    ChangelogItem item,
    ColorScheme cs,
    bool isDark,
  ) {
    if (item.type == ChangelogItemType.general && item.tag.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 8),
              child: Container(
                width: 5,
                height: 5,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: cs.primary.withValues(alpha: 0.7),
                ),
              ),
            ),
            Expanded(
              child: Text(
                item.content,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: cs.onSurface.withValues(alpha: 0.9),
                ),
              ),
            ),
          ],
        ),
      );
    }

    final (Color badgeColor, IconData badgeIcon) = switch (item.type) {
      ChangelogItemType.newItem => (
          isDark ? const Color(0xFF34D399) : const Color(0xFF059669),
          Icons.auto_awesome_rounded,
        ),
      ChangelogItemType.fix => (
          isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706),
          Icons.bug_report_rounded,
        ),
      ChangelogItemType.improve => (
          isDark ? const Color(0xFF38BDF8) : const Color(0xFF0284C7),
          Icons.trending_up_rounded,
        ),
      ChangelogItemType.general => (
          cs.onSurfaceVariant,
          Icons.label_outline_rounded,
        ),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: badgeColor.withValues(alpha: isDark ? 0.20 : 0.14),
              borderRadius: BorderRadius.circular(999),
              border: Border.all(
                color: badgeColor.withValues(alpha: 0.35),
                width: 0.8,
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(badgeIcon, size: 11, color: badgeColor),
                const SizedBox(width: 4),
                Text(
                  item.tag,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: badgeColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 1),
              child: Text(
                item.content,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.35,
                  color: cs.onSurface.withValues(alpha: 0.9),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSkipConfirmationCard(ColorScheme cs, {required bool compact}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    const amberBtn = Color(0xFFB45309);
    final amberTint = isDark ? const Color(0xFFF59E0B) : amberBtn;
    return Container(
      padding: EdgeInsets.all(compact ? 10 : 12),
      decoration: BoxDecoration(
        color: amberTint.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: amberTint.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_rounded, size: 18, color: amberTint),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _t(
                    'update_skip_confirm_title',
                    'Bỏ qua phiên bản {version}?',
                  ).replaceAll('{version}', 'v${widget.result.remoteVersion}'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: amberTint,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            _t(
              'update_skip_confirm_desc',
              'Bạn sẽ không nhận thông báo tự động về phiên bản này nữa.',
            ),
            style: TextStyle(
              fontSize: 11,
              color: cs.onSurfaceVariant,
              height: 1.3,
            ),
          ),
          const SizedBox(height: 10),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 8,
            runSpacing: 6,
            children: [
              TextButton(
                onPressed: _busy ? null : () => setState(() => _confirmSkip = false),
                child: Text(_t('update_skip_cancel', 'Hủy')),
              ),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: amberBtn,
                  foregroundColor: Colors.white,
                ),
                onPressed: _busy
                    ? null
                    : () async {
                        setState(() => _busy = true);
                        try {
                          await widget.onSkipVersion
                              ?.call(widget.result.remoteVersion);
                          if (mounted && Navigator.of(context).canPop()) {
                            Navigator.of(context).pop();
                          }
                        } finally {
                          if (mounted) {
                            setState(() => _busy = false);
                          }
                        }
                      },
                child: Text(_t('update_skip_confirm_btn', 'Bỏ qua')),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButtons(ColorScheme cs, {required bool compact}) {
    final buttonDensity = compact ? VisualDensity.compact : null;
    final tapTarget = compact ? MaterialTapTargetSize.shrinkWrap : null;
    return Wrap(
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      spacing: 8,
      runSpacing: compact ? 6 : 8,
      children: [
        if (widget.onSkipVersion != null)
          TextButton.icon(
            icon: const Icon(Icons.do_not_disturb_on_outlined, size: 15),
            label: Text(
              _t('update_skip_version', 'Bỏ qua phiên bản này'),
              style: const TextStyle(fontSize: 11.5),
            ),
            style: TextButton.styleFrom(
              foregroundColor: cs.onSurfaceVariant,
              padding: const EdgeInsets.symmetric(horizontal: 6),
              visualDensity: VisualDensity.compact,
              tapTargetSize: tapTarget,
            ),
            onPressed: _busy ? null : () => setState(() => _confirmSkip = true),
          ),
        Wrap(
          spacing: 8,
          runSpacing: compact ? 6 : 8,
          children: [
            OutlinedButton(
              style: OutlinedButton.styleFrom(
                visualDensity: buttonDensity,
                tapTargetSize: tapTarget,
              ),
              onPressed: _busy
                  ? null
                  : () {
                      widget.onRemindLater?.call();
                      if (Navigator.of(context).canPop()) {
                        Navigator.of(context).pop();
                      }
                    },
              child: Text(_t('update_remind_later', 'Để sau')),
            ),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                visualDensity: buttonDensity,
                tapTargetSize: tapTarget,
              ),
              icon: const Icon(Icons.download_rounded, size: 16),
              label: Text(_t('update_now', 'Cập nhật ngay')),
              onPressed: _busy
                  ? null
                  : () async {
                      setState(() => _busy = true);
                      try {
                        final launchUri = widget.result.launchUri;
                        var launched = false;
                        if (launchUri != null &&
                            isTrustedGitHubReleaseUri(
                              launchUri,
                              allowCdn: true,
                            )) {
                          try {
                            if (widget.onLaunchUrl != null) {
                              await widget.onLaunchUrl!(launchUri);
                              launched = true;
                            } else {
                              launched = await launchUrl(
                                launchUri,
                                mode: LaunchMode.externalApplication,
                              );
                            }
                          } catch (_) {
                            launched = false;
                          }
                        }
                        if (!mounted) return;
                        if (!launched) {
                          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
                            SnackBar(
                              behavior: SnackBarBehavior.floating,
                              content: Text(
                                _t(
                                  'update_no_link',
                                  'Link tải chưa sẵn sàng',
                                ),
                              ),
                            ),
                          );
                          return;
                        }
                        if (Navigator.of(context).canPop()) {
                          Navigator.of(context).pop();
                        }
                      } finally {
                        if (mounted) {
                          setState(() => _busy = false);
                        }
                      }
                    },
            ),
          ],
        ),
      ],
    );
  }
}

final class _MetaPill extends StatelessWidget {
  const _MetaPill({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: cs.outlineVariant.withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: cs.onSurfaceVariant),
          const SizedBox(width: 5),
          Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w500,
              color: cs.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
