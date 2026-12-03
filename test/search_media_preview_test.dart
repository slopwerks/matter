import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_viewer.dart';
import 'package:matter/pages/chat/search_media_preview.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

class _PreviewApi implements RustLibApi {
  final calls = <Symbol>[];

  @override
  dynamic noSuchMethod(Invocation invocation) {
    calls.add(invocation.memberName);
    return super.noSuchMethod(invocation);
  }
}

rust.MessageSearchResult _result(String id, rust.MessageType type) =>
    rust.MessageSearchResult(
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
  late _PreviewApi api;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    api = _PreviewApi();
    RustLib.initMock(api: api);
  });
  tearDown(RustLib.dispose);

  Widget wrap(Widget child) => ProviderScope(
    overrides: [
      activeUserIdProvider.overrideWith(() => MutableState('@me:example.org')),
      currentUserProvider.overrideWith(() => MutableState(null)),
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
        expect(tester.takeException(), isNull);
      }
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
