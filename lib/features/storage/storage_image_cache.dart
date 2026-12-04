import 'package:flutter/foundation.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';

import '../cache/image_cache_file_system.dart';
import '../diagnostics/media_diagnostics.dart';
import 'storage_models.dart';
import 'image_thumbnail_cache.dart';
import 'storage_registry.dart';

final managedDefaultImageCache = StorageImageCacheManager(
  Config(
    'libCachedImageData',
    fileSystem: imageCacheFileSystem('libCachedImageData'),
  ),
);

class StorageImageCacheManager extends CacheManager with ImageCacheManager {
  StorageImageCacheManager(Config config)
    : super(
        Config(
          config.cacheKey,
          stalePeriod: config.stalePeriod,
          maxNrOfCacheObjects: config.maxNrOfCacheObjects,
          repo: config.repo,
          fileSystem: config.fileSystem,
          fileService: mediaTraceEnabled
              ? _TraceImageFileService(config.fileService)
              : config.fileService,
        ),
      );

  final _thumbnails = ImageThumbnailCache();

  Stream<FileResponse> _track(
    String url,
    Stream<FileResponse> Function() source,
  ) async* {
    if (kIsWeb) {
      yield* source();
      return;
    }
    final handle = await config.fileSystem.createFile('.storage-lease');
    final release = storageRegistry.pin(handle.parent.path);
    try {
      await for (final response in source()) {
        if (response is FileInfo) {
          try {
            await storageRegistry.recordSource(
              url,
              response.file.path,
              StorageKind.image,
            );
          } catch (error) {
            debugPrint('Image storage index update failed: $error');
          }
        }
        yield response;
      }
    } finally {
      release();
    }
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => _track(
    url,
    () => super.getFileStream(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
    ),
  );

  @override
  Stream<FileResponse> getImageFile(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
    int? maxHeight,
    int? maxWidth,
  }) => _track(url, () async* {
    final trace = mediaTraceEnabled ? (Stopwatch()..start()) : null;
    if (maxWidth != null || maxHeight != null) {
      final cached = await _thumbnails.cached(
        this,
        key ?? url,
        maxWidth,
        maxHeight,
      );
      if (cached != null) {
        logMediaCacheTrace(
          url: url,
          stage: 'preview_cache_hit',
          elapsedMs: trace?.elapsedMilliseconds,
          width: maxWidth,
          height: maxHeight,
        );
        yield cached;
        return;
      }
    }
    FileInfo? expiredOriginal;
    await for (final response in super.getFileStream(
      url,
      key: key,
      headers: headers,
      withProgress: withProgress,
    )) {
      if (response is FileInfo) {
        logMediaCacheTrace(
          url: url,
          stage: response.source == FileSource.Cache
              ? 'original_cache_hit'
              : 'network_file_ready',
          elapsedMs: trace?.elapsedMilliseconds,
          width: maxWidth,
          height: maxHeight,
        );
      }
      if (response is FileInfo && (maxWidth != null || maxHeight != null)) {
        // Refresh replaces and deletes the expired source file. Do not give
        // its path to a decoder that may open it after that replacement.
        // If refreshing fails, the old file is still available below.
        if (!response.validTill.isAfter(DateTime.now())) {
          expiredOriginal = response;
          logMediaCacheTrace(
            url: url,
            stage: 'defer_expired_cache',
            width: maxWidth,
            height: maxHeight,
          );
          continue;
        }
        expiredOriginal = null;
        if (!kIsWeb) {
          try {
            await storageRegistry.recordSource(
              url,
              response.file.path,
              StorageKind.image,
            );
          } catch (error) {
            debugPrint('Image storage index update failed: $error');
          }
        }
        final resizeClock = mediaTraceEnabled ? (Stopwatch()..start()) : null;
        final resized = await _thumbnails.resize(
          this,
          response,
          key: key ?? url,
          width: maxWidth,
          height: maxHeight,
        );
        logMediaCacheTrace(
          url: url,
          stage: identical(resized, response)
              ? 'original_retained'
              : 'preview_ready',
          elapsedMs: resizeClock?.elapsedMilliseconds,
          width: maxWidth,
          height: maxHeight,
        );
        yield resized;
      } else {
        yield response;
      }
    }
    if (expiredOriginal != null && await expiredOriginal.file.exists()) {
      yield expiredOriginal;
    }
  });
}

class _TraceImageFileService extends FileService {
  _TraceImageFileService(this.inner) {
    concurrentFetches = inner.concurrentFetches;
  }
  final FileService inner;

  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    final timer = Stopwatch()..start();
    logMediaCacheTrace(url: url, stage: 'http_start');
    try {
      final response = await inner.get(url, headers: headers);
      logMediaCacheTrace(
        url: url,
        stage: 'http_headers',
        elapsedMs: timer.elapsedMilliseconds,
        status: response.statusCode,
        bytes: response.contentLength,
      );
      return response;
    } catch (_) {
      logMediaCacheTrace(
        url: url,
        stage: 'http_error',
        elapsedMs: timer.elapsedMilliseconds,
      );
      rethrow;
    }
  }
}
