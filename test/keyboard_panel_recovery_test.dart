import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/chat_detail_page.dart';
import 'package:matter/pages/chat/composer/composer_text_field.dart';
import 'package:matter/pages/chat/message_input.dart';
import 'package:matter/pages/chat/message_group.dart';
import 'package:matter/pages/chat/timeline/timeline_text_bubble.dart';
import 'package:matter/pages/chat/composer_picker_panel.dart';
import 'package:matter/pages/chat/attachment_media_gallery.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart'
    show stickerPacksProvider, messageCacheProvider;
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/api/matrix/unread.dart' as unread;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

const _userId = '@alice:example.org';
const _roomId = '!room:example.org';

class _KeyboardTestRustApi implements RustLibApi {
  final syncEvents = StreamController<rust.SyncEvent>.broadcast();
  final typingEvents = StreamController<rust.TypingNotification>.broadcast();
  List<rust.ChatMessage> messages = const [];

  @override
  rust.ConnectionStatus crateApiMatrixGetConnectionStatus() =>
      rust.ConnectionStatus.connected;

  @override
  Future<rust.UserProfile> crateApiMatrixGetProfile() async =>
      const rust.UserProfile(userId: _userId, displayName: 'Alice');

  @override
  Future<rust.IgnoredUsers> crateApiMatrixGetIgnoredUsers() async =>
      const rust.IgnoredUsers(userIds: [], fromServer: true);

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetChatRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => const [];

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetUngroupedRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => const [];

  @override
  Future<List<rust.Space>> crateApiMatrixGetSpaces() async => const [];

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetSpaceChildren({
    required String spaceId,
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => const [];

  @override
  Future<List<rust.ChatMessage>> crateApiMatrixGetMessages({
    required String roomId,
  }) async => messages;

  @override
  Future<List<rust.ChatMessage>> crateApiMatrixGetMessagesBefore({
    required String roomId,
    required String fromEventId,
    required int limit,
  }) async => const [];

  @override
  Future<bool> crateApiMatrixIsRoomEncrypted({required String roomId}) async =>
      false;

  @override
  Future<bool> crateApiMatrixMarkRoomAsRead({
    required String accountUserId,
    required String roomId,
    required bool explicit,
  }) async => true;

  @override
  Future<List<rust.Contact>> crateApiMatrixGetRoomMembers({
    required String roomId,
  }) async => const [];

  @override
  Future<List<String>> crateApiMatrixGetPinnedEventIds({
    required String accountUserId,
    required String roomId,
  }) async => const [];

  @override
  Future<List<rust.ChatMessage>> crateApiMatrixGetPinnedMessages({
    required String roomId,
  }) async => const [];

  @override
  Future<List<rust.StickerPack>> crateApiMatrixGetStickerPacks({
    required String accountUserId,
    required String roomId,
  }) async => const [];

  @override
  Future<String> crateApiMatrixSubscribeTypingForRoom({
    required String roomId,
    String? accountUserId,
  }) async => 'typing-1';

  @override
  Future<void> crateApiMatrixUnsubscribeTyping({
    required String roomId,
    required String subscriptionId,
    String? accountUserId,
  }) async {}

  @override
  Future<String> crateApiMatrixSubscribeRoomForReceipts({
    required String roomId,
    String? accountUserId,
  }) async => 'receipts-1';

  @override
  Future<void> crateApiMatrixUnsubscribeRoomForReceipts({
    required String roomId,
    required String subscriptionId,
    String? accountUserId,
  }) async {}

  @override
  Future<void> crateApiMatrixSendTypingNotice({
    required String accountUserId,
    required String roomId,
    required bool typing,
  }) async {}

  @override
  Future<unread.RoomUnreadState> crateApiMatrixUnreadGetRoomUnreadState({
    required String accountUserId,
    required String roomId,
  }) async => const unread.RoomUnreadState(unreadCount: 0);

  @override
  Stream<rust.SyncEvent> crateApiMatrixWatchSyncEvents() => syncEvents.stream;

  @override
  Stream<rust.TypingNotification> crateApiMatrixWatchTypingNotifications() =>
      typingEvents.stream;

  @override
  Future<rust.SessionTokenUpdate?> crateApiMatrixGetSessionTokens({
    required String accountUserId,
  }) async => null;

  @override
  Future<String?> crateApiMatrixGetAccessToken() async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError('Unexpected Rust call: ${invocation.memberName}');
  }
}

rust.ChatMessage _textMessage(String id, {String? content}) => rust.ChatMessage(
  id: id,
  senderId: '@bob:example.org',
  senderName: 'Bob',
  content: content ?? 'Hello $id',
  mentionedUserIds: const [],
  mentionsRoom: false,
  timestamp: '1000',
  isMe: false,
  msgType: rust.MessageType.text,
  isEdited: false,
  editHistory: const [],
  reactions: const [],
  readers: const [],
  totalMembers: 2,
);

Future<
  ({
    ProviderContainer container,
    void Function(double inset) setKeyboardInset,
    List<String> textInputMethods,
  })
>
_pumpChatDetail(
  WidgetTester tester,
  _KeyboardTestRustApi api, {
  bool material = true,
  TargetPlatform platform = TargetPlatform.android,
}) async {
  tester.view.physicalSize = const Size(420, 820);
  tester.view.devicePixelRatio = 1.0;

  const keyboardChannel = MethodChannel('moe.aks.matter/keyboard_insets');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    keyboardChannel,
    (_) async => null,
  );
  final textInputMethods = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.textInput,
    (call) async {
      textInputMethods.add(call.method);
      return null;
    },
  );

  var keyboardInset = 0.0;
  late StateSetter updateHost;

  final container = ProviderContainer(
    overrides: [
      stickerPacksProvider(_roomId).overrideWith(
        (_) async => const [
          rust.StickerPack(
            id: 'test',
            roomId: _roomId,
            stateKey: 'test',
            collected: true,
            title: 'Test pack',
            source: 'room',
            stickers: [],
          ),
        ],
      ),
    ],
  );
  container.read(isLoggedInProvider.notifier).value = true;
  container.read(sessionReadyProvider.notifier).value = true;
  container.read(currentUserProvider.notifier).value = const CurrentUser(
    id: _userId,
    displayName: 'Alice',
    homeserver: 'https://example.org',
  );
  container.read(activeUserIdProvider.notifier).value = _userId;
  addTearDown(() async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.textInput,
      null,
    );
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      keyboardChannel,
      null,
    );
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final theme = neuTestTheme(
    dark: false,
    material: material,
  ).copyWith(platform: platform);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: StatefulBuilder(
        builder: (context, setState) {
          updateHost = setState;
          final data = MediaQueryData(
            size: const Size(420, 820),
            viewInsets: EdgeInsets.only(bottom: keyboardInset),
          );
          return MediaQuery(
            data: data,
            child: MaterialApp(
              theme: theme,
              home: const ChatDetailPage(
                roomId: _roomId,
                roomName: 'Test Room',
                subtitle: '在线',
              ),
            ),
          );
        },
      ),
    ),
  );
  await tester.pumpAndSettle();

  return (
    container: container,
    setKeyboardInset: (double inset) => updateHost(() => keyboardInset = inset),
    textInputMethods: textInputMethods,
  );
}

double _composerBottomOffset(WidgetTester tester) {
  final composerFinder = find.byType(ComposerTextField);
  final animatedPositioned = tester.widgetList<AnimatedPositioned>(
    find.ancestor(
      of: composerFinder,
      matching: find.byType(AnimatedPositioned),
    ),
  );
  return animatedPositioned.first.bottom ?? 0.0;
}

Future<void> _keyboardAnimation(
  WidgetTester tester, {
  required bool animating,
  double? height,
}) async {
  final done = Completer<void>();
  tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    'moe.aks.matter/keyboard_insets',
    const StandardMethodCodec().encodeSuccessEnvelope({
      'animating': animating,
      'height': height,
    }),
    (_) => done.complete(),
  );
  await done.future;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _KeyboardTestRustApi();

  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(() async {
    await api.syncEvents.close();
    await api.typingEvents.close();
    RustLib.dispose();
  });

  setUp(() {
    api.messages = [_textMessage(r'$m1')];
    SharedPreferences.setMockInitialValues({});
  });

  for (final material in [false, true]) {
    testWidgets(
      'plain keyboard close reaches final timeline inset immediately ($material)',
      (tester) async {
        final host = await _pumpChatDetail(tester, api, material: material);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        host.setKeyboardInset(300);
        await tester.pumpAndSettle();
        double timelineInset() => tester
            .widget<CustomScrollView>(
              find
                  .descendant(
                    of: find.byType(ChatDetailPage),
                    matching: find.byType(CustomScrollView),
                  )
                  .first,
            )
            .slivers
            .whereType<SliverPadding>()
            .first
            .padding
            .resolve(TextDirection.ltr)
            .bottom;
        final openInset = timelineInset();
        for (final inset in [200.0, 100.0, 50.0, 0.0]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
        }
        final atZero = timelineInset();
        await tester.pumpAndSettle();
        expect(
          atZero,
          closeTo(timelineInset(), 0.01),
          reason: 'system IME completion must not start another 180ms timeline animation',
        );
        expect(openInset - timelineInset(), closeTo(300, 0.01));
      },
    );
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        'physical keyboard releases picker without IME events ($material, $platform)',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          const channel = MethodChannel('moe.aks.matter/keyboard_state');
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            (_) async => true,
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(channel, null),
          );
          final host = await _pumpChatDetail(
            tester,
            api,
            material: material,
            platform: platform,
          );
          host.setKeyboardInset(300);
          tester
              .widget<MessageInput>(find.byType(MessageInput))
              .onPanelModeChanged(InputPanelMode.keyboard);
          await tester.pumpAndSettle();
          tester
              .widget<MessageInput>(find.byType(MessageInput))
              .onPanelModeChanged(InputPanelMode.emoji);
          host.setKeyboardInset(0);
          await tester.pumpAndSettle();
          tester
              .state<MessageInputState>(find.byType(MessageInput))
              .showKeyboard();
          await tester.pumpAndSettle();
          expect(
            tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
            0,
          );
          expect(_composerBottomOffset(tester), 0);
          expect(
            tester.widget<MessageInput>(find.byType(MessageInput)).panelMode,
            InputPanelMode.keyboard,
          );
        },
      );
    }
    for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
      testWidgets(
        'confirmed zero-inset keyboard releases picker ($material, $platform)',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final host = await _pumpChatDetail(
            tester,
            api,
            material: material,
            platform: platform,
          );
          host.setKeyboardInset(300);
          tester
              .widget<MessageInput>(find.byType(MessageInput))
              .onPanelModeChanged(InputPanelMode.keyboard);
          await tester.pumpAndSettle();
          tester
              .widget<MessageInput>(find.byType(MessageInput))
              .onPanelModeChanged(InputPanelMode.emoji);
          host.setKeyboardInset(0);
          await _keyboardAnimation(tester, animating: false, height: 0);
          await tester.pumpAndSettle();
          tester
              .state<MessageInputState>(find.byType(MessageInput))
              .showKeyboard();
          await tester.pumpAndSettle();
          expect(
            tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
            300,
            reason: 'previous hidden completion must not finish a new opening',
          );
          await _keyboardAnimation(tester, animating: true);
          await tester.pump();
          await _keyboardAnimation(tester, animating: false, height: 0);
          await tester.pumpAndSettle();
          expect(
            tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
            0,
          );
          expect(_composerBottomOffset(tester), 0);
        },
      );
    }
    testWidgets(
      'iOS completion releases a shorter picker handoff ($material)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final host = await _pumpChatDetail(
          tester,
          api,
          material: material,
          platform: TargetPlatform.iOS,
        );
        host.setKeyboardInset(300);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        await tester.pumpAndSettle();
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.emoji);
        host.setKeyboardInset(0);
        await tester.pumpAndSettle();
        tester
            .state<MessageInputState>(find.byType(MessageInput))
            .showKeyboard();
        await tester.pump();
        await _keyboardAnimation(tester, animating: true);
        host.setKeyboardInset(100);
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(microseconds: 8333));
        }
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
          greaterThan(0),
        );
        await _keyboardAnimation(tester, animating: false, height: 180);
        await tester.pump(const Duration(microseconds: 8333));
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
          greaterThan(0),
        );
        host.setKeyboardInset(180);
        await tester.pumpAndSettle();
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
          0,
        );
        await _keyboardAnimation(tester, animating: true);
        host.setKeyboardInset(0);
        await _keyboardAnimation(tester, animating: false, height: 0);
        await tester.pumpAndSettle();
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).panelMode,
          InputPanelMode.none,
        );
      },
    );
    testWidgets(
      'keyboard handoff follows insets without a trailing animation ($material)',
      (tester) async {
        final host = await _pumpChatDetail(tester, api, material: material);
        host.setKeyboardInset(300);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        await tester.pumpAndSettle();
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.emoji);
        await tester.pump();
        final stableY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
        for (final inset in [250.0, 200.0, 100.0, 50.0, 0.0]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(stableY, 1),
            reason:
                'keyboard hide inset=$inset must not add a second animation',
          );
        }
        await tester.pumpAndSettle();
        tester
            .state<MessageInputState>(find.byType(MessageInput))
            .showKeyboard();
        await tester.pump();
        await _keyboardAnimation(tester, animating: true);
        host.setKeyboardInset(100);
        await tester.pump(const Duration(microseconds: 8333));
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(microseconds: 8333));
        }
        expect(
          tester.getTopLeft(find.byType(ComposerTextField)).dy,
          closeTo(stableY, 1),
          reason: 'a pause at an intermediate keyboard height is not animation completion',
        );
        await _keyboardAnimation(tester, animating: false, height: 180);
        await tester.pump(const Duration(microseconds: 8333));
        expect(
          tester.getTopLeft(find.byType(ComposerTextField)).dy,
          closeTo(stableY, 1),
          reason: 'native completion must wait for matching Flutter insets',
        );
        host.setKeyboardInset(180);
        await tester.pump(const Duration(microseconds: 8333));
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(microseconds: 8333));
        }
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).pickerHeight,
          0,
          reason: 'short keyboard must not leave a 160ms picker tail',
        );
        expect(_composerBottomOffset(tester), 180);
        expect(
          tester.getTopLeft(find.byType(ComposerTextField)).dy,
          closeTo(stableY + 120, 1),
          reason:
              'short keyboard completion must not animate the residual panel',
        );
        final keyboardY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
        for (final inset in [240.0, 300.0, 360.0]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(keyboardY - (inset - 180), 1),
          );
        }
        // A superseded post-frame focus request must not reopen the IME.
        final input = tester.widget<MessageInput>(find.byType(MessageInput));
        input.onPanelModeChanged(InputPanelMode.none);
        await tester.pumpAndSettle();
        input.onPanelModeChanged(InputPanelMode.keyboard);
        await tester.pump();
        input.onPanelModeChanged(InputPanelMode.emoji);
        await tester.pump();
        host.setKeyboardInset(0);
        await tester.pumpAndSettle();
        expect(
          tester.widget<MessageInput>(find.byType(MessageInput)).panelMode,
          InputPanelMode.emoji,
        );
        final editable = tester.widget<EditableText>(
          find.descendant(
            of: find.byType(ComposerTextField),
            matching: find.byType(EditableText),
          ),
        );
        expect(editable.focusNode.hasFocus, isFalse);
      },
    );

    for (final mode in [InputPanelMode.attachment, InputPanelMode.emoji]) {
      testWidgets(
        'picker open and close keep intermediate animation frames ($material, $mode)',
        (tester) async {
          await _pumpChatDetail(tester, api, material: material);
          final host = tester.widget<MessageInput>(find.byType(MessageInput));
          final closedY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          host.onPanelModeChanged(mode);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final openingY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          expect(
            openingY,
            greaterThan(closedY - host.pickerBaseHeight + 1),
            reason: 'opening must not jump straight to full height',
          );
          expect(openingY, lessThan(closedY - 1));
          await tester.pumpAndSettle();
          final openedY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          host.onPanelModeChanged(InputPanelMode.none);
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          final closingY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          expect(closingY, greaterThan(openedY + 1));
          expect(
            closingY,
            lessThan(closedY - 1),
            reason: 'closing must not jump straight to zero height',
          );
          await tester.pumpAndSettle();
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(closedY, 1),
          );
        },
      );
    }
    testWidgets(
      'keyboard inset ticks reuse visible message content (material=$material)',
      (tester) async {
        api.messages = List.generate(30, (index) => _textMessage('ime-$index'));
        final host = await _pumpChatDetail(tester, api, material: material);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        await tester.pumpAndSettle();
        final rowsBefore = {
          for (final row in tester.widgetList<MessageGroupWidget>(
            find.byType(MessageGroupWidget),
          ))
            row.key: row,
        };
        final retainedElements = <Element>{
          ...find.byType(MessageGroupWidget).evaluate(),
          ...find.byType(TimelineTextBubble).evaluate(),
        };
        var retainedRows = 0;
        var contentBuilds = 0;
        final previousRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousRebuild?.call(element, builtOnce);
          // builtOnce is only maintained when rebuild logging is enabled.
          // Count existing content directly, excluding newly visible rows.
          if (retainedElements.contains(element)) contentBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousRebuild);
        for (final inset in [
          24.0,
          48.0,
          72.0,
          96.0,
          120.0,
          96.0,
          72.0,
          48.0,
          24.0,
        ]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
          expect(
            MediaQuery.viewInsetsOf(tester.element(find.byType(MessageInput)))
                .bottom,
            inset,
          );
          for (final row in tester.widgetList<MessageGroupWidget>(
            find.byType(MessageGroupWidget),
          )) {
            if (rowsBefore.containsKey(row.key)) {
              retainedRows++;
              expect(
                identical(row, rowsBefore[row.key]),
                isTrue,
                reason: 'keyboard geometry must not recreate message content',
              );
            }
          }
        }
        expect(retainedRows, greaterThan(0));
        expect(contentBuilds, 0);
        debugOnRebuildDirtyWidget = previousRebuild;
        host.container.read(messageCacheProvider(_roomId).notifier).value = [
          for (final message in api.messages)
            _textMessage(message.id, content: 'Updated message'),
        ];
        await tester.pump();
        final updatedRows = tester
            .widgetList<MessageGroupWidget>(find.byType(MessageGroupWidget))
            .toList();
        expect(
          updatedRows.any(
            (row) => row.group.messages.any(
              (message) => message.content == 'Updated message',
            ),
          ),
          isTrue,
          reason: 'row reuse must not hide message updates',
        );
        await host.container
            .read(chatVisualSettingsProvider.notifier)
            .setStickyAvatarsEnabled(false);
        await tester.pump();
        expect(
          tester
              .widgetList<MessageGroupWidget>(find.byType(MessageGroupWidget))
              .every((row) => !row.showAvatar),
          isTrue,
          reason: 'presentation changes must invalidate retained row content',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
    testWidgets(
      'plain IME motion reuses composer content (material=$material)',
      (tester) async {
        final host = await _pumpChatDetail(tester, api, material: material);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        host.setKeyboardInset(50);
        await tester.pumpAndSettle();
        final input = tester.widget<MessageInput>(find.byType(MessageInput));
        var inputBuilds = 0;
        final previous = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previous?.call(element, builtOnce);
          if (element.widget is MessageInput) inputBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previous);
        for (final inset in [100.0, 200.0, 300.0, 200.0, 100.0, 50.0]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
          expect(
            identical(
              tester.widget<MessageInput>(find.byType(MessageInput)),
              input,
            ),
            isTrue,
          );
          expect(_composerBottomOffset(tester), inset);
        }
        expect(inputBuilds, 0);
        debugOnRebuildDirtyWidget = previous;
        await tester.enterText(
          find.byType(EditableText).first,
          'still editable',
        );
        await tester.pump();
        expect(find.text('still editable'), findsOneWidget);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.emoji);
        await tester.pump();
        expect(
          tester
              .widget<ComposerPickerPanel>(find.byType(ComposerPickerPanel))
              .height,
          300,
          reason:
              'opening the picker must use the latest remembered IME height',
        );
      },
    );
    testWidgets(
      'keyboard inset ticks reuse sticker panel (material=$material)',
      (tester) async {
        final host = await _pumpChatDetail(tester, api, material: material);
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.emoji);
        await tester.pumpAndSettle();
        tester
            .widget<ComposerPickerPanel>(find.byType(ComposerPickerPanel))
            .onTabChanged(ComposerPickerTab.sticker);
        await tester.pumpAndSettle();
        tester
            .widget<MessageInput>(find.byType(MessageInput))
            .onPanelModeChanged(InputPanelMode.keyboard);
        await tester.pump();
        final panel = tester.widget<ComposerPickerPanel>(
          find.byType(ComposerPickerPanel),
        );
        var panelBuilds = 0;
        final previousRebuild = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          previousRebuild?.call(element, builtOnce);
          if (element.widget is ComposerPickerPanel ||
              element.widget is StickerPackPanel) {
            panelBuilds++;
          }
        };
        addTearDown(() => debugOnRebuildDirtyWidget = previousRebuild);
        for (final inset in [
          24.0,
          48.0,
          72.0,
          96.0,
          120.0,
          96.0,
          72.0,
          48.0,
          24.0,
        ]) {
          host.setKeyboardInset(inset);
          await tester.pump(const Duration(microseconds: 8333));
          expect(
            identical(
              tester.widget<ComposerPickerPanel>(
                find.byType(ComposerPickerPanel),
              ),
              panel,
            ),
            isTrue,
            reason: 'keyboard motion must not recreate the sticker panel',
          );
        }
        expect(panelBuilds, 0);
        debugOnRebuildDirtyWidget = previousRebuild;
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
    for (final mode in [InputPanelMode.attachment, InputPanelMode.emoji]) {
      testWidgets(
        'picker height ticks reuse chat and panel widgets (material=$material, mode=$mode)',
        (tester) async {
          api.messages = List.generate(
            30,
            (index) => _textMessage('perf-$index'),
          );
          await _pumpChatDetail(tester, api, material: material);
          final host = tester.widget<MessageInput>(find.byType(MessageInput));
          host.onPanelModeChanged(mode);
          await tester.pumpAndSettle();
          final panelFinder = mode == InputPanelMode.attachment
              ? find.byKey(ValueKey('attachment_picker_${_userId}_$_roomId'))
              : find.byType(ComposerPickerPanel);
          if (mode == InputPanelMode.emoji) {
            tester
                .widget<ComposerPickerPanel>(panelFinder)
                .onTabChanged(ComposerPickerTab.sticker);
            await tester.pumpAndSettle();
          }
          final panel = tester.widget(panelFinder);
          final input = tester.widget<MessageInput>(find.byType(MessageInput));
          final before = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          final rowsBefore = {
            for (final row in tester.widgetList<MessageGroupWidget>(
              find.byType(MessageGroupWidget),
            ))
              row.key: row,
          };
          for (var tick = 1; tick <= 12; tick++) {
            input.onPickerHeightChanged(input.pickerBaseHeight + tick * 8);
            await tester.pump(const Duration(microseconds: 8333));
          }
          final after = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          var retainedRows = 0;
          for (final row in tester.widgetList<MessageGroupWidget>(
            find.byType(MessageGroupWidget),
          )) {
            if (rowsBefore.containsKey(row.key)) {
              retainedRows++;
              expect(
                identical(row, rowsBefore[row.key]),
                isTrue,
                reason: "height-only animation must not rebuild visible message rows",
              );
            }
          }
          expect(retainedRows, greaterThan(0));

          expect(
            identical(
              tester.widget<MessageInput>(find.byType(MessageInput)),
              input,
            ),
            isTrue,
            reason: '120Hz sheet ticks must not rebuild the chat/provider host',
          );
          expect(
            identical(tester.widget(panelFinder), panel),
            isTrue,
            reason: 'height-only updates must reuse the expensive panel child',
          );
          expect(before - after, closeTo(96, 1));
          await tester.pumpAndSettle();
          expect(
            identical(
              tester.widget<MessageInput>(find.byType(MessageInput)),
              input,
            ),
            isTrue,
          );
          input.onPickerHeightChanged(input.pickerBaseHeight);
          await tester.pump();
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(before, 1),
          );
          final galleryFinder = find.byType(AttachmentMediaFallback);
          final gallery = mode == InputPanelMode.attachment
              ? tester.widget(galleryFinder)
              : null;
          final sheet = tester.widget<DraggableScrollableSheet>(
            find.descendant(
              of: panelFinder,
              matching: find.byType(DraggableScrollableSheet),
            ),
          );
          sheet.controller!.jumpTo(0.9);
          await tester.pump();
          expect(
            tester.getSize(panelFinder).height,
            closeTo(input.pickerMaxHeight * 0.9, 1),
            reason: "picker content height must follow the expanded viewport",
          );
          if (gallery != null) {
            expect(
              identical(tester.widget(galleryFinder), gallery),
              isTrue,
              reason: "gallery content must not rebuild on sheet extent notifications",
            );
          }
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(
              before - (input.pickerMaxHeight * 0.9 - input.pickerBaseHeight),
              1,
            ),
          );
          expect(
            identical(
              tester.widget<MessageInput>(find.byType(MessageInput)),
              input,
            ),
            isTrue,
          );
          final collapse = sheet.controller!.animateTo(
            sheet.minChildSize,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOutCubic,
          );
          await tester.pump();
          var lastY = tester.getTopLeft(find.byType(ComposerTextField)).dy;
          for (var frame = 0; frame < 24; frame++) {
            await tester.pump(const Duration(microseconds: 8333));
            final contentHeight = tester.getSize(panelFinder).height;
            expect(
              contentHeight,
              closeTo(sheet.controller!.pixels, 1),
              reason: "content and sheet must stay aligned throughout collapse",
            );
            final y = tester.getTopLeft(find.byType(ComposerTextField)).dy;
            expect(
              y,
              greaterThanOrEqualTo(lastY - 0.5),
              reason: "collapsing must not reverse into expansion",
            );
            lastY = y;
          }
          await collapse;
          await tester.pumpAndSettle();
          expect(
            tester.getSize(panelFinder).height,
            closeTo(input.pickerBaseHeight, 1),
          );
          expect(
            tester.getTopLeft(find.byType(ComposerTextField)).dy,
            closeTo(before, 1),
            reason:
                "settling after collapse must not expand the viewport again",
          );
          input.onPanelModeChanged(InputPanelMode.none);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    're-tapping composer after closing keyboard mid-inset does not flash-cancel IME',
    (tester) async {
      final host = await _pumpChatDetail(tester, api, material: true);

      // Open keyboard and raise insets.
      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      host.setKeyboardInset(300);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 300);

      // Dismiss panel via system back while keyboard inset is still > 0,
      // then finish dropping insets to 0 (simulating Android IME close animation).
      await tester.binding.handlePopRoute();
      await tester.pump();
      host.setKeyboardInset(0);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 0);

      // Re-tap input while viewInsets.bottom is still 0 before Android raises IME.
      host.textInputMethods.clear();
      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      await tester.pump();

      expect(
        host.textInputMethods.contains('TextInput.hide'),
        isFalse,
        reason: 'stale _keyboardWasVisible must not hide the opening IME',
      );

      // As Android raises the keyboard, composer bottom offset must follow it.
      host.setKeyboardInset(140);
      await tester.pump();
      expect(_composerBottomOffset(tester), 140);

      host.setKeyboardInset(300);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 300);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'closing attachment panel after caption IME does not poison next keyboard tap',
    (tester) async {
      final host = await _pumpChatDetail(tester, api, material: false);

      // Open attachment panel and simulate keyboard inset inside attachment caption.
      await tester.tap(find.byIcon(Icons.add_rounded));
      await tester.pumpAndSettle();
      host.setKeyboardInset(280);
      await tester.pump();

      // Dismiss attachment panel before insets finish animating to 0.
      await tester.binding.handlePopRoute();
      await tester.pump();
      host.setKeyboardInset(0);
      await tester.pumpAndSettle();

      host.textInputMethods.clear();
      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      await tester.pump();

      expect(host.textInputMethods.contains('TextInput.hide'), isFalse);
      host.setKeyboardInset(290);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 290);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'system IME dismissal still collapses keyboard mode and allows re-opening',
    (tester) async {
      final host = await _pumpChatDetail(tester, api, material: true);

      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      host.setKeyboardInset(300);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 300);

      // Android IME back/down button drops insets to 0 while mode was keyboard.
      host.textInputMethods.clear();
      host.setKeyboardInset(0);
      await tester.pump();
      await tester.pumpAndSettle();
      expect(host.textInputMethods, contains('TextInput.hide'));

      // Tapping composer again opens the keyboard cleanly.
      host.textInputMethods.clear();
      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      await tester.pump();
      expect(host.textInputMethods.contains('TextInput.hide'), isFalse);
      host.setKeyboardInset(300);
      await tester.pumpAndSettle();
      expect(_composerBottomOffset(tester), 300);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'reply from message menu restores composer focus and keyboard when menu stole focus',
    (tester) async {
      final host = await _pumpChatDetail(tester, api, material: true);

      await tester.tap(find.byType(ComposerTextField));
      await tester.pump();
      host.setKeyboardInset(300);
      await tester.pumpAndSettle();

      // Long-press a message to open TimelineMessageMenu, which steals focus.
      await tester.longPress(find.text('Hello \$m1'));
      await tester.pumpAndSettle();

      host.textInputMethods.clear();
      await tester.tap(find.text('回复'));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(host.textInputMethods, contains('TextInput.show'));
      expect(_composerBottomOffset(tester), 300);
      final editable = tester.state<EditableTextState>(
        find.descendant(
          of: find.byType(ComposerTextField),
          matching: find.byType(EditableText),
        ),
      );
      expect(editable.widget.focusNode.hasFocus, isTrue);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
