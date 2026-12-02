import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mime/mime.dart';
import 'package:pasteboard/pasteboard.dart';

import 'attachment_media_utils.dart';

const _clipboardChannel = MethodChannel('moe.aks.matter/clipboard');
var _clipboardBatch = 0;
var _imeSequence = 0;

Future<List<XFile>> readClipboardAttachments({
  ValueChanged<String>? onWarning,
}) async {
  if (!kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS)) {
    try {
      final response = await _clipboardChannel.invokeMethod<dynamic>(
        'readFiles',
      );
      // iOS and complete Android reads retain the list response. Android partial
      // success carries both readable files and explicit-source read warnings.
      final items = response is Map
          ? response['files'] as List?
          : response as List?;
      if (response is Map) {
        final warnings = (response['warnings'] as List?)?.cast<String>();
        if (warnings != null && warnings.isNotEmpty) {
          onWarning?.call('部分附件未能粘贴：${warnings.join('；')}');
        }
      }
      if (items != null && items.isNotEmpty) {
        final files = <XFile>[];
        final batch = _clipboardBatch++;
        for (final (index, item) in items.indexed) {
          final values = Map<String, dynamic>.from(item as Map);
          final bytes = values['bytes'] as Uint8List;
          final suggestedName = values['name'] as String;
          final nativeMime = (values['mime'] as String?)?.trim();
          final mime = resolveAttachmentMime(
            suggestedName,
            nativeMime == null ||
                    nativeMime.isEmpty ||
                    nativeMime.toLowerCase() == 'application/octet-stream'
                ? lookupMimeType('', headerBytes: bytes) ??
                      detectImageMime(bytes)
                : nativeMime,
          );
          final extension = mime == null ? null : extensionFromMime(mime);
          final name = !suggestedName.contains('.') && extension != null
              ? '$suggestedName.$extension'
              : suggestedName;
          if (bytes.length > attachmentMaxBufferedBytes) {
            throw StateError('文件超过 64MB 限制');
          }
          files.add(
            XFile.fromData(
              bytes,
              name: name,
              path: 'clipboard_${batch}_${index}_$name',
              mimeType: mime,
            ),
          );
        }
        return files;
      }
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        return const [];
      }
    } on MissingPluginException {
      final image = await _readClipboardImage();
      return image == null ? const [] : [image];
    }
  } else if (!kIsWeb) {
    final paths = await Pasteboard.files();
    if (paths.isNotEmpty) {
      final files = <XFile>[];
      final seen = <String>{};
      for (final value in paths) {
        final uri = Uri.tryParse(value);
        final path = uri?.scheme == 'file' ? uri!.toFilePath() : value;
        if (!seen.add(path)) continue;
        final source = File(path);
        if (await FileSystemEntity.type(path) ==
            FileSystemEntityType.directory) {
          throw StateError('暂不支持发送文件夹，请选择文件');
        }
        if (await source.length() > attachmentMaxBufferedBytes) {
          throw StateError('文件超过 64MB 限制');
        }
        final header = await source.open();
        final Uint8List bytes;
        try {
          bytes = await header.read(defaultMagicNumbersMaxLength);
        } finally {
          await header.close();
        }
        files.add(
          XFile(path, mimeType: lookupMimeType(path, headerBytes: bytes)),
        );
      }
      return files;
    }
  }
  final image = await _readClipboardImage();
  return image == null ? const [] : [image];
}

/// Converts image content the on-screen keyboard inserted into an attachment.
///
/// The engine forwards the full bytes plus a content URI; non-image content is
/// rejected so the composer never stages something it cannot send.
List<XFile> insertedContentFiles(KeyboardInsertedContent content) {
  final nativeMime = content.mimeType.trim();
  final bytes = content.data;
  final declared =
      nativeMime.isEmpty ||
          nativeMime.toLowerCase() == 'application/octet-stream'
      ? (bytes == null
            ? null
            : lookupMimeType('', headerBytes: bytes) ?? detectImageMime(bytes))
      : nativeMime;
  final mime = resolveAttachmentMime(content.uri, declared);
  if (classifyAttachmentMime(mime) != AttachmentMediaKind.image ||
      mime == null ||
      bytes == null ||
      bytes.isEmpty) {
    return const [];
  }
  if (bytes.length > attachmentMaxBufferedBytes) {
    throw StateError('图片超过 64MB 限制');
  }
  // A counter, not a timestamp: two images inserted in the same millisecond
  // used to share a cache key in [AttachmentMediaDraft].
  final name = 'ime_${_imeSequence++}.${attachmentImageExtension(mime)}';
  return [XFile.fromData(bytes, name: name, path: name, mimeType: mime)];
}

Future<XFile?> _readClipboardImage() async {
  final Uint8List? bytes;
  try {
    bytes = await Pasteboard.image;
  } on MissingPluginException {
    return null;
  }
  if (bytes == null || bytes.isEmpty) return null;
  if (bytes.length > attachmentMaxBufferedBytes) {
    throw StateError('图片超过 64MB 限制');
  }
  final mime = detectImageMime(bytes);
  if (mime == null) throw StateError('无法识别剪贴板图片格式');
  final filename =
      'clipboard_${DateTime.now().millisecondsSinceEpoch}.${attachmentImageExtension(mime)}';
  return XFile.fromData(bytes, path: filename, name: filename, mimeType: mime);
}
