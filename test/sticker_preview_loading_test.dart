import 'dart:async';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/sticker_catalog.dart';
import 'package:matter/pages/chat/sticker_preview.dart';
import 'package:matter/providers/authenticated_media_cache.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/widgets/app_avatar.dart';
import 'package:matter/widgets/image_pacing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

const original =
    'https://example.org/_matrix/client/v1/media/download/example.org/cat';
const thumbnail =
    'https://example.org/_matrix/client/v1/media/thumbnail/example.org/cat?width=128&height=128&method=scale';
const mxc = 'mxc://example.org/cat';
StickerItem sticker(String mime) => StickerItem(
  id: 'cat',
  label: 'cat',
  body: 'cat',
  imageUrl: mxc,
  mimeType: mime,
);

class _CountingPaintBudget extends ImagePaintBudget {
  _CountingPaintBudget() : super(maxPerFrame: 2);

  int requests = 0;

  @override
  void request({
    required bool Function() isValid,
    required bool Function() isVisible,
    required VoidCallback onGrant,
  }) {
    requests++;
    super.request(isValid: isValid, isVisible: isVisible, onGrant: onGrant);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  void useAndroid() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
  }

  Future<void> mount(
    WidgetTester tester, {
    String mime = 'image/jpeg',
    int? size = 128,
  }) async {
    useAndroid();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          mxcUrlCacheProvider.overrideWith(
            () => MutableState({
              'anonymous::$mxc': original,
              'anonymous::$mxc|128x128': thumbnail,
            }),
          ),
        ],
        child: MaterialApp(
          theme: neuTestTheme(),
          home: RemoteStickerPreview(
            sticker: sticker(mime),
            cacheDimension: size,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets(
    'static grid preview uses size-specific thumbnail without overwriting original cache',
    (tester) async {
      await mount(tester);
      final image = tester.widget<AuthenticatedImageMessage>(
        find.byType(AuthenticatedImageMessage),
      );
      expect(image.imageUrl, thumbnail);
      image.onLoaded?.call();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(RemoteStickerPreview)),
      );
      expect(container.read(mxcUrlCacheProvider)['anonymous::$mxc'], original);
      expect(
        container.read(mxcUrlCacheProvider)['anonymous::$mxc|128x128'],
        thumbnail,
      );
    },
  );

  testWidgets('thumbnail error falls back to original and never loops', (
    tester,
  ) async {
    await mount(tester);
    tester
        .widget<AuthenticatedImageMessage>(
          find.byType(AuthenticatedImageMessage),
        )
        .onError!();
    await tester.pump();
    final image = tester.widget<AuthenticatedImageMessage>(
      find.byType(AuthenticatedImageMessage),
    );
    expect(image.imageUrl, original);
    expect(image.onError, isNull);
  });

  testWidgets('old thumbnail callbacks cannot replace full preview', (
    tester,
  ) async {
    await mount(tester);
    final previous = tester.widget<AuthenticatedImageMessage>(
      find.byType(AuthenticatedImageMessage),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RemoteStickerPreview)),
    );
    await mount(tester, size: null);
    previous.onError!();
    previous.onLoaded!();
    await tester.pump();
    expect(
      tester
          .widget<AuthenticatedImageMessage>(
            find.byType(AuthenticatedImageMessage),
          )
          .imageUrl,
      original,
    );
    expect(container.read(mxcUrlCacheProvider)['anonymous::$mxc'], original);
  });

  testWidgets('changing grid dimensions uses the matching cached thumbnail', (
    tester,
  ) async {
    await mount(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(RemoteStickerPreview)),
    );
    const larger =
        'https://example.org/_matrix/client/v1/media/thumbnail/example.org/cat?width=256&height=256&method=scale';
    container.read(mxcUrlCacheProvider.notifier).value = {
      ...container.read(mxcUrlCacheProvider),
      'anonymous::$mxc|256x256': larger,
    };
    await mount(tester, size: 256);
    expect(
      tester
          .widget<AuthenticatedImageMessage>(
            find.byType(AuthenticatedImageMessage),
          )
          .imageUrl,
      larger,
    );
  });

  for (final mime in ['image/gif', 'image/webp', 'image/apng', 'image/png']) {
    testWidgets('$mime keeps original to preserve possible animation', (
      tester,
    ) async {
      await mount(tester, mime: mime);
      expect(
        tester
            .widget<AuthenticatedImageMessage>(
              find.byType(AuthenticatedImageMessage),
            )
            .imageUrl,
        original,
      );
    });
  }
  testWidgets('full preview retains original resolution', (tester) async {
    await mount(tester, size: null);
    expect(
      tester
          .widget<AuthenticatedImageMessage>(
            find.byType(AuthenticatedImageMessage),
          )
          .imageUrl,
      original,
    );
  });

  for (final warm in [true, false]) {
    testWidgets(
      'memory hit bypasses paint queue, new load retains it (warm=$warm)',
      (tester) async {
        final budget = _CountingPaintBudget();
        final limiter = ImageDecodeLimiter();
        addTearDown(budget.dispose);
        final image = (await tester.runAsync(() async {
          final recorder = ui.PictureRecorder();
          ui.Canvas(recorder)
              .drawColor(const Color(0xffff0000), ui.BlendMode.src);
          final picture = recorder.endRecording();
          try {
            return await picture.toImage(32, 32);
          } finally {
            picture.dispose();
          }
        }))!;
        final pending = <Completer<ImageInfo>>[];
        final cache = PaintingBinding.instance.imageCache;
        addTearDown(() {
          cache.clear();
          cache.clearLiveImages();
          image.dispose();
        });
        for (var i = 0; i < 4; i++) {
          final provider = PacedImageProvider(
            ResizeImage.resizeIfNeeded(
              32,
              null,
              CachedNetworkImageProvider(
                '$original/memory-$i',
                cacheKey: authenticatedMediaCacheKey(
                  url: '$original/memory-$i',
                  userId: null,
                  homeserver: null,
                ),
                maxWidth: 32,
              ),
            ),
            limiter,
          );
          final key = await provider.obtainKey(ImageConfiguration.empty);
          final completer = Completer<ImageInfo>();
          pending.add(completer);
          cache.putIfAbsent(
            key,
            () => OneFrameImageStreamCompleter(
              warm
                  ? SynchronousFuture(ImageInfo(image: image.clone()))
                  : completer.future,
            ),
          );
        }
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: neuTestTheme(),
              home: Column(
                children: [
                  for (var i = 0; i < 4; i++)
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: AuthenticatedImageMessage(
                        imageUrl: '$original/memory-$i',
                        cacheWidth: 32,
                        paintBudget: budget,
                        decodeLimiter: limiter,
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
        if (warm) {
          expect(budget.requests, 0);
        } else {
          for (final completer in pending) {
            completer.complete(ImageInfo(image: image.clone()));
          }
          await tester.pump();
          expect(budget.requests, 4);
          expect(
            tester
                .widgetList<RawImage>(find.byType(RawImage))
                .where((w) => w.image != null)
                .length,
            lessThanOrEqualTo(2),
          );
          await tester.pump();
          await tester.pump();
        }
        // Verify the actual painted child, not just a cache hit or load callback.
        expect(
          tester
              .widgetList<RawImage>(find.byType(RawImage))
              .where((w) => w.image != null),
          hasLength(4),
        );
        await tester.pumpWidget(const SizedBox());
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('paint budget does not delay image creation', (tester) async {
    final budget = ImagePaintBudget(maxPerFrame: 2);
    addTearDown(budget.dispose);
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: neuTestTheme(),
          home: Column(
            children: [
              for (var i = 0; i < 8; i++)
                SizedBox(
                  width: 40,
                  height: 40,
                  child: AuthenticatedImageMessage(
                    imageUrl: '$original/$i',
                    cacheWidth: 32,
                    paintBudget: budget,
                    decodeLimiter: ImageDecodeLimiter(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
    expect(find.byType(Image), findsNWidgets(8));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(microseconds: 8333));
    expect(tester.takeException(), isNull);
  });

  testWidgets('image replacement does not retain stale source', (tester) async {
    final budget = ImagePaintBudget(maxPerFrame: 1);
    final limiter = ImageDecodeLimiter();
    addTearDown(budget.dispose);
    Widget host(String url) => ProviderScope(
      child: MaterialApp(
        theme: neuTestTheme(),
        home: SizedBox(
          width: 40,
          height: 40,
          child: AuthenticatedImageMessage(
            imageUrl: url,
            cacheWidth: 32,
            paintBudget: budget,
            decodeLimiter: limiter,
          ),
        ),
      ),
    );
    await tester.pumpWidget(host('$original/old'));
    expect(find.byType(Image), findsOneWidget);
    await tester.pumpWidget(host('$original/new'));
    await tester.pump(const Duration(microseconds: 8333));
    expect(find.byType(Image), findsOneWidget);
    final provider = tester.widget<Image>(find.byType(Image)).image;
    expect(provider.toString(), isNot(contains('/old')));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'paced previews request persistent thumbnails and retain decode dimensions',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: neuTestTheme(),
            home: AuthenticatedImageMessage(
              imageUrl: original,
              cacheWidth: 128,
              decodeLimiter: ImageDecodeLimiter(),
            ),
          ),
        ),
      );
      final image = tester.widget<Image>(find.byType(Image).first);
      final paced = image.image as PacedImageProvider;
      final resized = paced.inner as ResizeImage;
      final network = resized.imageProvider as CachedNetworkImageProvider;
      expect(resized.width, 128);
      expect(
        network.maxWidth,
        128,
        reason:
            'local thumbnails are persisted by the serialized managed cache',
      );
      expect(network.maxHeight, isNull);
    },
  );
}
