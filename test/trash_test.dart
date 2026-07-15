import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/trash.dart';

void main() {
  group('pathInTrash', () {
    test('moves vault path under Rác preserving structure', () {
      expect(pathInTrash('/a/b.txt'), '/Rác/a/b.txt');
      expect(pathInTrash('/docs/'), '/Rác/docs/');
    });

    test('leaves paths already in trash unchanged', () {
      expect(pathInTrash('/Rác/x.txt'), '/Rác/x.txt');
    });
  });

  group('uniqueVaultPath', () {
    test('appends counter when taken', () {
      expect(
        uniqueVaultPath('/Rác/a.txt', ['/Rác/a.txt']),
        '/Rác/a (1).txt',
      );
    });

    test('appends counter before trailing slash for folder markers', () {
      expect(
        uniqueVaultPath('/Rác/docs/', ['/Rác/docs/']),
        '/Rác/docs (1)/',
      );
      expect(
        uniqueVaultPath('/Rác/docs/', ['/Rác/docs/', '/Rác/docs (1)/']),
        '/Rác/docs (2)/',
      );
    });

    test('detects implicit folder collision from nested files without marker', () {
      expect(
        uniqueVaultPath('/Rác/docs/', ['/Rác/docs/old.txt']),
        '/Rác/docs (1)/',
      );
    });

    test('detects nested folder collision cleanly', () {
      expect(
        uniqueVaultPath('/dest/src/', ['/dest/src/a/b.txt']),
        '/dest/src (1)/',
      );
    });
  });

  group('pathFromTrash', () {
    test('strips Rác prefix', () {
      expect(pathFromTrash('/Rác/a/b.txt'), '/a/b.txt');
      expect(pathFromTrash('/Rác/docs/'), '/docs/');
    });
  });

  group('isInTrash and isTrashOrInTrash', () {
    test('folder marker is not in trash contents', () {
      expect(isInTrash(kTrashFolder), isFalse);
      expect(isInTrash('/Rác/file.txt'), isTrue);
      expect(isTrashOrInTrash(kTrashFolder), isTrue);
      expect(isTrashOrInTrash('/Rác/sub/'), isTrue);
      expect(isTrashOrInTrash('/docs/'), isFalse);
    });
  });
}
