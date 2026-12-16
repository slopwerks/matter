import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:matter/pages/chat/video_cover.dart';

void main() {
  test('invalid or oversized optional cover is omitted', () {
    for (final bytes in [
      Uint8List(0),
      Uint8List.fromList([1, 2, 3]),
      Uint8List(2 * 1024 * 1024 + 1)..setAll(0, [0xff, 0xd8, 0xff]),
    ]) {
      expect(videoCover(bytes), isNull);
    }
    final jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xd9]);
    expect(videoCover(jpeg, width: 320, height: 180)?.data, jpeg);
    expect(videoCover(jpeg, width: 320, height: 180)?.width, 320);
  });
}
