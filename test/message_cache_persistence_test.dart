import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:matter/providers/message_cache_persistence.dart';
import 'package:matter/providers/message_ordering.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/src/rust/api/matrix.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ChatMessage message(String id, String timestamp, {String? thumbnail}) =>
      ChatMessage(
        thumbnailSourceJson: thumbnail,
        id: id,
        senderId: '@alice:example.org',
        senderName: 'Alice',
        content: id,
        mentionedUserIds: const [],
        mentionsRoom: false,
        timestamp: timestamp,
        isMe: false,
        msgType: MessageType.text,
        isEdited: false,
        editHistory: const [],
        reactions: const [],
        readers: const [],
        totalMembers: 2,
      );

  test(
    'declared media duration survives cache, copy, and message reconciliation',
    () {
      final raw = chatMessageToMap(message(r'$audio', '100'))
        ..['msgType'] = 'file'
        ..['durationMs'] = 65432;
      final audio = chatMessageFromMap(raw);
      expect(audio.durationMs, 65432);
      expect(chatMessageFromMap(chatMessageToMap(audio)).durationMs, 65432);
      final copied = copyLocalOutgoingMessageWithId(
        LocalOutgoingMessage(message: audio),
        'sent:audio',
      );
      expect(copied.message.durationMs, 65432);
      final changed = chatMessageFromMap({...raw, 'durationMs': 70000});
      expect(chatMessageContentEquals(audio, changed), isFalse);
      final video = chatMessageFromMap({...raw, 'msgType': 'video'});
      expect(chatMessageFromMap(chatMessageToMap(video)).durationMs, 65432);
    },
  );

  test(
    'old or invalid cache durations are unknown without dropping the message',
    () {
      final raw = chatMessageToMap(message(r'$old', '100'))
        ..remove('durationMs');
      expect(chatMessageFromMap(raw).durationMs, isNull);
      for (final value in [0, -1, '123', 1.2, 0x80000000]) {
        expect(
          chatMessageFromMap({...raw, 'durationMs': value}).durationMs,
          isNull,
        );
      }
    },
  );

  test('an empty refresh cannot erase a visible message snapshot', () {
    final current = [message(r'$old', '100')];

    expect(reconcileMessageSnapshot(current, const []), same(current));
  });

  test('a refresh replaces its window and retains older cached history', () {
    final current = [message(r'$old', '100'), message(r'$replaced', '200')];
    final latest = [message(r'$replacement', '200'), message(r'$new', '300')];

    expect(reconcileMessageSnapshot(current, latest).map((item) => item.id), [
      r'$old',
      r'$replacement',
      r'$new',
    ]);
  });

  test('same-timestamp messages have deterministic event-id ordering', () {
    final messages = [message(r'$z', '100'), message(r'$a', '100')]
      ..sort(compareChatMessages);

    expect(messages.map((item) => item.id), [r'$a', r'$z']);
  });

  test(
    'local sort overrides preserve rapid send order after remote handoff',
    () {
      final messages =
          [message(r'$remote-b', '100'), message(r'$remote-a', '100')]..sort(
            (a, b) => compareChatMessagesWithOverrides(a, b, {
              r'$remote-b': 100,
              r'$remote-a': 200,
            }),
          );

      expect(messages.map((item) => item.id), [r'$remote-b', r'$remote-a']);
    },
  );

  test(
    'video cover survives disk serialization and optimistic ID replacement',
    () {
      const cover = '{"file":{"url":"mxc://example.org/cover"}}';
      final original = message('local', '123', thumbnail: cover);
      final restored = chatMessageFromMap(chatMessageToMap(original));
      expect(restored.thumbnailSourceJson, cover);
      expect(
        copyLocalOutgoingMessageWithId(
          LocalOutgoingMessage(message: original),
          'remote',
        ).message.thumbnailSourceJson,
        cover,
      );
      final legacy = chatMessageToMap(original)..remove('thumbnailSourceJson');
      expect(chatMessageFromMap(legacy).thumbnailSourceJson, isNull);
    },
  );

  test('message cache serialization preserves timeline fields', () {
    const message = ChatMessage(
      id: r'$event',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      content: 'hello',
      formattedBody: '<strong>hello</strong>',
      caption: 'image description',
      captionFormattedBody: '<em>image description</em>',
      mentionedUserIds: ['@bob:example.org'],
      mentionsRoom: true,
      timestamp: '1781798400000',
      isMe: true,
      msgType: MessageType.text,
      inReplyTo: r'$parent',
      isEdited: true,
      editHistory: ['hi'],
      reactions: [
        Reaction(key: 'ok', senders: ['Alice'], myEventId: r'$reaction'),
      ],
      readers: [
        MessageReader(
          userId: '@bob:example.org',
          displayName: 'Bob',
          avatarUrl: 'mxc://example.org/avatar',
        ),
      ],
      totalMembers: 2,
    );

    final restored = chatMessageFromMap(chatMessageToMap(message));

    expect(restored.id, message.id);
    expect(restored.formattedBody, message.formattedBody);
    expect(restored.caption, message.caption);
    expect(restored.captionFormattedBody, message.captionFormattedBody);
    expect(restored.mentionedUserIds, message.mentionedUserIds);
    expect(restored.mentionsRoom, isTrue);
    expect(restored.inReplyTo, message.inReplyTo);
    expect(restored.isEdited, isTrue);
    expect(restored.editHistory, message.editHistory);
    expect(restored.reactions.single.key, 'ok');
    expect(restored.reactions.single.myEventId, r'$reaction');
    expect(restored.readers.single.userId, '@bob:example.org');
    expect(restored.totalMembers, 2);
  });

  test('message cache preserves the sticker message type', () {
    final sticker = message(r'$sticker', '100');
    final map = chatMessageToMap(
      ChatMessage(
        id: sticker.id,
        senderId: sticker.senderId,
        senderName: sticker.senderName,
        content: sticker.content,
        mentionedUserIds: const [],
        mentionsRoom: false,
        timestamp: sticker.timestamp,
        isMe: sticker.isMe,
        msgType: MessageType.sticker,
        imageUrl: 'mxc://example.org/sticker',
        isEdited: false,
        editHistory: const [],
        reactions: const [],
        readers: const [],
        totalMembers: 2,
      ),
    );

    expect(chatMessageFromMap(map).msgType, MessageType.sticker);
  });

  test('message cache round-trips file and location fields', () {
    final file = chatMessageFromMap(
      chatMessageToMap(
        const ChatMessage(
          id: r'$file',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          content: 'report.pdf',
          mentionedUserIds: [],
          mentionsRoom: false,
          timestamp: '100',
          isMe: false,
          msgType: MessageType.file,
          mediaSourceJson: '{"url":"mxc://example.org/file"}',
          filename: 'report.pdf',
          fileSize: 1234,
          isEdited: false,
          editHistory: [],
          reactions: [],
          readers: [],
          totalMembers: 2,
        ),
      ),
    );
    final location = chatMessageFromMap(
      chatMessageToMap(
        const ChatMessage(
          id: r'$location',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          content: '公司',
          mentionedUserIds: [],
          mentionsRoom: false,
          timestamp: '200',
          isMe: false,
          msgType: MessageType.location,
          geoUri: 'geo:39.9,116.4',
          isEdited: false,
          editHistory: [],
          reactions: [],
          readers: [],
          totalMembers: 2,
        ),
      ),
    );

    expect(file.msgType, MessageType.file);
    expect(file.filename, 'report.pdf');
    expect(file.fileSize, 1234);
    expect(file.mediaSourceJson, '{"url":"mxc://example.org/file"}');
    expect(location.msgType, MessageType.location);
    expect(location.geoUri, 'geo:39.9,116.4');
  });

  test('message cache round-trips poll data', () {
    final restored = chatMessageFromMap(
      chatMessageToMap(
        const ChatMessage(
          id: r'$poll',
          senderId: '@alice:example.org',
          senderName: 'Alice',
          content: '午饭吃什么？',
          mentionedUserIds: [],
          mentionsRoom: false,
          timestamp: '300',
          isMe: false,
          msgType: MessageType.poll,
          poll: PollInfo(
            question: '午饭吃什么？',
            answers: [
              PollAnswerInfo(id: '0', text: '面条'),
              PollAnswerInfo(id: '1', text: '米饭'),
            ],
            disclosed: true,
            maxSelections: 2,
            myAnswerIds: ['0'],
            results: [
              PollAnswerResult(answerId: '0', count: 2, isMine: true),
              PollAnswerResult(answerId: '1', count: 1, isMine: false),
            ],
            totalVoters: 2,
            ended: true,
          ),
          isEdited: false,
          editHistory: [],
          reactions: [],
          readers: [],
          totalMembers: 2,
        ),
      ),
    );

    expect(restored.msgType, MessageType.poll);
    expect(restored.poll?.question, '午饭吃什么？');
    expect(restored.poll?.answers.map((answer) => answer.text), ['面条', '米饭']);
    expect(restored.poll?.myAnswerIds, ['0']);
    expect(restored.poll?.results.first.count, 2);
    expect(restored.poll?.totalVoters, 2);
    expect(restored.poll?.ended, isTrue);
  });

  group('disk cache round-trip', () {
    test('saveCachedMessages persists messages to SharedPreferences', () async {
      const roomId = '!room:example.org';
      final messages = [message(r'$a', '100'), message(r'$b', '200')];

      await saveCachedMessages(
        namespace: '@alice:example.org',
        roomId: roomId,
        messages: messages,
      );

      final prefs = await SharedPreferences.getInstance();
      final stored = prefs.getString(
        'msg_cache_v2_@alice:example.org::!room:example.org',
      );
      expect(stored, isNotNull);
      expect(stored, contains(r'$a'));
      expect(stored, contains(r'$b'));
    });

    test('loadCachedMessages restores persisted messages', () async {
      const roomId = '!room:example.org';
      final messages = [message(r'$a', '100'), message(r'$b', '200')];

      await saveCachedMessages(
        namespace: '@alice:example.org',
        roomId: roomId,
        messages: messages,
      );
      final restored = await loadCachedMessages(
        namespace: '@alice:example.org',
        roomId: roomId,
      );

      expect(restored.map((m) => m.id), [r'$a', r'$b']);
    });

    test(
      'loadCachedMessages returns empty list when cache is absent',
      () async {
        final messages = await loadCachedMessages(
          namespace: '@alice:example.org',
          roomId: '!room:example.org',
        );
        expect(messages, isEmpty);
      },
    );

    test(
      'loadCachedMessages returns empty list when payload is invalid',
      () async {
        SharedPreferences.setMockInitialValues({
          'msg_cache_v2_@alice:example.org::!room:example.org': 'not-json',
        });
        final messages = await loadCachedMessages(
          namespace: '@alice:example.org',
          roomId: '!room:example.org',
        );
        expect(messages, isEmpty);
      },
    );

    test('saveCachedMessages trims to the most recent messages', () async {
      final messages = <ChatMessage>[
        for (var i = 0; i < 210; i++) message('\$msg\$i', i.toString()),
      ];

      await saveCachedMessages(
        namespace: '@alice:example.org',
        roomId: '!room:example.org',
        messages: messages,
      );

      final restored = await loadCachedMessages(
        namespace: '@alice:example.org',
        roomId: '!room:example.org',
      );

      expect(restored.length, 200);
      expect(restored.first.timestamp, '10');
      expect(restored.last.timestamp, '209');
    });

    test(
      'saveCachedMessages removes existing disk cache when disabled',
      () async {
        const namespace = '@alice:example.org';
        const roomId = '!room:example.org';
        await saveCachedMessages(
          namespace: namespace,
          roomId: roomId,
          messages: [message(r'$a', '100')],
        );

        await saveCachedMessages(
          namespace: namespace,
          roomId: roomId,
          messages: [message(r'$secret', '200')],
          persistToDisk: false,
        );

        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('msg_cache_v2_$namespace::$roomId'), isNull);
        expect(
          await loadCachedMessages(
            namespace: namespace,
            roomId: roomId,
            allowDiskRead: false,
          ),
          isEmpty,
        );
      },
    );

    test(
      'clearCachedMessagesForNamespace removes only matching account keys',
      () async {
        await saveCachedMessages(
          namespace: '@alice:example.org',
          roomId: '!one:example.org',
          messages: [message(r'$a', '100')],
        );
        await saveCachedMessages(
          namespace: '@bob:example.org',
          roomId: '!one:example.org',
          messages: [message(r'$b', '100')],
        );

        await clearCachedMessagesForNamespace('@alice:example.org');

        final prefs = await SharedPreferences.getInstance();
        expect(
          prefs.getString('msg_cache_v2_@alice:example.org::!one:example.org'),
          isNull,
        );
        expect(
          prefs.getString('msg_cache_v2_@bob:example.org::!one:example.org'),
          isNotNull,
        );
      },
    );
  });
}
