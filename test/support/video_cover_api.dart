import 'dart:async';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:matter/src/rust/frb_generated.dart';

class VideoCoverApi implements RustLibApi {
  final covers = <String>[];
  Completer<void>? wait;
  Completer<void>? started;
  final png = Uint8List.fromList(
    img.encodePng(
      img.Image(width: 16, height: 9)..clear(img.ColorRgb8(255, 0, 0)),
    ),
  );

  @override
  Future<Uint8List> crateApiMatrixDownloadMediaSourceBytes({
    required String mediaSourceJson,
    int? maxSizeBytes,
  }) async {
    covers.add(mediaSourceJson);
    if (started?.isCompleted == false) started!.complete();
    await wait?.future;
    return png;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
