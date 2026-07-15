import 'package:flutter_test/flutter_test.dart';
import 'package:televault/update/app_changelog_parser.dart';

void main() {
  test('returns empty list for null or blank input', () {
    expect(AppChangelogParser.parse(null), isEmpty);
    expect(AppChangelogParser.parse('   \n\n  '), isEmpty);
  });

  test('parses bracketed tags, emojis, bullets, headings, and escaped newlines', () {
    const raw = r'''
## 🚀 Chi Tiết Bản Phát Hành
---
- [Mới] Tự động kiểm tra cập nhật
* [Fix] Sửa lỗi mất khóa mã hóa
1. [Cải tiến] Tối ưu thanh breadcrumb
• ✨ Chế độ OLED tối sâu
+ 🐛 Sửa lỗi timeout
- ⚡ Tăng tốc tải
```text
- dòng trong code fence phải bị bỏ qua
```
- ghi chú chung
''';

    final items = AppChangelogParser.parse(raw);
    expect(items.length, 8);

    expect(items[0].type, ChangelogItemType.general);
    expect(items[0].content, contains('Chi Tiết Bản Phát Hành'));

    expect(items[1].type, ChangelogItemType.newItem);
    expect(items[1].tag, 'Mới');
    expect(items[1].content, 'Tự động kiểm tra cập nhật');

    expect(items[2].type, ChangelogItemType.fix);
    expect(items[2].tag, 'Fix');
    expect(items[2].content, 'Sửa lỗi mất khóa mã hóa');

    expect(items[3].type, ChangelogItemType.improve);
    expect(items[3].tag, 'Cải tiến');
    expect(items[3].content, 'Tối ưu thanh breadcrumb');

    expect(items[4].type, ChangelogItemType.newItem);
    expect(items[4].tag, 'Mới');
    expect(items[4].content, 'Chế độ OLED tối sâu');

    expect(items[5].type, ChangelogItemType.fix);
    expect(items[5].tag, 'Sửa lỗi');
    expect(items[5].content, 'Sửa lỗi timeout');

    expect(items[6].type, ChangelogItemType.improve);
    expect(items[6].tag, 'Cải tiến');
    expect(items[6].content, 'Tăng tốc tải');

    expect(items[7].type, ChangelogItemType.general);
    expect(items[7].content, 'ghi chú chung');
  });

  test('expands escaped newlines on single-line input and preserves literal backslash-n on multiline input', () {
    const singleLine = r'- [Mới] Dòng 1\n- [Fix] Dòng 2';
    final expanded = AppChangelogParser.parse(singleLine);
    expect(expanded.length, 2);
    expect(expanded[0].content, 'Dòng 1');
    expect(expanded[1].content, 'Dòng 2');

    const multiLine = '- [Fix] Hiển thị ký tự \\n đúng\n- [Mới] Mục thứ hai';
    final preserved = AppChangelogParser.parse(multiLine);
    expect(preserved.length, 2);
    expect(preserved[0].content, contains(r'\n'));
    expect(preserved[1].content, 'Mục thứ hai');
  });

  test('localizes emoji badge tags when isVietnamese is false', () {
    const raw = '✨ Faster startup\n🐛 Fixed crash\n⚡ Lower memory usage';
    final items = AppChangelogParser.parse(raw, isVietnamese: false);
    expect(items.length, 3);
    expect(items[0].tag, 'New');
    expect(items[0].type, ChangelogItemType.newItem);
    expect(items[1].tag, 'Fix');
    expect(items[1].type, ChangelogItemType.fix);
    expect(items[2].tag, 'Improve');
    expect(items[2].type, ChangelogItemType.improve);
  });
}
