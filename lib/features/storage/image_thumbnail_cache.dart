import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:image/image.dart' as img;

import '../diagnostics/media_diagnostics.dart';

String imageThumbnailCacheKey(String key, int? width, int? height) =>
    'preview_v1_${width != null && width > 0 ? width : 0}x${height != null && height > 0 ? height : 0}_$key';

/// Disk thumbnails are generated once, with one conversion active at a time.
/// Downloads stay concurrent; only codec/PNG work joins this queue.
class ImageThumbnailCache {
  Future<void> _tail = Future<void>.value();

  Future<FileInfo> _schedule(Future<FileInfo> Function() convert) {
    final result = _tail.then((_) => convert());
    // A failed conversion must not block subsequent images.
    _tail = result.then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {},
    );
    return result;
  }

  final _pending = <String, Future<FileInfo>>{};
  final _unchanged = <String, FileInfo>{};

  Future<FileInfo?> cached(
    BaseCacheManager cache,
    String key,
    int? width,
    int? height,
  ) async {
    final file = await cache.getFileFromCache(
      imageThumbnailCacheKey(key, width, height),
    );
    return file != null && file.validTill.isAfter(DateTime.now()) ? file : null;
  }

  Future<FileInfo> resize(
    BaseCacheManager cache,
    FileInfo original, {
    required String key,
    int? width,
    int? height,
  }) {
    width = width != null && width > 0 ? width : null;
    height = height != null && height > 0 ? height : null;
    final resizedKey = imageThumbnailCacheKey(key, width, height);
    return _pending.putIfAbsent(
      resizedKey,
      () =>
          _schedule(() async {
            final cached = await cache.getFileFromCache(resizedKey);
            if (cached != null && cached.validTill.isAfter(DateTime.now())) {
              return cached;
            }
            final unchanged = _unchanged[resizedKey];
            if (unchanged?.file.path == original.file.path &&
                unchanged?.validTill == original.validTill) {
              return original;
            }
            final result = await _resize(
              cache,
              original,
              resizedKey,
              width,
              height,
            );
            return result;
          }).whenComplete(() {
            _pending.remove(resizedKey);
          }),
    );
  }

  Future<FileInfo> _resize(
    BaseCacheManager cache,
    FileInfo original,
    String key,
    int? width,
    int? height,
  ) async {
    // A stale original may be yielded before the cache refresh finishes.
    // Do not convert it into a thumbnail that is already expired at birth.
    if (!original.validTill.isAfter(DateTime.now())) {
      logMediaCacheTrace(
        url: original.originalUrl,
        stage: 'retain_expired_cache',
        elapsedMs: 0,
        width: width,
        height: height,
      );
      return original;
    }
    try {
      // Android decodes at the target size on a native worker. Sending only a
      // path avoids a full-size Dart decode and copying the original bytes.
      final watch = mediaTraceEnabled ? (Stopwatch()..start()) : null;
      final Uint8List? png;
      var reason = 'unchanged';
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        logMediaCacheTrace(
          url: original.originalUrl,
          stage: 'native_resize_start',
          width: width,
          height: height,
        );
        final result =
            await const MethodChannel('moe.aks.matter/image_thumbnail')
                .invokeMapMethod<String, dynamic>('resize', {
                  'path': original.file.path,
                  'width': width,
                  'height': height,
                });
        logMediaCacheTrace(
          url: original.originalUrl,
          stage: 'native_resize_done',
          elapsedMs: watch?.elapsedMilliseconds,
          width: width,
          height: height,
        );
        png = result?['bytes'] as Uint8List?;
        final reported = result?['reason'];
        if (const {
          'animated',
          'already_small',
          'decode_failed',
        }.contains(reported)) {
          reason = reported as String;
        }
      } else {
        final result = await compute(_thumbnailBytes, (
          await original.file.readAsBytes(),
          width,
          height,
        ), debugLabel: 'sticker_thumbnail');
        png = result.bytes;
        reason = result.reason;
      }
      if (png == null) {
        if (reason == 'animated' || reason == 'already_small') {
          if (_unchanged.length >= 512) _unchanged.clear();
          _unchanged[key] = original;
        }
        logMediaCacheTrace(
          url: original.originalUrl,
          stage: 'retain_$reason',
          elapsedMs: watch?.elapsedMilliseconds,
          width: width,
          height: height,
        );
        return original;
      }
      final maxAge = original.validTill.difference(DateTime.now());
      if (maxAge <= Duration.zero) return original;
      final file = await cache.putFile(
        original.originalUrl,
        png,
        key: key,
        maxAge: maxAge,
        fileExtension: 'png',
      );
      return FileInfo(
        file,
        FileSource.Cache,
        original.validTill,
        original.originalUrl,
      );
    } catch (_) {
      logMediaCacheTrace(
        url: original.originalUrl,
        stage: 'retain_conversion_failed',
        elapsedMs: 0,
        width: width,
        height: height,
      );
      // Invalid/unsupported images still use the normal image error path.
      return original;
    }
  }
}

/// Runs in a worker isolate on mobile/desktop. Only encoded bytes cross back.
({Uint8List? bytes, String reason}) _thumbnailBytes(
  (Uint8List, int?, int?) request,
) {
  final (bytes, width, height) = request;
  final decoder = img.findDecoderForData(bytes);
  final info = decoder?.startDecode(bytes);
  // Inspect the frame count before decoding pixels: never flatten animation.
  if (info == null) return (bytes: null, reason: 'decode_failed');
  if (info.numFrames > 1) return (bytes: null, reason: 'animated');
  var image = decoder!.decodeFrame(0);
  if (image == null) return (bytes: null, reason: 'decode_failed');
  if (image.exif.imageIfd.hasOrientation &&
      image.exif.imageIfd.orientation != 1) {
    image = img.bakeOrientation(image);
  }
  final scale = [
    1.0,
    if (width != null) width / image.width,
    if (height != null) height / image.height,
  ].reduce((a, b) => a < b ? a : b);
  if (scale >= 1) return (bytes: null, reason: 'already_small');
  final resized = img.copyResize(
    image,
    width: (image.width * scale).round().clamp(1, image.width),
    height: (image.height * scale).round().clamp(1, image.height),
    interpolation: img.Interpolation.average,
  );
  return (bytes: img.encodePng(resized, level: 1), reason: 'generated');
}
