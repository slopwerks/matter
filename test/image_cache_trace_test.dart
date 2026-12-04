import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:matter/features/storage/storage_image_cache.dart';
import 'package:matter/features/cache/media_decode_recovery.dart';
import 'package:matter/features/storage/storage_registry.dart';
import 'package:matter/features/diagnostics/media_diagnostics.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/temp_path_provider.dart';

class _CountingCache extends StorageImageCacheManager {
  _CountingCache(super.config);
  int lookups = 0;
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) {
    lookups++;
    return super.getFileFromCache(key, ignoreMemCache: ignoreMemCache);
  }
}

class _Service extends FileService {
  int requests = 0;
  bool fail = false;
  int statusCode = 200;
  @override
  Future<FileServiceResponse> get(
    String url, {
    Map<String, String>? headers,
  }) async {
    requests++;
    if (fail) throw const HttpException('offline');
    return _Response(statusCode);
  }
}

class _Response implements FileServiceResponse {
  _Response(this.statusCode);
  final bytes = img.encodePng(img.Image(width: 8, height: 8));
  @override
  Stream<List<int>> get content => Stream.value(bytes);
  @override
  int get contentLength => bytes.length;
  @override
  String? get eTag => null;
  @override
  String get fileExtension => 'png';
  @override
  final int statusCode;
  @override
  DateTime get validTill => DateTime.now().add(const Duration(days: 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _CountingCache cache;
  late _Service service;
  final messages = <String>[];
  const url = 'https://example.org/private-media?access_token=test-secret';

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('image-cache-trace-');
    installTempPathProvider(root);
    service = _Service();
    cache = _CountingCache(
      Config(
        'trace-test',
        repo: JsonCacheInfoRepository(path: '${root.path}/index.json'),
        fileService: service,
      ),
    );
    messages.clear();
    final previous = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) {
      if (message != null) messages.add(message);
    };
    addTearDown(() => debugPrint = previous);
  });
  tearDown(() async {
    await cache.dispose();
    await root.delete(recursive: true);
  });

  test('decode recovery evicts a corrupt local preview and displays regenerated pixels', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final preview = (await cache.getImageFile(url, maxWidth: 4).toList())
        .whereType<FileInfo>()
        .single;
    await preview.file.writeAsBytes([0, 1, 2, 3]);
    expect(img.decodeImage(await preview.file.readAsBytes()), isNull);
    await recoverMediaDecodeCache(
      manager: cache,
      url: url,
      cacheKey: null,
      width: 4,
      height: null,
    );
    final recovered = (await cache.getImageFile(url, maxWidth: 4).toList())
        .whereType<FileInfo>()
        .single;
    expect(img.decodeImage(await recovered.file.readAsBytes())?.width, 4);
  });

  test(
    'storage accounting records both the original and generated preview',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final preview = (await cache.getImageFile(url, maxWidth: 4).toList())
          .whereType<FileInfo>()
          .single;
      final original = (await cache.getFileFromCache(url))!;
      expect(preview.file.path, isNot(original.file.path));
      expect(storageRegistry.files.containsKey(preview.file.path), isTrue);
      expect(storageRegistry.files.containsKey(original.file.path), isTrue);
    },
  );

  test(
    'a 404 refresh never yields the old file scheduled for deletion',
    () async {
      await cache.putFile(
        url,
        img.encodePng(img.Image(width: 8, height: 8)),
        maxAge: const Duration(minutes: -1),
        fileExtension: 'png',
      );
      service.statusCode = 404;
      final files = <FileInfo>[];
      await expectLater(() async {
        await for (final response in cache.getImageFile(url, maxWidth: 4)) {
          if (response is FileInfo) files.add(response);
        }
      }, throwsA(isA<HttpExceptionWithStatus>()));
      expect(files, isEmpty);
    },
  );

  for (final offline in [false, true]) {
    test(
      'expired source is not exposed during replacement and survives offline (offline=$offline)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final png = img.encodePng(img.Image(width: 8, height: 8));
        await cache.putFile(
          url,
          png,
          maxAge: const Duration(minutes: -1),
          fileExtension: 'png',
        );
        service.fail = offline;
        final responses = <FileInfo>[];
        await for (final response in cache.getImageFile(url, maxWidth: 4)) {
          if (response is! FileInfo) continue;
          if (!offline && response.validTill.isBefore(DateTime.now())) {
            // The background refresh finishes before the decoder opens the
            // previously returned file, as can happen during a large fling.
            await cache.downloadFile(url);
          }
          expect(await response.file.readAsBytes(), isNotEmpty);
          responses.add(response);
        }
        expect(responses, hasLength(1));
        expect(responses.first.validTill.isBefore(DateTime.now()), offline);

        expect(
          messages.any((m) => m.contains('stage=defer_expired_cache')),
          mediaTraceEnabled,
        );
        expect(service.requests, 1);
        if (offline) {
          expect(await cache.getFileFromCache('preview_v1_4x0_$url'), isNull);
        } else {
          expect(
            img.decodePng(await responses.last.file.readAsBytes())!.width,
            4,
          );
          expect(responses.last.validTill.isAfter(DateTime.now()), isTrue);
          messages.clear();
          final reopened = await cache.getImageFile(url, maxWidth: 4).toList();
          expect(reopened, hasLength(1));
          expect(service.requests, 1);
          expect(
            messages.any((m) => m.contains('stage=preview_cache_hit')),
            mediaTraceEnabled,
          );
        }
      },
    );
  }

  test(
    'HTTP tracing is opt-in and second read uses cache without HTTP',
    () async {
      await cache.getImageFile(url).toList();
      expect(service.requests, 1);
      expect(identical(cache.config.fileService, service), !mediaTraceEnabled);
      expect(
        messages.any((m) => m.contains('stage=http_start')),
        mediaTraceEnabled,
      );
      expect(
        messages.any(
          (m) => m.contains('stage=http_headers') && m.contains('status=200'),
        ),
        mediaTraceEnabled,
      );
      expect(
        messages.any((m) => m.contains('stage=network_file_ready')),
        mediaTraceEnabled,
      );
      messages.clear();
      await cache.getImageFile(url).toList();
      expect(service.requests, 1);
      expect(
        messages.any((m) => m.contains('stage=original_cache_hit')),
        mediaTraceEnabled,
      );
      expect(messages.any((m) => m.contains('stage=http_')), isFalse);
      expect(messages.join(), isNot(contains('private-media')));
      expect(messages.join(), isNot(contains('test-secret')));
    },
  );

  test(
    'persistent preview hit is distinct from an original file hit',
    () async {
      final png = img.encodePng(img.Image(width: 4, height: 4));
      await cache.putFile(
        url,
        png,
        key: 'preview_v1_4x0_$url',
        fileExtension: 'png',
      );
      final responses = await cache.getImageFile(url, maxWidth: 4).toList();
      expect(responses, hasLength(1));
      expect(service.requests, 0);
      if (!mediaTraceEnabled) expect(messages, isEmpty);
      expect(
        messages.any((m) => m.contains('stage=preview_cache_hit')),
        mediaTraceEnabled,
      );
      expect(
        messages.any((m) => m.contains('stage=original_cache_hit')),
        isFalse,
      );
      expect(messages.any((m) => m.contains('stage=http_')), isFalse);
    },
  );
}
