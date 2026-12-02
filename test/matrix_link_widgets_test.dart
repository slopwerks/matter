import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/features/matrix_html/matrix_link_preview.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/interaction_mode_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/providers/navigation_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/theme/material_theme.dart';
import 'package:matter/pages/chat/link_preview.dart';
import 'package:matter/pages/chat/matrix_link_widgets.dart';
import 'package:matter/pages/chat/timeline/timeline_text_bubble.dart';

class _FixedAccount extends MutableState<String?> {
  _FixedAccount(super.initial);
}

class _FixedMode extends InteractionModeNotifier {
  final InteractionMode mode;

  _FixedMode(this.mode);

  @override
  InteractionMode build() => mode;
}

rust.ChatMessage _textMessage({
  required String id,
  required String content,
  String? formattedBody,
}) => rust.ChatMessage(
  id: id,
  senderId: '@bob:example.org',
  senderName: 'Bob',
  content: content,
  formattedBody: formattedBody,
  mentionedUserIds: const [],
  mentionsRoom: false,
  timestamp: '1700000000000',
  isMe: false,
  msgType: rust.MessageType.text,
  isEdited: false,
  editHistory: const [],
  reactions: const [],
  readers: const [],
  totalMembers: 2,
);

rust.ChatRoom _chatRoom({
  required String id,
  required String name,
  String roomType = 'group',
  String roomState = 'joined',
}) => rust.ChatRoom(
  id: id,
  name: name,
  lastMessage: '',
  lastMessageTime: '',
  lastEventId: '',
  unreadCount: 0,
  isMarkedUnread: false,
  roomType: roomType,
  isEncrypted: false,
  isMuted: false,
  roomState: roomState,
);

Future<ProviderContainer> _pumpTimelineBubble(
  WidgetTester tester, {
  required rust.ChatMessage message,
  String? currentRoomId = '!current:example.org',
  TargetPlatform platform = TargetPlatform.linux,
  InteractionMode mode = InteractionMode.auto,
  List<rust.ChatRoom> localRooms = const [],
  MatrixRoomPreviewLoader? previewLoader,
  MatrixRoomEnterExecutor? enterRoom,
  ValueChanged<String>? onMessageJumpRequested,
  DesktopRoomNavigation? desktopNav,
  VoidCallback? onOuterLongPress,
}) async {
  MatrixLinkPreviewRepository.clearCache();
  debugDefaultTargetPlatformOverride = platform;
  addTearDown(() => debugDefaultTargetPlatformOverride = null);

  final container = ProviderContainer(
    overrides: [
      activeUserIdProvider.overrideWith(() => _FixedAccount('@me:example.org')),
      interactionModeProvider.overrideWith(() => _FixedMode(mode)),
      allChatRoomsProvider.overrideWith((_) async => localRooms),
      spacesProvider.overrideWith((_) async => const <rust.Space>[]),
      if (previewLoader != null)
        matrixRoomPreviewLoaderProvider.overrideWithValue(previewLoader),
      if (enterRoom != null)
        matrixRoomEnterProvider.overrideWithValue(enterRoom),
      if (desktopNav != null)
        desktopRoomNavigationProvider.overrideWithValue(desktopNav),
    ],
  );
  addTearDown(container.dispose);

  // Pre-warm async room providers so local rooms are immediately readable.
  await container.read(allChatRoomsProvider.future);
  await container.read(spacesProvider.future);

  final bubble = TimelineTextBubble(
    message: message,
    roomId: currentRoomId,
    isMe: false,
    isFirst: true,
    isLast: true,
    formattedBody: message.formattedBody,
    mentionDisplayNames: const {},
    onMentionTap: (_) {},
    messageIndex: const {},
    metadata: const Text('15:00'),
    onMessageJumpRequested: onMessageJumpRequested,
  );

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildMaterialTheme(Brightness.light),
        home: Scaffold(
          body: Center(
            child: onOuterLongPress == null
                ? bubble
                : GestureDetector(onLongPress: onOuterLongPress, child: bubble),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

void main() {
  testWidgets(
    'standalone Matrix room link renders MatrixLinkCard without web LinkPreviewCard',
    (tester) async {
      await _pumpTimelineBubble(
        tester,
        message: _textMessage(
          id: r'$m1',
          content: 'https://matrix.to/#/!dev:example.org',
        ),
        previewLoader: ({required accountUserId, required address}) async =>
            const rust.DirectoryRoom(
              id: '!dev:example.org',
              name: 'Matter 研发群',
              alias: '#dev:example.org',
              topic: '讨论客户端渲染与协议细节',
              isSpace: false,
              state: 'left',
              joinRule: 'public',
              via: ['example.org'],
            ),
      );

      expect(find.byType(MatrixLinkCard), findsOneWidget);
      expect(find.byType(LinkPreviewCard), findsNothing);
      expect(find.text('Matter 研发群'), findsOneWidget);
      expect(find.text('公开'), findsOneWidget);
      expect(find.text('讨论客户端渲染与协议细节'), findsOneWidget);
    },
  );

  testWidgets(
    'mixed text with matrix: link renders inline chip and skips LinkPreviewCard',
    (tester) async {
      await _pumpTimelineBubble(
        tester,
        message: _textMessage(
          id: r'$m2',
          content: '欢迎来 matrix:r/design:example.org 看看',
        ),
        previewLoader: ({required accountUserId, required address}) async =>
            const rust.DirectoryRoom(
              id: '!design:example.org',
              name: '设计规范群',
              alias: '#design:example.org',
              isSpace: false,
              state: 'left',
              joinRule: 'public',
              via: ['example.org'],
            ),
      );

      expect(find.byType(MatrixLinkCard), findsNothing);
      expect(find.byType(MatrixInlineEntityChip), findsOneWidget);
      expect(find.byType(LinkPreviewCard), findsNothing);
      expect(find.text('设计规范群'), findsOneWidget);
    },
  );

  testWidgets(
    'tapping unjoined room opens preview confirmation before entering',
    (tester) async {
      var enterCalls = 0;
      String? joinedRoomId;
      bool? joinedKnock;
      final navigatedRooms = <rust.ChatRoom>[];
      final nav = DesktopRoomNavigation()
        ..open = (room, {messageId}) {
          navigatedRooms.add(room);
          return true;
        };

      await _pumpTimelineBubble(
        tester,
        message: _textMessage(
          id: r'$m3',
          content: 'https://matrix.to/#/!public:example.org',
        ),
        desktopNav: nav,
        previewLoader: ({required accountUserId, required address}) async =>
            const rust.DirectoryRoom(
              id: '!public:example.org',
              name: '公开测试群',
              alias: '#public:example.org',
              topic: '需要确认后再加入',
              isSpace: false,
              state: 'left',
              joinRule: 'public',
              via: ['example.org'],
            ),
        enterRoom:
            ({
              required accountUserId,
              required roomId,
              required via,
              required knock,
            }) async {
              enterCalls++;
              joinedRoomId = roomId;
              joinedKnock = knock;
            },
      );

      await tester.tap(find.byType(MatrixLinkCard));
      await tester.pumpAndSettle();

      expect(enterCalls, 0);
      expect(navigatedRooms, isEmpty);
      expect(find.text('加入并进入'), findsOneWidget);

      await tester.tap(find.text('加入并进入'));
      await tester.pumpAndSettle();

      expect(enterCalls, 1);
      expect(joinedRoomId, '!public:example.org');
      expect(joinedKnock, isFalse);
      expect(navigatedRooms.map((r) => r.id), ['!public:example.org']);
    },
  );

  testWidgets(
    'tapping already-joined room navigates directly without confirmation dialog',
    (tester) async {
      final navigatedRooms = <rust.ChatRoom>[];
      final nav = DesktopRoomNavigation()
        ..open = (room, {messageId}) {
          navigatedRooms.add(room);
          return true;
        };

      await _pumpTimelineBubble(
        tester,
        message: _textMessage(
          id: r'$m4',
          content: 'https://matrix.to/#/!joined:example.org',
        ),
        localRooms: [_chatRoom(id: '!joined:example.org', name: '已加入房间')],
        desktopNav: nav,
      );

      await tester.tap(find.byType(MatrixLinkCard));
      await tester.pumpAndSettle();

      expect(navigatedRooms.map((r) => r.id), ['!joined:example.org']);
      expect(find.text('加入并进入'), findsNothing);
    },
  );

  testWidgets('tapping same-room event permalink triggers message jump', (
    tester,
  ) async {
    String? jumpedEventId;
    await _pumpTimelineBubble(
      tester,
      currentRoomId: '!current:example.org',
      onMessageJumpRequested: (eventId) => jumpedEventId = eventId,
      message: _textMessage(
        id: r'$m5',
        content: 'https://matrix.to/#/!current:example.org/\$targetEvent',
      ),
      localRooms: [_chatRoom(id: '!current:example.org', name: '当前群')],
    );

    await tester.tap(find.byType(MatrixLinkCard));
    await tester.pumpAndSettle();

    expect(jumpedEventId, r'$targetEvent');
  });

  testWidgets('desktop hover opens overlay preview and exit dismisses it', (
    tester,
  ) async {
    await _pumpTimelineBubble(
      tester,
      platform: TargetPlatform.linux,
      mode: InteractionMode.auto,
      message: _textMessage(
        id: r'$m6',
        content: '来看看 https://matrix.to/#/!hover:example.org',
      ),
      previewLoader: ({required accountUserId, required address}) async =>
          const rust.DirectoryRoom(
            id: '!hover:example.org',
            name: '悬浮预览群',
            topic: '鼠标悬浮显示详情',
            isSpace: false,
            state: 'left',
            joinRule: 'public',
            via: ['example.org'],
          ),
    );

    final chip = find.byType(MatrixInlineEntityChip);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await tester.pump();

    await gesture.moveTo(tester.getCenter(chip));
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('鼠标悬浮显示详情'), findsOneWidget);
    expect(find.text('查看详情'), findsOneWidget);

    await gesture.moveTo(const Offset(5, 5));
    await tester.pump(const Duration(milliseconds: 220));

    expect(find.text('鼠标悬浮显示详情'), findsNothing);
  });

  testWidgets(
    'touch long-press on chip opens preview sheet without firing outer bubble menu',
    (tester) async {
      var outerMenuCount = 0;
      String? copiedText;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = call.arguments['text'] as String;
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await _pumpTimelineBubble(
        tester,
        platform: TargetPlatform.android,
        mode: InteractionMode.auto,
        onOuterLongPress: () => outerMenuCount++,
        message: _textMessage(
          id: r'$m7',
          content: '长按这里 https://matrix.to/#/!touch:example.org',
        ),
        previewLoader: ({required accountUserId, required address}) async =>
            const rust.DirectoryRoom(
              id: '!touch:example.org',
              name: '触屏预览群',
              topic: '移动端长按查看',
              isSpace: false,
              state: 'left',
              joinRule: 'knock',
              via: ['example.org'],
            ),
      );

      await tester.longPress(find.byType(MatrixInlineEntityChip));
      await tester.pumpAndSettle();

      expect(outerMenuCount, 0);
      expect(find.text('移动端长按查看'), findsOneWidget);
      expect(find.text('申请加入'), findsOneWidget);
      expect(find.text('复制链接'), findsOneWidget);

      await tester.tap(find.text('复制链接'));
      await tester.pumpAndSettle();
      expect(copiedText, 'https://matrix.to/#/!touch:example.org');
    },
  );

  testWidgets(
    'HTML mixed text renders inline chip while inline code keeps raw Matrix URI',
    (tester) async {
      await _pumpTimelineBubble(
        tester,
        message: _textMessage(
          id: r'$m8',
          content: '进群 #Dev 或看代码 matrix:r/raw:example.org',
          formattedBody:
              '<p>进群 <a href="https://matrix.to/#/!dev:example.org">#Dev</a> '
              '或看代码 <code>matrix:r/raw:example.org</code></p>',
        ),
        previewLoader: ({required accountUserId, required address}) async =>
            const rust.DirectoryRoom(
              id: '!dev:example.org',
              name: '开发 Space',
              isSpace: true,
              state: 'joined',
              via: ['example.org'],
            ),
      );

      expect(find.byType(MatrixInlineEntityChip), findsOneWidget);
      expect(find.text('开发 Space'), findsOneWidget);
      expect(find.byType(LinkPreviewCard), findsNothing);
    },
  );

  testWidgets(
    'hover overlay anchors in root overlay coordinates despite scoped pane MediaQuery',
    (tester) async {
      MatrixLinkPreviewRepository.clearCache();
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final container = ProviderContainer(
        overrides: [
          activeUserIdProvider.overrideWith(
            () => _FixedAccount('@me:example.org'),
          ),
          interactionModeProvider.overrideWith(
            () => _FixedMode(InteractionMode.auto),
          ),
          allChatRoomsProvider.overrideWith(
            (_) async => [_chatRoom(id: '!pane:example.org', name: '分栏群聊')],
          ),
          spacesProvider.overrideWith((_) async => const <rust.Space>[]),
        ],
      );
      addTearDown(container.dispose);
      await container.read(allChatRoomsProvider.future);
      await container.read(spacesProvider.future);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: buildMaterialTheme(Brightness.light),
            home: Scaffold(
              body: Row(
                children: [
                  const SizedBox(width: 480),
                  SizedBox(
                    width: 720,
                    child: MediaQuery(
                      // Simulates DesktopSplitView / MaxContentWidth scoped MediaQuery
                      data: const MediaQueryData(size: Size(360, 800)),
                      child: Align(
                        alignment: Alignment.topRight,
                        child: Padding(
                          padding: const EdgeInsets.all(24),
                          child: TimelineTextBubble(
                            message: _textMessage(
                              id: r'$m9',
                              content: 'https://matrix.to/#/!pane:example.org',
                            ),
                            roomId: '!current:example.org',
                            isMe: true,
                            isFirst: true,
                            isLast: true,
                            formattedBody: null,
                            mentionDisplayNames: const {},
                            onMentionTap: (_) {},
                            messageIndex: const {},
                            metadata: const Text('15:30'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final card = find.byType(MatrixLinkCard);
      final cardRect = tester.getRect(card);
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: Offset.zero);
      addTearDown(gesture.removePointer);
      await gesture.moveTo(cardRect.center);
      await tester.pump(const Duration(milliseconds: 350));

      final hoverButton = find.text('进入群聊');
      expect(hoverButton, findsOneWidget);
      final hoverRect = tester.getRect(hoverButton);
      expect(hoverRect.left, greaterThan(700));
      expect(hoverRect.right, lessThanOrEqualTo(1200));
    },
  );
}
