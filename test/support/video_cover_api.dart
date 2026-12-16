import 'dart:async';

import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:matter/src/rust/api/media_transfer.dart';
import 'package:matter/src/rust/frb_generated.dart';

import 'media_transfer_api.dart';

class VideoCoverApi implements RustLibApi {
  final covers = <String>[];
  final transfers = <FakeMediaTransfer>[];
  Object? downloadError;
  Completer<void>? wait;
  Completer<void>? started;
  final png = Uint8List.fromList(
    img.encodePng(
      img.Image(width: 16, height: 9)..clear(img.ColorRgb8(255, 0, 0)),
    ),
  );

  @override
  MediaTransfer crateApiMediaTransferMediaTransferNew() {
    final transfer = FakeMediaTransfer();
    transfers.add(transfer);
    return transfer;
  }

  @override
  Future<Uint8List> crateApiMediaTransferDownloadMediaSourceBytesCancellable({
    required MediaTransfer transfer,
    required String mediaSourceJson,
    required int maxSizeBytes,
    String? expectedUserId,
  }) async {
    covers.add(mediaSourceJson);
    if (downloadError case final error?) throw error;
    if (started?.isCompleted == false) started!.complete();
    if (wait case final pending?) {
      await Future.any([
        pending.future,
        (transfer as FakeMediaTransfer).cancellation.future.then<void>(
          (_) => throw StateError('Cancelled'),
        ),
      ]);
    }
    return png;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
