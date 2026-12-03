import 'dart:io' as io;
import 'dart:ui' as ui;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:matter/features/storage/image_thumbnail_cache.dart';
import 'package:matter/features/diagnostics/media_diagnostics.dart';

class _Cache implements BaseCacheManager {
  final fs = MemoryFileSystem();
  final files = <String, FileInfo>{};
  int writes = 0;
  int active = 0;
  int maxActive = 0;
  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => files[key];
  @override
  Future<File> putFile(
    String url,
    Uint8List bytes, {
    String? key,
    String? eTag,
    Duration maxAge = const Duration(days: 30),
    String fileExtension = 'file',
  }) async {
    active++;
    if (active > maxActive) maxActive = active;
    await Future<void>.delayed(Duration.zero);
    final file = fs.file('/thumb-${writes++}.$fileExtension')
      ..writeAsBytesSync(bytes);
    files[key!] = FileInfo(
      file,
      FileSource.Cache,
      DateTime.now().add(maxAge),
      url,
    );
    active--;
    return file;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Cache cache;
  late FileInfo original;
  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    cache = _Cache();
    final file = cache.fs.file('/original.png')
      ..writeAsBytesSync(img.encodePng(img.Image(width: 800, height: 400)));
    original = FileInfo(
      file,
      FileSource.Cache,
      DateTime.now().add(const Duration(days: 1)),
      'https://example.org/sticker',
    );
  });
  test(
    'local thumbnail has requested size and preserves aspect ratio',
    () async {
      final file = await ImageThumbnailCache().resize(
        cache,
        original,
        key: 'one',
        width: 128,
        height: 128,
      );
      final decoded = img.decodeImage(await file.file.readAsBytes())!;
      expect((decoded.width, decoded.height), (128, 64));
      expect(cache.writes, 1);
    },
  );
  test(
    'expired original is not repeatedly converted before its refresh',
    () async {
      final expired = FileInfo(
        original.file,
        FileSource.Cache,
        DateTime.now().subtract(const Duration(minutes: 1)),
        original.originalUrl,
      );
      final loader = ImageThumbnailCache();
      final results = <FileInfo>[];
      for (var i = 0; i < 2; i++) {
        results.add(
          await loader.resize(cache, expired, key: 'expired', width: 128),
        );
      }
      expect(
        cache.writes,
        0,
        reason:
            'stale bytes must not repeatedly create already-expired previews',
      );
      expect(results, everyElement(same(expired)));
      expect(await loader.cached(cache, 'expired', 128, null), isNull);
      final refreshed = FileInfo(
        original.file,
        FileSource.Online,
        DateTime.now().add(const Duration(days: 1)),
        original.originalUrl,
      );
      final small = await loader.resize(
        cache,
        refreshed,
        key: 'expired',
        width: 128,
      );
      expect(small, isNot(same(refreshed)));
      expect(cache.writes, 1);
      final reopened = await ImageThumbnailCache().cached(
        cache,
        'expired',
        128,
        null,
      );
      expect(reopened?.file.path, small.file.path);
      expect(cache.writes, 1);
    },
  );

  for (final reason in ['animated', 'already_small', 'decode_failed']) {
    test(
      'Android original retention reports $reason without exposing paths',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const channel = MethodChannel('moe.aks.matter/image_thumbnail');
        final binding =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        binding.setMockMethodCallHandler(
          channel,
          (_) async => {'reason': reason},
        );
        addTearDown(() => binding.setMockMethodCallHandler(channel, null));
        final messages = <String>[];
        final print = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) messages.add(message);
        };
        addTearDown(() => debugPrint = print);
        final result = await ImageThumbnailCache().resize(
          cache,
          original,
          key: 'reason-$reason',
          width: 128,
        );
        expect(result, same(original));
        expect(
          messages.any((m) => m.contains('stage=retain_$reason')),
          mediaTraceEnabled,
        );
        if (!mediaTraceEnabled) expect(messages, isEmpty);
        expect(messages.join(), isNot(contains(original.file.path)));
        expect(cache.writes, 0);
      },
    );
  }

  test('cold thumbnail generation never uses the Flutter raster codec', () {
    final source = io.File('lib/features/storage/image_thumbnail_cache.dart')
        .readAsStringSync();
    expect(
      source,
      isNot(contains("import 'dart:ui'")),
      reason: 'cold-cache conversion must not compete with rendering on the engine codec path',
    );
    expect(source, contains('compute('));
  });

  test(
    'Android cold thumbnail sends only a file path to the native worker',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('moe.aks.matter/image_thumbnail');
      final calls = <MethodCall>[];
      final binding =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      binding.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return {
          'reason': 'generated',
          'bytes': Uint8List.fromList(
            img.encodePng(img.Image(width: 128, height: 64)),
          ),
        };
      });
      addTearDown(() => binding.setMockMethodCallHandler(channel, null));
      final result = await ImageThumbnailCache().resize(
        cache,
        original,
        key: 'native',
        width: 128,
      );
      expect(calls, hasLength(1));
      expect(calls.single.method, 'resize');
      expect(calls.single.arguments, {
        'path': original.file.path,
        'width': 128,
        'height': null,
      });
      final decoded = img.decodePng(await result.file.readAsBytes())!;
      expect((decoded.width, decoded.height), (128, 64));
      expect(cache.writes, 1);
    },
  );

  test('Android animated or unsupported file uses original without software fallback', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const channel = MethodChannel('moe.aks.matter/image_thumbnail');
    final binding =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    binding.setMockMethodCallHandler(channel, (_) async => null);
    addTearDown(() => binding.setMockMethodCallHandler(channel, null));
    final result = await ImageThumbnailCache().resize(
      cache,
      original,
      key: 'native-animation',
      width: 128,
    );
    expect(result, same(original));
    expect(cache.writes, 0);
  });

  test(
    'non-positive dimensions use the same preview as absent dimensions',
    () async {
      final result = await ImageThumbnailCache().resize(
        cache,
        original,
        key: 'mxc://test/sticker',
        width: 0,
        height: 20,
      );
      final decoded = img.decodeImage(await result.file.readAsBytes())!;
      expect(decoded.width, 40);
      expect(decoded.height, 20);
      expect(
        imageThumbnailCacheKey('x', 0, -1),
        imageThumbnailCacheKey('x', null, null),
      );
    },
  );

  test(
    'transient native conversion failure is retried for the same original',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('moe.aks.matter/image_thumbnail');
      var calls = 0;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async {
            calls++;
            return calls == 1
                ? {'bytes': null, 'reason': 'decode_failed'}
                : {
                    'bytes': img.encodePng(img.Image(width: 4, height: 4)),
                    'reason': 'generated',
                  };
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );
      final loader = ImageThumbnailCache();
      expect(
        await loader.resize(cache, original, key: 'retry', width: 4),
        same(original),
      );
      final recovered = await loader.resize(
        cache,
        original,
        key: 'retry',
        width: 4,
      );
      expect(calls, 2);
      expect(img.decodeImage(await recovered.file.readAsBytes())!.width, 4);
    },
  );

  test('transparent pixels survive local thumbnail generation', () async {
    final pixels = img.Image(width: 200, height: 100, numChannels: 4);
    img.fillRect(
      pixels,
      x1: 100,
      y1: 0,
      x2: 199,
      y2: 99,
      color: img.ColorRgba8(255, 0, 0, 255),
    );
    final file = cache.fs.file('/alpha.png')
      ..writeAsBytesSync(img.encodePng(pixels));
    final alpha = FileInfo(
      file,
      FileSource.Cache,
      original.validTill,
      original.originalUrl,
    );
    final result = await ImageThumbnailCache().resize(
      cache,
      alpha,
      key: 'alpha',
      width: 40,
    );
    final decoded = img.decodePng(await result.file.readAsBytes())!;
    expect((decoded.width, decoded.height), (40, 20));
    expect(decoded.getPixel(0, 10).a, 0);
    expect(decoded.getPixel(39, 10).a, 255);
    expect(decoded.getPixel(39, 10).r, 255);
  });

  test('EXIF rotated image uses the displayed aspect ratio', () async {
    final pixels = img.Image(width: 80, height: 40);
    pixels.exif.imageIfd.orientation = 6;
    final file = cache.fs.file('/rotated.jpg')
      ..writeAsBytesSync(img.encodeJpg(pixels));
    final rotated = FileInfo(
      file,
      FileSource.Cache,
      original.validTill,
      original.originalUrl,
    );
    final result = await ImageThumbnailCache().resize(
      cache,
      rotated,
      key: 'rotate',
      width: 20,
    );
    final decoded = img.decodePng(await result.file.readAsBytes())!;
    expect((decoded.width, decoded.height), (20, 40));
  });

  test('new loader reuses disk thumbnail after original was deleted', () async {
    final first = await ImageThumbnailCache().resize(
      cache,
      original,
      key: 'one',
      width: 128,
    );
    await original.file.delete();
    final loader = ImageThumbnailCache();
    final cached = await loader.cached(cache, 'one', 128, null);
    expect(cached!.file.path, first.file.path);
    final again = await loader.resize(cache, original, key: 'one', width: 128);
    expect(again.file.path, first.file.path);
    expect(cache.writes, 1);
  });
  test('duplicate requests share generation and distinct conversions are serialized', () async {
    final loader = ImageThumbnailCache();
    final a = loader.resize(cache, original, key: 'one', width: 128);
    final b = loader.resize(cache, original, key: 'one', width: 128);
    final c = loader.resize(cache, original, key: 'two', width: 64);
    expect(identical(a, b), isTrue);
    await Future.wait([a, b, c]);
    expect(cache.writes, 2);
    expect(cache.maxActive, 1);
  });
  test('animated GIF is not flattened', () async {
    final animation = img.Image(width: 20, height: 20);
    animation.addFrame(img.Image(width: 20, height: 20));
    final file = cache.fs.file('/animated.gif')
      ..writeAsBytesSync(img.encodeGif(animation));
    final gif = FileInfo(
      file,
      FileSource.Cache,
      original.validTill,
      original.originalUrl,
    );
    final result = await ImageThumbnailCache().resize(
      cache,
      gif,
      key: 'gif',
      width: 8,
    );
    final codec = await ui.instantiateImageCodec(
      await result.file.readAsBytes(),
    );
    expect(codec.frameCount, 2);
    codec.dispose();
    expect(cache.writes, 0);
  });
  test('animated PNG is kept intact instead of cached as a still', () async {
    final animation = img.Image(width: 20, height: 20, numChannels: 4);
    animation.addFrame(img.Image(width: 20, height: 20, numChannels: 4));
    final file = cache.fs.file('/animated.png')
      ..writeAsBytesSync(img.encodePng(animation));
    final originalAnimation = FileInfo(
      file,
      FileSource.Cache,
      original.validTill,
      original.originalUrl,
    );
    final result = await ImageThumbnailCache().resize(
      cache,
      originalAnimation,
      key: 'apng',
      width: 8,
    );
    expect(result, same(originalAnimation));
    expect(cache.writes, 0);
  });

  test('conversion failure does not block next queued image', () async {
    final bad = cache.fs.file('/bad')..writeAsStringSync('invalid');
    final loader = ImageThumbnailCache();
    final invalid = FileInfo(
      bad,
      FileSource.Cache,
      original.validTill,
      original.originalUrl,
    );
    expect(
      await loader.resize(cache, invalid, key: 'bad', width: 128),
      same(invalid),
    );
    final good = await loader.resize(cache, original, key: 'good', width: 128);
    expect(good.file.path, isNot(original.file.path));
    expect(cache.writes, 1);
  });
}
