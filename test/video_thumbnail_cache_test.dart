import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_message_loader.dart';
import 'package:matter/pages/chat/cached_chat_image.dart';
import 'package:matter/pages/chat/video_thumbnail.dart';
import 'package:matter/features/storage/storage_providers.dart';
import 'package:matter/features/storage/storage_settings.dart';
import 'package:matter/features/storage/storage_models.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/api/media_transfer.dart';
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';
import 'support/video_cover_api.dart';
import 'support/temp_path_provider.dart';

class _SessionCoverApi extends VideoCoverApi {
  final staleStarted = Completer<void>();
  final releaseStale = Completer<void>();
  final recovered = Completer<void>();
  int requests = 0;

  @override
  Future<Uint8List> crateApiMediaTransferDownloadMediaSourceBytesCancellable({
    required MediaTransfer transfer,
    required String mediaSourceJson,
    required int maxSizeBytes,
    String? expectedUserId,
  }) async {
    if (++requests == 1) {
      staleStarted.complete();
      await releaseStale.future;
      throw StateError('Obsolete session');
    }
    recovered.complete();
    return png;
  }
}

void main() {
  testWidgets(
    'session recovery drains pending covers after agreeing policy notifications',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final api = _SessionCoverApi();
      RustLib.initMock(api: api);
      addTearDown(RustLib.dispose);
      const connection = MethodChannel(
        'dev.fluttercommunity.plus/connectivity',
      );
      const events = MethodChannel(
        'dev.fluttercommunity.plus/connectivity_status',
      );
      for (final channel in [connection, events]) {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (_) async => channel == connection ? ['wifi'] : null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
      }
      const user = CurrentUser(
        id: '@alice:example.org',
        displayName: 'Alice',
        homeserver: 'https://example.org',
      );
      final container = ProviderContainer(
        overrides: [
          // No disk I/O: this regression targets outstanding resolve tracking.
          currentUserProvider.overrideWith(() => MutableState(null)),
          activeUserIdProvider.overrideWith(() => MutableState(user.id)),
          sessionReadyProvider.overrideWith(() => MutableState(true)),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: neuTestTheme(),
            home: VideoThumbnail(
              sourceJson: jsonEncode({
                'file': {'url': 'mxc://example.org/session-cover'},
              }),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(
        () => api.staleStarted.future.timeout(const Duration(seconds: 3)),
      );
      // Change the unused network rule: the effective Wi-Fi budget is unchanged.
      await tester.runAsync(
        () => container
            .read(storageSettingsProvider.notifier)
            .save(
              const StorageSettings(
                mobileDownloads: DownloadRules(
                  limits: {StorageKind.image: 1024},
                ),
              ),
            ),
      );
      await tester.pumpAndSettle();
      container.read(sessionReadyProvider.notifier).value = false;
      await tester.pump();
      container.read(sessionReadyProvider.notifier).value = true;
      await tester.pumpAndSettle();
      expect(
        api.requests,
        1,
        reason: 'recovery must wait for the actual pending operation',
      );
      await tester.runAsync(() async {
        api.releaseStale.complete();
        await api.recovered.future.timeout(const Duration(seconds: 3));
      });
      await tester.pumpAndSettle();
      expect(api.requests, 2);
      expect(find.byType(Image), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('encrypted cover is reused from account-scoped disk on remount', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final root = Directory.systemTemp.createTempSync('video-cover-cache-');
    installTempPathProvider(root);
    addTearDown(() => root.delete(recursive: true));
    final api = VideoCoverApi();
    RustLib.initMock(api: api);
    addTearDown(RustLib.dispose);
    const connectivity = MethodChannel(
      'dev.fluttercommunity.plus/connectivity',
    );
    const events = MethodChannel(
      'dev.fluttercommunity.plus/connectivity_status',
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      connectivity,
      (_) async => ['wifi'],
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      events,
      (_) async => null,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        connectivity,
        null,
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        events,
        null,
      );
    });
    const user = CurrentUser(
      id: '@alice:example.org',
      displayName: 'Alice',
      homeserver: 'https://example.org',
    );
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [currentUserProvider.overrideWith(() => MutableState(user))],
        child: Consumer(
          builder: (context, value, child) {
            ref = value;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final json = jsonEncode({
      'file': {'url': 'mxc://example.org/cover', 'key': {}},
    });
    final source = ImageBubbleSource(
      imageUrl: null,
      mediaSourceJson: json,
      fileSize: null,
      filename: 'video-cover.jpg',
      roomId: '!room:example.org',
      hasPreview: false,
      isSticker: false,
      boundedPreview: true,
      spoilerHidden: false,
    );
    for (var mount = 0; mount < 2; mount++) {
      final loader = ImageMessageLoader(ref: ref, onLoaded: () {});
      await tester.runAsync(() => loader.resolve(source: source));
      expect(loader.decryptedBytes, api.png);
      loader.dispose();
    }
    expect(api.covers, [
      json,
    ], reason: 'remount must not download and decrypt again');
    // A network budget must not reject a larger, already local cover.
    await tester.runAsync(() async {
      await saveStorageSettings(
        const StorageSettings(
          wifiDownloads: DownloadRules(limits: {StorageKind.image: 1}),
        ),
      );
      final local = ImageMessageLoader(ref: ref, onLoaded: () {});
      await local.resolve(source: source);
      expect(local.decryptedBytes, api.png);
      expect(api.covers.length, 1);
      local.dispose();
      await saveStorageSettings(const StorageSettings());
    });
    await tester.runAsync(() async {
      const url =
          'https://example.org/_matrix/client/v1/media/download/example.org/plain-cover';
      await cacheChatImageBytes(ref, url, api.png, '!room:example.org');
      expect(
        await cachedChatImageBytes(
          ref,
          url,
          '!room:example.org',
          maxBytes: 2 * 1024 * 1024,
        ),
        api.png,
      );
      await cacheChatImageBytes(
        ref,
        url,
        Uint8List(2 * 1024 * 1024 + 1),
        '!room:example.org',
      );
      expect(
        await cachedChatImageBytes(
          ref,
          url,
          '!room:example.org',
          maxBytes: 2 * 1024 * 1024,
        ),
        isNull,
      );
    });
    // One disposed owner must not cancel the shared, bounded cache fill.
    final otherSource = ImageBubbleSource(
      imageUrl: null,
      mediaSourceJson: '$json ',
      fileSize: null,
      filename: 'video-cover.jpg',
      roomId: '!room:example.org',
      hasPreview: false,
      isSticker: false,
      boundedPreview: true,
      spoilerHidden: false,
    );
    await tester.runAsync(() async {
      api.wait = Completer<void>();
      api.started = Completer<void>();
      final first = ImageMessageLoader(ref: ref, onLoaded: () {});
      final second = ImageMessageLoader(ref: ref, onLoaded: () {});
      final pending = first.resolve(source: otherSource);
      await api.started!.future.timeout(const Duration(seconds: 3));
      final surviving = second.resolve(source: otherSource);
      first.dispose();
      api.wait!.complete();
      await Future.wait([pending, surviving])
          .timeout(const Duration(seconds: 3));
      expect(second.decryptedBytes, api.png);
      expect(api.covers.length, 2, reason: 'each source downloaded once');
      second.dispose();
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
