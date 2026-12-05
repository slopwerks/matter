import 'dart:typed_data';

import '../../src/rust/api/matrix.dart' as rust;

/// Optional cover metadata must never prevent sending the original video.
rust.VideoMessageThumbnail? videoCover(
  Uint8List bytes, {
  int? width,
  int? height,
}) {
  if (bytes.length < 3 ||
      bytes.length > 2 * 1024 * 1024 ||
      bytes[0] != 0xff ||
      bytes[1] != 0xd8 ||
      bytes[2] != 0xff) {
    return null;
  }
  return rust.VideoMessageThumbnail(data: bytes, width: width, height: height);
}
