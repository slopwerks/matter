import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_viewer.dart';
import 'package:matter/pages/chat/image_media.dart';
import 'package:matter/pages/chat/search_media_preview.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/features/storage/storage_download_policy.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:matter/src/rust/api/media_transfer.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';
import 'support/media_transfer_api.dart';

class _PreviewApi implements RustLibApi {
  final calls = <Symbol>[];
  final thumbnailUrls = <String>[];
  final thumbnailSources = <String>[];
  final transfers = <FakeMediaTransfer>[];
  late Uint8List pixels;
  Completer<Uint8List>? pendingDownload;

  @override
  MediaTransfer crateApiMediaTransferMediaTransferNew() {
    final transfer = FakeMediaTransfer();
    transfers.add(transfer);
    return transfer;
  }

  @override
  Future<Uint8List> crateApiMediaTransferDownloadMediaSourceBytesCancellable({
    required MediaTransfer transfer,
    required String mediaSourceJson,
    required int maxSizeBytes,
    String? expectedUserId,
  }) async {
    thumbnailSources.add(mediaSourceJson);
    expect(maxSizeBytes, lessThanOrEqualTo(2 * 1024 * 1024));
    if (pendingDownload case final pending?) {
      return Future.any([
        pending.future,
        (transfer as FakeMediaTransfer).cancellation.future.then<Uint8List>(
          (_) => throw StateError('Cancelled'),
        ),
      ]);
    }
    return pixels;
  }

  @override
  Future<String?> crateApiMatrixMxcToHttpThumbnail({
    required String mxcUrl,
    required int width,
    required int height,
  }) async {
    thumbnailUrls.add(mxcUrl);
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}

rust.MessageSearchResult _result(
  String id,
  rust.MessageType type, {
  String? thumbnailSourceJson,
}) => rust.MessageSearchResult(
  roomId: '!room:example.org',
  roomName: 'Room',
  eventId: id,
  senderId: '@alice:example.org',
  senderName: 'Alice',
  body: 'attachment',
  timestamp: '1000',
  isDm: false,
  isEdited: false,
  links: const [],
  thumbnailSourceJson: thumbnailSourceJson,
  thumbnailSize: thumbnailSourceJson == null ? null : 100,
  media: rust.ChatMessage(
    id: id,
    senderId: '@alice:example.org',
    senderName: 'Alice',
    content: 'attachment',
    timestamp: '1000',
    isMe: false,
    msgType: type,
    mediaSourceJson: '{"file":{"url":"mxc://example.org/original"}}',
    imageMetadata: const rust.ImageMessageMetadata(spoiler: true),
    mentionedUserIds: const [],
    mentionsRoom: false,
    isEdited: false,
    editHistory: const [],
    reactions: const [],
    readers: const [],
    totalMembers: 2,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.fluttercommunity.plus/connectivity');
  late _PreviewApi api;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => ['wifi']);
    api = _PreviewApi();
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xff000000), ui.BlendMode.src);
    final picture = recorder.endRecording();
    final image = await picture.toImage(1, 1);
    api.pixels = (await image.toByteData(format: ui.ImageByteFormat.png))!
        .buffer
        .asUint8List();
    image.dispose();
    picture.dispose();
    RustLib.initMock(api: api);
  });
  tearDown(RustLib.dispose);
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  Widget wrap(Widget child) => ProviderScope(
    overrides: [
      activeUserIdProvider.overrideWith(() => MutableState('@me:example.org')),
      currentUserProvider.overrideWith(() => MutableState(null)),
      storageConnectionProvider.overrideWith(
        (ref) => Stream.value(StorageConnection.wifi),
      ),
    ],
    child: MaterialApp(
      theme: neuTestTheme(),
      home: Scaffold(body: SizedBox(width: 300, child: child)),
    ),
  );

  testWidgets(
    'scrolling image and video previews never downloads an encrypted original',
    (tester) async {
      for (final type in [rust.MessageType.image, rust.MessageType.video]) {
        final result = _result('test-${type.name}', type);
        await tester.pumpWidget(
          wrap(
            SearchMediaPreview(
              result: result,
              gallery: [result],
              onMessageJump: (_) {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('spoiler-image-cover')));
        await tester.pumpAndSettle();
        expect(api.calls, isEmpty);
        expect(api.thumbnailSources, isEmpty);
        expect(api.thumbnailUrls, isEmpty);
        expect(tester.takeException(), isNull);
      }
    },
  );

  for (final type in [rust.MessageType.image, rust.MessageType.video]) {
    for (final encrypted in [false, true]) {
      testWidgets(
        '${type.name} uses only its ${encrypted ? 'encrypted' : 'plaintext'} thumbnail and retains it while inactive',
        (tester) async {
          const url = 'mxc://example.org/thumbnail';
          final source = jsonEncode(
            encrypted
                ? {
                    'file': {'url': url},
                  }
                : {'url': url},
          );
          final result = _result(
            'thumbnail',
            type,
            thumbnailSourceJson: source,
          );
          final active = ValueNotifier(true);
          addTearDown(active.dispose);
          await tester.pumpWidget(
            wrap(
              ValueListenableBuilder<bool>(
                valueListenable: active,
                builder: (_, enabled, child) =>
                    TickerMode(enabled: enabled, child: child!),
                child: SearchMediaPreview(
                  result: result,
                  gallery: [result],
                  onMessageJump: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(api.thumbnailSources, isEmpty);
          expect(api.thumbnailUrls, isEmpty);
          await tester.tap(find.byKey(const ValueKey('spoiler-image-cover')));
          await tester.pumpAndSettle();
          expect(api.thumbnailSources, encrypted ? [source] : isEmpty);
          expect(api.thumbnailUrls, encrypted ? isEmpty : [url]);
          expect(api.calls, isEmpty);
          if (encrypted) {
            expect(
              tester
                  .widget<ChatMediaImage>(find.byType(ChatMediaImage))
                  .imageBytes,
              api.pixels,
            );
          }
          final state = tester.state(find.byType(SearchMediaPreview));
          active.value = false;
          await tester.pumpAndSettle();
          active.value = true;
          await tester.pumpAndSettle();
          expect(tester.state(find.byType(SearchMediaPreview)), same(state));
          expect(
            find.byKey(const ValueKey('spoiler-image-cover')),
            findsNothing,
          );
          expect(api.thumbnailSources, encrypted ? [source] : isEmpty);
          expect(api.thumbnailUrls, encrypted ? isEmpty : [url]);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('inactive previews defer thumbnail work until reactivated', (
    tester,
  ) async {
    final active = ValueNotifier(false);
    addTearDown(active.dispose);
    final result = _result(
      'inactive',
      rust.MessageType.video,
      thumbnailSourceJson: '{"url":"mxc://example.org/thumbnail"}',
    );
    await tester.pumpWidget(
      wrap(
        ValueListenableBuilder<bool>(
          valueListenable: active,
          builder: (_, enabled, child) =>
              TickerMode(enabled: enabled, child: child!),
          child: SearchMediaPreview(
            result: result,
            gallery: [result],
            onMessageJump: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('spoiler-image-cover')));
    await tester.pumpAndSettle();
    expect(api.thumbnailUrls, isEmpty);
    active.value = true;
    await tester.pumpAndSettle();
    expect(api.thumbnailUrls, ['mxc://example.org/thumbnail']);
    expect(api.calls, isEmpty);
  });

  testWidgets(
    'inactive previews cancel pending transfers and resume on return',
    (tester) async {
      api.pendingDownload = Completer<Uint8List>();
      final active = ValueNotifier(true);
      addTearDown(active.dispose);
      final result = _result(
        'pending',
        rust.MessageType.video,
        thumbnailSourceJson: '{"file":{"url":"mxc://example.org/thumbnail"}}',
      );
      await tester.pumpWidget(
        wrap(
          ValueListenableBuilder<bool>(
            valueListenable: active,
            builder: (_, enabled, child) =>
                TickerMode(enabled: enabled, child: child!),
            child: SearchMediaPreview(
              result: result,
              gallery: [result],
              onMessageJump: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spoiler-image-cover')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(api.transfers, hasLength(1));
      active.value = false;
      await tester.pumpAndSettle();
      expect(api.transfers.single.cancelled, isTrue);
      api.pendingDownload = null;
      active.value = true;
      await tester.pumpAndSettle();
      expect(api.transfers, hasLength(2));
      expect(
        tester.widget<ChatMediaImage>(find.byType(ChatMediaImage)).imageBytes,
        api.pixels,
      );
      expect(api.calls, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'image preview opens a filtered room gallery instead of jumping to chat',
    (tester) async {
      final result = _result('selected', rust.MessageType.image);
      final other = _result('other', rust.MessageType.image);
      var jumps = 0;
      await tester.pumpWidget(
        wrap(
          SearchMediaPreview(
            result: result,
            gallery: [result, other],
            onMessageJump: (_) => jumps++,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('spoiler-image-cover')));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('查看图片'));
      await tester.pumpAndSettle();
      final viewer = tester.widget<ChatImageViewer>(
        find.byType(ChatImageViewer),
      );
      expect(viewer.messages.map((message) => message.id), [
        'selected',
        'other',
      ]);
      expect(viewer.loadOlderImages, isNull);
      expect(jumps, 0);
    },
  );
}
