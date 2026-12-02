import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import '../../pages/chat/media_preparation.dart';
import '../../pages/chat/prepared_media_source.dart';
import '../../src/rust/api/media_transfer.dart' as rust;
import '../storage/managed_media.dart';
import '../storage/storage_models.dart';
import '../storage/storage_registry.dart';
import 'download_transfer.dart';

String _safeTempExtension(String filename) {
  final dot = filename.lastIndexOf('.');
  if (dot < 0 || dot == filename.length - 1) return 'bin';
  final raw = filename.substring(dot + 1).toLowerCase();
  return RegExp(r'^[a-z0-9]{1,8}$').hasMatch(raw) ? raw : 'bin';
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
}) async {
  preparation.throwIfCancelled();
  final accountKey = storageAccountKey(accountId, homeserver);
  final key = mediaSourceJson ?? imageUrl ?? '';
  if (key.isEmpty) throw StateError('缺少文件下载地址');
  final owner = roomId == null ? null : StorageOwner(accountKey, roomId);

  final existing = await cachedManagedMedia(
    account: accountKey,
    key: key,
    filename: filename,
    kind: kind,
    owner: owner,
  );
  if (existing != null) {
    final file = File(Uri.parse(existing.media.uri).toFilePath());
    final length = await file.length();
    onProgress(FileDownloadPhase.completed, length, length);
    return DownloadedFileResult(
      cachedPath: file.path,
      release: existing.cleanup,
    );
  }

  final source = await prepareManagedMedia(
    account: accountKey,
    key: key,
    filename: filename,
    kind: kind,
    owner: owner,
    load: () => _downloadToTemp(
      accountId: accountId,
      filename: filename,
      mediaSourceJson: mediaSourceJson,
      imageUrl: imageUrl,
      preparation: preparation,
      onProgress: onProgress,
    ),
  );
  final file = File(Uri.parse(source.media.uri).toFilePath());
  final length = await file.length();
  onProgress(FileDownloadPhase.completed, length, length);
  return DownloadedFileResult(cachedPath: file.path, release: source.cleanup);
}

Future<PreparedMediaSource> _downloadToTemp({
  required String accountId,
  required String filename,
  required String? mediaSourceJson,
  required String? imageUrl,
  required MediaPreparation preparation,
  required DownloadProgressCallback onProgress,
}) async {
  preparation.throwIfCancelled();
  final tempDirectory = await getTemporaryDirectory();
  final mediaDirectory = Directory(
    '${tempDirectory.path}/matter_decrypted_media',
  );
  await mediaDirectory.create(recursive: true);
  final sourceDirectory = await mediaDirectory.createTemp('file-');
  final releasePin = storageRegistry.pin(sourceDirectory.path);
  final targetFile = File(
    '${sourceDirectory.path}/source.${_safeTempExtension(filename)}',
  );

  try {
    final matrixSource =
        mediaSourceJson ??
        (imageUrl?.startsWith('mxc://') == true ? imageUrl : null);
    if (matrixSource != null) {
      await _downloadMatrixSource(
        matrixSource: matrixSource,
        accountId: accountId,
        destination: targetFile.path,
        preparation: preparation,
        onProgress: onProgress,
      );
    } else if (imageUrl != null && imageUrl.isNotEmpty) {
      await _downloadPlainHttp(
        uri: Uri.parse(imageUrl),
        destination: targetFile,
        preparation: preparation,
        onProgress: onProgress,
      );
    } else {
      throw StateError('文件不可用');
    }
    if (preparation.isCancelled) throw const DownloadCancelledException();
    if (!await targetFile.exists() || await targetFile.length() == 0) {
      throw StateError('下载文件不完整');
    }
  } catch (error) {
    try {
      if (await sourceDirectory.exists()) {
        await sourceDirectory.delete(recursive: true);
      }
    } finally {
      releasePin();
    }
    if (preparation.isCancelled || error.toString().contains('cancelled')) {
      throw const DownloadCancelledException();
    }
    rethrow;
  }

  return PreparedMediaSource(
    media: Media(targetFile.uri.toString()),
    cleanup: () async {
      try {
        if (await sourceDirectory.exists()) {
          await sourceDirectory.delete(recursive: true);
        }
      } catch (_) {
        // Best-effort cleanup of staging directory.
      } finally {
        releasePin();
      }
    },
  );
}

Future<void> _downloadMatrixSource({
  required String matrixSource,
  required String accountId,
  required String destination,
  required MediaPreparation preparation,
  required DownloadProgressCallback onProgress,
}) async {
  final transfer = rust.MediaTransfer();
  final detach = preparation.onCancel(transfer.cancel);
  try {
    onProgress(FileDownloadPhase.downloading, 0, null);
    final stream = rust.downloadMediaSourceToFileWithProgress(
      transfer: transfer,
      mediaSourceJson: matrixSource,
      expectedUserId: accountId,
      destination: destination,
    );
    await for (final event in stream) {
      if (preparation.isCancelled) {
        throw const DownloadCancelledException();
      }
      onProgress(
        event.phase == rust.MediaTransferPhase.decrypting
            ? FileDownloadPhase.decrypting
            : FileDownloadPhase.downloading,
        event.receivedBytes.toInt(),
        event.totalBytes?.toInt(),
      );
    }
  } finally {
    detach();
  }
}

Future<void> _downloadPlainHttp({
  required Uri uri,
  required File destination,
  required MediaPreparation preparation,
  required DownloadProgressCallback onProgress,
}) async {
  final client = http.Client();
  final detach = preparation.onCancel(client.close);
  try {
    final response = await client.send(http.Request('GET', uri));
    if (response.statusCode != 200) {
      throw http.ClientException(
        'Media download failed (HTTP ${response.statusCode})',
        uri,
      );
    }
    final total = response.contentLength;
    var received = 0;
    var lastReport = DateTime.now();
    onProgress(FileDownloadPhase.downloading, 0, total);
    final sink = destination.openWrite();
    try {
      await for (final chunk in response.stream) {
        if (preparation.isCancelled) throw const DownloadCancelledException();
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastReport) >= const Duration(milliseconds: 150)) {
          lastReport = now;
          onProgress(FileDownloadPhase.downloading, received, total);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    onProgress(FileDownloadPhase.downloading, received, total ?? received);
  } finally {
    detach();
    client.close();
  }
}

Future<Uint8List> readDownloadedResultBytes(
  DownloadedFileResult result, {
  required int maxBytes,
}) async {
  if (result.bytes != null) {
    if (result.bytes!.length > maxBytes) {
      throw Exception('文件超过 2 MB，请点击下载按钮保存后用其他应用打开');
    }
    return result.bytes!;
  }
  final path = result.cachedPath;
  if (path == null) throw StateError('文件不可用');
  final file = File(path);
  if (await file.length() > maxBytes) {
    throw Exception('文件超过 2 MB，请点击下载按钮保存后用其他应用打开');
  }
  return file.readAsBytes();
}
