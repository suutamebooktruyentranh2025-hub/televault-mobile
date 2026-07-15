import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/utils/entry_name.dart';

void main() {
  group('validateVaultEntryName', () {
    test('returns null for valid file and folder names', () {
      expect(validateVaultEntryName('report.pdf'), isNull);
      expect(validateVaultEntryName('One Piece - Tập 1'), isNull);
      expect(validateVaultEntryName('  folder name  '), isNull);
    });

    test('rejects empty, dot, dot-dot, slashes, and control characters', () {
      expect(validateVaultEntryName(''), 'invalid_entry_name');
      expect(validateVaultEntryName('   '), 'invalid_entry_name');
      expect(validateVaultEntryName('.'), 'invalid_entry_name');
      expect(validateVaultEntryName('..'), 'invalid_entry_name');
      expect(validateVaultEntryName('a/b'), 'invalid_entry_name');
      expect(validateVaultEntryName(r'a\b'), 'invalid_entry_name');
      expect(validateVaultEntryName('bad\x00name'), 'invalid_entry_name');
      expect(validateVaultEntryName('bad\nname'), 'invalid_entry_name');
    });
  });

  group('sanitizeRelativeExportPath', () {
    test('normalizes valid relative paths', () {
      expect(sanitizeRelativeExportPath('a/b/c.txt'), p.join('a', 'b', 'c.txt'));
      expect(sanitizeRelativeExportPath('/a/b.txt'), p.join('a', 'b.txt'));
      expect(sanitizeRelativeExportPath(r'folder\file.pdf'), p.join('folder', 'file.pdf'));
    });

    test('throws ArgumentError on traversal or empty path', () {
      expect(() => sanitizeRelativeExportPath('../secret.txt'), throwsArgumentError);
      expect(() => sanitizeRelativeExportPath('a/../../secret.txt'), throwsArgumentError);
      expect(() => sanitizeRelativeExportPath(r'a\..\b.txt'), throwsArgumentError);
      expect(() => sanitizeRelativeExportPath('./file.txt'), throwsArgumentError);
      expect(() => sanitizeRelativeExportPath(''), throwsArgumentError);
      expect(() => sanitizeRelativeExportPath('/'), throwsArgumentError);
    });
  });
}
