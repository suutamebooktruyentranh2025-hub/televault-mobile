import 'package:flutter/material.dart';

/// File and Folder icon component styled after Google Drive & TeleVault Desktop.
class DriveFileIcon extends StatelessWidget {
  final String name;
  final bool isFolder;
  final Color? folderColor;
  final bool isDownloaded;
  final double size;

  const DriveFileIcon({
    super.key,
    required this.name,
    this.isFolder = false,
    this.folderColor,
    this.isDownloaded = false,
    this.size = 28,
  });

  @override
  Widget build(BuildContext context) {
    if (isFolder) {
      final color = folderColor ?? const Color(0xFF1A73E8);
      return Icon(
        Icons.folder_rounded,
        size: size,
        color: color,
      );
    }

    final ext = name.contains('.') ? name.split('.').last.toLowerCase().trim() : '';

    final (IconData iconData, Color iconColor) = switch (ext) {
      'pdf' => (Icons.picture_as_pdf_rounded, const Color(0xFFEA4335)),
      'png' ||
      'jpg' ||
      'jpeg' ||
      'gif' ||
      'webp' ||
      'svg' ||
      'bmp' => (Icons.image_rounded, const Color(0xFFFA7B17)),
      'mp4' ||
      'mov' ||
      'mkv' ||
      'webm' ||
      'avi' ||
      'flv' => (Icons.video_file_rounded, const Color(0xFFA142F4)),
      'mp3' ||
      'flac' ||
      'wav' ||
      'aac' ||
      'm4a' ||
      'ogg' => (Icons.audio_file_rounded, const Color(0xFFFBBC04)),
      'zip' ||
      'rar' ||
      '7z' ||
      'tar' ||
      'gz' => (Icons.folder_zip_rounded, const Color(0xFFF29900)),
      'txt' ||
      'md' ||
      'json' ||
      'csv' ||
      'xml' ||
      'dart' ||
      'js' ||
      'ts' ||
      'html' => (Icons.description_rounded, const Color(0xFF24C1E0)),
      _ => (Icons.insert_drive_file_rounded, const Color(0xFF5F6368)),
    };

    if (isDownloaded) {
      return Stack(
        clipBehavior: Clip.none,
        children: [
          Icon(iconData, size: size, color: iconColor),
          Positioned(
            right: -2,
            bottom: -2,
            child: Container(
              padding: const EdgeInsets.all(1.5),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.check_circle_rounded,
                size: 13,
                color: Color(0xFF188038),
              ),
            ),
          ),
        ],
      );
    }

    return Icon(iconData, size: size, color: iconColor);
  }
}
