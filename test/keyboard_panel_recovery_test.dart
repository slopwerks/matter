import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/chat_detail_page.dart';
import 'package:matter/pages/chat/composer/composer_text_field.dart';
import 'package:matter/pages/chat/message_input.dart';
import 'package:matter/pages/chat/message_group.dart';
import 'package:matter/pages/chat/composer_picker_panel.dart';
import 'package:matter/pages/chat/attachment_media_gallery.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart' show stickerPacksProvider;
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

rust.ChatMessage _textMessage(String id) => rust.ChatMessage(
  id: id,
  senderId: '@bob:example.org',
  senderName: 'Bob',
  content: 'Hello $id',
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
}) async {
  tester.view.physicalSize = const Size(420, 820);
  tester.view.devicePixelRatio = 1.0;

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
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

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
              theme: neuTestTheme(
                dark: false,
                material: material,
              ).copyWith(platform: TargetPlatform.android),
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
