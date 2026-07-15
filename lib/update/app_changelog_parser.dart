/// Categorization type for changelog line items.
enum ChangelogItemType {
  newItem,
  fix,
  improve,
  general,
}

/// Represents a single parsed changelog line item.
final class ChangelogItem {
  const ChangelogItem({
    required this.id,
    required this.type,
    required this.tag,
    required this.content,
  });

  final int id;
  final ChangelogItemType type;
  final String tag;
  final String content;

  @override
  String toString() =>
      'ChangelogItem(id: $id, type: $type, tag: "$tag", content: "$content")';
}

/// Parses raw changelog / release notes into structured, tagged items.
///
/// - Normalizes escaped newlines (`\n`) when notes are stored on a single line
/// - Skips fenced code block bodies
/// - Strips leading markdown headings, bullet markers, and numbered prefixes
/// - Detects `[Tag]` prefixes and leading emojis (`✨`, `🐛`, `⚡`)
final class AppChangelogParser {
  AppChangelogParser._();

  static final RegExp _tagRegex = RegExp(r'^\[([^\]]+)\]\s*(.*)$');
  static final RegExp _bulletRegex = RegExp(r'^[-*•+]\s+');
  static final RegExp _numberedBulletRegex = RegExp(r'^\d+\.\s+');
  static final RegExp _markdownDividerRegex = RegExp(r'^[-*_]{3,}$');
  static final RegExp _markdownHeadingRegex = RegExp(r'^#{1,6}\s+');

  static final RegExp _newTagRegex = RegExp(
    r'^(new|mới|feature|tính năng)$',
    caseSensitive: false,
  );
  static final RegExp _fixTagRegex = RegExp(
    r'^(fix|sửa lỗi|bug|hotfix|sửa)$',
    caseSensitive: false,
  );
  static final RegExp _improveTagRegex = RegExp(
    r'^(improve|cải tiến|tối ưu|update|nâng cấp|perf|hiệu năng|optimize)$',
    caseSensitive: false,
  );

  static List<ChangelogItem> parse(
    String? rawText, {
    bool isVietnamese = true,
  }) {
    if (rawText == null || rawText.trim().isEmpty) return <ChangelogItem>[];

    final String normalized = rawText.contains('\n')
        ? rawText
        : rawText.replaceAll(r'\n', '\n');
    final List<String> lines = normalized.split(RegExp(r'\r?\n'));
    final List<ChangelogItem> items = <ChangelogItem>[];
    var inCodeFence = false;
    var id = 1;

    for (final String rawLine in lines) {
      String text = rawLine.trim();
      if (text.startsWith('```')) {
        inCodeFence = !inCodeFence;
        continue;
      }
      if (inCodeFence ||
          text.isEmpty ||
          _markdownDividerRegex.hasMatch(text)) {
        continue;
      }

      text = text
          .replaceFirst(_markdownHeadingRegex, '')
          .replaceFirst(_bulletRegex, '')
          .replaceFirst(_numberedBulletRegex, '')
          .trim();
      if (text.isEmpty) continue;

      ChangelogItemType type = ChangelogItemType.general;
      String tag = '';
      String content = text;

      if (content.startsWith('✨')) {
        type = ChangelogItemType.newItem;
        tag = isVietnamese ? 'Mới' : 'New';
        content = content.replaceFirst(RegExp(r'^✨\s*'), '').trim();
      } else if (content.startsWith('🐛')) {
        type = ChangelogItemType.fix;
        tag = isVietnamese ? 'Sửa lỗi' : 'Fix';
        content = content.replaceFirst(RegExp(r'^🐛\s*'), '').trim();
      } else if (content.startsWith('⚡')) {
        type = ChangelogItemType.improve;
        tag = isVietnamese ? 'Cải tiến' : 'Improve';
        content = content.replaceFirst(RegExp(r'^⚡\s*'), '').trim();
      }

      final Match? match = _tagRegex.firstMatch(content);
      if (match != null) {
        final String rawTag = match.group(1)!.trim();
        final String rest = match.group(2)!.trim();

        if (_newTagRegex.hasMatch(rawTag)) {
          type = ChangelogItemType.newItem;
          tag = rawTag;
          content = rest;
        } else if (_fixTagRegex.hasMatch(rawTag)) {
          type = ChangelogItemType.fix;
          tag = rawTag;
          content = rest;
        } else if (_improveTagRegex.hasMatch(rawTag)) {
          type = ChangelogItemType.improve;
          tag = rawTag;
          content = rest;
        } else {
          tag = rawTag;
          content = rest;
        }
      }

      if (content.isNotEmpty) {
        items.add(
          ChangelogItem(
            id: id++,
            type: type,
            tag: tag,
            content: content,
          ),
        );
      }
    }

    return items;
  }
}
