import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Resolves a usable thumbnail URL from an explicit URL or YouTube video ID.
String? resolveYoutubeThumbnailUrl(String? explicitUrl, String? videoId) {
  final trimmed = explicitUrl?.trim() ?? '';
  if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
    return trimmed;
  }
  final id = videoId?.trim() ?? '';
  if (id.isNotEmpty) {
    return 'https://i.ytimg.com/vi/$id/hqdefault.jpg';
  }
  return null;
}

/// Rounded YouTube thumbnail with safe offline/error placeholder and optional
/// top-left status badge overlay (e.g., `"64%"`).
class YoutubeThumbnail extends StatelessWidget {
  final String? url;
  final double width;
  final double height;
  final double radius;
  final String? overlayBadge;

  const YoutubeThumbnail({
    super.key,
    required this.url,
    required this.width,
    required this.height,
    this.radius = 10,
    this.overlayBadge,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final placeholder = DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: SizedBox(
        width: width,
        height: height,
        child: Center(
          child: Icon(
            Icons.ondemand_video_rounded,
            size: math.min(width, height) * 0.42,
            color: cs.onSurfaceVariant,
          ),
        ),
      ),
    );

    final resolved = url;
    final Widget image = (resolved == null || resolved.isEmpty)
        ? placeholder
        : ClipRRect(
            borderRadius: BorderRadius.circular(radius),
            child: Image.network(
              resolved,
              width: width,
              height: height,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => placeholder,
              loadingBuilder: (_, child, progress) =>
                  progress == null ? child : placeholder,
            ),
          );

    final badge = overlayBadge?.trim() ?? '';
    if (badge.isEmpty) return image;

    return SizedBox(
      width: width,
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          Positioned(
            top: 4,
            left: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(5),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                child: Text(
                  badge,
                  maxLines: 1,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 10,
                        height: 1.1,
                      ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
