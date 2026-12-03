import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/video_message_bubble.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

class _CoverApi implements RustLibApi {
  final covers = <String>[];
  final png = Uint8List.fromList(
    img.encodePng(
      img.Image(width: 16, height: 9)..clear(img.ColorRgb8(255, 0, 0)),
    ),
  );

  @override
  Future<Uint8List> crateApiMatrixDownloadMediaSourceBytes({
    required String mediaSourceJson,
    int? maxSizeBytes,
  }) async {
    covers.add(mediaSourceJson);
    return png;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('cover bytes reach a decoded image without downloading video', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final api = _CoverApi();
    RustLib.initMock(api: api);
    addTearDown(RustLib.dispose);
    const events = MethodChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      events,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        null,
      ),
    );
    const channel = MethodChannel('dev.fluttercommunity.plus/connectivity');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => ['wifi'],
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    final cover = jsonEncode({
      'file': {'url': 'mxc://example.org/cover', 'key': {}},
    });
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          theme: neuTestTheme(),
          home: Scaffold(
            body: VideoMessageBubble(
              videoUrl: 'https://example.org/clip.mp4',
              thumbnailSourceJson: cover,
              filename: 'clip.mp4',
              isMe: false,
              heroTag: 'cover',
              metadata: const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(api.covers, [cover]);
    final imageWidget = tester.widget<Image>(find.byType(Image));
    await tester.runAsync(
      () =>
          precacheImage(imageWidget.image, tester.element(find.byType(Image))),
    );
    await tester.pump();
    final images = tester.widgetList<RawImage>(find.byType(RawImage));
    expect(images.any((image) => image.image != null), isTrue);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final material in [false, true]) {
    testWidgets(
      'video offers playback rather than download (material=$material)',
      (tester) async {
        await tester.pumpWidget(
          ProviderScope(
            child: MaterialApp(
              theme: neuTestTheme(material: material),
              home: Scaffold(
                body: VideoMessageBubble(
                  videoUrl: 'https://example.org/clip.mp4',
                  filename: 'clip.mp4',
                  videoWidth: 640,
                  videoHeight: 360,
                  durationMs: 125000,
                  isMe: false,
                  heroTag: 'video',
                  metadata: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.byIcon(Icons.download_rounded), findsNothing);
        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        expect(find.text('2:05'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
