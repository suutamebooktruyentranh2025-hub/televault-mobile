import 'package:path/path.dart' as p;

final _controlCharPattern = RegExp(r'[\x00-\x1f\x7f]');

/// Validates a single file or folder name entered by the user.
/// Returns an error string key (`'invalid_entry_name'`) if invalid, or `null` if valid.
String? validateVaultEntryName(String raw) {
  final name = raw.trim();
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains('/') ||
      name.contains(r'\') ||
      _controlCharPattern.hasMatch(name)) {
    return 'invalid_entry_name';
  }
  return null;
}

/// Sanitizes a relative export path to prevent directory traversal outside the target directory.
String sanitizeRelativeExportPath(String relativePath) {
  final rawSegments = relativePath.split(RegExp(r'[/\\]+'));
  final clean = <String>[];
  for (final seg in rawSegments) {
    if (seg.isEmpty) continue;
    if (seg == '.' || seg == '..') {
      throw ArgumentError('Invalid relative path: $relativePath');
    }
    clean.add(seg);
  }
  if (clean.isEmpty) {
    throw ArgumentError('Invalid relative path: $relativePath');
  }
  return p.joinAll(clean);
}
