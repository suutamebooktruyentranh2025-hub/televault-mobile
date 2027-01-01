import 'package:flutter/material.dart';

import '../../models/vault_entry.dart';
import '../../services/offline_thumbnail_service.dart';
import '../vault_video_thumbnail.dart';

/// List item for the "Up next in folder" queue inside the expanded video player.
///
/// Displays a 16:9 thumbnail (backed by [VaultVideoThumbnail]) and the full
/// wrapped filename without single-line truncation.
class UpNextVideoTile extends StatelessWidget {
  final int chatId;
  final VaultEntry entry;
  final bool isCurrent;
  final OfflineThumbnailService? thumbnailService;
  final VoidCallback? onTap;

  const UpNextVideoTile({
    super.key,
    required this.chatId,
    required this.entry,
    required this.isCurrent,
    this.thumbnailService,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final radius = BorderRadius.circular(10);

    return Material(
      color: isCurrent
          ? cs.primaryContainer.withValues(alpha: 0.35)
          : Colors.transparent,
      borderRadius: radius,
      child: InkWell(
        borderRadius: radius,
        onTap: isCurrent ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 96,
                height: 54,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      VaultVideoThumbnail(
                        chatId: chatId,
                        entry: entry,
                        service: thumbnailService,
                        placeholder: ColoredBox(
                          color: cs.surfaceContainerHighest,
                          child: Center(
                            child: Icon(
                              Icons.movie_outlined,
                              size: 22,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ),
                      if (isCurrent)
                        ColoredBox(
                          color: Colors.black.withValues(alpha: 0.35),
                          child: const Center(
                            child: Icon(
                              Icons.play_arrow_rounded,
                              color: Colors.white,
                              size: 24,
                            ),
                          ),
                        ),
                      if (entry.isEncrypted)
                        Positioned(
                          right: 4,
                          bottom: 4,
                          child: Container(
                            padding: const EdgeInsets.all(3),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.65),
                              borderRadius: BorderRadius.circular(4),
                            ),
                            child: const Icon(
                              Icons.lock_rounded,
                              size: 12,
                              color: Colors.white,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  entry.displayName,
                  softWrap: true,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: isCurrent ? FontWeight.w700 : FontWeight.w500,
                    color: isCurrent ? cs.primary : cs.onSurface,
                    height: 1.3,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
