import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'features/push/push_runtime.dart';
import 'pages/chat/chat_detail_page.dart';
import 'pages/chat/create_chat_page.dart';
import 'pages/chat/room_directory_page.dart';
import 'pages/chat/chat_page.dart';
import 'pages/chat/desktop_room_details_panel.dart';
import 'pages/chat/desktop_split_view.dart';
import 'pages/chat/room_metadata_patch.dart';
import 'pages/chat/room_state_edit_tracker.dart';
import 'pages/chat/space_page.dart';
import 'pages/contacts/contacts_page.dart';
import 'pages/settings/encryption_page.dart';
import 'pages/settings/settings_page.dart';
import 'providers/auth_provider.dart';
import 'providers/chat_provider.dart';
import 'providers/material_color_provider.dart';
import 'providers/navigation_provider.dart';
import 'providers/search_navigation_provider.dart';
import 'providers/startup_page_provider.dart';
import 'providers/text_selection_target.dart';
import 'src/rust/api/matrix.dart' as rust;
import 'theme/neu_colors.dart';
import 'widgets/app_avatar.dart';
import 'widgets/glass.dart';
import 'widgets/material_adaptive_shell.dart';
import 'widgets/material_list_detail.dart';
import 'widgets/material_rail_actions.dart';
import 'widgets/mobile_tab_view.dart';
import 'widgets/neu_action.dart';
import 'widgets/neu_surface.dart';
import 'widgets/max_content_width.dart';
import 'widgets/sheets.dart';
import 'widgets/selected_chat_navigator.dart';
import 'widgets/native_snapshot_transitions.dart';

part 'app_material_layout.dart';
part 'app_legacy_navigation.dart';

enum _DesktopRoomSource {
  allChats,
  unread,
  directMessages,
  ungroupedRooms,
  space,
}

class MatterApp extends ConsumerStatefulWidget {
  const MatterApp({super.key});

  @override
  ConsumerState<MatterApp> createState() => _MatterAppState();
}

class _MatterAppState extends ConsumerState<MatterApp> {
  final _tabPosition = ValueNotifier(0.0);

  Timer? _verificationTimer;
  bool _checkingVerification = false;
  bool _verificationDialogOpen = false;
  final Set<String> _handledVerificationFlows = {};
  rust.ChatRoom? _selectedRoom;
  int? _nativeBackgroundToken;
  GlobalKey _selectedChatKey = GlobalKey();
  var _selectedChatNavigator = GlobalKey<NavigatorState>();
  var _conversationNavigator = GlobalKey<NavigatorState>();
  bool _conversationRoutesOpen = false;
  String? _selectedMessageId;
  bool _waitingForSelectedRoomSync = false;
  late final DesktopRoomNavigation _desktopRoomNavigation;
  late final NotificationRoomNavigation _notificationRoomNavigation;
  late final DesktopSettingsNavigation _desktopSettingsNavigation;
  rust.Space? _selectedDesktopSpace;
  _DesktopRoomSource _desktopRoomSource = _DesktopRoomSource.allChats;
  int _navigationRevision = 0;
  String? _startupAccount;
  bool _showRoomDetails = false;
  bool? _materialDetailsVisible;
  bool _usesDesktopLayout = false;
  String? _lastActiveUserId;
  final _selectedRoomNameEdit = RoomStateEditTracker();
  final _selectedRoomAvatarEdit = RoomStateEditTracker();

  void _setMaterialDetails(bool visible) =>
      setState(() => _materialDetailsVisible = visible);

  void _setConversationRoutesOpen(bool open) =>
      setState(() => _conversationRoutesOpen = open);

  /// The selected ChatDetailPage's room-details handler, registered via its
  /// `onRegisterRoomDetailsHandler` prop. Desktop details-panel edits are
  /// routed through it so they go through the page's sync-echo trackers.
  ValueChanged<RoomMetadataPatch>? _desktopRoomDetailsHandler;

  void _registerDesktopRoomDetailsHandler(
    ValueChanged<RoomMetadataPatch> handler,
  ) {
    _desktopRoomDetailsHandler = handler;
  }

  static const double _desktopBreakpoint = 960;
  static const double _desktopDetailsPaneBreakpoint = 1024;

  static const _pages = [
    ChatPage(),
    SpacePage(),
    ContactsPage(),
    SettingsPage(),
  ];

  @override
  void initState() {
    super.initState();
    _desktopRoomNavigation = ref.read(desktopRoomNavigationProvider)
      ..open = _openRoomInPane;
    _notificationRoomNavigation = ref.read(notificationRoomNavigationProvider)
      ..open = _openRoomFromNotification;
    _desktopSettingsNavigation = ref.read(desktopSettingsNavigationProvider)
      ..open = _openSettings;
    _verificationTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _checkIncomingVerification(),
    );
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _checkIncomingVerification(),
    );
  }

  @override
  void dispose() {
    _verificationTimer?.cancel();
    if (_desktopRoomNavigation.open == _openRoomInPane) {
      _desktopRoomNavigation.open = null;
    }
    if (_notificationRoomNavigation.open == _openRoomFromNotification) {
      _notificationRoomNavigation.open = null;
    }
    if (_desktopSettingsNavigation.open == _openSettings) {
      _desktopSettingsNavigation.open = null;
    }
    _tabPosition.dispose();
    super.dispose();
  }

  Future<void> _checkIncomingVerification() async {
    if (_checkingVerification ||
        _verificationDialogOpen ||
        !mounted ||
        !ref.read(sessionReadyProvider)) {
      return;
    }

    _checkingVerification = true;
    try {
      final status = await rust.getDeviceVerificationStatus();
      if (!mounted ||
          status == null ||
          !status.incoming ||
          status.phase != 'requested' ||
          _handledVerificationFlows.contains(status.flowId)) {
        return;
      }
      _handledVerificationFlows.add(status.flowId);
      // Bound the handled-flow set on long-running sessions: flows are
      // one-shot, so only recent ones can possibly reappear.
      while (_handledVerificationFlows.length > 64) {
        _handledVerificationFlows.remove(_handledVerificationFlows.first);
      }
      await _showVerificationRequest(status);
    } catch (_) {
      // The active client can be temporarily unavailable during account changes.
    } finally {
      _checkingVerification = false;
    }
  }

  Future<void> _showVerificationRequest(
    rust.DeviceVerificationStatus status,
  ) async {
    _verificationDialogOpen = true;
    final accepted = await showNeuConfirm(
      context,
      title: '设备验证请求',
      message: '设备 ${status.deviceId} 正在请求验证当前设备。',
      confirmLabel: '接受',
    );
    _verificationDialogOpen = false;
    if (!mounted) return;

    try {
      if (accepted) {
        await rust.acceptDeviceVerification();
        if (!mounted) return;
        await Navigator.of(context)
            .push(MaterialPageRoute(builder: (_) => const EncryptionPage()));
      } else {
        await rust.cancelDeviceVerification(mismatch: false);
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('处理设备验证失败：$error')));
    }
  }

  void _openSettings() {
    if (mounted) _onItemTapped(3);
  }

  void _onItemTapped(int index) {
    _navigationRevision++;
    if (!_usesDesktopLayout && index == 0) {
      setState(() {
        _desktopRoomSource = _DesktopRoomSource.allChats;
        _selectedDesktopSpace = null;
      });
    }
    if (ref.read(navigationIndexProvider) != index) {
      ref.read(navigationIndexProvider.notifier).value = index;
    }
    _rememberPage();
  }

  void _rememberPage() {
    final userId = ref.read(activeUserIdProvider);
    if (userId == null) return;
    final index = ref.read(navigationIndexProvider);
    final page = switch (index) {
      1 => NavigationDestinationPage.spaces,
      2 => NavigationDestinationPage.contacts,
      3 => NavigationDestinationPage.settings,
      _ => switch (_desktopRoomSource) {
        _DesktopRoomSource.unread ||
        _DesktopRoomSource.allChats => NavigationDestinationPage.allChats,
        _DesktopRoomSource.directMessages =>
          NavigationDestinationPage.directMessages,
        _DesktopRoomSource.ungroupedRooms =>
          NavigationDestinationPage.ungroupedRooms,
        _DesktopRoomSource.space => NavigationDestinationPage.space,
      },
    };
    unawaited(
      rememberNavigationPage(
        userId,
        StartupLocation(page, spaceId: _selectedDesktopSpace?.id),
      ),
    );
  }

  Future<void> _restoreStartupPage(String userId, int revision) async {
    var location = await loadStartupLocation(userId);
    if (!mounted ||
        ref.read(activeUserIdProvider) != userId ||
        revision != _navigationRevision) {
      return;
    }
    rust.Space? space;
    if (location.page == NavigationDestinationPage.space) {
      try {
        final spaces = await ref.read(spacesProvider.future);
        space = spaces.where((item) => item.id == location.spaceId).firstOrNull;
      } catch (_) {
        // A failed or stale saved space must not prevent opening conversations.
      }
      if (space == null) {
        location = const StartupLocation(NavigationDestinationPage.allChats);
      }
    }
    if (!mounted ||
        ref.read(activeUserIdProvider) != userId ||
        revision != _navigationRevision) {
      return;
    }
    final index = switch (location.page) {
      NavigationDestinationPage.spaces => 1,
      NavigationDestinationPage.contacts => 2,
      NavigationDestinationPage.settings => 3,
      _ => 0,
    };
    setState(() {
      _desktopRoomSource = switch (location.page) {
        NavigationDestinationPage.directMessages =>
          _DesktopRoomSource.directMessages,
        NavigationDestinationPage.ungroupedRooms =>
          _DesktopRoomSource.ungroupedRooms,
        NavigationDestinationPage.space => _DesktopRoomSource.space,
        _ => _DesktopRoomSource.allChats,
      };
      _selectedDesktopSpace = space;
      _tabPosition.value = index.toDouble();
    });
    ref.read(navigationIndexProvider.notifier).value = index;
  }

  void _clearSelectedRoomDetailsEdits() {
    _selectedRoomNameEdit.clear();
    _selectedRoomAvatarEdit.clear();
  }

  rust.ChatRoom _reconcileSelectedRoomDetails(
    rust.ChatRoom selectedRoom,
    rust.ChatRoom refreshedRoom,
  ) {
    final acceptName = _selectedRoomNameEdit.shouldAccept(
      refreshedRoom.nameEventId,
    );
    final acceptAvatar = _selectedRoomAvatarEdit.shouldAccept(
      refreshedRoom.avatarEventId,
    );
    if (acceptName && acceptAvatar) return refreshedRoom;
    return _roomWithDetails(
      refreshedRoom,
      name: acceptName ? refreshedRoom.name : selectedRoom.name,
      avatarUrl: acceptAvatar
          ? refreshedRoom.avatarUrl
          : selectedRoom.avatarUrl,
      nameEventId: acceptName
          ? refreshedRoom.nameEventId
          : selectedRoom.nameEventId,
      avatarEventId: acceptAvatar
          ? refreshedRoom.avatarEventId
          : selectedRoom.avatarEventId,
    );
  }

  bool _openRoomInPane(rust.ChatRoom room, {String? messageId}) {
    if (!mounted || !_usesDesktopLayout) {
      return false;
    }
    _navigationRevision++;
    ref.read(navigationIndexProvider.notifier).value = 0;
    _desktopRoomSource = room.roomType == 'dm'
        ? _DesktopRoomSource.directMessages
        : _DesktopRoomSource.ungroupedRooms;
    _selectedDesktopSpace = null;
    _selectRoom(room, messageId: messageId);
    // A newly created DM can arrive before its first sync snapshot.
    setState(() => _waitingForSelectedRoomSync = true);
    _rememberPage();
    final shellRoute = ModalRoute.of(context);
    Navigator.of(context).popUntil((route) => route == shellRoute);
    return true;
  }

  Future<bool> _openRoomFromNotification(
    rust.ChatRoom room, {
    String? messageId,
  }) async {
    if (!mounted) return false;
    final usesInShellNavigation =
        _usesDesktopLayout ||
        Theme.of(context).platform == TargetPlatform.android;
    if (!usesInShellNavigation) {
      if (_selectedRoom != null) {
        _clearSelectedRoom();
      }
      return false;
    }
    _navigationRevision++;
    final account = ref.read(activeUserIdProvider);
    final revision = _navigationRevision;
    final needsTabSwitch = ref.read(navigationIndexProvider) != 0;
    final needsStateReset =
        _desktopRoomSource != _DesktopRoomSource.allChats ||
        _selectedDesktopSpace != null ||
        _showRoomDetails ||
        _materialDetailsVisible == true;
    if (needsTabSwitch) {
      ref.read(navigationIndexProvider.notifier).value = 0;
    }
    if (needsStateReset) {
      setState(() {
        _desktopRoomSource = _DesktopRoomSource.allChats;
        _selectedDesktopSpace = null;
        _showRoomDetails = false;
        if (_materialDetailsVisible == true) {
          _materialDetailsVisible = null;
        }
        if (needsTabSwitch) {
          _tabPosition.value = 0;
        }
      });
    } else if (needsTabSwitch) {
      _tabPosition.value = 0;
    }
    _conversationNavigator.currentState?.popUntil((route) => route.isFirst);
    _selectedChatNavigator.currentState?.popUntil(
      (route) => route.settings is Page,
    );
    if (needsTabSwitch) {
      // Wait until the chat list tab has painted before capturing the native
      // predictive-back background or replacing the selected chat route.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted ||
          revision != _navigationRevision ||
          account != ref.read(activeUserIdProvider)) {
        return false;
      }
    }
    await _selectRoom(room, messageId: messageId);
    return mounted && account == ref.read(activeUserIdProvider);
  }

  Future<void> _selectRoom(rust.ChatRoom room, {String? messageId}) async {
    final search = ref.read(searchNavigationProvider);
    if (search.session != null &&
        (search.session!.selectedRoomId != room.id ||
            search.session!.selectedEventId != messageId)) {
      ref.read(searchNavigationProvider.notifier).close();
    }
    _conversationNavigator.currentState?.popUntil((route) => route.isFirst);
    _navigationRevision++;
    if (room.roomType == 'space') {
      _showSpace(
        rust.Space(id: room.id, name: room.name, avatarUrl: room.avatarUrl),
      );
      return;
    }
    _waitingForSelectedRoomSync = false;
    if (_selectedRoom?.id == room.id) {
      if (_selectedMessageId != messageId) {
        setState(() => _selectedMessageId = messageId);
      } else if (messageId != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            ChatDetailPage.jumpToMessage(_selectedChatKey, messageId);
          }
        });
      }
      final selectedRoom = _selectedRoom!;
      final refreshedRoom = _reconcileSelectedRoomDetails(selectedRoom, room);
      if (selectedRoom != refreshedRoom) {
        setState(() => _selectedRoom = refreshedRoom);
      }
      final autoReadSuppressed = ref.read(
        roomAutoReadSuppressedProvider(room.id),
      );
      if (!autoReadSuppressed &&
          refreshedRoom.unreadCount == 0 &&
          !refreshedRoom.isMarkedUnread) {
        return;
      }
      if (autoReadSuppressed) {
        setRoomAutoReadSuppressed(ref, room.id, suppressed: false);
      }
      unawaited(_markSelectedRoomAsRead(refreshedRoom));
      return;
    }
    final revision = _navigationRevision;
    final account = ref.read(activeUserIdProvider);
    final width = MediaQuery.sizeOf(context).width;
    final immediateBack =
        Theme.of(context).platform == TargetPlatform.android &&
        (context.isMaterial
            ? !MaterialWindowClass.fromWidth(width).hasSplit
            : width < _desktopBreakpoint);
    final backgroundToken = immediateBack && _selectedRoom == null
        ? await captureNativeBackBackground()
        : null;
    if (!mounted ||
        revision != _navigationRevision ||
        account != ref.read(activeUserIdProvider)) {
      return;
    }
    _clearSelectedRoomDetailsEdits();
    setState(() {
      _nativeBackgroundToken = backgroundToken;
      _selectedChatKey = GlobalKey();
      _selectedMessageId = messageId;
      _selectedRoom = room;
    });
  }

  Future<void> _markSelectedRoomAsRead(rust.ChatRoom room) async {
    // The receipts are written for the account that starts this call.
    final accountUserId = ref.read(activeUserIdProvider);
    // No account yet (deep-link before login completed): skip — a write
    // with an empty account id would be rejected by the Rust guard anyway.
    if (accountUserId == null) return;
    try {
      final cleared = await markRoomAsReadWithPushCleanup(
        accountUserId: accountUserId,
        roomId: room.id,
        // Selecting the room is a viewing action: rely on the store-checked
        // inner clear, not the unconditional explicit write.
        explicit: false,
      );
      if (!mounted ||
          _selectedRoom?.id != room.id ||
          // The account may have switched mid-flight: the read bookkeeping
          // must not apply to the new account's session.
          ref.read(activeUserIdProvider) != accountUserId ||
          ref.read(roomAutoReadSuppressedProvider(room.id))) {
        return;
      }
      // Only claim the room is read when the flag was actually cleared (a
      // skipped clear's tail may still fail).
      if (cleared) {
        setRoomUnreadOverride(ref, room, unread: false);
      }
      ref.invalidate(allChatRoomsProvider);
      ref.invalidate(allUngroupedRoomsProvider);
      ref.invalidate(allSpaceChildrenProvider);
      ref.invalidate(searchRoomsProvider);
    } catch (error) {
      debugPrint('markRoomAsRead after room reselection failed: $error');
    }
  }

  void _updateSelectedRoomDetails(RoomMetadataPatch patch) {
    final room = _selectedRoom;
    if (room == null || room.id != patch.roomId) return;
    var name = room.name;
    var avatarUrl = room.avatarUrl;
    var nameEventId = room.nameEventId;
    var avatarEventId = room.avatarEventId;
    switch (patch) {
      case RoomNamePatch():
        _selectedRoomNameEdit.record(
          currentEventId: nameEventId,
          nextEventId: patch.nameEventId,
        );
        name = patch.name;
        nameEventId = patch.nameEventId;
        break;
      case RoomAvatarPatch():
        _selectedRoomAvatarEdit.record(
          currentEventId: avatarEventId,
          nextEventId: patch.avatarEventId,
        );
        avatarUrl = patch.avatarUrl;
        avatarEventId = patch.avatarEventId;
        break;
    }
    setState(() {
      _selectedRoom = _roomWithDetails(
        room,
        name: name,
        avatarUrl: avatarUrl,
        nameEventId: nameEventId,
        avatarEventId: avatarEventId,
      );
    });
  }

  rust.ChatRoom _roomWithDetails(
    rust.ChatRoom room, {
    required String name,
    required String? avatarUrl,
    required String? nameEventId,
    required String? avatarEventId,
  }) {
    return rust.ChatRoom(
      id: room.id,
      name: name,
      avatarUrl: avatarUrl,
      nameEventId: nameEventId,
      avatarEventId: avatarEventId,
      lastMessage: room.lastMessage,
      lastMessageSender: room.lastMessageSender,
      lastMessageTime: room.lastMessageTime,
      lastEventId: room.lastEventId,
      unreadCount: room.unreadCount,
      isMarkedUnread: room.isMarkedUnread,
      roomType: room.roomType,
      isEncrypted: room.isEncrypted,
      isMuted: room.isMuted,
      roomState: room.roomState,
    );
  }

  void _clearSelectedRoom() {
    setState(() {
      _selectedRoom = null;
      _nativeBackgroundToken = null;
      _clearSelectedRoomDetailsEdits();
      _showRoomDetails = false;
      _materialDetailsVisible = null;
    });
  }

  void _showAllChats({bool unreadOnly = false}) {
    _navigationRevision++;
    ref.read(navigationIndexProvider.notifier).value = 0;
    setState(() {
      _desktopRoomSource = unreadOnly
          ? _DesktopRoomSource.unread
          : _DesktopRoomSource.allChats;
      _selectedDesktopSpace = null;
      _selectedRoom = null;
      _clearSelectedRoomDetailsEdits();
    });
    _rememberPage();
  }

  void _showDirectMessages() {
    _navigationRevision++;
    ref.read(navigationIndexProvider.notifier).value = 0;
    setState(() {
      _desktopRoomSource = _DesktopRoomSource.directMessages;
      _selectedDesktopSpace = null;
      _selectedRoom = null;
      _clearSelectedRoomDetailsEdits();
    });
    _rememberPage();
  }

  void _showUngroupedRooms() {
    _navigationRevision++;
    ref.read(navigationIndexProvider.notifier).value = 0;
    setState(() {
      _desktopRoomSource = _DesktopRoomSource.ungroupedRooms;
      _selectedDesktopSpace = null;
      _selectedRoom = null;
      _clearSelectedRoomDetailsEdits();
    });
    _rememberPage();
  }

  void _showSpace(rust.Space space) {
    _navigationRevision++;
    ref.read(navigationIndexProvider.notifier).value = 0;
    setState(() {
      _desktopRoomSource = _DesktopRoomSource.space;
      _selectedDesktopSpace = space;
      _selectedRoom = null;
      _clearSelectedRoomDetailsEdits();
    });
    _rememberPage();
  }

  @override
  Widget build(BuildContext context) {
    // Keep the sync stream listener alive for the app's lifetime.
    // Without watch(), the provider auto-disposes and stops receiving events.
    ref.watch(syncStreamProvider);
    _syncDesktopSelectionAfterAccountChange(ref.watch(activeUserIdProvider));

    return LayoutBuilder(
      builder: (context, constraints) {
        final isDesktop = constraints.maxWidth >= _desktopBreakpoint;
        final material = context.isMaterial;
        _usesDesktopLayout = isDesktop || material;
        if (_usesDesktopLayout) {
          // M3 retains its selection across every window class. Neu keeps
          // the original desktop-only pane navigation.
          if (_desktopRoomSource == _DesktopRoomSource.space) {
            final spaceId = _selectedDesktopSpace?.id;
            if (spaceId != null) {
              // Space children live in spaceChildrenProvider, not
              // chatRooms: follow that source so a renamed/departed space
              // child updates the panel snapshot.
              _syncSelectedRoomFromRooms(
                ref.watch(spaceChildrenProvider(spaceId)),
              );
            }
          } else {
            _syncSelectedRoomFromRooms(ref.watch(chatRoomsProvider));
          }
          if (material) {
            return _buildMaterialLayout(
              MaterialWindowClass.fromWidth(constraints.maxWidth),
            );
          }
          return _buildDesktopLayout(context, constraints);
        }
        return _buildMobileLayout();
      },
    );
  }

  void _syncDesktopSelectionAfterAccountChange(String? activeUserId) {
    final previousUserId = _lastActiveUserId;
    _lastActiveUserId = activeUserId;
    if (previousUserId != activeUserId) {
      _conversationNavigator = GlobalKey<NavigatorState>();
      _selectedChatNavigator = GlobalKey<NavigatorState>();
      _conversationRoutesOpen = false;
    }
    if (_startupAccount != activeUserId) {
      _startupAccount = activeUserId;
      final revision = ++_navigationRevision;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && activeUserId != null) {
          unawaited(_restoreStartupPage(activeUserId, revision));
        }
      });
    }
    if (previousUserId == null || previousUserId == activeUserId) return;

    _selectedRoom = null;
    _selectedChatKey = GlobalKey();
    _clearSelectedRoomDetailsEdits();
    _selectedDesktopSpace = null;
    _desktopRoomSource = _DesktopRoomSource.allChats;
    _showRoomDetails = false;
    _materialDetailsVisible = null;
  }

  void _syncSelectedRoomFromRooms(AsyncValue<List<rust.ChatRoom>> roomsAsync) {
    final selectedRoom = _selectedRoom;
    final rooms = roomsAsync.asData?.value;
    if (selectedRoom == null || rooms == null) return;

    rust.ChatRoom? refreshedRoom;
    for (final room in rooms) {
      if (room.id == selectedRoom.id) {
        refreshedRoom = room;
        break;
      }
    }
    if (refreshedRoom == null) {
      if (_waitingForSelectedRoomSync) return;
      // The selected room no longer exists (e.g. the user left it from the
      // management page while the desktop panel was open). Clear the stale
      // selection so the panel does not keep showing a departed room.
      if (_desktopRoomSource == _DesktopRoomSource.space) {
        // Space children live in spaceChildrenProvider, not chatRooms, so
        // their absence here is not necessarily a departure — but a room
        // removed from the space is gone from chatRooms as well: double-
        // check against the room list before clearing the selection. A
        // list that is still LOADING must not clear it — "unknown" is not
        // "departed" (the room may merely have been moved out of the
        // space, and the room list refetch races the children refetch).
        final allRooms = ref.read(chatRoomsProvider).asData?.value;
        if (allRooms == null) return;
        if (allRooms.any((room) => room.id == selectedRoom.id)) {
          return;
        }
      }
      _selectedRoom = null;
      _clearSelectedRoomDetailsEdits();
      return;
    }
    _waitingForSelectedRoomSync = false;
    _selectedRoom = _reconcileSelectedRoomDetails(selectedRoom, refreshedRoom);
  }

  Widget _buildMobileLayout() {
    final navigationIndex = ref.watch(navigationIndexProvider);
    final android = Theme.of(context).platform == TargetPlatform.android;
    if (!android && _selectedRoom != null && navigationIndex == 0) {
      return PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _clearSelectedRoom();
        },
        child: _buildSelectedChat(embedded: false),
      );
    }

    final shell = Scaffold(
      extendBody: true,
      body: MobileTabView(
        key: ValueKey(ref.watch(activeUserIdProvider)),
        index: navigationIndex,
        position: _tabPosition,
        onChanged: _onItemTapped,
        children: [_buildMobileChatList(), ..._pages.skip(1)],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        minimum: const EdgeInsets.fromLTRB(14, 8, 14, 10),
        child: GlassPanel(
          key: const ValueKey('mobile-dock'),
          radius: NeuRadius.nav,
          padding: const EdgeInsets.all(6),
          child: AnimatedBuilder(
            animation: _tabPosition,
            builder: (context, _) {
              final page = _tabPosition.value;
              return Stack(
                children: [
                  Positioned.fill(
                    child: IgnorePointer(
                      child: FractionallySizedBox(
                        widthFactor: 1 / _pages.length,
                        alignment: AlignmentDirectional(-1 + 2 * page / 3, 0),
                        child: const NeuSurface(
                          accent: true,
                          // Keep the pill concentric with the dock's padding.
                          radius: NeuRadius.nav - 6,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: _NavItem(
                          icon: Icons.chat_bubble_outline_rounded,
                          activeIcon: Icons.chat_bubble_rounded,
                          label: '聊天',
                          isActive: navigationIndex == 0,
                          activation: (1 - page.abs()).clamp(0.0, 1.0),
                          onTap: () => _onItemTapped(0),
                        ),
                      ),
                      Expanded(
                        child: _NavItem(
                          icon: Icons.account_tree_outlined,
                          activeIcon: Icons.account_tree_rounded,
                          label: '空间',
                          isActive: navigationIndex == 1,
                          activation: (1 - (page - 1).abs()).clamp(0.0, 1.0),
                          onTap: () => _onItemTapped(1),
                        ),
                      ),
                      Expanded(
                        child: _NavItem(
                          icon: Icons.people_outline_rounded,
                          activeIcon: Icons.people_rounded,
                          label: '通讯录',
                          isActive: navigationIndex == 2,
                          activation: (1 - (page - 2).abs()).clamp(0.0, 1.0),
                          onTap: () => _onItemTapped(2),
                        ),
                      ),
                      Expanded(
                        child: _NavItem(
                          icon: Icons.settings_outlined,
                          activeIcon: Icons.settings_rounded,
                          label: '设置',
                          isActive: navigationIndex == 3,
                          activation: (1 - (page - 3).abs()).clamp(0.0, 1.0),
                          onTap: () => _onItemTapped(3),
                        ),
                      ),
                    ],
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
    if (!android) return shell;
    return SelectedChatNavigator(
      key: ValueKey(ref.watch(activeUserIdProvider)),
      navigatorKey: _selectedChatNavigator,
      roomId: _selectedRoom?.id,
      nativeBackgroundToken: _nativeBackgroundToken,
      active: navigationIndex == 0,
      list: shell,
      detail: _selectedRoom == null
          ? const SizedBox.shrink()
          : _buildSelectedChat(embedded: false, nativeChatRoute: true),
      onChatPopped: _clearSelectedRoom,
    );
  }

  Widget _buildDesktopLayout(BuildContext context, BoxConstraints constraints) {
    final navigationIndex = ref.watch(navigationIndexProvider);
    final selectedRoom = _selectedRoom;
    final canShowRoomDetails =
        constraints.maxWidth >= _desktopDetailsPaneBreakpoint;
    final showRoomDetails =
        canShowRoomDetails &&
        _showRoomDetails &&
        navigationIndex == 0 &&
        selectedRoom != null;

    Widget withTabTransition(Widget child) {
      if (!context.isMaterial) return child;
      return AnimatedSwitcher(
        key: ValueKey(ref.watch(activeUserIdProvider)),
        duration: const Duration(milliseconds: 240),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        layoutBuilder: (currentChild, previousChildren) => Stack(
          fit: StackFit.expand,
          children: [
            for (final previous in previousChildren)
              IgnorePointer(
                child: ExcludeFocus(child: ExcludeSemantics(child: previous)),
              ),
            ?currentChild,
          ],
        ),
        child: KeyedSubtree(key: ValueKey(navigationIndex), child: child),
      );
    }

    return Scaffold(
      body: Row(
        children: [
          _DesktopSidebar(
            navigationIndex: navigationIndex,
            roomSource: _desktopRoomSource,
            selectedSpaceId: _selectedDesktopSpace?.id,
            onAllChatsSelected: _showAllChats,
            onDirectMessagesSelected: _showDirectMessages,
            onUngroupedRoomsSelected: _showUngroupedRooms,
            onSpaceSelected: _showSpace,
            onNavigate: _onItemTapped,
          ),
          const VerticalDivider(width: 1, thickness: 1),
          Expanded(
            child: withTabTransition(
              navigationIndex == 0
                  ? DesktopSplitView(
                      roomList: _buildDesktopRoomList(),
                      chat: selectedRoom == null
                          ? const _DesktopEmptyChat()
                          : _buildSelectedChat(
                              embedded: true,
                              canShowRoomDetails: canShowRoomDetails,
                              showRoomDetails: showRoomDetails,
                            ),
                      details: showRoomDetails
                          ? DesktopRoomDetailsPanel(
                              roomId: selectedRoom.id,
                              roomName: selectedRoom.name,
                              avatarUrl: selectedRoom.avatarUrl,
                              onTimelineAction: (action) =>
                                  ChatDetailPage.openPanelAction(
                                    _selectedChatKey,
                                    action,
                                  ),
                              onRoomLeft: _clearSelectedRoom,
                              onRoomDetailsChanged: (patch) =>
                                  _desktopRoomDetailsHandler?.call(patch),
                            )
                          : null,
                    )
                  : MaxContentWidth(child: _pages[navigationIndex]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedChat({
    required bool embedded,
    bool paneVisible = true,
    bool nativeChatRoute = false,
    bool canShowRoomDetails = false,
    bool showRoomDetails = false,
    VoidCallback? onToggleDetailsPanel,
  }) {
    final room = _selectedRoom!;
    final unreadOverride = ref.watch(roomUnreadOverrideProvider(room.id));
    final hasUnread = roomHasUnread(room, unreadOverride);
    return ChatDetailPage(
      key: _selectedChatKey,
      roomId: room.id,
      roomName: room.name,
      avatarUrl: room.avatarUrl,
      nameEventId: room.nameEventId,
      avatarEventId: room.avatarEventId,
      isDm: room.roomType == 'dm',
      initialMessageId: _selectedMessageId,
      subtitle: hasUnread
          ? (room.unreadCount > 0 ? '${room.unreadCount} 条未读消息' : '已标记未读')
          : '在线',
      embedded: embedded,
      paneVisible: paneVisible,
      nativeChatRoute: nativeChatRoute,
      onBack: nativeChatRoute ? null : (embedded ? null : _clearSelectedRoom),
      detailsPanelOpen: showRoomDetails,
      onToggleDetailsPanel: canShowRoomDetails
          ? onToggleDetailsPanel ??
                () => setState(() => _showRoomDetails = !_showRoomDetails)
          : null,
      onRoomLeft: _clearSelectedRoom,
      onRoomDetailsChanged: _updateSelectedRoomDetails,
      onRegisterRoomDetailsHandler: _registerDesktopRoomDetailsHandler,
    );
  }

  Widget _buildMobileChatList({
    bool showFloatingActionButton = true,
  }) => ChatPage(
    key: ValueKey((
      'mobile-chat-list',
      _desktopRoomSource,
      _selectedDesktopSpace?.id,
    )),
    title: switch (_desktopRoomSource) {
      _DesktopRoomSource.allChats => null,
      _DesktopRoomSource.unread => '未读',
      _DesktopRoomSource.directMessages => '私聊',
      _DesktopRoomSource.ungroupedRooms => '未归属群组',
      _DesktopRoomSource.space => _selectedDesktopSpace?.name,
    },
    unreadOnly: _desktopRoomSource == _DesktopRoomSource.unread,
    directMessagesOnly: _desktopRoomSource == _DesktopRoomSource.directMessages,
    ungroupedRoomsOnly: _desktopRoomSource == _DesktopRoomSource.ungroupedRooms,
    spaceId: _selectedDesktopSpace?.id,
    autoSelectFirstRoom: false,
    showFloatingActionButton: showFloatingActionButton,
    onRoomSelected: Theme.of(context).platform == TargetPlatform.android
        ? _selectRoom
        : null,
  );

  Widget _buildDesktopRoomList({
    Widget? filters,
    bool highlightSelection = true,
  }) {
    final selectedRoomId = highlightSelection ? _selectedRoom?.id : null;
    final stableMaterialKey = filters != null
        ? const ValueKey('material-chat-list')
        : null;
    return switch (_desktopRoomSource) {
      _DesktopRoomSource.unread || _DesktopRoomSource.allChats => ChatPage(
        key: stableMaterialKey ?? ValueKey(_desktopRoomSource),
        unreadOnly: _desktopRoomSource == _DesktopRoomSource.unread,
        emptyLabel: _desktopRoomSource == _DesktopRoomSource.unread
            ? '没有未读会话'
            : null,
        embedded: true,
        filters: filters,
        title: filters == null ? '全部会话' : '聊天',
        autoSelectFirstRoom: false,
        selectedRoomId: selectedRoomId,
        onRoomSelected: _selectRoom,
      ),
      _DesktopRoomSource.directMessages => ChatPage(
        key: stableMaterialKey ?? const ValueKey('desktop-direct-messages'),
        embedded: true,
        filters: filters,
        title: '私聊',
        autoSelectFirstRoom: filters == null,
        emptyLabel: '暂无私聊',
        directMessagesOnly: true,
        selectedRoomId: selectedRoomId,
        onRoomSelected: _selectRoom,
      ),
      _DesktopRoomSource.ungroupedRooms => ChatPage(
        key: stableMaterialKey ?? const ValueKey('desktop-ungrouped-rooms'),
        embedded: true,
        filters: filters,
        title: '未归属群组',
        autoSelectFirstRoom: filters == null,
        emptyLabel: '暂无未归属群组',
        ungroupedRoomsOnly: true,
        selectedRoomId: selectedRoomId,
        onRoomSelected: _selectRoom,
      ),
      _DesktopRoomSource.space => switch (_selectedDesktopSpace) {
        final space? => ChatPage(
          key: stableMaterialKey ?? ValueKey('desktop-space:${space.id}'),
          embedded: true,
          filters: filters,
          title: space.name,
          autoSelectFirstRoom: filters == null,
          emptyLabel: '该空间暂无房间',
          spaceId: space.id,
          selectedRoomId: selectedRoomId,
          onRoomSelected: _selectRoom,
        ),
        null => const _DesktopEmptyRoomList(),
      },
    };
  }
}
