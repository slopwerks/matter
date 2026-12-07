import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64, PlatformInt64Util;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/room_banned_members_page.dart';
import 'package:matter/pages/chat/room_management_page.dart';
import 'package:matter/pages/chat/room_moderation_helpers.dart';
import 'package:matter/pages/chat/room_permissions_page.dart';
import 'package:matter/pages/chat/timeline/timeline_message_menu.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';

import 'helpers/neu_test_theme.dart';

class _FakeModerationRustApi implements RustLibApi {
  late rust.RoomDetails roomDetails;
  List<rust.Contact> members = const [];
  List<rust.KnockRequest> knocks = const [];
  List<rust.BannedMember> bannedMembers = const [];
  late rust.RoomPowerLevelsInfo powerLevels;
  Set<String> ignoredUsers = {};

  final List<({String roomId, String userId, String? reason})> kicked = [];
  final List<({String roomId, String userId, String? reason})> banned = [];
  final List<({String roomId, String userId, String? reason})> unbanned = [];
  final List<({String roomId, String userId, int level})> updatedUserLevels =
      [];
  final List<({String roomId, rust.RoomPowerLevelUpdate update})>
  updatedRoomLevels = [];
  final List<({String roomId, String reason})> reportedRooms = [];

  @override
  Stream<rust.SyncEvent> crateApiMatrixWatchSyncEvents() =>
      const Stream.empty();

  @override
  Future<rust.RoomDetails> crateApiMatrixGetRoomDetails({
    required String roomId,
  }) async => roomDetails;

  @override
  Future<bool> crateApiMatrixIsRoomMuted({required String roomId}) async =>
      false;

  @override
  Future<List<rust.Contact>> crateApiMatrixGetRoomMembers({
    required String roomId,
  }) async => members;

  @override
  Future<List<rust.KnockRequest>> crateApiMatrixGetRoomKnockRequests({
    required String roomId,
  }) async => knocks;

  @override
  Future<List<rust.BannedMember>> crateApiMatrixGetRoomBannedMembers({
    required String roomId,
  }) async => bannedMembers;

  @override
  Future<rust.RoomPowerLevelsInfo> crateApiMatrixGetRoomPowerLevels({
    required String roomId,
  }) async => powerLevels;

  @override
  Future<rust.IgnoredUsers> crateApiMatrixGetIgnoredUsers() async =>
      rust.IgnoredUsers(userIds: ignoredUsers.toList(), fromServer: true);

  @override
  Future<List<rust.StickerPack>> crateApiMatrixGetStickerPacks({
    required String accountUserId,
    required String roomId,
  }) async => const [];

  @override
  Future<void> crateApiMatrixKickRoomMember({
    required String accountUserId,
    required String roomId,
    required String userId,
    String? reason,
  }) async {
    kicked.add((roomId: roomId, userId: userId, reason: reason));
  }

  @override
  Future<void> crateApiMatrixBanRoomMember({
    required String accountUserId,
    required String roomId,
    required String userId,
    String? reason,
  }) async {
    banned.add((roomId: roomId, userId: userId, reason: reason));
  }

  @override
  Future<void> crateApiMatrixUnbanRoomMember({
    required String accountUserId,
    required String roomId,
    required String userId,
    String? reason,
  }) async {
    unbanned.add((roomId: roomId, userId: userId, reason: reason));
  }

  @override
  Future<void> crateApiMatrixSetMemberPowerLevel({
    required String accountUserId,
    required String roomId,
    required String userId,
    required PlatformInt64 powerLevel,
  }) async {
    updatedUserLevels.add((
      roomId: roomId,
      userId: userId,
      level: powerLevel.toInt(),
    ));
  }

  @override
  Future<void> crateApiMatrixUpdateRoomPowerLevels({
    required String accountUserId,
    required String roomId,
    required rust.RoomPowerLevelUpdate update,
  }) async {
    updatedRoomLevels.add((roomId: roomId, update: update));
  }

  @override
  Future<void> crateApiMatrixReportRoom({
    required String accountUserId,
    required String roomId,
    required String reason,
  }) async {
    reportedRooms.add((roomId: roomId, reason: reason));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnsupportedError('Unexpected Rust call: ${invocation.memberName}');
  }
}

rust.RoomPowerLevelsInfo _powerLevels({
  required String myUserId,
  required int myPowerLevel,
  bool myIsCreator = false,
  List<String> creatorIds = const ['@creator:example.org'],
  List<rust.MemberPowerLevel>? userLevels,
  int eventsDefault = 0,
  bool canInvite = true,
  bool canKick = true,
  bool canBan = true,
  bool canUnban = true,
  bool canRedactOther = true,
  bool canChangePowerLevels = true,
}) => rust.RoomPowerLevelsInfo(
  myUserId: myUserId,
  myPowerLevel: PlatformInt64Util.from(myPowerLevel),
  myIsCreator: myIsCreator,
  creatorIds: creatorIds,
  userLevels:
      userLevels ??
      [
        rust.MemberPowerLevel(
          userId: '@creator:example.org',
          powerLevel: PlatformInt64Util.from(100),
        ),
        rust.MemberPowerLevel(
          userId: '@admin:example.org',
          powerLevel: PlatformInt64Util.from(100),
        ),
        rust.MemberPowerLevel(
          userId: '@mod:example.org',
          powerLevel: PlatformInt64Util.from(50),
        ),
      ],
  usersDefault: PlatformInt64Util.from(0),
  eventsDefault: PlatformInt64Util.from(eventsDefault),
  stateDefault: PlatformInt64Util.from(50),
  invite: PlatformInt64Util.from(0),
  kick: PlatformInt64Util.from(50),
  ban: PlatformInt64Util.from(50),
  redact: PlatformInt64Util.from(50),
  roomName: PlatformInt64Util.from(50),
  roomAvatar: PlatformInt64Util.from(50),
  roomTopic: PlatformInt64Util.from(50),
  notificationsRoom: PlatformInt64Util.from(50),
  canInvite: canInvite,
  canKick: canKick,
  canBan: canBan,
  canUnban: canUnban,
  canRedactOther: canRedactOther,
  canChangePowerLevels: canChangePowerLevels,
);

Widget _wrap({
  required Widget child,
  String activeUserId = '@admin:example.org',
  bool material = true,
}) => ProviderScope(
  overrides: [
    activeUserIdProvider.overrideWith(() => MutableState(activeUserId)),
    sessionReadyProvider.overrideWith(() => MutableState(true)),
    ignoredUserIdsProvider.overrideWith((_) async => const <String>{}),
    stickerPacksProvider.overrideWith((_, _) async => const []),
  ],
  child: MaterialApp(
    theme: neuTestTheme(material: material),
    home: child,
  ),
);

void main() {
  late _FakeModerationRustApi rustApi;

  setUpAll(() {
    rustApi = _FakeModerationRustApi();
    RustLib.initMock(api: rustApi);
  });

  tearDownAll(RustLib.dispose);

  setUp(() {
    rustApi.roomDetails = const rust.RoomDetails(
      id: '!room:example.org',
      name: '测试群',
      hasExplicitName: true,
    );
    rustApi.members = const [
      rust.Contact(
        roomRole: rust.MemberRole.creator,
        id: '@creator:example.org',
        name: 'Creator',
        status: '@creator:example.org',
      ),
      rust.Contact(
        roomRole: rust.MemberRole.administrator,
        id: '@admin:example.org',
        name: 'Admin',
        status: '@admin:example.org',
      ),
      rust.Contact(
        roomRole: rust.MemberRole.moderator,
        id: '@mod:example.org',
        name: 'Mod',
        status: '@mod:example.org',
      ),
      rust.Contact(
        roomRole: rust.MemberRole.member,
        id: '@alice:example.org',
        name: 'Alice',
        status: '@alice:example.org',
      ),
    ];
    rustApi.bannedMembers = const [
      rust.BannedMember(
        userId: '@spammer:example.org',
        displayName: 'Spammer',
        reason: '刷屏广告',
      ),
    ];
    rustApi.powerLevels = _powerLevels(
      myUserId: '@admin:example.org',
      myPowerLevel: 100,
    );
    rustApi.kicked.clear();
    rustApi.banned.clear();
    rustApi.unbanned.clear();
    rustApi.updatedUserLevels.clear();
    rustApi.updatedRoomLevels.clear();
    rustApi.reportedRooms.clear();
  });

  group('moderation permission helpers', () {
    test('respects v12 privileged creator immutability', () {
      final v12 = _powerLevels(
        myUserId: '@creator:example.org',
        myPowerLevel: 9223372036854775807,
        myIsCreator: true,
        creatorIds: ['@creator:example.org'],
        userLevels: [
          rust.MemberPowerLevel(
            userId: '@admin:example.org',
            powerLevel: PlatformInt64Util.from(100),
          ),
        ],
      );
      expect(isPrivilegedCreator(v12, '@creator:example.org'), isTrue);
      expect(canChangeTargetPowerLevel(v12, '@creator:example.org'), isFalse);
      expect(canChangeTargetPowerLevel(v12, '@admin:example.org'), isTrue);
      expect(canBanTarget(v12, '@admin:example.org'), isTrue);

      final asAdmin = _powerLevels(
        myUserId: '@admin:example.org',
        myPowerLevel: 100,
        creatorIds: ['@creator:example.org'],
        userLevels: [
          rust.MemberPowerLevel(
            userId: '@admin:example.org',
            powerLevel: PlatformInt64Util.from(100),
          ),
        ],
      );
      expect(canKickTarget(asAdmin, '@creator:example.org'), isFalse);
      expect(canBanTarget(asAdmin, '@creator:example.org'), isFalse);
      expect(
        canChangeTargetPowerLevel(asAdmin, '@creator:example.org'),
        isFalse,
      );
      expect(canChangeTargetPowerLevel(asAdmin, '@admin:example.org'), isTrue);
    });
  });

  group('RoomManagementPage moderation', () {
    testWidgets('displays role badges and performs kick on member', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          child: const RoomManagementPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Creator'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('创建者'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Admin'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('管理员'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Mod'),
        120,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('版主'), findsOneWidget);

      // Open actions for Alice (last member row)
      await tester.scrollUntilVisible(
        find.text('Alice'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final moreButtons = find.byTooltip('成员操作');
      await tester.ensureVisible(moreButtons.last);
      await tester.tap(moreButtons.last);
      await tester.pumpAndSettle();

      expect(find.text('设置权限等级'), findsOneWidget);
      expect(find.text('移出房间'), findsOneWidget);
      expect(find.text('封禁成员'), findsOneWidget);

      await tester.tap(find.text('移出房间'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(TextField).last, '违反群规');
      await tester.tap(find.text('移出'));
      await tester.pumpAndSettle();

      expect(rustApi.kicked, hasLength(1));
      expect(rustApi.kicked.single.userId, '@alice:example.org');
      expect(rustApi.kicked.single.reason, '违反群规');

      await tester.scrollUntilVisible(
        find.text('封禁名单 (1)'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('封禁名单 (1)'), findsOneWidget);
    });

    testWidgets('regular member cannot see kick/ban/power-level actions', (
      tester,
    ) async {
      rustApi.powerLevels = _powerLevels(
        myUserId: '@alice:example.org',
        myPowerLevel: 0,
        canInvite: false,
        canKick: false,
        canBan: false,
        canUnban: false,
        canRedactOther: false,
        canChangePowerLevels: false,
      );

      await tester.pumpWidget(
        _wrap(
          activeUserId: '@alice:example.org',
          child: const RoomManagementPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Mod'),
        100,
        scrollable: find.byType(Scrollable).first,
      );
      await Scrollable.ensureVisible(
        tester.element(find.text('Mod')),
        alignment: 0.5,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('成员操作').last);
      await tester.pumpAndSettle();

      expect(find.text('忽略用户'), findsOneWidget);
      expect(find.text('设置权限等级'), findsNothing);
      expect(find.text('移出房间'), findsNothing);
      expect(find.text('封禁成员'), findsNothing);
    });

    testWidgets('admin can update member power level', (tester) async {
      await tester.pumpWidget(
        _wrap(
          child: const RoomManagementPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Alice'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      final moreButtons = find.byTooltip('成员操作');
      await tester.ensureVisible(moreButtons.last);
      await tester.tap(moreButtons.last);
      await tester.pumpAndSettle();

      await tester.tap(find.text('设置权限等级'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('版主 (50)'));
      await tester.pumpAndSettle();

      expect(rustApi.updatedUserLevels, hasLength(1));
      expect(rustApi.updatedUserLevels.single.userId, '@alice:example.org');
      expect(rustApi.updatedUserLevels.single.level, 50);
    });

    testWidgets('reports room with required reason', (tester) async {
      await tester.pumpWidget(
        _wrap(
          child: const RoomManagementPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('举报房间'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(find.text('举报房间'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('举报房间'));
      await tester.pumpAndSettle();

      // Submitting empty shows validation error
      await tester.tap(find.text('提交举报'));
      await tester.pumpAndSettle();
      expect(find.text('请填写举报原因'), findsOneWidget);

      await tester.enterText(find.byType(TextField).last, '垃圾广告群');
      await tester.tap(find.text('提交举报'));
      await tester.pumpAndSettle();

      expect(rustApi.reportedRooms, hasLength(1));
      expect(rustApi.reportedRooms.single.reason, '垃圾广告群');
    });

    testWidgets('Neu theme renders moderation badges and actions cleanly', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          material: false,
          child: const RoomManagementPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('Creator'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('创建者'), findsOneWidget);

      await tester.scrollUntilVisible(
        find.text('Alice'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.scrollUntilVisible(
        find.text('治理与权限'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      final moreButtons = find.byIcon(Icons.more_horiz_rounded);
      await tester.tap(moreButtons.last);
      await tester.pumpAndSettle();
      expect(find.text('封禁成员'), findsOneWidget);
    });
  });

  group('RoomBannedMembersPage', () {
    testWidgets('lists banned users, supports unban and ban by id', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          child: const RoomBannedMembersPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Spammer'), findsOneWidget);
      expect(find.text('封禁原因：刷屏广告'), findsOneWidget);

      await tester.tap(find.text('解封'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, '解除封禁'));
      await tester.pumpAndSettle();

      expect(rustApi.unbanned, hasLength(1));
      expect(rustApi.unbanned.single.userId, '@spammer:example.org');

      await tester.tap(find.byTooltip('按用户 ID 封禁'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '@bad:example.org');
      await tester.tap(find.text('封禁'));
      await tester.pumpAndSettle();

      expect(rustApi.banned, hasLength(1));
      expect(rustApi.banned.single.userId, '@bad:example.org');
    });
  });

  group('RoomPermissionsPage', () {
    testWidgets('admin can toggle mute-all and save thresholds', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          child: const RoomPermissionsPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('全员禁言（仅版主及以上可发言）'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('保存权限设置'));
      await tester.pumpAndSettle();

      expect(rustApi.updatedRoomLevels, hasLength(1));
      expect(
        rustApi.updatedRoomLevels.single.update.eventsDefault?.toInt(),
        50,
      );
    });

    testWidgets('non-admin views read-only notice', (tester) async {
      rustApi.powerLevels = _powerLevels(
        myUserId: '@alice:example.org',
        myPowerLevel: 0,
        canChangePowerLevels: false,
      );

      await tester.pumpWidget(
        _wrap(
          activeUserId: '@alice:example.org',
          child: const RoomPermissionsPage(
            roomId: '!room:example.org',
            roomName: '测试群',
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('无权修改'), findsOneWidget);
      expect(find.byTooltip('保存权限设置'), findsNothing);
    });
  });

  group('TimelineMessageMenu moderation & report', () {
    rust.ChatMessage otherMsg() => const rust.ChatMessage(
      id: r'$event1',
      senderId: '@alice:example.org',
      senderName: 'Alice',
      content: 'hello',
      mentionedUserIds: [],
      mentionsRoom: false,
      timestamp: '1700000000000',
      isMe: false,
      msgType: rust.MessageType.text,
      isEdited: false,
      editHistory: [],
      reactions: [],
      readers: [],
      totalMembers: 4,
    );

    testWidgets('shows report and moderator delete for others message', (
      tester,
    ) async {
      var reported = 0;
      var recalled = 0;
      await tester.pumpWidget(
        _wrap(
          child: Scaffold(
            body: TimelineMessageMenu(
              message: otherMsg(),
              isMe: false,
              canRedactOther: true,
              onReport: () => reported++,
              bubbleRect: const Rect.fromLTWH(10, 10, 200, 40),
              onClose: () {},
              onCopy: () {},
              onReply: () {},
              onForward: () {},
              onEdit: () {},
              onRecall: () => recalled++,
              isPinned: false,
              pinStateLoading: false,
              onPin: null,
              onReact: (_) {},
              onShowFullEmojiPicker: () {},
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('举报'), findsOneWidget);
      expect(find.text('删除'), findsOneWidget);
      await tester.tap(find.text('举报'));
      expect(reported, 1);
      await tester.tap(find.text('删除'));
      expect(recalled, 1);
    });

    testWidgets('hides report on own message and hides delete without redact', (
      tester,
    ) async {
      await tester.pumpWidget(
        _wrap(
          child: Scaffold(
            body: TimelineMessageMenu(
              message: otherMsg(),
              isMe: false,
              canRedactOther: false,
              onReport: () {},
              bubbleRect: const Rect.fromLTWH(10, 10, 200, 40),
              onClose: () {},
              onCopy: () {},
              onReply: () {},
              onForward: () {},
              onEdit: () {},
              onRecall: () {},
              isPinned: false,
              pinStateLoading: false,
              onPin: null,
              onReact: (_) {},
              onShowFullEmojiPicker: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('举报'), findsOneWidget);
      expect(find.text('删除'), findsNothing);

      await tester.pumpWidget(
        _wrap(
          child: Scaffold(
            body: TimelineMessageMenu(
              message: otherMsg(),
              isMe: true,
              canRedactOther: true,
              onReport: () {},
              bubbleRect: const Rect.fromLTWH(10, 10, 200, 40),
              onClose: () {},
              onCopy: () {},
              onReply: () {},
              onForward: () {},
              onEdit: () {},
              onRecall: () {},
              isPinned: false,
              pinStateLoading: false,
              onPin: null,
              onReact: (_) {},
              onShowFullEmojiPicker: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.text('举报'), findsNothing);
      expect(find.text('撤回'), findsOneWidget);
    });
  });
}
