import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_message_loader.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/video_cover_api.dart';
import 'support/temp_path_provider.dart';

void main() {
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
