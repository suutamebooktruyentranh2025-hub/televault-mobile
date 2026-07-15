import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/widgets/drive_file_icon.dart';

void main() {
  group('DriveFileIcon Component Tests', () {
    testWidgets('renders PDF icon with red color', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(name: 'document.pdf'),
          ),
        ),
      );

      final iconFinder = find.byType(Icon);
      expect(iconFinder, findsOneWidget);
      final icon = tester.widget<Icon>(iconFinder);
      expect(icon.icon, Icons.picture_as_pdf_rounded);
      expect(icon.color, const Color(0xFFEA4335));
    });

    testWidgets('renders Image icon with orange color', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(name: 'photo.PNG'),
          ),
        ),
      );

      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.image_rounded);
      expect(icon.color, const Color(0xFFFA7B17));
    });

    testWidgets('renders Video icon with purple color', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(name: 'movie.mp4'),
          ),
        ),
      );

      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.video_file_rounded);
      expect(icon.color, const Color(0xFFA142F4));
    });

    testWidgets('renders Audio icon with amber color', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(name: 'track.flac'),
          ),
        ),
      );

      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.audio_file_rounded);
      expect(icon.color, const Color(0xFFFBBC04));
    });

    testWidgets('renders Archive icon with deep amber color', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(name: 'archive.7z'),
          ),
        ),
      );

      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.folder_zip_rounded);
      expect(icon.color, const Color(0xFFF29900));
    });

    testWidgets('renders Folder icon with custom folderColor if provided', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: DriveFileIcon(
              name: 'Comics',
              isFolder: true,
              folderColor: Color(0xFFE91E63),
            ),
          ),
        ),
      );

      final icon = tester.widget<Icon>(find.byType(Icon));
      expect(icon.icon, Icons.folder_rounded);
      expect(icon.color, const Color(0xFFE91E63));
    });
  });
}
