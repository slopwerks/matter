import 'dart:async';
import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:matter/features/markdown/markdown_source_store.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/connection_provider.dart';
import 'package:matter/providers/hidden_rooms_provider.dart';
import 'package:matter/providers/message_cache_persistence.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';

class _FakeRustApi implements RustLibApi {
  final syncEvents = StreamController<rust.SyncEvent>.broadcast();
  final typingEvents = StreamController<rust.TypingNotification>.broadcast();
  int ignoredUsersCalls = 0;
  List<String> ignoredUsers = const [];
  bool ignoredUsersFromServer = true;
  Object? ignoredUsersError;
  Completer<List<String>>? pendingIgnoredUsers;
  int getMessagesCalls = 0;
  int markRoomAsReadCalls = 0;
  bool? lastMarkReadExplicit;
  int chatRoomsCalls = 0;
  List<String>? chatRoomsIgnoredFilter;
  bool? chatRoomsAuthoritative;
  int ungroupedRoomsCalls = 0;
  int spaceChildrenCalls = 0;
  int knockRequestsCalls = 0;
  int membersCalls = 0;
  int contactsCalls = 0;
  Completer<List<rust.ChatMessage>>? pendingMessages;
  Completer<List<rust.ChatRoom>>? pendingChatRooms;
  List<rust.ChatRoom> chatRooms = const [];
  List<rust.Contact> contacts = const [];

  rust.ConnectionStatus connectionStatus = rust.ConnectionStatus.connected;
  Object? profileError;

  @override
  rust.ConnectionStatus crateApiMatrixGetConnectionStatus() => connectionStatus;

  @override
  Future<rust.UserProfile> crateApiMatrixGetProfile() async {
    if (profileError case final error?) throw error;
    return const rust.UserProfile(
      userId: '@alice:example.org',
      displayName: 'Alice',
    );
  }

  @override
  Future<rust.IgnoredUsers> crateApiMatrixGetIgnoredUsers() async {
    ignoredUsersCalls++;
    if (ignoredUsersError case final error?) throw error;
    final pending = pendingIgnoredUsers;
    if (pending != null) {
      return rust.IgnoredUsers(
        userIds: await pending.future,
        fromServer: ignoredUsersFromServer,
      );
    }
    return rust.IgnoredUsers(
      userIds: ignoredUsers,
      fromServer: ignoredUsersFromServer,
    );
  }

  @override
  Future<List<rust.ChatMessage>> crateApiMatrixGetMessages({
    required String roomId,
  }) {
    getMessagesCalls++;
    return pendingMessages?.future ?? Future.value(const []);
  }

  @override
  Future<bool> crateApiMatrixIsRoomEncrypted({required String roomId}) async =>
      false;

  @override
  Future<bool> crateApiMatrixMarkRoomAsRead({
    required String accountUserId,
    required String roomId,
    required bool explicit,
  }) async {
    markRoomAsReadCalls++;
    lastMarkReadExplicit = explicit;
    return true;
  }

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetChatRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) {
    chatRoomsCalls++;
    chatRoomsIgnoredFilter = ignoredUserIds;
    chatRoomsAuthoritative = authoritative;
    return pendingChatRooms?.future ?? Future.value(chatRooms);
  }

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetUngroupedRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async {
    ungroupedRoomsCalls++;
    return const [];
  }

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetSpaceChildren({
    required String spaceId,
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async {
    spaceChildrenCalls++;
    return const [];
  }

  @override
  Future<List<rust.KnockRequest>> crateApiMatrixGetRoomKnockRequests({
    required String roomId,
  }) async {
    knockRequestsCalls++;
    return const [];
  }

  @override
  Future<List<rust.Contact>> crateApiMatrixGetRoomMembers({
    required String roomId,
  }) async {
    membersCalls++;
    return const [];
  }

  @override
  Future<List<rust.Contact>> crateApiMatrixGetContacts() async {
    contactsCalls++;
    return contacts;
  }

  Completer<String>? pendingSend;

  @override
  Future<String> crateApiMatrixSendMessage({
    required String accountUserId,
    required String roomId,
    required rust.FormattedMessageInput message,
  }) {
    final pending = pendingSend ??= Completer<String>();
    return pending.future;
  }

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

Future<WidgetRef> _captureRef(WidgetTester tester) async {
  WidgetRef? ref;
  await tester.pumpWidget(
    ProviderScope(
      child: Consumer(
        builder: (context, r, _) {
          ref = r;
          return Container();
        },
      ),
    ),
  );
  return ref!;
}

rust.ChatMessage _message(String id, String timestamp) => rust.ChatMessage(
  id: id,
  senderId: '@alice:example.org',
  senderName: 'Alice',
  content: id,
  mentionedUserIds: const [],
  mentionsRoom: false,
  timestamp: timestamp,
  isMe: false,
  msgType: rust.MessageType.text,
  isEdited: false,
  editHistory: const [],
  reactions: const [],
  readers: const [],
  totalMembers: 2,
);

rust.ChatRoom _room(
  String id, {
  String name = 'Room',
  bool isEncrypted = false,
}) => rust.ChatRoom(
  id: id,
  name: name,
  lastMessage: '',
  lastMessageTime: '0',
  lastEventId: '',
  unreadCount: 0,
  isMarkedUnread: false,
  roomType: 'group',
  isEncrypted: isEncrypted,
  isMuted: false,
  roomState: 'joined',
);

final _refreshMessagesRefProvider = FutureProvider.family<void, String>(
  (ref, roomId) => refreshMessagesRef(ref, roomId),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FakeRustApi rustApi;

  setUpAll(() {
    rustApi = _FakeRustApi();
    RustLib.initMock(api: rustApi);
  });

  tearDownAll(() async {
    await rustApi.syncEvents.close();
    await rustApi.typingEvents.close();
    RustLib.dispose();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // The ignore-list globals are process-wide; drop leftovers from earlier
    // tests so a stale confirmed list cannot leak into the next account
    // snapshot read.
    resetIgnoredListAccountState('@alice:example.org');
    rustApi.connectionStatus = rust.ConnectionStatus.connected;
    rustApi.profileError = null;
    rustApi.ignoredUsersCalls = 0;
    rustApi.ignoredUsers = const [];
    rustApi.ignoredUsersFromServer = true;
    rustApi.ignoredUsersError = null;
    rustApi.pendingIgnoredUsers = null;
    rustApi.getMessagesCalls = 0;
    rustApi.markRoomAsReadCalls = 0;
    rustApi.lastMarkReadExplicit = null;
    rustApi.chatRooms = const [];
    rustApi.pendingChatRooms = null;
    rustApi.chatRoomsCalls = 0;
    rustApi.chatRoomsIgnoredFilter = null;
    rustApi.chatRoomsAuthoritative = null;
    rustApi.ungroupedRoomsCalls = 0;
    rustApi.spaceChildrenCalls = 0;
    rustApi.knockRequestsCalls = 0;
    rustApi.membersCalls = 0;
    rustApi.contactsCalls = 0;
    rustApi.contacts = const [];
    rustApi.pendingSend = null;
    rustApi.pendingMessages = null;
  });

  group('clearActiveSessionState', () {
    testWidgets('resets session-related providers', (tester) async {
      final ref = await _captureRef(tester);

      ref.read(isLoggedInProvider.notifier).value = true;
      ref.read(currentUserProvider.notifier).value = const CurrentUser(
        id: '@alice:example.org',
        displayName: 'Alice',
        homeserver: 'https://example.org',
      );
      ref.read(currentAccessTokenProvider.notifier).value = 'token';
      ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';
      ref.read(connectionProvider.notifier).value =
          AppConnectionState.connected;

      clearActiveSessionState(ref);

      expect(ref.read(isLoggedInProvider), isFalse);
      expect(ref.read(currentUserProvider), isNull);
      expect(ref.read(currentAccessTokenProvider), isNull);
      expect(ref.read(activeUserIdProvider), isNull);
      expect(ref.read(connectionProvider), AppConnectionState.disconnected);
    });

    testWidgets('can mark session ready when requested', (tester) async {
      final ref = await _captureRef(tester);

      clearActiveSessionState(ref, markSessionReady: true);

      expect(ref.read(sessionReadyProvider), isTrue);
    });

    testWidgets('drops ignore-list freshness of the outgoing account', (
      tester,
    ) async {
      final ref = await _captureRef(tester);
      ref.read(sessionReadyProvider.notifier).value = true;
      ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';

      // A completed server fetch marks the list confirmed.
      await ref.read(chatRoomsProvider.future);
      expect(rustApi.chatRoomsAuthoritative, isTrue);

      // Tearing the session down (logout, account switch) must drop that
      // freshness: the sync subscription is stopped while the session is
      // down, so the demoting event can be missed across a re-login.
      clearActiveSessionState(ref);

      ref.read(sessionReadyProvider.notifier).value = true;
      ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';
      await ref.read(chatRoomsProvider.future);
      await tester.pump();

      expect(rustApi.chatRoomsAuthoritative, isFalse);
    });

    testWidgets(
      're-establishing a session drops leftover ignore-list freshness',
      (tester) async {
        final ref = await _captureRef(tester);
        ref.read(sessionReadyProvider.notifier).value = true;
        ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';

        // A completed server fetch marks the list confirmed.
        await ref.read(chatRoomsProvider.future);
        expect(rustApi.chatRoomsAuthoritative, isTrue);

        // Account switch (and its rollback) funnels through
        // applyActiveSessionState. The confirmed list from the previous
        // session must not survive: cross-device changes that landed while
        // the session was down were never demoted. Hold the revalidation so
        // the post-switch state is observed deterministically.
        rustApi.pendingIgnoredUsers = Completer<List<String>>();
        ref.read(sessionReadyProvider.notifier).value = false;
        await applyActiveSessionState(
          ref,
          userId: '@alice:example.org',
          displayName: 'Alice',
          homeserver: 'https://example.org',
        );
        ref.read(sessionReadyProvider.notifier).value = true;
        await ref.read(chatRoomsProvider.future);
        await tester.pump();
        expect(rustApi.chatRoomsAuthoritative, isFalse);

        // Revalidation confirms the list again.
        rustApi.pendingIgnoredUsers!.complete(const []);
        await tester.pump();
        await ref.read(chatRoomsProvider.future);
        await tester.pump();
        expect(rustApi.chatRoomsAuthoritative, isTrue);
      },
    );
  });

  group('invalidateSessionCollections', () {
    testWidgets('resets room-local optimistic state', (tester) async {
      final ref = await _captureRef(tester);
      const roomId = '!room:example.org';
      ref
          .read(roomUnreadOverrideProvider(roomId).notifier)
          .value = const RoomUnreadOverride(
        unread: true,
        baselineUnreadCount: 0,
        baselineMarkedUnread: false,
        baselineLastEventId: '0',
      );
      ref.read(roomAutoReadSuppressedProvider(roomId).notifier).value = true;

      invalidateSessionCollections(ref);
      await tester.pump();

      expect(ref.read(roomUnreadOverrideProvider(roomId)), isNull);
      expect(ref.read(roomAutoReadSuppressedProvider(roomId)), isFalse);
    });
  });

  testWidgets('contacts exclude ignored users', (tester) async {
    rustApi.ignoredUsers = const ['@ignored:example.org'];
    rustApi.contacts = const [
      rust.Contact(
        id: '@ignored:example.org',
        name: 'Ignored',
        status: 'offline',
      ),
      rust.Contact(
        id: '@visible:example.org',
        name: 'Visible',
        status: 'online',
      ),
    ];
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';

    final contacts = await container.read(contactsProvider.future);

    expect(contacts.map((contact) => contact.id), ['@visible:example.org']);
    expect(rustApi.contactsCalls, 1);
  });

  testWidgets('contacts restore unignored users', (tester) async {
    rustApi.ignoredUsers = const ['@ignored:example.org'];
    rustApi.contacts = const [
      rust.Contact(
        id: '@ignored:example.org',
        name: 'Ignored',
        status: 'offline',
      ),
      rust.Contact(
        id: '@visible:example.org',
        name: 'Visible',
        status: 'online',
      ),
    ];
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';

    var contacts = await container.read(contactsProvider.future);
    expect(contacts.map((contact) => contact.id), ['@visible:example.org']);

    // Unignore via the confirmed write-through path the management page uses.
    await persistIgnoredUserList('@alice:example.org', const {});
    rustApi.ignoredUsers = const [];
    container.invalidate(ignoredUserIdsProvider);
    await tester.pump();

    contacts = await container.read(contactsProvider.future);
    expect(contacts.map((contact) => contact.id), [
      '@ignored:example.org',
      '@visible:example.org',
    ]);

    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('contacts survive a failing ignore-list fetch', (tester) async {
    rustApi.ignoredUsersError = StateError('offline');
    rustApi.contacts = const [
      rust.Contact(
        id: '@ignored:example.org',
        name: 'Ignored',
        status: 'offline',
      ),
      rust.Contact(
        id: '@visible:example.org',
        name: 'Visible',
        status: 'online',
      ),
    ];
    final container = ProviderContainer();
    addTearDown(container.dispose);
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';

    // No persisted snapshot and a failing fetch: the contact list must not
    // go down with the ignore list (same degradation as _previewIgnoreFilter),
    // so the unfiltered contacts are served instead of an error.
    final contacts = await container.read(contactsProvider.future);

    expect(contacts.map((contact) => contact.id), [
      '@ignored:example.org',
      '@visible:example.org',
    ]);
    expect(rustApi.contactsCalls, 1);
  });

  testWidgets(
    'a retry completing after the page is disposed is not marked failed',
    (tester) async {
      // Regression: the old retry path wrapped the post-send local
      // bookkeeping (mark sent, timeline poll) in the same try as the send.
      // Leaving the page while the request was in flight made ref.read throw
      // there, so the catch restored the failed entry and rethrew — reporting
      // a message the server had already accepted as failed and inviting a
      // duplicate retry.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      const key = (
        roomId: '!retry-disposed:example.org',
        userId: '@alice:example.org',
      );
      final failedId = '${localOutgoingFailedPrefix}1';
      container.read(localOutgoingMessagesProvider(key).notifier).value = [
        LocalOutgoingMessage(
          message: _message(failedId, '0'),
          sourceImageUrl: null,
        ),
      ];

      WidgetRef? ref;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, r, _) {
              ref = r;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      final pendingSend = Completer<String>();
      rustApi.pendingSend = pendingSend;
      final retry = retryFailedLocalMessage(ref!, key, failedId);
      await tester.pump();

      // Leave the page while the retried send is still in flight.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      // The server accepts the message after the page is gone: the retry
      // must complete cleanly instead of restoring the failed entry and
      // rethrowing. The pending entry is dropped through the captured
      // notifier — the provider outlives the page, so a leftover entry
      // would resurface as a stuck "sending" bubble on the next visit,
      // while the echo renders as a normal message via sync.
      pendingSend.complete(r'$retried');
      await retry;
      expect(
        container
            .read(localOutgoingMessagesProvider(key))
            .map((message) => message.message.id),
        isEmpty,
      );
    },
  );

  testWidgets('a successful retry saves the original markdown source', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    const key = (
      roomId: '!retry-markdown:example.org',
      userId: '@alice:example.org',
    );
    const failedId = '${localOutgoingFailedPrefix}markdown';
    const eventId = r'$retried-markdown';
    const source = '| a | b |\n|---|---|\n| **one** | two |';
    const body = 'a | b\none | two';
    const formattedBody =
        '<table><tr><th>a</th><th>b</th></tr>'
        '<tr><td><strong>one</strong></td><td>two</td></tr></table>';
    container.read(activeUserIdProvider.notifier).value = key.userId;
    container.read(localOutgoingMessagesProvider(key).notifier).value = [
      LocalOutgoingMessage(
        message: rust.ChatMessage(
          id: failedId,
          senderId: key.userId,
          senderName: 'Alice',
          content: body,
          formattedBody: formattedBody,
          thumbnailSourceJson: '"mxc://example.org/retry-cover"',
          mentionedUserIds: const [],
          mentionsRoom: false,
          timestamp: '0',
          isMe: true,
          msgType: rust.MessageType.text,
          isEdited: false,
          editHistory: const [],
          reactions: const [],
          readers: const [],
          totalMembers: 2,
        ),
        markdownSource: source,
      ),
    ];

    WidgetRef? ref;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: Consumer(
          builder: (context, r, _) {
            ref = r;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final pendingSend = Completer<String>();
    rustApi.pendingSend = pendingSend;
    final retry = retryFailedLocalMessage(ref!, key, failedId);
    await tester.pump();
    expect(
      container
          .read(localOutgoingMessagesProvider(key))
          .single
          .message
          .thumbnailSourceJson,
      '"mxc://example.org/retry-cover"',
    );
    await tester.pumpWidget(const SizedBox.shrink());
    pendingSend.complete(eventId);
    await retry;

    expect(
      await const MarkdownSourceStore().load(
        userId: key.userId,
        roomId: key.roomId,
        eventId: eventId,
        body: body,
        formattedBody: formattedBody,
        allowPersistence: true,
      ),
      source,
    );
  });

  testWidgets('room-list events refresh every room collection', (tester) async {
    rustApi.chatRooms = [
      _room('!project-one:example.org', name: 'Project one'),
    ];
    final container = ProviderContainer();
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';
    final subscriptions = <ProviderSubscription<dynamic>>[
      container.listen(chatRoomsProvider, (_, _) {}, fireImmediately: true),
      container.listen(
        ungroupedRoomsProvider,
        (_, _) {},
        fireImmediately: true,
      ),
      container.listen(
        spaceChildrenProvider('!space:example.org'),
        (_, _) {},
        fireImmediately: true,
      ),
      container.listen(
        searchRoomsProvider('project'),
        (_, _) {},
        fireImmediately: true,
      ),
      container.listen(
        roomKnockRequestsProvider('!room:example.org'),
        (_, _) {},
        fireImmediately: true,
      ),
      container.listen(
        roomMembersProvider('!room:example.org'),
        (_, _) {},
        fireImmediately: true,
      ),
      container.listen(syncStreamProvider, (_, _) {}, fireImmediately: true),
    ];
    await tester.pump();
    expect(rustApi.chatRoomsCalls, 1);
    expect(rustApi.ungroupedRoomsCalls, 1);
    expect(rustApi.spaceChildrenCalls, 1);
    expect(
      (await container.read(searchRoomsProvider('project').future)).single.id,
      '!project-one:example.org',
    );
    expect(rustApi.knockRequestsCalls, 1);
    expect(rustApi.membersCalls, 1);

    rustApi.chatRooms = [
      _room('!project-two:example.org', name: 'Project two'),
    ];
    rustApi.syncEvents.add(const rust.SyncEvent.roomListChanged());
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(rustApi.chatRoomsCalls, 2);
    expect(rustApi.ungroupedRoomsCalls, 2);
    expect(rustApi.spaceChildrenCalls, 2);
    expect(
      (await container.read(searchRoomsProvider('project').future)).single.id,
      '!project-two:example.org',
    );
    // Member/knock lists are driven by member-state events, not generic
    // room-list activity: refetching them per sync burst would fire a
    // network /members request for every incoming message while the
    // management page is open.
    expect(rustApi.knockRequestsCalls, 1);
    expect(rustApi.membersCalls, 1);

    rustApi.syncEvents.add(const rust.SyncEvent.fullRefreshRequired());
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(rustApi.knockRequestsCalls, 2);
    expect(rustApi.membersCalls, 2);

    rustApi.syncEvents.add(
      const rust.SyncEvent.roomMembersChanged(roomId: '!room:example.org'),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();

    expect(rustApi.knockRequestsCalls, 3);
    expect(rustApi.membersCalls, 3);

    for (final subscription in subscriptions) {
      subscription.close();
    }
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'manual hiding filters cached rooms and persists for the account',
    (tester) async {
      rustApi.chatRooms = [
        _room('!hidden:example.org'),
        _room('!shown:example.org'),
      ];
      final container = ProviderContainer();
      container.read(sessionReadyProvider.notifier).value = true;
      container.read(activeUserIdProvider.notifier).value =
          '@alice:example.org';
      final subscription = container.listen(chatRoomsProvider, (_, _) {});

      expect((await container.read(chatRoomsProvider.future)).length, 2);
      await tester.pump();
      await container.read(hiddenRoomsProvider.notifier).hideRooms([
        '!hidden:example.org',
      ]);
      await tester.pump();

      expect(
        (await container.read(chatRoomsProvider.future)).map((room) => room.id),
        ['!shown:example.org'],
      );
      expect((await container.read(allChatRoomsProvider.future)).length, 2);
      expect(rustApi.chatRoomsCalls, 1);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getStringList('hidden_room_ids_@alice:example.org'), [
        '!hidden:example.org',
      ]);

      await container.read(hiddenRoomsProvider.notifier).unhideRooms([
        '!hidden:example.org',
      ]);
      await tester.pump();
      expect((await container.read(chatRoomsProvider.future)).length, 2);

      subscription.close();
      container.dispose();
      await tester.pump();
    },
  );

  testWidgets('marks a newly refreshed current-room message as read', (
    tester,
  ) async {
    const roomId = '!current:example.org';
    rustApi.chatRooms = const [
      rust.ChatRoom(
        id: roomId,
        name: 'Current room',
        lastMessage: 'Old message',
        lastMessageTime: '0',
        lastEventId: r'$event-0',
        unreadCount: 0,
        isMarkedUnread: false,
        roomType: 'group',
        isEncrypted: false,
        isMuted: false,
        roomState: 'joined',
      ),
    ];
    final container = ProviderContainer();
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';
    container.read(currentRoomIdProvider.notifier).value = roomId;
    // Mirror the chat page recording itself as the viewer of this room.
    container.read(roomViewOwnerProvider(roomId).notifier).value = container
        .read(activeUserIdProvider);
    await container.read(chatRoomsProvider.future);
    final subscription = container.listen(
      syncStreamProvider,
      (_, _) {},
      fireImmediately: true,
    );

    rustApi.chatRooms = const [
      rust.ChatRoom(
        id: roomId,
        name: 'Current room',
        lastMessage: 'New message',
        lastMessageTime: '1',
        lastEventId: r'$event-1',
        unreadCount: 2,
        isMarkedUnread: false,
        roomType: 'group',
        isEncrypted: false,
        isMuted: false,
        roomState: 'joined',
      ),
    ];
    rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
    rustApi.syncEvents.add(const rust.SyncEvent.messageSent(roomId: roomId));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    // The direct room-list fetch used by auto-read consumes the pending
    // debounced chat-list refresh rather than issuing the same request again.
    await tester.pump(const Duration(milliseconds: 500));

    expect(rustApi.getMessagesCalls, 1);
    expect(rustApi.markRoomAsReadCalls, 1);
    // The sync-driven auto-read passes explicit:false (it must not
    // unconditionally clear the server flag — the store-checked clear inside
    // the Rust side handles the "room being viewed" case).
    expect(rustApi.lastMarkReadExplicit, isFalse);
    expect(rustApi.chatRoomsCalls, 2);
    final unreadOverride = container.read(roomUnreadOverrideProvider(roomId));
    expect(unreadOverride?.unread, isFalse);
    expect(unreadOverride?.baselineUnreadCount, 2);
    expect(unreadOverride?.baselineLastEventId, r'$event-1');

    subscription.close();
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('keeps an explicitly unread current room unread on refresh', (
    tester,
  ) async {
    const roomId = '!unread:example.org';
    final container = ProviderContainer();
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';
    container.read(currentRoomIdProvider.notifier).value = roomId;
    // Mirror the chat page recording itself as the viewer of this room.
    container.read(roomViewOwnerProvider(roomId).notifier).value = container
        .read(activeUserIdProvider);
    container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
        true;
    final subscription = container.listen(
      syncStreamProvider,
      (_, _) {},
      fireImmediately: true,
    );

    rustApi.syncEvents.add(const rust.SyncEvent.messageSent(roomId: roomId));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();

    expect(rustApi.getMessagesCalls, 1);
    expect(rustApi.markRoomAsReadCalls, 0);

    subscription.close();
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('does not mark read after the refreshed room was closed', (
    tester,
  ) async {
    const roomId = '!closed:example.org';
    final messages = Completer<List<rust.ChatMessage>>();
    rustApi.pendingMessages = messages;
    final container = ProviderContainer();
    container.read(sessionReadyProvider.notifier).value = true;
    container.read(activeUserIdProvider.notifier).value = '@alice:example.org';
    container.read(currentRoomIdProvider.notifier).value = roomId;
    // Mirror the chat page recording itself as the viewer of this room.
    container.read(roomViewOwnerProvider(roomId).notifier).value = container
        .read(activeUserIdProvider);
    final subscription = container.listen(
      syncStreamProvider,
      (_, _) {},
      fireImmediately: true,
    );

    rustApi.syncEvents.add(const rust.SyncEvent.messageSent(roomId: roomId));
    await tester.pump(const Duration(milliseconds: 150));
    expect(rustApi.getMessagesCalls, 1);

    container.read(currentRoomIdProvider.notifier).value = null;
    messages.complete(const []);
    await tester.pump();
    await tester.pump();

    expect(rustApi.markRoomAsReadCalls, 0);

    subscription.close();
    container.dispose();
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'drops a pending room refresh when the sync provider is disposed',
    (tester) async {
      const roomId = '!disposed:example.org';
      final pendingRooms = Completer<List<rust.ChatRoom>>();
      rustApi.pendingChatRooms = pendingRooms;
      final container = ProviderContainer();
      container.read(sessionReadyProvider.notifier).value = true;
      container.read(activeUserIdProvider.notifier).value =
          '@alice:example.org';
      container.read(currentRoomIdProvider.notifier).value = roomId;
      // Mirror the chat page recording itself as the viewer of this room.
      container.read(roomViewOwnerProvider(roomId).notifier).value = container
          .read(activeUserIdProvider);
      final subscription = container.listen(
        syncStreamProvider,
        (_, _) {},
        fireImmediately: true,
      );

      rustApi.syncEvents.add(const rust.SyncEvent.messageSent(roomId: roomId));
      await tester.pump(const Duration(milliseconds: 150));
      expect(rustApi.chatRoomsCalls, greaterThanOrEqualTo(1));
      expect(rustApi.markRoomAsReadCalls, 0);

      subscription.close();
      container.dispose();
      pendingRooms.complete(const []);
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      expect(rustApi.markRoomAsReadCalls, 0);
    },
  );

  testWidgets(
    'profile authentication failure reports expired and keeps cached user',
    (tester) async {
      final ref = await _captureRef(tester);
      const cached = CurrentUser(
        id: '@alice:example.org',
        displayName: 'Cached Alice',
        homeserver: 'https://example.org',
      );
      ref.read(currentUserProvider.notifier).value = cached;
      rustApi.connectionStatus = rust.ConnectionStatus.sessionExpired;
      rustApi.profileError = StateError(
        '[401 / M_MISSING_TOKEN] Missing or invalid access token.',
      );

      await refreshCurrentUserProfile(ref);

      expect(ref.read(currentUserProvider), same(cached));
      expect(ref.read(connectionProvider), AppConnectionState.sessionExpired);
      expect(ref.read(connectionLabelProvider), '登录已失效，请重新登录');
    },
  );

  testWidgets('offline profile failure keeps the existing connection state', (
    tester,
  ) async {
    final ref = await _captureRef(tester);
    ref.read(connectionProvider.notifier).value =
        AppConnectionState.disconnected;
    rustApi.profileError = StateError('offline');
    await refreshCurrentUserProfile(ref);
    expect(ref.read(connectionProvider), AppConnectionState.disconnected);
  });

  group('bootstrapActiveSessionSync', () {
    testWidgets(
      'required sync propagates authentication failure without retrying',
      (tester) async {
        final ref = await _captureRef(tester);
        rustApi.connectionStatus = rust.ConnectionStatus.sessionExpired;
        final error = StateError('M_MISSING_TOKEN');
        await expectLater(
          bootstrapActiveSessionSyncForTest(
            ref,
            attemptLabel: 'test sync',
            startSyncLabel: 'test start sync',
            requireSyncLoop: true,
            syncOnce: () async => throw error,
            startSync: () async => fail('expired session must not start sync'),
            delay: (_) async => fail('expired session must not retry'),
          ),
          throwsA(same(error)),
        );
        expect(ref.read(connectionProvider), AppConnectionState.sessionExpired);
      },
    );

    testWidgets(
      'authentication failure while starting sync keeps expired status',
      (tester) async {
        final ref = await _captureRef(tester);
        await bootstrapActiveSessionSyncForTest(
          ref,
          attemptLabel: 'test sync',
          startSyncLabel: 'test start sync',
          syncOnce: () async {},
          startSync: () async {
            rustApi.connectionStatus = rust.ConnectionStatus.sessionExpired;
            throw StateError('M_MISSING_TOKEN');
          },
          delay: (_) async {},
        );
        expect(ref.read(connectionProvider), AppConnectionState.sessionExpired);
      },
    );

    testWidgets(
      'expired session stops retries and does not start the sync loop',
      (tester) async {
        final ref = await _captureRef(tester);
        var attempts = 0;
        var starts = 0;
        var delays = 0;
        rustApi.connectionStatus = rust.ConnectionStatus.sessionExpired;
        await bootstrapActiveSessionSyncForTest(
          ref,
          attemptLabel: 'test sync',
          startSyncLabel: 'test start sync',
          syncOnce: () async {
            attempts++;
            throw StateError('M_MISSING_TOKEN');
          },
          startSync: () async {
            starts++;
          },
          delay: (_) async {
            delays++;
          },
        );
        expect(attempts, 1);
        expect(starts, 0);
        expect(delays, 0);
        expect(ref.read(connectionProvider), AppConnectionState.sessionExpired);
      },
    );

    testWidgets(
      'profile expiry during initial sync survives a successful response',
      (tester) async {
        final ref = await _captureRef(tester);
        var starts = 0;
        await bootstrapActiveSessionSyncForTest(
          ref,
          attemptLabel: 'test sync',
          startSyncLabel: 'test start sync',
          syncOnce: () async {
            rustApi.connectionStatus = rust.ConnectionStatus.sessionExpired;
          },
          startSync: () async {
            starts++;
          },
          delay: (_) async {},
        );
        expect(starts, 0);
        expect(ref.read(connectionProvider), AppConnectionState.sessionExpired);
      },
    );

    testWidgets('retries until the third sync attempt succeeds', (
      tester,
    ) async {
      final ref = await _captureRef(tester);
      var syncAttempts = 0;
      var startSyncCalls = 0;
      final delays = <Duration>[];

      await bootstrapActiveSessionSyncForTest(
        ref,
        attemptLabel: 'test sync',
        startSyncLabel: 'test start sync',
        syncOnce: () async {
          syncAttempts++;
          if (syncAttempts < 3) throw StateError('transient failure');
        },
        startSync: () async {
          startSyncCalls++;
        },
        delay: (duration) async {
          delays.add(duration);
        },
      );

      expect(syncAttempts, 3);
      expect(delays, const [Duration(seconds: 2), Duration(seconds: 4)]);
      expect(startSyncCalls, 1);
      expect(ref.read(connectionProvider), AppConnectionState.connected);
    });

    testWidgets('reports disconnected after all initial sync attempts fail', (
      tester,
    ) async {
      final ref = await _captureRef(tester);
      var syncAttempts = 0;
      var startSyncCalls = 0;

      await bootstrapActiveSessionSyncForTest(
        ref,
        attemptLabel: 'test sync',
        startSyncLabel: 'test start sync',
        syncOnce: () async {
          syncAttempts++;
          throw StateError('offline');
        },
        startSync: () async {
          startSyncCalls++;
        },
        delay: (_) async {},
      );

      expect(syncAttempts, 3);
      expect(startSyncCalls, 1);
      expect(ref.read(connectionProvider), AppConnectionState.disconnected);
    });

    testWidgets('reports disconnected when starting the sync loop fails', (
      tester,
    ) async {
      final ref = await _captureRef(tester);

      await bootstrapActiveSessionSyncForTest(
        ref,
        attemptLabel: 'test sync',
        startSyncLabel: 'test start sync',
        syncOnce: () async {},
        startSync: () async => throw StateError('start failed'),
        delay: (_) async {},
      );

      expect(ref.read(connectionProvider), AppConnectionState.disconnected);
    });
  });

  group('primeMessageCache', () {
    testWidgets('loads the persisted snapshot into the cache', (tester) async {
      const roomId = '!room:example.org';
      const namespace = '@alice:example.org';
      final message = _message(r'$cached', '100');
      final encoded = jsonEncode([chatMessageToMap(message)]);

      SharedPreferences.setMockInitialValues({
        'msg_cache_v2_$namespace::$roomId': encoded,
      });

      WidgetRef? ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            chatRoomsProvider.overrideWith((ref) async => [_room(roomId)]),
          ],
          child: Consumer(
            builder: (context, r, _) {
              ref = r;
              return Container();
            },
          ),
        ),
      );
      final widgetRef = ref!;
      await widgetRef.read(chatRoomsProvider.future);
      widgetRef.read(activeUserIdProvider.notifier).value = namespace;

      await primeMessageCache(widgetRef, roomId);

      expect(widgetRef.read(messageCacheProvider(roomId)).length, 1);
      expect(
        widgetRef.read(messageCacheProvider(roomId)).single.id,
        r'$cached',
      );
      expect(widgetRef.read(messageCachePrimedProvider(roomId)), isTrue);
    });

    testWidgets('clears stale cache when the namespace changes', (
      tester,
    ) async {
      const roomId = '!room:example.org';
      final ref = await _captureRef(tester);
      ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';
      ref.read(messageCacheProvider(roomId).notifier).value = [
        _message(r'$stale', '100'),
      ];
      ref.read(messageCacheOwnerProvider(roomId).notifier).value =
          '@bob:example.org';

      await primeMessageCache(ref, roomId);

      expect(ref.read(messageCacheProvider(roomId)), isEmpty);
      expect(ref.read(messageCacheOwnerProvider(roomId)), '@alice:example.org');
    });

    testWidgets('only primes once per room', (tester) async {
      const roomId = '!room:example.org';
      final ref = await _captureRef(tester);
      ref.read(activeUserIdProvider.notifier).value = '@alice:example.org';
      ref.read(messageCachePrimedProvider(roomId).notifier).value = true;

      await primeMessageCache(ref, roomId);

      // No persisted cache exists, but priming was skipped so the provider stays empty.
      expect(ref.read(messageCacheProvider(roomId)), isEmpty);
    });
  });

  group('message refresh', () {
    testWidgets('drops a network refresh after an account switch', (
      tester,
    ) async {
      const roomId = '!room:example.org';
      final pendingMessages = Completer<List<rust.ChatMessage>>();
      WidgetRef? ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            messagesProvider(roomId)
                .overrideWith((ref) => pendingMessages.future),
          ],
          child: Consumer(
            builder: (context, r, _) {
              ref = r;
              return Container();
            },
          ),
        ),
      );
      final widgetRef = ref!;
      widgetRef.read(activeUserIdProvider.notifier).value =
          '@alice:example.org';

      final refresh = refreshMessagesFromNetwork(widgetRef, roomId);
      widgetRef.read(activeUserIdProvider.notifier).value = '@bob:example.org';
      pendingMessages.complete([_message(r'$alice', '100')]);
      await refresh;

      expect(widgetRef.read(messageCacheProvider(roomId)), isEmpty);
      expect(widgetRef.read(messageCacheOwnerProvider(roomId)), isNull);
    });

    testWidgets('drops a sync refresh after an account switch', (tester) async {
      const roomId = '!room:example.org';
      final pendingMessages = Completer<List<rust.ChatMessage>>();
      WidgetRef? ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            messagesProvider(roomId)
                .overrideWith((ref) => pendingMessages.future),
          ],
          child: Consumer(
            builder: (context, r, _) {
              ref = r;
              return Container();
            },
          ),
        ),
      );
      final widgetRef = ref!;
      widgetRef.read(activeUserIdProvider.notifier).value =
          '@alice:example.org';

      final refresh = widgetRef.read(
        _refreshMessagesRefProvider(roomId).future,
      );
      widgetRef.read(activeUserIdProvider.notifier).value = '@bob:example.org';
      pendingMessages.complete([_message(r'$alice', '100')]);
      await refresh;

      expect(widgetRef.read(messageCacheProvider(roomId)), isEmpty);
      expect(widgetRef.read(messageCacheOwnerProvider(roomId)), isNull);
    });
  });

  group('timed-out unread suppression convergence', () {
    testWidgets('a failed write is lifted, a landing write is kept', (
      tester,
    ) async {
      var fakeNow = DateTime(2026, 1, 1, 12);
      await withClock(Clock(() => fakeNow), () async {
        const roomId = '!room:example.org';
        final container = ProviderContainer();
        container.read(sessionReadyProvider.notifier).value = true;
        container.read(activeUserIdProvider.notifier).value =
            '@alice:example.org';
        final syncSubscription = container.listen(
          syncStreamProvider,
          (_, _) {},
          fireImmediately: true,
        );
        rustApi.chatRooms = [_room(roomId)];

        // Timed-out mark-unread write with the suppression armed.
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            true;

        // A refresh inside the 250s window keeps the suppression.
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);

        // Past the window with the write NOT landed (isMarkedUnread false,
        // room not being viewed): the suppression is lifted.
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isFalse);

        // A landing write (echo now shows the marker) keeps the suppression
        // while the room is NOT being viewed.
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            true;
        rustApi.chatRooms = [
          rust.ChatRoom(
            id: roomId,
            name: 'Room',
            lastMessage: '',
            lastMessageTime: '0',
            lastEventId: '',
            unreadCount: 0,
            isMarkedUnread: true,
            roomType: 'group',
            isEncrypted: false,
            isMuted: false,
            roomState: 'joined',
          ),
        ];
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);

        // A landing write keeps the suppression even while the user IS
        // viewing the room: the marker was explicitly requested and stays
        // until the room is opened again (same as the success path, which
        // closes the room instead).
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(currentRoomIdProvider.notifier).value = roomId;
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);

        // A viewed room whose write did not land: the suppression stays
        // armed (a late landing must not be revoked by the auto-read; the
        // success path behaves the same), and the entry is retained for
        // re-checks.
        rustApi.chatRooms = [_room(roomId)];
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            true;
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);

        // Once the user stops viewing, the retained entry's next due
        // evaluation drains it (still false).
        container.read(currentRoomIdProvider.notifier).value = null;
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isFalse);

        // A marker that lands while the suppression was lifted by an
        // explicit read action stays lifted: re-arming would block the
        // auto-read for a marker that the read action is about to remove.
        container.read(currentRoomIdProvider.notifier).value = roomId;
        rustApi.chatRooms = [
          rust.ChatRoom(
            id: roomId,
            name: 'Room',
            lastMessage: '',
            lastMessageTime: '0',
            lastEventId: '',
            unreadCount: 0,
            isMarkedUnread: true,
            roomType: 'group',
            isEncrypted: false,
            isMuted: false,
            roomState: 'joined',
          ),
        ];
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            false;
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isFalse);

        // A write that never lands is not protected forever: past the
        // bounded retention (~750s) the suppression is lifted even while
        // the user keeps viewing (a viewed room's receipts must not be
        // frozen indefinitely with no visible recovery).
        rustApi.chatRooms = [_room(roomId)];
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            true;
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);
        fakeNow = fakeNow.add(const Duration(seconds: 300));
        rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pump();
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isFalse);

        // A NEWER mark-unread write that re-armed the suppression is not
        // lifted by the OLD registration's expiry: the revision guard keeps
        // the newer write's protection until it lands or registers itself.
        rustApi.chatRooms = [_room(roomId)];
        noteTimedOutUnreadSuppression(
          roomId,
          revision: container.read(
            roomAutoReadSuppressionRevisionProvider(roomId),
          ),
        );
        container
            .read(roomAutoReadSuppressionRevisionProvider(roomId).notifier)
            .value++;
        container.read(roomAutoReadSuppressedProvider(roomId).notifier).value =
            true;
        for (var i = 0; i < 3; i++) {
          fakeNow = fakeNow.add(const Duration(seconds: 300));
          rustApi.syncEvents.add(const rust.SyncEvent.syncCompleted());
          await tester.pump(const Duration(milliseconds: 600));
          await tester.pump();
        }
        // Past the old entry's 750s bound, but the revision mismatch means
        // the expiry must not lift the newer write's suppression.
        expect(container.read(roomAutoReadSuppressedProvider(roomId)), isTrue);

        syncSubscription.close();
        container.dispose();
        await tester.pump(const Duration(seconds: 1));
      });
    });
  });
}
