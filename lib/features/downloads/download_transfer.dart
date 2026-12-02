import 'dart:typed_data';

import '../../pages/chat/media_preparation.dart';
import '../storage/storage_models.dart';
import 'download_transfer_stub.dart'
    if (dart.library.io) 'download_transfer_io.dart'
    as impl;

enum FileDownloadPhase {
  idle,
  downloading,
  decrypting,
  completed,
  failed,
  cancelled,
}

class DownloadCancelledException implements Exception {
  const DownloadCancelledException();

  @override
  String toString() => '下载已取消';
}

typedef DownloadProgressCallback = void Function(
  FileDownloadPhase phase,
  int receivedBytes,
  int? totalBytes,
);

class DownloadedFileResult {
  final String? cachedPath;
  final Uint8List? bytes;
  final Future<void> Function() release;

  const DownloadedFileResult({
    this.cachedPath,
    this.bytes,
    required this.release,
  });
}

Future<DownloadedFileResult> downloadAttachmentWithProgress({
  required String accountId,
  required String homeserver,
  required String? roomId,
  required String filename,
  required StorageKind kind,
  String? mediaSourceJson,
  String? imageUrl,
  required MediaPreparation preparation,
  required DownloadProgressCallback onProgress,
}) => impl.downloadAttachmentWithProgress(
  accountId: accountId,
  homeserver: homeserver,
  roomId: roomId,
  filename: filename,
  kind: kind,
  mediaSourceJson: mediaSourceJson,
  imageUrl: imageUrl,
  preparation: preparation,
  onProgress: onProgress,
);

Future<Uint8List> readDownloadedResultBytes(
  DownloadedFileResult result, {
  required int maxBytes,
}) => impl.readDownloadedResultBytes(result, maxBytes: maxBytes);
