import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/chat_media_source.dart';
import 'package:matter/pages/chat/media_preparation.dart';
import 'package:matter/pages/chat/prepared_media_source.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/media_transfer_api.dart';
import 'support/temp_path_provider.dart';

void main() {
  late Directory root;
  late MediaTransferApi api;
  const user = CurrentUser(
    id: '@alice:example.org',
    displayName: 'Alice',
    homeserver: 'https://example.org',
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    root = await Directory.systemTemp.createTemp('video-stream-test-');
    installTempPathProvider(root);
    api = MediaTransferApi();
    RustLib.initMock(api: api);
  });
  tearDown(() async {
    RustLib.dispose();
    await root.delete(recursive: true);
  });

  Future<WidgetRef> mount(WidgetTester tester) async {
    late WidgetRef ref;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          currentUserProvider.overrideWith(() => MutableState(user)),
          currentAccessTokenProvider.overrideWith(
            () => MutableState('test-token'),
          ),
        ],
        child: Consumer(
          builder: (context, value, child) {
            ref = value;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    return ref;
  }

  for (final ownServer in [true, false]) {
    testWidgets(
      'stream source stays remote; auth only goes to homeserver (own=$ownServer)',
      (tester) async {
        final ref = await mount(tester);
        final host = ownServer ? 'example.org' : 'other.example';
        final url =
            'https://$host/_matrix/client/v1/media/download/example.org/video';
        final source = (await tester.runAsync(
          () => prepareChatMediaSource(
            ref: ref,
            url: url,
            mediaSourceJson: null,
            filename: 'clip.mp4',
            preparation: MediaPreparation(),
            preferStreaming: true,
          ),
        ))!;
        expect(Uri.parse(source.media.uri).host, '127.0.0.1');
        expect(
          source.media.httpHeaders,
          isNull,
          reason: 'the native player must never receive the bearer token',
        );
        expect(api.requests, isEmpty);
        expect(
          await tester.runAsync(() => root.list().toList()),
          isEmpty,
          reason: 'streaming must not download the full video into a temporary file',
        );
        await tester.runAsync(source.cleanup);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('one cancelled video consumer does not cancel a shared fill', (
    tester,
  ) async {
    final ref = await mount(tester);
    await tester.runAsync(() async {
      final firstOwner = MediaPreparation();
      Future<PreparedMediaSource> start(MediaPreparation preparation) =>
          prepareChatMediaSource(
            ref: ref,
            url: null,
            mediaSourceJson:
                '{"file":{"url":"mxc://example.org/shared-video","key":{}}}',
            filename: 'clip.mp4',
            preparation: preparation,
            preferStreaming: true,
          );
      final first = start(firstOwner);
      final failed = expectLater(first, throwsStateError);
      await api.waitForRequests(1);
      final second = start(MediaPreparation());
      firstOwner.cancel();
      expect(api.requests.single.transfer.cancelled, isFalse);
      await api.requests.single.succeed();
      final source = await second;
      await failed;
      expect(api.requests, hasLength(1));
      expect(await File(source.media.uri).readAsBytes(), [1, 2, 3]);
      await source.cleanup();
    });
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'encrypted video waits for a verified local file even with streaming requested',
    (tester) async {
      final ref = await mount(tester);
      final source = await tester.runAsync(() async {
        final pending = prepareChatMediaSource(
          ref: ref,
          url: null,
          mediaSourceJson:
              '{"file":{"url":"mxc://example.org/video","key":{}}}',
          filename: 'clip.mp4',
          preparation: MediaPreparation(),
          preferStreaming: true,
        );
        await api.waitForRequests(1);
        expect(api.requests.single.expectedUserId, user.id);
        await api.requests.single.succeed();
        return pending;
      });
      expect(source, isNotNull);
      expect(source!.media.uri, startsWith('/'));
      expect(
        await tester.runAsync(() => File(source.media.uri).readAsBytes()),
        [1, 2, 3],
      );
      await tester.runAsync(source.cleanup);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
