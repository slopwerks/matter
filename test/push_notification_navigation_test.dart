import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/app.dart';
import 'package:matter/features/push/fcm_push_runtime.dart';
import 'package:matter/features/desktop/linux_tray_listener.dart';
import 'package:matter/features/push/desktop_notification_listener.dart';
import 'package:matter/features/push/desktop_notification_runtime.dart';
import 'package:matter/features/push/desktop_notification_settings.dart';
import 'package:matter/features/push/firebase_client_config.dart';
import 'package:matter/features/push/push_notification_listener.dart';
import 'package:matter/features/push/push_providers.dart';
import 'package:matter/features/push/push_settings.dart';
import 'package:matter/pages/chat/chat_detail_page.dart';
import 'package:matter/pages/settings/settings_page.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/navigation_provider.dart';
import 'package:matter/providers/theme_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/api/matrix/unread.dart' as unread;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

const _userId = '@alice:example.org';

class _NavTestRustApi implements RustLibApi {
  final syncEvents = StreamController<rust.SyncEvent>.broadcast();
  final typingEvents = StreamController<rust.TypingNotification>.broadcast();
  List<rust.ChatRoom> rooms = const [];
  final notificationMessageIds = <String, String?>{};
  Future<String?> Function()? resolveNotification;

  @override
  Future<String?> crateApiMatrixNotificationsGetNotificationMessageId({
    required String accountUserId,
    required String roomId,
    required String eventId,
  }) async => resolveNotification != null
      ? await resolveNotification!()
      : notificationMessageIds.containsKey(eventId)
      ? notificationMessageIds[eventId]
      : eventId;

  @override
  rust.ConnectionStatus crateApiMatrixGetConnectionStatus() =>
      rust.ConnectionStatus.connected;

  @override
  Future<rust.UserProfile> crateApiMatrixGetProfile() async =>
      const rust.UserProfile(userId: _userId, displayName: 'Alice');

  @override
  Future<List<rust.AccountInfo>> crateApiMatrixListAccounts() async => const [];

  @override
  Future<rust.IgnoredUsers> crateApiMatrixGetIgnoredUsers() async =>
      const rust.IgnoredUsers(userIds: [], fromServer: true);

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetChatRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => rooms;

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetUngroupedRooms({
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => rooms;

  @override
  Future<List<rust.Space>> crateApiMatrixGetSpaces() async => const [];

  @override
  Future<List<rust.ChatRoom>> crateApiMatrixGetSpaceChildren({
    required String spaceId,
    List<String>? ignoredUserIds,
    required bool authoritative,
  }) async => const [];

  @override
  Future<rust.DeviceVerificationStatus?>
  crateApiMatrixGetDeviceVerificationStatus() async => null;

  @override
  Future<List<rust.Contact>> crateApiMatrixGetContacts() async => const [];

  @override
  Future<List<rust.ChatMessage>> crateApiMatrixGetMessages({
    required String roomId,
  }) async => const [];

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
  Future<void> crateApiMatrixLogAppMessage({
    required String level,
    required String tag,
    required String message,
  }) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError('Unexpected Rust call: ${invocation.memberName}');
  }
}

class _DesktopRuntime extends DesktopNotificationRuntime {
  final clicks = StreamController<PushTarget>.broadcast();
  @override
  Stream<PushTarget> get opened => clicks.stream;
  @override
  Future<void> cancelRoom(
    String userId,
    String roomId, {
    List<String>? eventIds,
  }) async {}
}

class _NoopAccountSwitchController extends AccountSwitchController {
  _NoopAccountSwitchController(super.ref);

  @override
  Future<void> switchTo(String userId) async {}
}

rust.ChatRoom _room(String id, String name) => rust.ChatRoom(
  id: id,
  name: name,
  lastMessage: 'hi',
  lastMessageTime: '1000',
  lastEventId: r'$last',
  unreadCount: 0,
  isMarkedUnread: false,
  roomType: 'group',
  isEncrypted: false,
  isMuted: false,
  roomState: 'joined',
);

Future<({ProviderContainer container, GlobalKey<NavigatorState> navigatorKey})>
_pumpApp(
  WidgetTester tester,
  _NavTestRustApi api, {
  ThemeFamily family = ThemeFamily.neu,
  TargetPlatform platform = TargetPlatform.android,
  Size size = const Size(420, 820),
  _DesktopRuntime? desktopRuntime,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;

  final navigatorKey = GlobalKey<NavigatorState>();
  final container = ProviderContainer(
    overrides: [
      accountSwitchControllerProvider.overrideWith(
        _NoopAccountSwitchController.new,
      ),
      pushLifecycleProvider.overrideWith((_) {}),
      pushReadStateProvider.overrideWith((_) {}),
      desktopNotificationEventsProvider.overrideWith(
        (_) => const Stream.empty(),
      ),
      if (desktopRuntime != null)
        desktopNotificationRuntimeProvider.overrideWithValue(desktopRuntime),
    ],
  );
  container.read(sessionsProvider.notifier).value = const [
    rust.StoredSession(
      homeserverUrl: "https://example.org",
      accessToken: "test",
      userId: _userId,
      deviceId: "test",
    ),
  ];
  container.read(isLoggedInProvider.notifier).value = true;
  container.read(sessionReadyProvider.notifier).value = true;
  container.read(currentUserProvider.notifier).value = const CurrentUser(
    id: _userId,
    displayName: 'Alice',
    homeserver: 'https://example.org',
  );
  container.read(activeUserIdProvider.notifier).value = _userId;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  final theme = neuTestTheme(
    dark: false,
    material: family == ThemeFamily.material,
  ).copyWith(platform: platform);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: PushNotificationListener(
        navigatorKey: navigatorKey,
        child: MaterialApp(
          navigatorKey: navigatorKey,
          theme: theme,
          builder: (_, child) => LinuxTrayListener(
            navigatorKey: navigatorKey,
            showMainApp: () => true,
            settingsBuilder: (_) => const SizedBox(),
            child: desktopRuntime == null
                ? child!
                : DesktopNotificationListener(
                    navigatorKey: navigatorKey,
                    child: child!,
                  ),
          ),
          home: const MatterApp(),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container: container, navigatorKey: navigatorKey);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const notificationsChannel = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );
  const routeBackChannel = MethodChannel('moe.aks.matter/route_back');
  final api = _NavTestRustApi();

  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(() async {
    await api.syncEvents.close();
    await api.typingEvents.close();
    RustLib.dispose();
  });

  setUp(() {
    api.notificationMessageIds.clear();
    api.resolveNotification = null;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    fcmPushRuntime.initialTarget = null;
    fcmPushRuntime.configuration = const FirebaseClientConfig(
      apiKey: 'test',
      appId: 'test',
      senderId: 'test',
      projectId: 'test',
    );
    api.rooms = [
      _room('!roomA:example.org', 'Room A'),
      _room('!roomB:example.org', 'Room B'),
    ];
    SharedPreferences.setMockInitialValues({
      pushSettingsKey(_userId): jsonEncode(
        const PushSettings(enabled: true, registrationId: 'current').toJson(),
      ),
      'multi_sessions': jsonEncode([
        {'user_id': _userId},
      ]),
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, (_) async => null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(routeBackChannel, (_) async => null);
  });

  tearDown(() {
    fcmPushRuntime.configuration = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notificationsChannel, null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(routeBackChannel, null);
  });

  for (final family in [ThemeFamily.neu, ThemeFamily.material]) {
    testWidgets(
      'opening notification while chat is active keeps single chat route ($family)',
      (tester) async {
        final app = await _pumpApp(tester, api, family: family);

        if (find.byType(ChatDetailPage).evaluate().isEmpty) {
          await tester.tap(find.text('Room A'));
          await tester.pumpAndSettle();
        }
        expect(find.byType(ChatDetailPage), findsOneWidget);
        expect(
          tester.widget<ChatDetailPage>(find.byType(ChatDetailPage)).roomId,
          '!roomA:example.org',
        );
        expect(app.navigatorKey.currentState!.canPop(), isFalse);

        // Tapping a notification for the already-active room must not stack a
        // duplicate ChatDetailPage on the root navigator.
        fcmPushRuntime.emitOpenedForTest(
          const PushTarget(
            userId: _userId,
            roomId: '!roomA:example.org',
            eventId: r'$e1',
            registrationId: 'current',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChatDetailPage), findsOneWidget);
        expect(app.navigatorKey.currentState!.canPop(), isFalse);

        // One back press returns directly to the home list.
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ChatDetailPage), findsNothing);
        expect(find.text('Room A'), findsOneWidget);

        // Opening a different room via notification while already inside a chat
        // must also leave only a single chat page layer.
        await tester.tap(find.text('Room A'));
        await tester.pumpAndSettle();
        expect(find.byType(ChatDetailPage), findsOneWidget);

        fcmPushRuntime.emitOpenedForTest(
          const PushTarget(
            userId: _userId,
            roomId: '!roomB:example.org',
            eventId: r'$e2',
            registrationId: 'current',
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byType(ChatDetailPage), findsOneWidget);
        expect(
          tester.widget<ChatDetailPage>(find.byType(ChatDetailPage)).roomId,
          '!roomB:example.org',
        );
        expect(app.navigatorKey.currentState!.canPop(), isFalse);

        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ChatDetailPage), findsNothing);
        expect(find.text('Room A'), findsOneWidget);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );
  }

  for (final desktop in [false, true]) {
    for (final scenario in [
      'reaction',
      'redacted',
      'account switch',
      'disabled',
    ]) {
      testWidgets(
        'notification resolution handles $scenario desktop=$desktop',
        (tester) async {
          const tray = MethodChannel('moe.aks.matter/tray');
          if (desktop) {
            tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
              tray,
              (_) async => null,
            );
            addTearDown(
              () => tester.binding.defaultBinaryMessenger
                  .setMockMethodCallHandler(tray, null),
            );
          }
          final runtime = desktop ? _DesktopRuntime() : null;
          if (runtime != null) {
            addTearDown(() async {
              await runtime.clicks.close();
              runtime.dispose();
            });
          }
          final app = await _pumpApp(
            tester,
            api,
            desktopRuntime: runtime,
            platform: desktop ? TargetPlatform.linux : TargetPlatform.android,
          );
          api.notificationMessageIds[r'$reaction'] = r'$annotated-message';
          if (scenario == 'redacted') {
            api.notificationMessageIds[r'$reaction'] = null;
          }
          final resolution = Completer<String?>();
          var resolving = false;
          if (scenario == 'account switch' || scenario == 'disabled') {
            api.resolveNotification = () {
              resolving = true;
              return resolution.future;
            };
          }
          var opened = false;
          String? openedMessageId;
          if (desktop) {
            app.container
                .read(desktopRoomNavigationProvider)
                .open = (room, {messageId}) {
              openedMessageId = messageId;
              opened = true;
              return true;
            };
          } else {
            app.container
                .read(notificationRoomNavigationProvider)
                .open = (room, {messageId}) async {
              openedMessageId = messageId;
              opened = true;
              return true;
            };
          }
          final target = PushTarget(
            userId: _userId,
            roomId: '!roomA:example.org',
            eventId: r'$reaction',
            registrationId: desktop ? 'desktop' : 'current',
          );
          if (runtime != null) {
            runtime.clicks.add(target);
          } else {
            fcmPushRuntime.emitOpenedForTest(target);
          }
          await tester.pumpAndSettle();
          if (scenario == 'account switch' || scenario == 'disabled') {
            expect(resolving, isTrue);
            if (scenario == 'account switch') {
              app.container.read(activeUserIdProvider.notifier).value =
                  '@bob:example.org';
            } else if (desktop) {
              await saveDesktopNotificationsEnabled(_userId, false);
              app.container.invalidate(
                desktopNotificationsEnabledProvider(_userId),
              );
            } else {
              final prefs = await SharedPreferences.getInstance();
              await prefs.setString(
                pushSettingsKey(_userId),
                jsonEncode(
                  const PushSettings(
                    enabled: false,
                    registrationId: 'current',
                  ).toJson(),
                ),
              );
            }
            resolution.complete(r'$annotated-message');
            await tester.pumpAndSettle();
            expect(opened, isFalse);
          } else {
            expect(opened, isTrue);
            expect(
              openedMessageId,
              scenario == 'redacted' ? null : r'$annotated-message',
            );
          }
          expect(target.eventId, r'$reaction');
        },
        variant: TargetPlatformVariant({
          desktop ? TargetPlatform.linux : TargetPlatform.android,
        }),
      );
    }
  }

  testWidgets(
    'notification open clears nested chat routes and switches from other tabs on Android',
    (tester) async {
      final app = await _pumpApp(tester, api, family: ThemeFamily.material);

      // Switch away to Settings tab before receiving a notification.
      await tester.tap(
        find
            .descendant(
              of: find.byKey(const ValueKey('material-dock')),
              matching: find.text('设置'),
            )
            .first,
      );
      await tester.pumpAndSettle();

      fcmPushRuntime.emitOpenedForTest(
        const PushTarget(
          userId: _userId,
          roomId: '!roomA:example.org',
          eventId: r'$e3',
          registrationId: 'current',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChatDetailPage), findsOneWidget);
      expect(app.navigatorKey.currentState!.canPop(), isFalse);

      // Push an imperative sub-route onto the nested SelectedChatNavigator.
      final detailContext = tester.element(find.byType(ChatDetailPage));
      Navigator.of(detailContext).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('Nested Detail')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Nested Detail'), findsOneWidget);

      // Opening a notification again pops the nested route and leaves 1 chat.
      fcmPushRuntime.emitOpenedForTest(
        const PushTarget(
          userId: _userId,
          roomId: '!roomA:example.org',
          eventId: r'$e4',
          registrationId: 'current',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Nested Detail'), findsNothing);
      expect(find.byType(ChatDetailPage), findsOneWidget);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(ChatDetailPage), findsNothing);
      expect(find.text('Room A'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'non-Android Neu shell leaves notification navigation to root navigator fallback',
    (tester) async {
      final app = await _pumpApp(
        tester,
        api,
        family: ThemeFamily.neu,
        platform: TargetPlatform.iOS,
      );

      final handled = await app.container
          .read(notificationRoomNavigationProvider)
          .open!(api.rooms.first, messageId: r'$e5');
      expect(handled, isFalse);
      expect(find.byType(ChatDetailPage), findsNothing);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  for (final family in ThemeFamily.values) {
    for (final width in [600.0, 1200.0]) {
      testWidgets('Linux tray settings and notification wake $family $width', (
        tester,
      ) async {
        const tray = MethodChannel('moe.aks.matter/tray');
        final calls = <String>[];
        bindingHandler(MethodCall call) async {
          calls.add(call.method);
        }

        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          tray,
          bindingHandler,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            tray,
            null,
          ),
        );
        final runtime = _DesktopRuntime();
        addTearDown(() async {
          await runtime.clicks.close();
          runtime.dispose();
        });
        final app = await _pumpApp(
          tester,
          api,
          family: family,
          platform: TargetPlatform.linux,
          size: Size(width, 900),
          desktopRuntime: runtime,
        );
        app.navigatorKey.currentState!.push(
          MaterialPageRoute<void>(
            builder: (_) =>
                const Scaffold(body: Text('Nested settings detail')),
          ),
        );
        await tester.pumpAndSettle();
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          tray.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('openSettings'),
          ),
          (_) {},
        );
        await tester.pumpAndSettle();
        expect(app.container.read(navigationIndexProvider), 3);
        expect(find.text('Nested settings detail'), findsNothing);
        expect(find.byType(SettingsPage), findsOneWidget);
        expect(calls, isNot(contains("show")));
        runtime.clicks.add(
          const PushTarget(
            userId: _userId,
            roomId: '!roomA:example.org',
            eventId: r'$desktop',
            registrationId: 'desktop',
          ),
        );
        await tester.pumpAndSettle();
        expect(calls, contains('show'));
        expect(find.byType(ChatDetailPage), findsOneWidget);
        expect(
          app.navigatorKey.currentState!.canPop(),
          family == ThemeFamily.neu && width < 960,
        );
      }, variant: const TargetPlatformVariant({TargetPlatform.linux}));
    }
  }

  testWidgets(
    'PushNotificationListener falls back to root push without shell opener',
    (tester) async {
      tester.view.physicalSize = const Size(420, 820);
      tester.view.devicePixelRatio = 1.0;
      final navigatorKey = GlobalKey<NavigatorState>();
      final container = ProviderContainer(
        overrides: [
          accountSwitchControllerProvider.overrideWith(
            _NoopAccountSwitchController.new,
          ),
          pushLifecycleProvider.overrideWith((_) {}),
          pushReadStateProvider.overrideWith((_) {}),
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
        await tester.pumpWidget(const SizedBox());
        container.dispose();
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: PushNotificationListener(
            navigatorKey: navigatorKey,
            child: MaterialApp(
              navigatorKey: navigatorKey,
              theme: neuTestTheme(
                dark: false,
                material: false,
              ).copyWith(platform: TargetPlatform.android),
              home: const Scaffold(body: Text('Root Home')),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      api.notificationMessageIds[r'$e6'] = r'$annotated-message';
      fcmPushRuntime.emitOpenedForTest(
        const PushTarget(
          userId: _userId,
          roomId: '!roomA:example.org',
          eventId: r'$e6',
          registrationId: 'current',
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChatDetailPage), findsOneWidget);
      expect(navigatorKey.currentState!.canPop(), isTrue);
      expect(
        tester
            .widget<ChatDetailPage>(find.byType(ChatDetailPage))
            .initialMessageId,
        r'$annotated-message',
      );
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );
}
