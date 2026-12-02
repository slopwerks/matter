import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/timeline/timeline_clustering.dart';
import 'package:matter/pages/chat/timeline/timeline_message_group.dart';
import 'package:matter/pages/chat/timeline/timeline_message_menu.dart';
import 'package:matter/pages/chat/timeline/timeline_reactions_bar.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/api/matrix.dart';
import 'package:matter/widgets/app_avatar.dart';

import 'helpers/neu_test_theme.dart';

final _testPixels = Uint8List.fromList(
  img.encodePng(img.Image(width: 2, height: 2)),
);

const _members = <String, Contact>{
  '@alice:example.org': Contact(
    id: '@alice:example.org',
    name: 'Alice',
    status: 'joined',
  ),
  '@bob:example.org': Contact(
    id: '@bob:example.org',
    name: 'Bob',
    status: 'joined',
  ),
  '@carol:example.org': Contact(
    id: '@carol:example.org',
    name: 'Carol',
    status: 'joined',
  ),
  '@dave:example.org': Contact(
    id: '@dave:example.org',
    name: 'Dave',
    status: 'joined',
  ),
};

ChatMessage _message({
  String id = r'$m1',
  String senderId = '@alice:example.org',
  String senderName = 'Alice',
  String content = 'Hello there',
  String? caption,
  bool isMe = false,
  MessageType msgType = MessageType.text,
  List<Reaction> reactions = const [],
  PollInfo? poll,
  String? geoUri,
  String? mediaSourceJson,
  String? filename,
  int? imageWidth,
  int? imageHeight,
}) => ChatMessage(
  id: id,
  senderId: senderId,
  senderName: senderName,
  content: content,
  caption: caption,
  mentionedUserIds: const [],
  mentionsRoom: false,
  timestamp: '1700000000000',
  isMe: isMe,
  msgType: msgType,
  mediaSourceJson: mediaSourceJson,
  filename: filename,
  imageWidth: imageWidth,
  imageHeight: imageHeight,
  poll: poll,
  geoUri: geoUri,
  isEdited: false,
  editHistory: const [],
  reactions: reactions,
  readers: const [],
  totalMembers: 4,
);

Widget _wrapApp({
  required Widget child,
  bool material = true,
  bool dark = false,
  String? activeUserId = '@alice:example.org',
}) => ProviderScope(
  overrides: [
    activeUserIdProvider.overrideWith(() => MutableState(activeUserId)),
  ],
  child: MaterialApp(
    theme: neuTestTheme(dark: dark, material: material),
    home: ChatVisualSettingsScope(
      settings: const ChatVisualSettings(),
      child: Scaffold(body: Center(child: child)),
    ),
  ),
);

void main() {
  testWidgets(
    'shows overlapping mini avatars for <=3 senders and count for >3 senders',
    (tester) async {
      final msg = _message(
        reactions: const [
          Reaction(
            key: '👍',
            senders: ['@alice:example.org', '@bob:example.org'],
          ),
          Reaction(
            key: '🔥',
            senders: [
              '@alice:example.org',
              '@bob:example.org',
              '@carol:example.org',
              '@dave:example.org',
            ],
          ),
        ],
      );

      for (final material in [true, false]) {
        await tester.pumpWidget(
          _wrapApp(
            material: material,
            child: TimelineReactionsBar(
              message: msg,
              isMe: false,
              inBubble: true,
              membersById: _members,
              onToggle: (_) {},
            ),
          ),
        );
        await tester.pump();

        final twoChip = find.byKey(ValueKey('${msg.id}:👍'));
        expect(twoChip, findsOneWidget);
        expect(
          find.descendant(of: twoChip, matching: find.byType(AppAvatar)),
          findsNWidgets(2),
        );
        expect(
          find.descendant(of: twoChip, matching: find.text('2')),
          findsNothing,
        );

        final fourChip = find.byKey(ValueKey('${msg.id}:🔥'));
        expect(fourChip, findsOneWidget);
        expect(
          find.descendant(of: fourChip, matching: find.byType(AppAvatar)),
          findsNothing,
        );
        expect(
          find.descendant(of: fourChip, matching: find.text('4')),
          findsOneWidget,
        );
      }
    },
  );

  testWidgets(
    'tooltip resolves display names with localpart fallback and long-press opens senders sheet without triggering parent menu',
    (tester) async {
      var parentLongPressed = 0;
      String? toggled;
      final msg = _message(
        reactions: const [
          Reaction(
            key: '👍',
            senders: ['@alice:example.org', '@outsider:example.org'],
          ),
          Reaction(
            key: '❤️',
            senders: [
              '@alice:example.org',
              '@bob:example.org',
              '@carol:example.org',
              '@dave:example.org',
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        _wrapApp(
          child: GestureDetector(
            onLongPress: () => parentLongPressed++,
            child: TimelineReactionsBar(
              message: msg,
              isMe: false,
              inBubble: true,
              membersById: _members,
              onToggle: (emoji) => toggled = emoji,
            ),
          ),
        ),
      );
      await tester.pump();

      final tooltip = tester.widget<Tooltip>(
        find
            .ancestor(of: find.text('👍'), matching: find.byType(Tooltip))
            .first,
      );
      expect(tooltip.message, contains('Alice'));
      expect(tooltip.message, contains('outsider'));

      await tester.tap(find.byKey(ValueKey('${msg.id}:👍')));
      expect(toggled, '👍');

      await tester.longPress(find.byKey(ValueKey('${msg.id}:❤️')));
      await tester.pumpAndSettle();

      expect(parentLongPressed, 0);
      expect(find.text('回应 6'), findsOneWidget);
      expect(find.text('全部 6'), findsOneWidget);
      expect(find.text('👍 2'), findsOneWidget);
      expect(find.text('❤️ 4'), findsOneWidget);
      // Initial filter defaults to the long-pressed ❤️ chip.
      expect(find.text('Bob'), findsOneWidget);
      expect(find.text('Dave'), findsOneWidget);
      expect(find.text('outsider'), findsNothing);

      // Switching to 全部 reveals every sender.
      await tester.tap(find.text('全部 6'));
      await tester.pumpAndSettle();
      expect(find.text('outsider'), findsOneWidget);
    },
  );

  testWidgets('message menu includes 回应详情 only when reactions exist', (
    tester,
  ) async {
    var viewed = 0;
    await tester.pumpWidget(
      _wrapApp(
        child: TimelineMessageMenu(
          message: _message(
            reactions: const [
              Reaction(key: '👍', senders: ['@bob:example.org']),
            ],
          ),
          isMe: false,
          bubbleRect: const Rect.fromLTWH(10, 10, 200, 40),
          onClose: () {},
          onCopy: () {},
          onReply: () {},
          onForward: () {},
          onEdit: () {},
          onRecall: () {},
          isPinned: null,
          pinStateLoading: false,
          onPin: null,
          onReact: (_) {},
          onShowFullEmojiPicker: () {},
          onViewReactions: () => viewed++,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('回应详情'), findsOneWidget);
    await tester.tap(find.text('回应详情'));
    expect(viewed, 1);

    await tester.pumpWidget(
      _wrapApp(
        child: TimelineMessageMenu(
          message: _message(),
          isMe: false,
          bubbleRect: const Rect.fromLTWH(10, 10, 200, 40),
          onClose: () {},
          onCopy: () {},
          onReply: () {},
          onForward: () {},
          onEdit: () {},
          onRecall: () {},
          isPinned: null,
          pinStateLoading: false,
          onPin: null,
          onReact: (_) {},
          onShowFullEmojiPicker: () {},
          onViewReactions: null,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('回应详情'), findsNothing);
  });

  testWidgets(
    'text, file, poll, location, and captioned image keep reactions inside bubble',
    (tester) async {
      const reactions = [
        Reaction(
          key: '👍',
          senders: ['@alice:example.org', '@bob:example.org'],
        ),
      ];
      final textMsg = _message(id: r'$text', reactions: reactions);
      final fileMsg = _message(
        id: r'$file',
        msgType: MessageType.file,
        filename: 'notes.pdf',
        mediaSourceJson: '{"url":"mxc://example.org/doc"}',
        reactions: reactions,
      );
      final pollMsg = _message(
        id: r'$poll',
        msgType: MessageType.poll,
        poll: const PollInfo(
          question: 'Lunch?',
          answers: [PollAnswerInfo(id: 'a', text: 'Ramen')],
          disclosed: true,
          maxSelections: 1,
          myAnswerIds: [],
          results: [PollAnswerResult(answerId: 'a', count: 1, isMine: false)],
          totalVoters: 1,
          ended: false,
        ),
        reactions: reactions,
      );
      final locationMsg = _message(
        id: r'$loc',
        msgType: MessageType.location,
        content: 'Office',
        geoUri: 'geo:35.68,139.76',
        reactions: reactions,
      );
      final captionedImageMsg = _message(
        id: r'$imgcap',
        msgType: MessageType.image,
        caption: 'Beach',
        imageWidth: 160,
        imageHeight: 120,
        reactions: reactions,
      );

      for (final msg in [
        textMsg,
        fileMsg,
        pollMsg,
        locationMsg,
        captionedImageMsg,
      ]) {
        await tester.pumpWidget(
          _wrapApp(
            child: MessageGroupWidget(
              group: MessageGroup(
                senderId: '@alice:example.org',
                senderName: 'Alice',
                isMe: false,
                messages: [msg],
              ),
              roomId: '!room:example.org',
              messageIndex: {msg.id: msg},
              membersById: _members,
              localImagePreviews: msg.id == captionedImageMsg.id
                  ? {captionedImageMsg.id: _testPixels}
                  : const {},
            ),
          ),
        );
        await tester.pump();

        final bubbleSlot = find.byKey(
          ValueKey('message-bubble-slot:${msg.id}'),
        );
        expect(bubbleSlot, findsOneWidget);
        expect(
          find.descendant(
            of: bubbleSlot,
            matching: find.byType(TimelineReactionsBar),
          ),
          findsOneWidget,
          reason: '${msg.id} must render reactions inside its bubble slot',
        );
        if (msg.id == textMsg.id) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('text-bubble:${msg.id}')),
              matching: find.byType(TimelineReactionsBar),
            ),
            findsOneWidget,
          );
        }
        if (msg.id == captionedImageMsg.id) {
          expect(
            find.descendant(
              of: find.byKey(const ValueKey('image-caption-bubble')),
              matching: find.byType(TimelineReactionsBar),
            ),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'sticker keeps reactions outside bubble and aligns sticky avatar with sticker bottom',
    (tester) async {
      final plainSticker = _message(
        id: r'$sticker',
        msgType: MessageType.sticker,
        imageWidth: 120,
        imageHeight: 120,
        reactions: const [],
      );
      final reactedSticker = _message(
        id: r'$sticker',
        msgType: MessageType.sticker,
        imageWidth: 120,
        imageHeight: 120,
        reactions: const [
          Reaction(key: '👍', senders: ['@bob:example.org']),
          Reaction(key: '❤️', senders: ['@carol:example.org']),
          Reaction(key: '😂', senders: ['@dave:example.org']),
          Reaction(key: '🔥', senders: ['@alice:example.org']),
          Reaction(key: '🎉', senders: ['@bob:example.org']),
          Reaction(key: '👀', senders: ['@carol:example.org']),
        ],
      );

      Future<Rect> pumpSticker(ChatMessage msg) async {
        await tester.pumpWidget(
          _wrapApp(
            child: SizedBox(
              width: 300,
              height: 400,
              child: SingleChildScrollView(
                child: MessageGroupWidget(
                  group: MessageGroup(
                    senderId: '@bob:example.org',
                    senderName: 'Bob',
                    isMe: false,
                    messages: [msg],
                  ),
                  roomId: '!room:example.org',
                  messageIndex: {msg.id: msg},
                  membersById: _members,
                  localImagePreviews: {msg.id: _testPixels},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        return tester.getRect(
          find.byKey(const ValueKey('message-sender-avatar')),
        );
      }

      final baselineAvatarRect = await pumpSticker(plainSticker);
      final baselineStickerRect = tester.getRect(
        find.byKey(ValueKey('image-bubble:${plainSticker.id}')),
      );
      final reactedAvatarRect = await pumpSticker(reactedSticker);

      final bubbleSlot = find.byKey(
        ValueKey('message-bubble-slot:${reactedSticker.id}'),
      );
      expect(
        find.descendant(
          of: bubbleSlot,
          matching: find.byType(TimelineReactionsBar),
        ),
        findsNothing,
      );
      expect(find.byType(TimelineReactionsBar), findsOneWidget);

      final stickerRect = tester.getRect(
        find.byKey(ValueKey('image-bubble:${reactedSticker.id}')),
      );
      expect(
        baselineAvatarRect.bottom,
        moreOrLessEquals(baselineStickerRect.bottom, epsilon: 2.0),
      );
      expect(
        reactedAvatarRect.bottom,
        moreOrLessEquals(stickerRect.bottom, epsilon: 2.0),
      );
    },
  );

  testWidgets(
    'text bubble aligns metadata beside inline reactions and wraps cleanly when full',
    (tester) async {
      final shortMsg = _message(
        id: r'$short',
        content: 'OK',
        isMe: true,
        reactions: const [
          Reaction(
            key: '👍',
            senders: ['@alice:example.org', '@bob:example.org'],
          ),
        ],
      );
      final wrappedMsg = _message(
        id: r'$wrapped',
        senderId: '@bob:example.org',
        senderName: 'Bob',
        content: 'Hi',
        isMe: false,
        reactions: const [
          Reaction(
            key: '👍',
            senders: ['@alice:example.org', '@bob:example.org'],
          ),
          Reaction(key: '❤️', senders: ['@carol:example.org']),
          Reaction(key: '😂', senders: ['@dave:example.org']),
          Reaction(
            key: '🔥',
            senders: [
              '@alice:example.org',
              '@bob:example.org',
              '@carol:example.org',
              '@dave:example.org',
            ],
          ),
          Reaction(key: '🎉', senders: ['@alice:example.org']),
          Reaction(key: '👀', senders: ['@bob:example.org']),
        ],
      );

      for (final material in [true, false]) {
        for (final dark in [false, true]) {
          await tester.pumpWidget(
            _wrapApp(
              material: material,
              dark: dark,
              child: SizedBox(
                width: 340,
                height: 500,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      MessageGroupWidget(
                        group: MessageGroup(
                          senderId: '@alice:example.org',
                          senderName: '我',
                          isMe: true,
                          messages: [shortMsg],
                        ),
                        roomId: '!room:example.org',
                        messageIndex: {shortMsg.id: shortMsg},
                        membersById: _members,
                      ),
                      MessageGroupWidget(
                        group: MessageGroup(
                          senderId: '@bob:example.org',
                          senderName: 'Bob',
                          isMe: false,
                          messages: [wrappedMsg],
                        ),
                        roomId: '!room:example.org',
                        messageIndex: {wrappedMsg.id: wrappedMsg},
                        membersById: _members,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pump();

          final shortChipRect = tester.getRect(
            find.byKey(ValueKey('${shortMsg.id}:👍')),
          );
          final shortMetaRect = tester.getRect(
            find.byKey(ValueKey('message-metadata:${shortMsg.id}')),
          );
          expect(shortMetaRect.left, greaterThan(shortChipRect.right));
          expect(
            shortMetaRect.center.dy,
            moreOrLessEquals(shortChipRect.center.dy, epsilon: 4.0),
          );

          final wrappedBubbleRect = tester.getRect(
            find.byKey(ValueKey('text-bubble:${wrappedMsg.id}')),
          );
          final wrappedMetaRect = tester.getRect(
            find.byKey(ValueKey('message-metadata:${wrappedMsg.id}')),
          );
          final avatarRect = tester.getRect(
            find.byKey(const ValueKey('message-sender-avatar')),
          );
          expect(
            wrappedMetaRect.right,
            lessThanOrEqualTo(wrappedBubbleRect.right),
          );
          expect(
            wrappedMetaRect.bottom,
            lessThanOrEqualTo(wrappedBubbleRect.bottom),
          );
          expect(
            avatarRect.bottom,
            moreOrLessEquals(wrappedBubbleRect.bottom, epsilon: 2.0),
          );
          expect(tester.takeException(), isNull);
        }
      }
    },
  );
}
