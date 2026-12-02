import 'dart:typed_data';

import '../../pages/chat/media_preparation.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../storage/storage_models.dart';
import 'download_transfer.dart';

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
}) async {
  preparation.throwIfCancelled();
  onProgress(FileDownloadPhase.downloading, 0, null);
  final bytes = mediaSourceJson != null
      ? await rust.downloadMediaSourceBytes(
          mediaSourceJson: mediaSourceJson,
          maxSizeBytes: 128 * 1024 * 1024,
        )
      : imageUrl != null
      ? await rust.downloadMediaBytes(mxcUrl: imageUrl)
      : null;
  if (preparation.isCancelled) throw const DownloadCancelledException();
  if (bytes == null || bytes.isEmpty) {
    throw Exception('文件不可用');
  }
  onProgress(FileDownloadPhase.completed, bytes.length, bytes.length);
  return DownloadedFileResult(bytes: bytes, release: () async {});
}

Future<Uint8List> readDownloadedResultBytes(
  DownloadedFileResult result, {
  required int maxBytes,
}) async {
  final bytes = result.bytes;
  if (bytes == null) throw StateError('文件不可用');
  if (bytes.length > maxBytes) {
    throw Exception('文件超过 2 MB，请点击下载按钮保存后用其他应用打开');
  }
  return bytes;
}
