/// JSON builders tương thích TDLib 1.8.0 (legacy) và ≥1.8.6 (modern).
Map<String, dynamic> inputMessageDocument({
  required String filePath,
  required String captionText,
  required bool legacyApi,
  bool disableContentTypeDetection = false,
  ({String path, int width, int height})? thumbnail,
}) {
  final caption = {'@type': 'formattedText', 'text': captionText};
  final thumb = thumbnail == null ? null : {
    '@type': 'inputThumbnail',
    'thumbnail': {'@type': 'inputFileLocal', 'path': thumbnail.path},
    'width': thumbnail.width,
    'height': thumbnail.height,
  };
  if (legacyApi) {
    return {
      '@type': 'inputMessageDocument',
      'document': {'@type': 'inputFileLocal', 'path': filePath},
      if (thumb != null) 'thumbnail': thumb,
      'caption': caption,
    };
  }
  return {
    '@type': 'inputMessageDocument',
    'document': {
      '@type': 'inputDocument',
      'document': {'@type': 'inputFileLocal', 'path': filePath},
      if (thumb != null) 'thumbnail': thumb,
      'disable_content_type_detection': disableContentTypeDetection,
    },
    'caption': caption,
  };
}

/// Bật khi extension không phải MIME chuẩn (cbz, cbr, epub, tvenc, bin...).
bool shouldDisableContentTypeDetection(String path) {
  const exotic = {
    '.cbz',
    '.cbr',
    '.cb7',
    '.epub',
    '.mobi',
    '.azw3',
    '.tvenc',
    '.bin',
  };
  final dot = path.lastIndexOf('.');
  if (dot < 0) return false;
  return exotic.contains(path.substring(dot).toLowerCase());
}
