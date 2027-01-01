import 'package:collection/collection.dart' show compareNatural;

import '../models/offline_file_record.dart';
import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import 'file_viewer_kind.dart';

const Set<String> supportedSubtitleExtensions = {
  'srt',
  'vtt',
  'ass',
  'ssa',
  'sub',
};

const Set<String> subtitleSubfolderNames = {
  'subs',
  'subtitles',
  'sub',
  'subtitle',
};

const Map<String, String> _languageTokenMap = {
  'vi': 'vi',
  'vie': 'vi',
  'viet': 'vi',
  'vietsub': 'vi',
  'vn': 'vi',
  'vietnamese': 'vi',
  'en': 'en',
  'eng': 'en',
  'english': 'en',
  'engsub': 'en',
  'ja': 'ja',
  'jp': 'ja',
  'jpn': 'ja',
  'japanese': 'ja',
  'zh': 'zh',
  'chs': 'zh',
  'cht': 'zh',
  'chi': 'zh',
  'cmn': 'zh',
  'chinese': 'zh',
  'ko': 'ko',
  'kor': 'ko',
  'korean': 'ko',
  'fr': 'fr',
  'fre': 'fr',
  'fra': 'fr',
  'french': 'fr',
  'de': 'de',
  'ger': 'de',
  'deu': 'de',
  'german': 'de',
  'es': 'es',
  'spa': 'es',
  'spanish': 'es',
  'th': 'th',
  'tha': 'th',
  'thai': 'th',
};

final RegExp _suffixSeparator = RegExp(r'^[\._\-\s\[\(]');
final RegExp _tokenSplit = RegExp(r'[\._\-\s\[\]\(\)]+');

enum ExternalSubtitleMatchKind { exact, languageSuffix, folderOther }

class ExternalSubtitleCandidate {
  const ExternalSubtitleCandidate({
    required this.id,
    required this.messageId,
    required this.vaultPath,
    required this.displayName,
    required this.extension,
    required this.languageCode,
    required this.label,
    required this.matchKind,
    required this.isEncrypted,
    this.localPath,
    this.entry,
  });

  final String id;
  final int messageId;
  final String vaultPath;
  final String displayName;
  final String extension;
  final String? languageCode;
  final String label;
  final ExternalSubtitleMatchKind matchKind;
  final bool isEncrypted;
  final String? localPath;
  final VaultEntry? entry;

  bool get shouldAutoSelect => matchKind != ExternalSubtitleMatchKind.folderOther;

  ExternalSubtitleCandidate copyWith({String? label}) {
    return ExternalSubtitleCandidate(
      id: id,
      messageId: messageId,
      vaultPath: vaultPath,
      displayName: displayName,
      extension: extension,
      languageCode: languageCode,
      label: label ?? this.label,
      matchKind: matchKind,
      isEncrypted: isEncrypted,
      localPath: localPath,
      entry: entry,
    );
  }
}

String _stripTvencSuffix(String name) {
  if (name.toLowerCase().endsWith('.tvenc')) {
    return name.substring(0, name.length - '.tvenc'.length);
  }
  return name;
}

String _extractExtension(String name) {
  final stripped = _stripTvencSuffix(name);
  final dot = stripped.lastIndexOf('.');
  if (dot <= 0 || dot >= stripped.length - 1) return '';
  return stripped.substring(dot + 1).toLowerCase();
}

String _extractStem(String name) {
  final stripped = _stripTvencSuffix(name);
  final dot = stripped.lastIndexOf('.');
  if (dot <= 0) return stripped;
  return stripped.substring(0, dot);
}

String _baseName(String path) {
  final trimmed = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  final idx = trimmed.lastIndexOf('/');
  return idx < 0 ? trimmed : trimmed.substring(idx + 1);
}

String _parentDir(String path) {
  final trimmed = path.endsWith('/') ? path.substring(0, path.length - 1) : path;
  final idx = trimmed.lastIndexOf('/');
  return idx <= 0 ? '/' : trimmed.substring(0, idx + 1);
}

String _normalizeLanguage(String? raw) {
  if (raw == null || raw.isEmpty) return '';
  final lower = raw.trim().toLowerCase();
  final base = lower.split(RegExp(r'[-_]')).first;
  return _languageTokenMap[lower] ?? _languageTokenMap[base] ?? base;
}

String? _detectLanguageCode(String text) {
  for (final rawToken in text.split(_tokenSplit)) {
    final token = rawToken.trim().toLowerCase();
    if (token.isEmpty) continue;
    final mapped = _languageTokenMap[token];
    if (mapped != null) return mapped;
  }
  return null;
}

bool _matchesVideoStem(String subStemLower, String videoStemLower) {
  if (subStemLower == videoStemLower) return true;
  if (!subStemLower.startsWith(videoStemLower)) return false;
  final remainder = subStemLower.substring(videoStemLower.length);
  return _suffixSeparator.hasMatch(remainder);
}

/// Returns true when [name] (including `.tvenc`-wrapped variants) has a
/// supported external subtitle extension.
bool isSubtitleFileName(String name) {
  final base = name.split(RegExp(r'[/\\]')).last;
  final ext = _extractExtension(base);
  return supportedSubtitleExtensions.contains(ext);
}

class _MergedFile {
  const _MergedFile({
    required this.messageId,
    required this.canonicalPath,
    required this.displayName,
    required this.isEncrypted,
    required this.localPath,
    required this.entry,
  });

  final int messageId;
  final String canonicalPath;
  final String displayName;
  final bool isEncrypted;
  final String? localPath;
  final VaultEntry? entry;
}

/// Discovers external subtitle candidates for [videoEntry] within the same
/// Vault folder and immediate subtitle subfolders (`Subs/`, `Subtitles/`, etc.).
List<ExternalSubtitleCandidate> discoverExternalSubtitles({
  required VaultEntry videoEntry,
  required List<VaultEntry> vaultEntries,
  List<OfflineFileRecord> offlineRecords = const [],
  String preferredLanguage = 'vi',
}) {
  final videoParent = canonicalVaultPath(videoEntry.parent);
  final videoStemLower =
      _extractStem(canonicalVaultPath(videoEntry.displayName)).toLowerCase();
  if (videoStemLower.isEmpty) return const [];

  final mergedById = <int, _MergedFile>{};
  final mergedByPath = <String, _MergedFile>{};

  void addMerged(_MergedFile item) {
    if (item.messageId > 0) {
      final existing = mergedById[item.messageId];
      if (existing != null) {
        mergedById[item.messageId] = _MergedFile(
          messageId: item.messageId,
          canonicalPath: existing.canonicalPath,
          displayName: existing.displayName,
          isEncrypted: existing.isEncrypted || item.isEncrypted,
          localPath: item.localPath ?? existing.localPath,
          entry: existing.entry ?? item.entry,
        );
        return;
      }
      mergedById[item.messageId] = item;
    } else {
      final existing = mergedByPath[item.canonicalPath];
      if (existing != null) {
        mergedByPath[item.canonicalPath] = _MergedFile(
          messageId: existing.messageId,
          canonicalPath: existing.canonicalPath,
          displayName: existing.displayName,
          isEncrypted: existing.isEncrypted || item.isEncrypted,
          localPath: item.localPath ?? existing.localPath,
          entry: existing.entry ?? item.entry,
        );
        return;
      }
      mergedByPath[item.canonicalPath] = item;
    }
  }

  for (final e in vaultEntries) {
    if (e.isDir) continue;
    final path = canonicalVaultPath(e.path);
    addMerged(
      _MergedFile(
        messageId: e.messageId,
        canonicalPath: path,
        displayName: canonicalVaultPath(e.displayName),
        isEncrypted: e.isEncrypted,
        localPath: e.localPath,
        entry: e,
      ),
    );
  }

  for (final r in offlineRecords) {
    if (r.vaultPath.endsWith('/')) continue;
    final path = canonicalVaultPath(r.vaultPath);
    final rawName = _baseName(path);
    final display = _stripTvencSuffix(rawName);
    addMerged(
      _MergedFile(
        messageId: r.messageId,
        canonicalPath: path,
        displayName: display,
        isEncrypted: r.isEncrypted || rawName.toLowerCase().endsWith('.tvenc'),
        localPath: r.offlinePath,
        entry: null,
      ),
    );
  }

  final allFiles = <_MergedFile>[
    ...mergedById.values,
    ...mergedByPath.values,
  ];

  // Collect stems of other videos directly in the same folder so multi-episode
  // directories do not show another episode's subtitles as candidates.
  final otherVideoStems = <String>{};
  for (final file in allFiles) {
    if (file.messageId > 0 && file.messageId == videoEntry.messageId) continue;
    if (_parentDir(file.canonicalPath) != videoParent) continue;
    if (viewerKindOf(file.displayName, isEncryptedVideo: file.isEncrypted) ==
        ViewerKind.video) {
      final stem = _extractStem(file.displayName).toLowerCase();
      if (stem.isNotEmpty && stem != videoStemLower) {
        otherVideoStems.add(stem);
      }
    }
  }

  final candidates = <ExternalSubtitleCandidate>[];
  final seenPaths = <String>{};

  for (final file in allFiles) {
    if (file.messageId > 0 && file.messageId == videoEntry.messageId) continue;
    if (!isSubtitleFileName(file.displayName)) continue;
    if (!file.canonicalPath.startsWith(videoParent)) continue;

    final relative = file.canonicalPath.substring(videoParent.length);
    final segments = relative.split('/').where((s) => s.isNotEmpty).toList();
    if (segments.isEmpty) continue;

    final bool inStemSubfolder;
    if (segments.length == 1) {
      inStemSubfolder = false;
    } else if (segments.length == 2 &&
        subtitleSubfolderNames.contains(segments[0].toLowerCase())) {
      inStemSubfolder = false;
    } else if (segments.length == 3 &&
        subtitleSubfolderNames.contains(segments[0].toLowerCase()) &&
        segments[1].toLowerCase() == videoStemLower) {
      inStemSubfolder = true;
    } else {
      continue;
    }

    if (!seenPaths.add(file.canonicalPath)) continue;

    final ext = _extractExtension(file.displayName);
    final subStem = _extractStem(file.displayName);
    final subStemLower = subStem.toLowerCase();

    final ExternalSubtitleMatchKind matchKind;
    final String? lang;

    if (inStemSubfolder) {
      matchKind = ExternalSubtitleMatchKind.languageSuffix;
      lang = _detectLanguageCode(subStem);
    } else if (subStemLower == videoStemLower) {
      matchKind = ExternalSubtitleMatchKind.exact;
      lang = null;
    } else if (_matchesVideoStem(subStemLower, videoStemLower)) {
      matchKind = ExternalSubtitleMatchKind.languageSuffix;
      final suffix = subStem.substring(videoStemLower.length);
      lang = _detectLanguageCode(suffix);
    } else {
      final belongsToOtherVideo =
          otherVideoStems.any((other) => _matchesVideoStem(subStemLower, other));
      if (belongsToOtherVideo) continue;
      matchKind = ExternalSubtitleMatchKind.folderOther;
      lang = _detectLanguageCode(subStem);
    }

    final baseLabel = lang != null
        ? '${lang.toUpperCase()} · ${ext.toUpperCase()}'
        : file.displayName;
    final id = file.messageId > 0
        ? 'msg:${file.messageId}'
        : 'path:${file.canonicalPath}';

    candidates.add(
      ExternalSubtitleCandidate(
        id: id,
        messageId: file.messageId,
        vaultPath: file.canonicalPath,
        displayName: file.displayName,
        extension: ext,
        languageCode: lang,
        label: baseLabel,
        matchKind: matchKind,
        isEncrypted: file.isEncrypted,
        localPath: file.localPath,
        entry: file.entry,
      ),
    );
  }

  final prefLang = _normalizeLanguage(preferredLanguage);

  candidates.sort((a, b) {
    final aMatched = a.shouldAutoSelect ? 0 : 1;
    final bMatched = b.shouldAutoSelect ? 0 : 1;
    if (aMatched != bMatched) return aMatched.compareTo(bMatched);

    if (a.shouldAutoSelect && b.shouldAutoSelect && prefLang.isNotEmpty) {
      final aPref = a.languageCode == prefLang ? 0 : 1;
      final bPref = b.languageCode == prefLang ? 0 : 1;
      if (aPref != bPref) return aPref.compareTo(bPref);
    }

    if (a.matchKind != b.matchKind) {
      return a.matchKind.index.compareTo(b.matchKind.index);
    }

    return compareNatural(a.displayName.toLowerCase(), b.displayName.toLowerCase());
  });

  // Disambiguate duplicate labels with the full displayName.
  final labelCounts = <String, int>{};
  for (final c in candidates) {
    labelCounts[c.label] = (labelCounts[c.label] ?? 0) + 1;
  }

  return candidates.map((c) {
    if ((labelCounts[c.label] ?? 0) > 1) {
      return c.copyWith(label: c.displayName);
    }
    return c;
  }).toList(growable: false);
}
