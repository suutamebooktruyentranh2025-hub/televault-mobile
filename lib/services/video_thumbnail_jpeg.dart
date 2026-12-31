import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// TDLib inputThumbnail accepts a JPEG below 200 KB with sides up to 320 px.
({Uint8List bytes, int width, int height})? videoThumbnailJpeg(
  Uint8List frame,
) {
  var image = img.decodeImage(frame, frame: 0);
  if (image == null) return null;
  if (image.width > 320 || image.height > 320) {
    image = image.width >= image.height
        ? img.copyResize(image, width: 320)
        : img.copyResize(image, height: 320);
  }
  final bytes = img.encodeJpg(image, quality: 82);
  if (bytes.length >= 200000) return null;
  return (bytes: bytes, width: image.width, height: image.height);
}
