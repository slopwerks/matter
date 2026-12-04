import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/composer/composer_draft_controller.dart';
import 'package:matter/pages/chat/composer/composer_send.dart';
import 'package:matter/pages/chat/composer/composer_send_controller.dart';
import 'package:matter/pages/chat/composer/composer_tools_controller.dart';
import 'package:matter/pages/chat/latest_message_control.dart';
import 'package:matter/pages/chat/markdown_composer_page.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/composer_draft_store.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

const _key = (userId: '@me:example.org', roomId: '!room:example.org');
const _message = rust.ChatMessage(
  id: r'$original',
  senderId: '@me:example.org',
  senderName: 'Me',
  content: 'original',
  mentionedUserIds: [],
  mentionsRoom: false,
  timestamp: '1',
  isMe: true,
  msgType: rust.MessageType.text,
  isEdited: false,
  editHistory: [],
  reactions: [],
  readers: [],
  totalMembers: 2,
);

class _Api implements RustLibApi {
  late Completer<String> pending;

  @override
  Future<String> crateApiMatrixSendMessage({
    required String accountUserId,
    required String roomId,
    required rust.FormattedMessageInput message,
  }) => pending.future;

  @override
  Future<String> crateApiMatrixEditMessage({
    required String accountUserId,
    required String roomId,
    required String eventId,
    required rust.FormattedMessageInput message,
    required List<String> previousMentionedUserIds,
    required bool previousMentionsRoom,
  }) => pending.future;

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('${invocation.memberName}');
}

void main() {
  final api = _Api();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);

  testWidgets(
    'detached markdown callbacks remain invalid after removal and login',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
      final store = ComposerDraftStore();
      final container = ProviderContainer(
        overrides: [composerDraftStoreProvider.overrideWithValue(store)],
      );
      container.read(activeUserIdProvider.notifier).value = _key.userId;
      final text = TextEditingController(text: 'old');
      final hostVisible = ValueNotifier(true);
      late ComposerToolsController tools;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: neuTestTheme(),
            home: Scaffold(
              body: ValueListenableBuilder<bool>(
                valueListenable: hostVisible,
                builder: (_, visible, _) => visible
                    ? Consumer(
                        builder: (context, ref, _) {
                          tools = ComposerToolsController(
                            ref: ref,
                            draftKey: _key,
                            context: () => context,
                            isMounted: () => context.mounted,
                            textController: text,
                            totalMembers: () => 2,
                            isDesktop: () => true,
                            keyboardMouse: () => true,
                            sourceLoading: () => false,
                            hidePanel: () {},
                            showKeyboard: () {},
                            onChanged: () {},
                            onTyping: (_) {},
                            sendText: (_, {onDetachedError}) async =>
                                throw StateError('removed host'),
                            resolveSendPresentation: () =>
                                MessageSendPresentation.quiet,
                            onMessageQueued: (_, _) {},
                            onMessageSent: (_, _) {},
                          );
                          return const SizedBox();
                        },
                      )
                    : const SizedBox(),
              ),
            ),
          ),
        ),
      );
      final opened = tools.openMarkdownComposer();
      await tester.pumpAndSettle();
      final page = tester.widget<MarkdownComposerPage>(
        find.byType(MarkdownComposerPage),
      );
      final routeRef = (tester.state(
        find.byType(MarkdownComposerPage),
      ) as ConsumerState).ref;
      hostVisible.value = false;
      await tester.pump();
      expect(await store.flush(), isTrue);
      await store.clearForUser(_key.userId);
      final reset = Provider(
        (ref) =>
            () => clearAccountComposerStateFromRef(ref, _key.userId),
      );
      container.read(reset)();
      store.resumeUser(_key.userId);
      container.read(messageDraftProvider(_key).notifier).value = 'new login';
      page.onDraftChanged!('old detached edit');
      expect(await page.onSend('old detached edit', routeRef), isFalse);
      page.onTyping!(false);
      Navigator.of(tester.element(find.byType(MarkdownComposerPage)))
          .pop(const MarkdownComposerResult(text: 'late close', sent: false));
      await tester.pumpAndSettle();
      await opened;
      expect(container.read(messageDraftProvider(_key)), 'new login');
      await tester.pumpWidget(const SizedBox());
      text.dispose();
      hostVisible.dispose();
      container.dispose();
      await store.flush();
      store.dispose();
    },
  );

  for (final editing in [false, true]) {
    for (final fail in [false, true]) {
      for (final inline in [false, true]) {
        testWidgets(
          'removed account during editing=$editing failure=$fail inline=$inline',
          (tester) async {
            FlutterSecureStorage.setMockInitialValues({});
            SharedPreferences.setMockInitialValues({});
            api.pending = Completer<String>();
            final store = ComposerDraftStore();
            final container = ProviderContainer(
              overrides: [composerDraftStoreProvider.overrideWithValue(store)],
            );
            container.read(activeUserIdProvider.notifier).value = _key.userId;
            if (editing) {
              container.read(editingMessageProvider(_key).notifier).value =
                  _message;
            }
            final text = TextEditingController(text: 'draft');
            late WidgetRef widgetRef;
            late ComposerSendController sender;
            await tester.pumpWidget(
              UncontrolledProviderScope(
                container: container,
                child: MaterialApp(
                  home: Scaffold(
                    body: Consumer(
                      builder: (context, ref, _) {
                        widgetRef = ref;
                        ref.watch(replyingToProvider(_key));
                        ref.watch(editingSendInFlightProvider(_key));
                        ref.watch(localOutgoingMessagesProvider(_key));
                        sender = ComposerSendController(
                          ref: ref,
                          draftKey: _key,
                          context: () => context,
                          isMounted: () => context.mounted,
                          textController: text,
                          textFieldKey: GlobalKey(),
                          totalMembers: () => 2,
                          sourceLoading: () => false,
                          composerOpen: () => true,
                          shouldRestoreKeyboard: () => false,
                          showKeyboard: () {},
                          stopTyping: () {},
                          onChanged: () {},
                          resolveSendPresentation: () =>
                              MessageSendPresentation.quiet,
                          onMessageQueued: (_, _) {},
                          onMessageSent: (_, _) {},
                        );
                        return const SizedBox();
                      },
                    ),
                  ),
                ),
              ),
            );
            final sending = inline
                ? sender.sendText('draft')
                : sendDraftText(
                    widgetRef,
                    roomId: _key.roomId,
                    draftKey: _key,
                    rawText: 'draft',
                    totalMembers: 2,
                    composerHoldsDraft: true,
                    refreshContainer: container,
                  );
            final reset = Provider(
              (ref) => () {
                clearAccountComposerStateFromRef(ref, _key.userId);
              },
            );
            container.read(activeUserIdProvider.notifier).value = null;
            container.read(reset)();
            await tester.pump();
            if (fail) {
              api.pending.completeError(StateError('offline'));
            } else {
              api.pending.complete(r'$sent');
            }
            expect(await sending, !fail);
            expect(container.read(messageDraftProvider(_key)), isEmpty);
            expect(container.read(replyingToProvider(_key)), isNull);
            expect(container.read(editingSendInFlightProvider(_key)), isNull);
            expect(
              container.read(localOutgoingMessagesProvider(_key)),
              isEmpty,
            );
            await tester.pumpWidget(const SizedBox());
            text.dispose();
            container.dispose();
            await store.flush();
            store.dispose();
          },
        );
      }
    }
  }
}
