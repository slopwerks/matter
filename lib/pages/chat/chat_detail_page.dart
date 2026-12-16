import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/foundation.dart'
    show listEquals, mapEquals, setEquals, defaultTargetPlatform;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';

import '../../features/push/push_runtime.dart';
import '../../features/diagnostics/diagnostic_exporter.dart'
    show redactLogMessage;
import '../../features/audio/audio_playback_provider.dart';
import '../../features/audio/audio_message_bar.dart';
import '../../features/audio/audio_player_panel.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/connection_provider.dart';
import '../../providers/keyboard_insets_provider.dart';
import '../../providers/chat_visual_settings_provider.dart';
import '../../providers/timeline_event_settings_provider.dart';
import '../../providers/message_cache_persistence.dart';
import '../../providers/message_ordering.dart';
import '../../providers/text_selection_target.dart';
import '../../providers/message_history_cursor.dart';
import '../../providers/image_view_history.dart';
import '../../providers/mutable_state.dart';
import '../../src/rust/api/matrix.dart';
import '../../src/rust/api/matrix/unread.dart' as unread;
import '../../theme/neu_colors.dart';
import '../../theme/tokens.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/chat_route_scope.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/material_list_detail.dart';
import '../../widgets/max_content_width.dart';
import '../../widgets/glass.dart';
import '../../widgets/neu_surface.dart';
import '../../widgets/sheets.dart';
import 'attachment_caption_composer.dart' show attachmentCaptionClearance;
import 'chat_timestamp.dart';
import 'chat_notice_frame.dart';
import 'composer_picker_panel.dart';
import 'desktop_file_drop.dart';
import 'date_separator.dart';
import 'floating_date_header.dart';
import 'forward_message_sheet.dart';
import 'latest_message_control.dart';
import 'local_outgoing_matcher.dart';
import 'material_room_details_panel.dart';
import 'message_group.dart';
import 'image_message_runs.dart';
import 'message_input.dart';
import 'pinned_messages_page.dart';
import 'pinned_messages_stack.dart';
import 'room_management_page.dart';
import 'room_moderation_helpers.dart';
import 'room_sticker_packs_page.dart';
import 'room_metadata_patch.dart';
import 'room_state_edit_tracker.dart';
import 'search_page.dart';
import '../../providers/search_navigation_provider.dart';
import 'search_navigation_controls.dart';
import 'open_search_result.dart';
import 'send_flight.dart';
import 'timeline/timeline_clustering.dart' show clusterTimelineMessages;
import 'timeline/timeline_inset_scope.dart';
import 'timeline/timeline_plus_one.dart' show plusOneEligibleIds;
import 'unread_messages_banner.dart';
import 'unread_navigation.dart';
import 'material_unread_pill.dart';
import 'action_failure_message.dart';

export '../../widgets/chat_route_scope.dart' show chatRouteObserver;

class ChatDetailPage extends ConsumerStatefulWidget {
  final String roomId;
  final String roomName;
  final String? avatarUrl;
  final String? nameEventId;
  final String? avatarEventId;
  final String subtitle;
  final bool isDm;
  final String? initialMessageId;
  final bool embedded;
  final bool nativeChatRoute;

  /// The route was pushed from a search results page and can pop back to it.
  final bool openedFromSearch;
  final bool paneVisible;
  final VoidCallback? onBack;
  static void openPanelAction(GlobalKey chatKey, RoomPanelAction action) {
    final state = chatKey.currentState;
    if (state is _ChatDetailPageState) state._openPanelAction(action);
  }

  /// The shell owns system back for a retained single-pane chat.
  static void handleSystemBack(GlobalKey chatKey) {
    final state = chatKey.currentState;
    if (state is _ChatDetailPageState) state._handleSystemBack();
  }

  static void jumpToMessage(GlobalKey chatKey, String messageId) {
    final state = chatKey.currentState;
    if (state is _ChatDetailPageState) {
      unawaited(state._jumpToInitialMessage(messageId));
    }
  }

  final bool detailsPanelOpen;
  final VoidCallback? onToggleDetailsPanel;
  final VoidCallback? onRoomLeft;
  final ValueChanged<RoomMetadataPatch>? onRoomDetailsChanged;

  /// Lets an external owner (the desktop details panel is a sibling of this
  /// page in the desktop layout) route room-details edits through this
  /// page's [_roomNameEdit]/[_roomAvatarEdit] trackers, so edits made
  /// outside this page get the same sync-echo rollback protection as edits
  /// made from the room management page inside it.
  final void Function(ValueChanged<RoomMetadataPatch>)?
  onRegisterRoomDetailsHandler;

  const ChatDetailPage({
    super.key,
    required this.roomId,
    required this.roomName,
    this.avatarUrl,
    this.nameEventId,
    this.avatarEventId,
    this.subtitle = '在线',
    this.isDm = false,
    this.initialMessageId,
    this.embedded = false,
    this.nativeChatRoute = false,
    this.openedFromSearch = false,
    this.paneVisible = true,
    this.onBack,
    this.detailsPanelOpen = false,
    this.onToggleDetailsPanel,
    this.onRoomLeft,
    this.onRoomDetailsChanged,
    this.onRegisterRoomDetailsHandler,
  });

  @override
  ConsumerState<ChatDetailPage> createState() => _ChatDetailPageState();
}

class _ChatDetailPageState extends ConsumerState<ChatDetailPage>
    with RouteAware, WidgetsBindingObserver {
  /// Monotonic counter for room activations across page instances. The
  /// dispose microtask clears the global current-room only when THIS page
  /// still holds the latest activation: a re-push of the same room during
  /// the pop animation must not have its activation wiped by the dying
  /// page (its microtask would otherwise match the shared room id).
  static int _activationCounter = 0;

  /// The activation id this page last wrote (0 = never activated).
  int _activationId = 0;

  Completer<void>? _timelineAttached;
  late final _scrollController = ScrollController(
    onAttach: (_) {
      _timelineAttached?.complete();
      _timelineAttached = null;
    },
  );
  final _scrollViewportKey = GlobalKey();
  final _timelineCenterKey = GlobalKey();
  String? _timelinePivotEndId;
  Set<String> _timelinePivotRunIds = const {};
  bool _timelinePivotAlbum = false;
  bool _timelinePivotEndsCluster = true;
  bool _isJumpingToMessage = false;
  bool _userScrollActive = false;
  final _messageInputKey = GlobalKey<MessageInputState>();
  final Map<String, GlobalKey> _messageAnchorKeys = {};
  final Map<String, GlobalKey> _stableMessageAnchorKeys = {};
  late final MutableState<String?> _currentRoomIdNotifier;

  /// Latest live notifier, retained only for the deferred dispose cleanup.
  /// Normal writes re-read the family because session invalidation disposes
  /// its previous notifier while this page can remain mounted.
  MutableState<String?>? _roomViewOwnerStateForDispose;

  Future<void> _subscriptionLifecycle = Future.value();
  bool _subscriptionsDesired = false;
  bool _viewSuspended = false;

  /// The account the subscriptions were (last) opened under; used to detect
  /// an account switch-back that must re-subscribe.
  String? _subscriptionsAccount;
  String? _typingSubscriptionId;
  String? _roomSubscriptionId;
  ModalRoute<dynamic>? _route;
  List<({ChatRouteObserver observer, ModalRoute<dynamic> route})>
  _routeBindings = [];
  bool get _routesCurrent =>
      _routeBindings.every((entry) => entry.route.isCurrent);
  bool _tabActive = true;
  bool get _paneVisible => widget.paneVisible && _tabActive;
  final List<ChatMessage> _olderMessages = [];
  final List<MessageGroup> _groupedMessages = [];
  final Map<String, ChatMessage> _messageIndex = {};
  final List<_TimelineEntry> _timelineEntries = [];
  final Map<Key, int> _timelineEntryIndexByKey = {};
  final Map<String, GlobalKey> _dateSeparatorKeys = {};
  List<ChatMessage> _displayedMessages = [];

  /// Last copy of each repeated text message; those rows show the inline +1.
  Set<String> _plusOneIds = const {};
  final _floatingDateMessageTimestamps = ValueNotifier<Map<GlobalKey, String>>(
    const {},
  );
  bool _hasTimelineGroups = false;
  late String _roomName;
  String? _avatarUrl;
  String? _nameEventId;
  String? _avatarEventId;

  /// State-event IDs distinguish repeated values (A → B → A), so a cached A
  /// cannot be mistaken for the final A's echo.
  final _roomNameEdit = RoomStateEditTracker();
  final _roomAvatarEdit = RoomStateEditTracker();
  List<ChatMessage>? _lastMessageMergeInput;
  List<LocalOutgoingMessage>? _lastLocalMergeInput;
  RoomAccountKey? _lastLocalRoomAccountKey;
  List<ChatMessage> _lastTimelineMessages = const [];
  List<ChatMessage>? _lastDerivedMessagesInput;
  Set<String>? _lastDerivedRedactedIds;
  TimelineEventSettings? _lastDerivedEventSettings;
  int _olderMessagesRevision = 0;
  int _lastDerivedOlderMessagesRevision = -1;
  int _sortOverrideRevision = 0;
  int _lastDerivedSortOverrideRevision = -1;
  bool _isLoadingOlder = false;
  bool _hasMoreMessages = true;
  int _liveHistoryGeneration = 0;
  RoomAccountKey? _liveHistoryKey;
  unread.RoomUnreadState? _entryUnread;
  String? _entryUnreadOwner;
  bool _jumpingToUnread = false;
  bool _markingEntryRead = false;
  AxisDirection? _unreadDirection;
  bool _unreadPositionScheduled = false;
  bool _entryMessagesRefreshPending = false;
  bool _refreshUnreadOnActivation = false;
  String? _unreadRetryTargetId;
  UnreadNavigation? _unreadNavigation;
  int _unreadScanGeneration = 0;
  bool _unreadScanRunning = false;
  String? _unreadNextBatch;
  Object? _unreadScanError;
  bool _unreadCandidateUpdateScheduled = false;
  bool get _showUnreadNavigation => _entryUnread != null;
  double _unreadTopInset = 0;
  double get _noticeGap => context.isMaterial ? ChatNoticeFrame.topGap : 0;
  double get _unreadBannerExtent =>
      context.isMaterial ? 0 : unreadMessagesBannerHeight;
  double _unreadBottomInset = 0;
  final _unreadPageTokens = <String>{};
  bool _olderLoadArmed = true;
  bool _automaticOlderLoadBlocked = false;
  bool _olderLoadBlockedByError = false;
  // Set when the auto-pagination block was decided while the ignore list
  // was still unknown (first load with no snapshot): "no visible messages"
  // computed without the filter must not block the room forever. The build
  // clears it once the list arrives (see _rebuildDerivedMessages / the
  // ignored-list watch).
  bool _olderLoadBlockedWithUnknownList = false;
  String _derivedMessagesFingerprint = '';
  InputPanelMode _inputPanelMode = InputPanelMode.none;
  double? _composerChromeHeight;
  double _typingChromeHeight = 0;
  double _panelBaselineHeight = 0;
  double _transitionPickerBaselineHeight = 0;
  bool _keyboardHandoffActive = false;
  int _keyboardHandoffGeneration = 0;
  bool _keyboardHandoffCheckScheduled = false;
  ProviderSubscription<AsyncValue<dynamic>>? _keyboardInsetsSubscription;
  bool _nativeKeyboardInsets = false;
  bool _keyboardAnimating = false;
  double? _settledKeyboardPixels;
  final _pickerExtent = ValueNotifier((height: 0.0, resizing: false));
  final _timelineBottomInset = ValueNotifier(0.0);
  double get _expandedPickerHeight => _pickerExtent.value.height;
  bool get _isPickerResizing => _pickerExtent.value.resizing;
  Timer? _pickerResizeTimer;
  Timer? _sentNoticeTimer;
  Timer? _forwardNoticeTimer;
  bool _showLatestMessageControl = false;
  bool _showSentNotice = false;
  ChatRoom? _forwardNoticeRoom;
  final Set<String> _insertionAnimationIds = {};
  final Set<String> _lateralInsertionAnimationIds = {};
  int _messageJumpGeneration = 0;
  final _jumpHighlight = ValueNotifier<String?>(null);
  Map<String, Contact> _rowMembers = const {};
  Map<String, String?> _rowAvatars = const {};
  Set<String> _rowInsertionIds = const {};
  Set<String> _rowLateralInsertionIds = const {};
  Map<String, Uint8List> _rowLocalPreviews = const {};
  (String, bool, bool)? _rowPresentation;
  int _rowContentRevision = 0;
  int _pinnedStackVisibleCount = 0;

  /// Measured height of the floating top bar (SafeArea + panel included).
  /// Null until the first layout; [build] falls back to the design estimate
  /// [_headerChromeHeight] before that.
  double? _measuredHeaderHeight;

  /// True while the timeline shows a detached history slice loaded by
  /// [_loadMessageContext] instead of the live window. The slice does not
  /// connect to the live window yet. Forward pages fill that gap; only an
  /// actual event overlap reconnects it, unless the user explicitly returns
  /// to the latest window.
  bool _focusedBrowsing = false;
  int _focusedWindowGeneration = 0;
  String? _focusedOlderAnchorId;
  String? _focusedNewerAnchorId;
  MessageHistoryCursor? _focusedLiveCursor;
  bool _isLoadingNewer = false;
  bool _hasMoreNewerMessages = true;
  bool _newerLoadArmed = true;
  bool _newerLoadBlocked = false;
  bool _newerLoadBlockedByError = false;
  bool _newerLoadBlockedWithUnknownList = false;
  bool _isJoiningFocusedHistory = false;
  bool _initialMessageJumpPending = false;
  bool _searchRouteOpen = false;

  /// Remote event ids that have already been matched with a local outgoing
  /// message. Keeps duplicate sends of the same payload from being incorrectly
  /// collapsed onto the same remote event.
  final Set<String> _consumedRemoteIds = {};

  /// Decoded preview bytes for optimistic image rows, keyed by local message
  /// id. Rebuilt from the outgoing provider whenever a local image is queued,
  /// so the timeline can paint the picked file before the upload produces a
  /// `mxc://` source.
  final Map<String, Uint8List> _localImagePreviews = {};

  /// Maps a remote event id to the stable flight id of the local message it
  /// replaced. Used to keep [SendFlightTarget] state alive across the
  /// local-to-remote transition.
  final Map<String, String> _remoteToLocalFlightId = {};

  /// Maps a matched remote event id to the optimistic local timestamp it
  /// replaced. This keeps rapid sends visually ordered by send intent while
  /// the server copy takes over from the local optimistic row.
  final Map<String, int> _remoteToLocalSortTimestamp = {};
  bool _keepPickerDuringKeyboardOpen = false;
  bool _keyboardWasVisible = false;
  double _lastKeyboardHeight = 0;
  bool _attachmentInputFocused = false;
  Object? _composerConfiguration;
  MessageInput? _composerContent;

  static const double _olderLoadTriggerMinDistance = 1200.0;
  static const double _olderLoadTriggerViewportMultiplier = 2.0;
  static const double _olderLoadRearmDistance = 480.0;
  static const double _baseInputChromeHeight = 60.0;
  // Floating glass header: 12pt gap above a ~54pt panel (38pt row + v8
  // padding), then an 8pt gap before the pinned stack / timeline clearance.
  // The panel height is measured at runtime (CJK text metrics can exceed the
  // estimate); these constants are only the first-frame fallback.
  static const double _headerTopGap = 12.0;
  static const double _headerPanelHeight = 54.0;
  static const double _headerBottomGap = 8.0;
  static const double _headerChromeHeight =
      _headerTopGap + _headerPanelHeight + _headerBottomGap;
  static const double _headerCompactBreakpoint = 480.0;
  static const Duration _sentNoticeDuration = Duration(milliseconds: 2800);
  static const Duration _forwardNoticeDuration = Duration(seconds: 4);
  static const Duration _insertionAnimationLifetime = Duration(
    milliseconds: 500,
  );
  static const Duration _sendFlightBurstSuppression = Duration(
    milliseconds: 450,
  );
  DateTime _sendFlightSuppressedUntil = DateTime.fromMillisecondsSinceEpoch(0);

  void _setInputPanelMode(InputPanelMode mode) {
    if (mode == InputPanelMode.keyboard &&
        MediaQuery.viewInsetsOf(context).bottom <= 0) {
      _keyboardWasVisible = false;
    }
    if (_inputPanelMode == mode) return;
    _keyboardWasVisible = false;
    final pickerIsOpen =
        _inputPanelMode == InputPanelMode.emoji ||
        _inputPanelMode == InputPanelMode.attachment;
    final opensPicker =
        mode == InputPanelMode.emoji || mode == InputPanelMode.attachment;
    final hasSoftKeyboard = switch (Theme.of(context).platform) {
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => false,
      _ => true,
    };
    final currentBaseHeight = _panelBaselineHeight > 0
        ? _panelBaselineHeight
        : ComposerPickerPanel.baseHeight;
    final transitionToKeyboard =
        hasSoftKeyboard && pickerIsOpen && mode == InputPanelMode.keyboard;
    _keyboardHandoffGeneration++;
    _keyboardHandoffCheckScheduled = false;
    if (transitionToKeyboard && MediaQuery.viewInsetsOf(context).bottom <= 0) {
      // A previous hide completion does not complete this new opening.
      _settledKeyboardPixels = null;
    }
    _keyboardHandoffActive =
        hasSoftKeyboard &&
        (transitionToKeyboard ||
            (opensPicker && MediaQuery.viewInsetsOf(context).bottom > 0));
    setState(() {
      _keepPickerDuringKeyboardOpen = transitionToKeyboard;
      _transitionPickerBaselineHeight = transitionToKeyboard
          ? currentBaseHeight
          : 0;
      if (mode == InputPanelMode.none) {
        _keepPickerDuringKeyboardOpen = false;
        _transitionPickerBaselineHeight = 0;
      }
      if (mode != InputPanelMode.attachment) {
        _attachmentInputFocused = false;
      }
      if (!opensPicker || (pickerIsOpen && _inputPanelMode != mode)) {
        _pickerExtent.value = (height: 0.0, resizing: false);
      }
      _inputPanelMode = mode;
    });
    if (transitionToKeyboard &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS) &&
        MediaQuery.viewInsetsOf(context).bottom <= 0) {
      unawaited(_checkHardwareKeyboard(_keyboardHandoffGeneration));
    }
  }

  Future<void> _checkHardwareKeyboard(int generation) async {
    try {
      final suppressed =
          await const MethodChannel('moe.aks.matter/keyboard_state')
              .invokeMethod<bool>(
                defaultTargetPlatform == TargetPlatform.iOS
                    ? 'hasHardwareKeyboard'
                    : 'isSoftKeyboardSuppressed',
              );
      if (!mounted ||
          generation != _keyboardHandoffGeneration ||
          suppressed != true ||
          MediaQuery.viewInsetsOf(context).bottom > 0) {
        return;
      }
      setState(() {
        _keepPickerDuringKeyboardOpen = false;
        _transitionPickerBaselineHeight = 0;
        _keyboardHandoffActive = false;
        _keyboardHandoffCheckScheduled = false;
      });
    } on MissingPluginException {
      // Platforms without a hardware query use native IME completion.
    } on PlatformException {
      // A failed capability query is not evidence that the IME is suppressed.
    }
  }

  void _scheduleKeyboardHandoffCheck() {
    if (!_keyboardHandoffActive || _keyboardHandoffCheckScheduled) return;
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final confirmedZero =
        _nativeKeyboardInsets &&
        !_keyboardAnimating &&
        _settledKeyboardPixels == 0;
    if (_keepPickerDuringKeyboardOpen
        ? inset <= 0 && !confirmedZero
        : inset > 0) {
      return;
    }
    if (_nativeKeyboardInsets) {
      final target = _settledKeyboardPixels;
      if (_keyboardAnimating ||
          target == null ||
          (inset * View.of(context).devicePixelRatio - target).abs() > 1) {
        return;
      }
    } else if (_keepPickerDuringKeyboardOpen &&
        inset < _transitionPickerBaselineHeight - 1) {
      // Without native completion, retain the baseline rather than guessing
      // that a pause at an intermediate height means the IME has finished.
      return;
    }
    _keyboardHandoffCheckScheduled = true;
    final generation = _keyboardHandoffGeneration;
    var stableFrames = 0;
    var lastInset = inset;
    void check(Duration _) {
      if (!mounted || generation != _keyboardHandoffGeneration) return;
      final current = MediaQuery.viewInsetsOf(context).bottom;
      final target = _settledKeyboardPixels;
      if ((_nativeKeyboardInsets &&
              (_keyboardAnimating ||
                  target == null ||
                  (current * View.of(context).devicePixelRatio - target).abs() >
                      1)) ||
          (_keepPickerDuringKeyboardOpen
              ? current <= 0 &&
                    !(_nativeKeyboardInsets &&
                        !_keyboardAnimating &&
                        _settledKeyboardPixels == 0)
              : current > 0)) {
        _keyboardHandoffCheckScheduled = false;
        return;
      }
      stableFrames = (current - lastInset).abs() < 0.5 ? stableFrames + 1 : 0;
      lastInset = current;
      // Observe settled geometry without adding a fixed-duration tail.
      if (stableFrames >= 2) {
        setState(() {
          if (current > _panelBaselineHeight) _panelBaselineHeight = current;
          _keepPickerDuringKeyboardOpen = false;
          _transitionPickerBaselineHeight = 0;
          _keyboardHandoffActive = false;
          _keyboardHandoffCheckScheduled = false;
        });
        return;
      }
      WidgetsBinding.instance.addPostFrameCallback(check);
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    WidgetsBinding.instance.addPostFrameCallback(check);
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _requestReplyKeyboard() {
    _keyboardWasVisible = false;
    _setInputPanelMode(InputPanelMode.keyboard);
    _messageInputKey.currentState?.showKeyboard();
  }

  @override
  void initState() {
    super.initState();
    widget.onRegisterRoomDetailsHandler?.call(_handleRoomDetailsChanged);
    if (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS) {
      void applyKeyboardState(AsyncValue<dynamic> next) {
        if (next.hasError) {
          _nativeKeyboardInsets = false;
          return;
        }
        final event = next.asData?.value;
        if (event is! Map) return;
        _nativeKeyboardInsets = true;
        _keyboardAnimating = event['animating'] == true;
        _settledKeyboardPixels = (event['height'] as num?)?.toDouble();
      }

      applyKeyboardState(ref.read(keyboardInsetsProvider));
      _keyboardInsetsSubscription = ref.listenManual(keyboardInsetsProvider, (
        _,
        next,
      ) {
        if (!mounted) return;
        setState(() => applyKeyboardState(next));
      });
    }
    WidgetsBinding.instance.addObserver(this);
    _roomName = widget.roomName;
    _avatarUrl = widget.avatarUrl;
    _nameEventId = widget.nameEventId;
    _avatarEventId = widget.avatarEventId;
    _currentRoomIdNotifier = ref.read(currentRoomIdProvider.notifier);
    if (widget.initialMessageId != null) {
      _initialMessageJumpPending = true;
    }
    final roomAccountKey = activeRoomAccountKey(ref, widget.roomId);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(replyingToProvider(roomAccountKey).notifier).value = null;
      _activateRoom(resetAutoReadSuppression: true);
      if (widget.initialMessageId case final messageId?) {
        unawaited(_jumpToInitialMessage(messageId));
      }
    });
    // Switching away clears the Rust-side room/typing subscriptions; coming
    // back to the original account must re-subscribe (and re-mark the room
    // as being viewed under the right account). `_activateRoom`'s
    // `_setSubscriptionsDesired` early-returns when the desired flag already
    // matches, so reset it first. Switching to another account (defense in
    // depth: navigation usually already deactivates) drops the view
    // ownership so no auto-read or subscription runs under the new account.
    ref.listenManual(activeUserIdProvider, (_, next) {
      if (!mounted) return;
      if (_subscriptionsAccount == null && next != null) {
        // Opened before login completed: adopt the first account and
        // activate under it (same as the management/pinned pages), instead
        // of misreading it as a switch-away and tearing down forever.
        // `_activateRoom`'s `_setSubscriptionsDesired` early-returns when
        // the desired flag already matches, so reset it first — a pre-login
        // postFrame activation may have registered subscriptions against
        // the pending (account-less) client, and they must be rebuilt under
        // the real account (same discipline as the switch-back branch).
        if (_subscriptionsDesired) {
          _setSubscriptionsDesired(false);
        }
        _subscriptionsAccount = next;
        _activateRoom(resetAutoReadSuppression: true);
      } else if (next == _subscriptionsAccount) {
        // Back on the original account: re-subscribe and re-mark the room
        // as being viewed. `_activateRoom`'s `_setSubscriptionsDesired`
        // early-returns when the desired flag already matches, so reset it
        // first — through the real unsubscribe path so the old subscription
        // ids are torn down, not by clobbering the flag.
        if (_subscriptionsDesired) {
          _setSubscriptionsDesired(false);
        }
        _activateRoom(resetAutoReadSuppression: true);
      } else if (next != null) {
        _cancelUnreadScan();
        // Switched to another account: drop the view ownership so no
        // auto-read or subscription runs under the new account.
        _exitFocusedBrowsing(scrollToLatest: false);
        if (_currentRoomIdNotifier.value == widget.roomId) {
          _currentRoomIdNotifier.value = null;
          _setRoomViewOwner(null);
        }
        _setSubscriptionsDesired(false);
      } else {
        _cancelUnreadScan();
        // Logged out entirely: same teardown as switching away.
        _exitFocusedBrowsing(scrollToLatest: false);
        if (_currentRoomIdNotifier.value == widget.roomId) {
          _currentRoomIdNotifier.value = null;
          _setRoomViewOwner(null);
        }
        _setSubscriptionsDesired(false);
      }
    });
  }

  @override
  void didUpdateWidget(covariant ChatDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.paneVisible != oldWidget.paneVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_paneVisible) {
          _activateRoom();
        } else {
          _deactivateRoom();
        }
      });
    }
    if (oldWidget.roomName != widget.roomName) {
      _roomName = widget.roomName;
    }
    if (oldWidget.avatarUrl != widget.avatarUrl) {
      _avatarUrl = widget.avatarUrl;
    }
    if (oldWidget.nameEventId != widget.nameEventId) {
      _nameEventId = widget.nameEventId;
    }
    if (oldWidget.avatarEventId != widget.avatarEventId) {
      _avatarEventId = widget.avatarEventId;
    }
    if (oldWidget.initialMessageId != widget.initialMessageId &&
        widget.initialMessageId != null) {
      final messageId = widget.initialMessageId!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) unawaited(_jumpToInitialMessage(messageId));
      });
    }
  }

  void _handleRoomDetailsChanged(RoomMetadataPatch patch) {
    if (!mounted || patch.roomId != widget.roomId) return;
    setState(() {
      switch (patch) {
        case RoomNamePatch():
          _roomNameEdit.record(
            currentEventId: _nameEventId,
            nextEventId: patch.nameEventId,
          );
          _roomName = patch.name;
          _nameEventId = patch.nameEventId;
          break;
        case RoomAvatarPatch():
          _roomAvatarEdit.record(
            currentEventId: _avatarEventId,
            nextEventId: patch.avatarEventId,
          );
          _avatarUrl = patch.avatarUrl;
          _avatarEventId = patch.avatarEventId;
          break;
      }
    });
    widget.onRoomDetailsChanged?.call(patch);
  }

  void _applySyncedRoomMeta(
    ({
      String name,
      String? avatarUrl,
      String? nameEventId,
      String? avatarEventId,
    })?
    meta,
  ) {
    if (meta == null) return;
    if (_roomNameEdit.shouldAccept(meta.nameEventId)) {
      _roomName = meta.name;
      _nameEventId = meta.nameEventId;
    }
    if (_roomAvatarEdit.shouldAccept(meta.avatarEventId)) {
      _avatarUrl = meta.avatarUrl;
      _avatarEventId = meta.avatarEventId;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final scope = ChatRouteScope.of(context);
    final active = scope?.active ?? true;
    if (active != _tabActive) {
      _tabActive = active;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_paneVisible) {
          _activateRoom();
        } else {
          _deactivateRoom();
        }
      });
    }
    final route = ModalRoute.of(context);
    final bindings = ChatRouteScope.routesOf(context);
    if (route == _route && listEquals(bindings, _routeBindings)) return;
    for (final entry in _routeBindings) {
      entry.observer.unsubscribe(this);
    }
    _route = route;
    _routeBindings = bindings;
    for (final entry in _routeBindings) {
      entry.observer.subscribe(this, entry.route);
    }
  }

  @override
  void didPopNext() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && (_route?.isCurrent ?? false)) {
        if (_viewSuspended) {
          _resumeSuspendedRoom();
        } else {
          _activateRoom();
        }
      }
    });
  }

  @override
  void didPushNext() {
    if (_routeBindings.any(
          (entry) => entry.observer.isCoveredByPopup(entry.route),
        ) &&
        _routeBindings.every(
          (entry) =>
              entry.route.isCurrent ||
              entry.observer.isCoveredByPopup(entry.route),
        )) {
      _suspendRoomView();
    } else {
      // A full page replaces this chat, so tear down its room subscriptions.
      _deactivateRoom();
    }
  }

  void _handleSystemBack() {
    if (!_paneVisible) return;
    if (_inputPanelMode != InputPanelMode.none ||
        MediaQuery.viewInsetsOf(context).bottom > 0) {
      SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
      _setInputPanelMode(InputPanelMode.none);
      return;
    }
    if (_hasSearchNavigation) {
      _closeSearchNavigation();
      return;
    }
    widget.onBack?.call();
  }

  bool get _hasSearchNavigation =>
      ref.read(searchNavigationProvider).session?.selectedRoomId ==
      widget.roomId;

  void _closeSearchNavigation() {
    ref.read(searchNavigationProvider.notifier).close();
    _messageJumpGeneration++;
    _isJumpingToMessage = false;
    _jumpHighlight.value = null;
    if (_initialMessageJumpPending) {
      setState(() => _initialMessageJumpPending = false);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        if (mounted) {
          if (_viewSuspended) {
            _resumeSuspendedRoom();
          } else if (_currentRoomIdNotifier.value != widget.roomId) {
            _activateRoom();
          }
        }
      case AppLifecycleState.inactive:
        // Transient focus loss (notification shade, system prompt) pauses
        // read ownership without rebuilding the room subscriptions.
        _suspendRoomView();
      case AppLifecycleState.paused ||
          AppLifecycleState.hidden ||
          AppLifecycleState.detached:
        // While the app is not visible the room must not be treated as
        // "being viewed": background sync would otherwise mark incoming
        // messages as read.
        _refreshUnreadOnActivation = true;
        _deactivateRoom();
    }
  }

  void _suspendRoomView() {
    if (_currentRoomIdNotifier.value != widget.roomId) return;
    _clearActiveRoomProviders();
    _viewSuspended = true;
    _keyboardHandoffGeneration++;
    _keyboardHandoffActive = false;
    _keyboardHandoffCheckScheduled = false;
    _keepPickerDuringKeyboardOpen = false;
    _transitionPickerBaselineHeight = 0;
    _cancelUnreadScan();
    _messageJumpGeneration++;
    _isJumpingToMessage = false;
  }

  void _clearActiveRoomProviders({bool clearCurrentRoom = false}) {
    final currentRoomIdNotifier = _currentRoomIdNotifier;
    final roomId = widget.roomId;
    final roomViewOwnerState = _roomViewOwnerStateForDispose;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      // Declarative page updates inside LayoutBuilder (e.g. SelectedChatNavigator)
      // trigger didPushNext during build/layout, when Riverpod forbids writes.
      final expectedActivation = ++_activationCounter;
      _activationId = expectedActivation;
      Future.microtask(() {
        if (!currentRoomIdNotifier.mounted ||
            _activationId != expectedActivation ||
            currentRoomIdNotifier.value != roomId) {
          return;
        }
        if (clearCurrentRoom) {
          currentRoomIdNotifier.value = null;
        }
        if (roomViewOwnerState case final state? when state.mounted) {
          state.value = null;
        }
      });
      return;
    }
    if (clearCurrentRoom && currentRoomIdNotifier.value == roomId) {
      currentRoomIdNotifier.value = null;
    }
    _setRoomViewOwner(null);
  }

  void _setRoomViewOwner(String? accountUserId) {
    final state = ref.read(roomViewOwnerProvider(widget.roomId).notifier);
    state.value = accountUserId;
    _roomViewOwnerStateForDispose = state;
  }

  void _resumeSuspendedRoom() {
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) return;
    if (!(_route?.isCurrent ?? ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    final activeAccount = ref.read(activeUserIdProvider);
    if (_subscriptionsAccount != null &&
        activeAccount != _subscriptionsAccount) {
      return;
    }
    _activateRoom();
  }

  void _deactivateRoom() {
    _messageJumpGeneration++;
    _isJumpingToMessage = false;
    _cancelUnreadScan();
    _entryMessagesRefreshPending = false;
    _viewSuspended = false;
    if (_currentRoomIdNotifier.value == widget.roomId) {
      _clearActiveRoomProviders(clearCurrentRoom: true);
    }
    _setSubscriptionsDesired(false);
  }

  void _activateRoom({bool resetAutoReadSuppression = false}) {
    if (!_paneVisible || !_routesCurrent) return;
    // Never activate unless the app itself is in the foreground: a route
    // callback (e.g. a cover popped while inactive/paused) must not make the
    // room "being viewed" again in the background. A null lifecycle state
    // means no event has been delivered yet (app start, tests); the first
    // real transition will re-evaluate activation either way.
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
      return;
    }
    if (!(_route?.isCurrent ?? ModalRoute.of(context)?.isCurrent ?? false)) {
      return;
    }
    // The page belongs to the account it was first subscribed under (or the
    // one it switched back to). Reactivation after an account switch (route
    // pop, app resume) must not activate — and advance receipts — under a
    // different account: the switch-away listener already tore down the
    // ownership, and only the switch-back listener may re-activate.
    final activeAccount = ref.read(activeUserIdProvider);
    if (_subscriptionsAccount != null &&
        activeAccount != _subscriptionsAccount) {
      return;
    }
    _currentRoomIdNotifier.value = widget.roomId;
    _viewSuspended = false;
    _activationId = ++_activationCounter;
    // Capture the existing read position before sync-driven auto-reads may
    // advance it. Subscriptions and cached rendering need not wait for this.
    _setRoomViewOwner(null);
    if (resetAutoReadSuppression) {
      setRoomAutoReadSuppressed(ref, widget.roomId, suppressed: false);
    }
    _setSubscriptionsDesired(true);
    unawaited(_primeAndRefreshMessages());
  }

  void _setSubscriptionsDesired(bool desired) {
    if (_subscriptionsDesired == desired) return;
    _subscriptionsDesired = desired;
    final roomId = widget.roomId;
    final accountUserId = desired ? ref.read(activeUserIdProvider) : null;
    // Only record the account when subscribing: on teardown the account must
    // stay at the last opened one so a switch-back listener can detect it.
    if (desired) {
      _subscriptionsAccount = accountUserId;
    }
    _subscriptionLifecycle = _subscriptionLifecycle.then((_) async {
      await Future.wait([
        _updateTypingSubscription(
          roomId,
          accountUserId: accountUserId,
          subscribe: desired,
        ),
        _updateRoomSubscription(
          roomId,
          accountUserId: accountUserId,
          subscribe: desired,
        ),
      ]);
    });
    unawaited(_subscriptionLifecycle);
  }

  Future<void> _updateTypingSubscription(
    String roomId, {
    required String? accountUserId,
    required bool subscribe,
  }) async {
    try {
      if (subscribe) {
        _typingSubscriptionId = await subscribeTypingForRoom(
          roomId: roomId,
          accountUserId: accountUserId,
        );
      } else {
        final subscriptionId = _typingSubscriptionId;
        _typingSubscriptionId = null;
        if (subscriptionId != null) {
          await unsubscribeTyping(
            roomId: roomId,
            subscriptionId: subscriptionId,
            accountUserId: _subscriptionsAccount,
          );
        }
      }
    } catch (error) {
      debugPrint(
        '${subscribe ? 'subscribe' : 'unsubscribe'}Typing failed: $error',
      );
    }
  }

  Future<void> _updateRoomSubscription(
    String roomId, {
    required String? accountUserId,
    required bool subscribe,
  }) async {
    try {
      if (subscribe) {
        _roomSubscriptionId = await subscribeRoomForReceipts(
          roomId: roomId,
          accountUserId: accountUserId,
        );
      } else {
        final subscriptionId = _roomSubscriptionId;
        _roomSubscriptionId = null;
        if (subscriptionId != null) {
          await unsubscribeRoomForReceipts(
            roomId: roomId,
            subscriptionId: subscriptionId,
            accountUserId: _subscriptionsAccount,
          );
        }
      }
    } catch (error) {
      debugPrint(
        '${subscribe ? 'subscribe' : 'unsubscribe'}RoomForReceipts failed: '
        '$error',
      );
    }
  }

  Future<void> _primeAndRefreshMessages() async {
    final account = ref.read(activeUserIdProvider);
    final activation = _activationId;
    _entryMessagesRefreshPending = true;
    try {
      if (account != null &&
          (_entryUnreadOwner != account || _refreshUnreadOnActivation)) {
        try {
          final entry = await unread.getRoomUnreadState(
            accountUserId: account,
            roomId: widget.roomId,
          );
          if (!mounted ||
              activation != _activationId ||
              ref.read(activeUserIdProvider) != account ||
              _viewSuspended) {
            return;
          }
          setState(() {
            final previous = _entryUnreadOwner == account ? _entryUnread : null;
            if (_entryUnreadOwner != account) _clearUnreadNavigation();
            _entryUnreadOwner = account;
            _refreshUnreadOnActivation = false;
            if (previous != null &&
                entry.throughEventId != null &&
                entry.throughEventId != previous.throughEventId) {
              // Extend the saved interval, never replace its old starting point
              // with the receipt that auto-read advanced during the last visit.
              _cancelUnreadScan();
              _unreadNextBatch = null;
              _unreadPageTokens.clear();
              _unreadScanError = null;
              final knownCount = _unreadNavigation?.candidateCount;
              final fallbackCount = math.max(
                knownCount != null && knownCount > 0
                    ? knownCount
                    : previous.unreadCount,
                entry.unreadCount,
              );
              _entryUnread = unread.RoomUnreadState(
                unreadCount: fallbackCount,
                readEventId: previous.readEventId,
                throughEventId: entry.throughEventId,
                boundaryResolved: previous.boundaryResolved,
              );
              _unreadNavigation!.complete = false;
            } else if (previous == null && entry.unreadCount > 0) {
              final navigation = UnreadNavigation(
                boundaryResolved: entry.boundaryResolved == true,
                eventIds: entry.unreadEventIds ?? const [],
                unresolvedIds: entry.unresolvedEventIds ?? const [],
                complete: entry.unreadEventIds != null,
              );
              if (!navigation.complete ||
                  navigation.hasUnresolved ||
                  navigation.firstNavigableId != null) {
                _entryUnread = entry;
                _unreadNavigation = navigation;
                _unreadDirection = null;
              }
            }
          });
        } catch (error) {
          debugPrint('capture unread position failed: $error');
        }
      }
      await primeMessageCache(ref, widget.roomId);
      if (!mounted ||
          _currentRoomIdNotifier.value != widget.roomId ||
          activation != _activationId ||
          _viewSuspended ||
          ref.read(activeUserIdProvider) != account) {
        return;
      }
      _setRoomViewOwner(account);
      // Fire the read marker without blocking the timeline: awaiting it first
      // delays message rendering on a slow network, and awaiting the refresh
      // first would leave the room marked unread for the whole refresh
      // duration (and permanently, if the user leaves mid-refresh).
      if (!ref.read(roomAutoReadSuppressedProvider(widget.roomId))) {
        unawaited(_markRoomReadAndRefreshList());
      }
      await refreshMessagesFromNetwork(ref, widget.roomId);
      if (mounted &&
          activation == _activationId &&
          ref.read(activeUserIdProvider) == account &&
          !_viewSuspended) {
        unawaited(_loadUnreadPages());
        _scheduleUnreadCandidateUpdate();
      }
    } finally {
      if (mounted && activation == _activationId) {
        _entryMessagesRefreshPending = false;
        _scheduleUnreadPosition();
      }
    }
  }

  Future<void> _markRoomReadAndRefreshList() async {
    // The receipts are written for the account that starts this call:
    // capture it before the await, and require the room's current viewer to
    // be that same account — both before sending (a switch between
    // activation and the call must not advance receipts for an account the
    // user is not looking at) and after (the local unread bookkeeping must
    // not apply to a different account that took over the room meanwhile).
    final startAccount = ref.read(activeUserIdProvider);
    // No account yet (deep-link before login completed): skip — a write
    // with an empty account id would be rejected by the Rust guard anyway
    // (same guard as clearViewedMarkedUnread / the flush path).
    if (startAccount == null ||
        ref.read(connectionProvider) == AppConnectionState.sessionExpired) {
      return;
    }
    if (ref.read(roomViewOwnerProvider(widget.roomId)) != startAccount) {
      return;
    }
    try {
      final cleared = await markRoomAsReadWithPushCleanup(
        accountUserId: startAccount,
        roomId: widget.roomId,
        // Opening the room clears a marked-unread flag via the store-checked
        // inner path (and our own pending override) — not the unconditional
        // explicit write, which is reserved for the explicit "标记为已读"
        // actions to avoid a per-open account-data write.
        explicit: false,
      );
      if (!mounted ||
          _currentRoomIdNotifier.value != widget.roomId ||
          ref.read(roomViewOwnerProvider(widget.roomId)) != startAccount ||
          ref.read(roomAutoReadSuppressedProvider(widget.roomId))) {
        return;
      }
      // Only claim the room is read when the flag was actually cleared (a
      // skipped clear's tail may still fail).
      if (cleared) {
        setRoomUnreadOverrideById(ref, widget.roomId, unread: false);
      }
      ref.invalidate(allChatRoomsProvider);
      ref.invalidate(allUngroupedRoomsProvider);
      ref.invalidate(allSpaceChildrenProvider);
      ref.invalidate(searchRoomsProvider);
    } catch (error) {
      debugPrint('markRoomAsRead failed: $error');
    }
  }

  Future<void> _markEntryRead() async {
    final account = _entryUnreadOwner;
    final entry = _entryUnread;
    final room = widget.roomId;
    if (_markingEntryRead ||
        entry == null ||
        account == null ||
        ref.read(activeUserIdProvider) != account) {
      return;
    }
    setState(() => _markingEntryRead = true);
    final revision = ref.read(roomAutoReadSuppressionRevisionProvider(room));
    bool current() =>
        mounted &&
        identical(entry, _entryUnread) &&
        widget.roomId == room &&
        ref.read(activeUserIdProvider) == account &&
        ref.read(roomAutoReadSuppressionRevisionProvider(room)) == revision;
    try {
      final cleared = await markRoomAsReadWithPushCleanup(
        accountUserId: account,
        roomId: room,
        explicit: true,
      );
      if (!current()) return;
      if (!cleared) throw StateError('未能清除未读标记');
      setRoomAutoReadSuppressed(ref, room, suppressed: false);
      setRoomUnreadOverrideById(ref, room, unread: false);
      ref.invalidate(allChatRoomsProvider);
      ref.invalidate(allUngroupedRoomsProvider);
      ref.invalidate(allSpaceChildrenProvider);
      ref.invalidate(searchRoomsProvider);
      setState(_clearUnreadNavigation);
    } catch (error) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(actionFailureMessage(error))));
      }
    } finally {
      if (mounted) setState(() => _markingEntryRead = false);
    }
  }

  void _scheduleUnreadPosition() {
    if (_entryUnread == null ||
        !context.isMaterial ||
        _unreadPositionScheduled) {
      return;
    }
    _unreadPositionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _unreadPositionScheduled = false;
      if (!mounted || _entryUnread == null) return;
      final navigation = _unreadNavigation;
      final id = _unreadRetryTargetId ?? navigation?.firstNavigableId;
      final box = id == null
          ? null
          : _messageAnchorKeys[id]?.currentContext?.findRenderObject();
      final viewport = _scrollViewportKey.currentContext?.findRenderObject();
      final hasViewport = viewport is RenderBox && viewport.hasSize;
      final readableTop = _unreadTopInset;
      final readableBottom = hasViewport
          ? viewport.size.height - _unreadBottomInset
          : 0.0;

      AxisDirection? direction;
      var targetVisibleInReadableViewport = false;

      if (!hasViewport || readableBottom <= readableTop) {
        return;
      }

      if (id != null) {
        if (box is RenderBox &&
            box.attached &&
            box.hasSize &&
            hasViewport &&
            readableBottom > readableTop &&
            _unreadMessagePainted(box, viewport)) {
          final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
          final fits = box.size.height <= readableBottom - readableTop;
          if (top < readableTop - 1) {
            direction = AxisDirection.up;
          } else if (top >= readableBottom ||
              (fits && top + box.size.height > readableBottom + 1)) {
            direction = AxisDirection.down;
          } else {
            direction = null;
            targetVisibleInReadableViewport = true;
          }
        } else if (_messageIndex.containsKey(id)) {
          final target = _timelineEntryIndexForMessage(id);
          final built = _builtMessageEntryIndices();
          if (target != null && built.isNotEmpty) {
            if (target < built.first) {
              direction = AxisDirection.down;
            } else if (target > built.last) {
              direction = AxisDirection.up;
            }
          }
        } else if (!_entryMessagesRefreshPending) {
          if (_focusedBrowsing &&
              ref
                  .read(messageCacheProvider(widget.roomId))
                  .any((message) => message.id == id)) {
            direction = AxisDirection.down;
          } else {
            direction = AxisDirection.up;
          }
        }
      } else if (_unreadScanError != null) {
        direction = AxisDirection.up;
      } else if (_unreadNeedsHistoryFallback && !_entryMessagesRefreshPending) {
        final oldestId = _displayedMessages.isEmpty
            ? null
            : _displayedMessages.first.id;
        final oldestBox = oldestId == null
            ? null
            : _messageAnchorKeys[oldestId]?.currentContext?.findRenderObject();
        final oldestVisible =
            !_hasMoreMessages &&
            (_displayedMessages.isEmpty ||
                (oldestBox is RenderBox &&
                    oldestBox.attached &&
                    oldestBox.hasSize &&
                    hasViewport &&
                    readableBottom > readableTop &&
                    _unreadMessagePainted(oldestBox, viewport) &&
                    oldestBox
                            .localToGlobal(Offset.zero, ancestor: viewport)
                            .dy >=
                        readableTop - 1));
        if (oldestVisible) {
          if (!_jumpingToUnread &&
              !_isJumpingToMessage &&
              !_initialMessageJumpPending &&
              !_viewSuspended &&
              (_route?.isCurrent ?? true)) {
            setState(_clearUnreadNavigation);
            return;
          }
        } else {
          direction = AxisDirection.up;
        }
      }

      if (direction == AxisDirection.down &&
          !_focusedBrowsing &&
          _scrollController.hasClients &&
          _distanceFromLatest(_scrollController.position) <= 1.0) {
        direction = null;
      }

      final canAutoClearVisibleTarget =
          targetVisibleInReadableViewport &&
          id != null &&
          !(navigation?.hasUnresolvedBefore(id) ?? false) &&
          (_unreadRetryTargetId == null || _unreadRetryTargetId == id) &&
          !_jumpingToUnread &&
          !_isJumpingToMessage &&
          !_initialMessageJumpPending &&
          !_viewSuspended &&
          (_route?.isCurrent ?? true);
      if (canAutoClearVisibleTarget) {
        setState(_clearUnreadNavigation);
        return;
      }
      if (direction != _unreadDirection) {
        setState(() => _unreadDirection = direction);
      }
    });
  }

  void _cancelUnreadScan() {
    _unreadScanGeneration++;
    _unreadScanRunning = false;
  }

  void _clearUnreadNavigation() {
    if (_jumpingToUnread) {
      _messageJumpGeneration++;
      _isJumpingToMessage = false;
    }
    _cancelUnreadScan();
    _entryUnread = null;
    _unreadDirection = null;
    _unreadNavigation = null;
    _unreadNextBatch = null;
    _unreadScanError = null;
    _unreadRetryTargetId = null;
    _unreadPageTokens.clear();
  }

  bool get _unreadNeedsHistoryFallback =>
      _entryUnread != null &&
      !(_unreadNavigation?.complete ?? true) &&
      (_entryUnread!.readEventId == null ||
          _entryUnread!.throughEventId == null);

  Future<void> _retryUnreadPages() async {
    setState(() => _unreadScanError = null);
    await _loadUnreadPages();
  }

  Future<void> _loadUnreadPages() async {
    final entry = _entryUnread;
    final navigation = _unreadNavigation;
    final account = _entryUnreadOwner;
    if (entry == null ||
        navigation == null ||
        account == null ||
        navigation.complete ||
        _unreadScanRunning ||
        _unreadScanError != null ||
        entry.readEventId == null ||
        entry.throughEventId == null) {
      return;
    }
    final generation = ++_unreadScanGeneration;
    _unreadScanRunning = true;
    bool current() =>
        mounted &&
        generation == _unreadScanGeneration &&
        identical(_entryUnread, entry) &&
        !_viewSuspended &&
        _currentRoomIdNotifier.value == widget.roomId &&
        ref.read(activeUserIdProvider) == account;
    try {
      final ignored = await ref.read(ignoredUserIdsProvider.future);
      while (current() && !navigation.complete) {
        final page = await unread.getUnreadPage(
          accountUserId: account,
          roomId: widget.roomId,
          readEventId: entry.readEventId!,
          throughEventId: entry.throughEventId!,
          nextBatch: _unreadNextBatch,
          ignoredUserIds: ignored.toList(),
        );
        if (!current()) return;
        if (!page.reachedEnd) {
          final token = page.nextBatch;
          if (token == null || !_unreadPageTokens.add(token)) {
            throw StateError('未读分页没有前进，请重试');
          }
        }
        setState(() {
          if (page.resetBefore) _unreadRetryTargetId = null;
          navigation.addPage(
            page.eventIds,
            unresolvedIds: page.unresolvedEventIds,
            reachedEnd: page.reachedEnd,
            resetBefore: page.resetBefore,
            boundaryResolved: page.boundaryResolved,
          );
          _unreadNextBatch = page.nextBatch;
        });
        _scheduleUnreadCandidateUpdate();
        await WidgetsBinding.instance.endOfFrame;
      }
    } catch (error) {
      if (current()) setState(() => _unreadScanError = error);
    } finally {
      if (mounted && generation == _unreadScanGeneration) {
        _unreadScanRunning = false;
        _scheduleUnreadCandidateUpdate();
      }
    }
  }

  bool _unreadMessagePainted(RenderBox box, RenderBox viewport) {
    RenderObject? node = box;
    while (node != null && !identical(node, viewport)) {
      if ((node is RenderOffstage && node.offstage) ||
          (node is RenderOpacity && node.opacity == 0) ||
          (node is RenderAnimatedOpacity && node.opacity.value == 0) ||
          (node is RenderIgnorePointer && node.ignoring) ||
          (node is RenderExcludeSemantics && node.excluding)) {
        return false;
      }
      node = node.parent;
    }
    return node != null;
  }

  void _scheduleUnreadCandidateUpdate() {
    if (_unreadCandidateUpdateScheduled || _entryUnread == null) return;
    _unreadCandidateUpdateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _unreadCandidateUpdateScheduled = false;
      final navigation = _unreadNavigation;
      if (!mounted ||
          navigation == null ||
          _entryUnread == null ||
          _viewSuspended ||
          _isJumpingToMessage ||
          _jumpingToUnread ||
          _initialMessageJumpPending ||
          _currentRoomIdNotifier.value != widget.roomId ||
          ref.read(activeUserIdProvider) != _entryUnreadOwner ||
          !(_route?.isCurrent ?? true)) {
        return;
      }
      final ignored = ref.read(ignoredUserIdsProvider).value;
      if (ignored == null) return;
      final previousCount = navigation.candidateCount;
      final previousTarget = navigation.firstNavigableId;
      final previouslyUnresolved = navigation.hasUnresolved;
      final redacted = ref.read(
        redactedMessageIdsProvider(activeRoomAccountKey(ref, widget.roomId)),
      );
      navigation.exclude(redacted);
      if (ref.read(messageCacheOwnerProvider(widget.roomId)) !=
          _entryUnreadOwner) {
        return;
      }
      final known = <String, ChatMessage>{
        for (final message in ref.read(messageCacheProvider(widget.roomId)))
          message.id: message,
        for (final message in _olderMessages) message.id: message,
        for (final message in _displayedMessages) message.id: message,
      };
      for (final message in known.values) {
        if (isUnableToDecryptPlaceholder(message)) continue;
        navigation.resolve(
          message.id,
          candidate:
              !message.isMe &&
              message.msgType != MessageType.event &&
              !ignored.contains(message.senderId),
        );
      }
      if (_unreadRetryTargetId != null &&
          navigation.isExcluded(_unreadRetryTargetId!)) {
        _unreadRetryTargetId = null;
      }
      final noUnreadLeft =
          _unreadScanError == null &&
          !_unreadNeedsHistoryFallback &&
          _unreadRetryTargetId == null &&
          navigation.firstNavigableId == null &&
          navigation.complete &&
          !navigation.hasUnresolved;
      if (noUnreadLeft) {
        setState(_clearUnreadNavigation);
        return;
      }
      if (previousCount != navigation.candidateCount ||
          previousTarget != navigation.firstNavigableId ||
          previouslyUnresolved != navigation.hasUnresolved) {
        setState(() {});
        _scheduleUnreadPosition();
      }
    });
  }

  Future<void> _jumpToFirstUnread() async {
    final entry = _entryUnread;
    final account = _entryUnreadOwner;
    if (entry == null || account == null || _jumpingToUnread) return;
    final activation = _activationId;
    bool current() =>
        mounted &&
        identical(_entryUnread, entry) &&
        activation == _activationId &&
        !_viewSuspended &&
        _currentRoomIdNotifier.value == widget.roomId &&
        ref.read(activeUserIdProvider) == account;
    // Capture before awaiting ignored users or context loading.
    var targetId = _unreadRetryTargetId ?? _unreadNavigation?.firstNavigableId;
    setState(() => _jumpingToUnread = true);
    try {
      final ignored = await ref.read(ignoredUserIdsProvider.future);
      if (!current()) return;
      if (targetId == null && _unreadNeedsHistoryFallback) {
        final context = await unread.getUnreadContext(
          accountUserId: account,
          roomId: widget.roomId,
          readEventId: entry.readEventId,
          ignoredUserIds: ignored.toList(),
        );
        if (!current()) return;
        targetId = context
            .where(
              (message) =>
                  !message.isMe &&
                  message.msgType != MessageType.event &&
                  !ignored.contains(message.senderId) &&
                  !isUnableToDecryptPlaceholder(message),
            )
            .firstOrNull
            ?.id;
        if (targetId == null) throw StateError('暂时没有可定位的历史消息，请稍后重试');
      }
      if (targetId == null) return;
      _unreadRetryTargetId = targetId;
      final target = _messageIndex[targetId];
      if (target != null &&
          (target.isMe || ignored.contains(target.senderId))) {
        _unreadRetryTargetId = null;
        _unreadNavigation?.resolve(targetId, candidate: false);
        _scheduleUnreadCandidateUpdate();
        return;
      }
      _jumpHighlight.value = null;
      final located = await _jumpToMessage(targetId, unreadTarget: true);
      if (current() && located) setState(_clearUnreadNavigation);
    } catch (error) {
      if (mounted && _entryUnread == entry) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('无法定位未读消息: $error')));
      }
    } finally {
      if (mounted) {
        setState(() => _jumpingToUnread = false);
        _scheduleUnreadCandidateUpdate();
      }
    }
  }

  Map<String, String?> _buildAvatarMap(List<Contact> members) {
    final map = <String, String?>{};
    for (final m in members) {
      map[m.id] = m.avatarUrl;
    }
    return map;
  }

  @override
  void dispose() {
    _cancelUnreadScan();
    WidgetsBinding.instance.removeObserver(this);
    for (final entry in _routeBindings) {
      entry.observer.unsubscribe(this);
    }
    final currentRoomIdNotifier = _currentRoomIdNotifier;
    final roomId = widget.roomId;
    final roomViewOwnerState = _roomViewOwnerStateForDispose;
    // Riverpod forbids touching providers during dispose; defer both the
    // active-room and the view-owner clears to a microtask (the same batch
    // the sync stream observes, so an auto-read cannot slip in between).
    Future.microtask(() {
      if (currentRoomIdNotifier.mounted &&
          _activationId == _activationCounter &&
          currentRoomIdNotifier.value == roomId) {
        _activationId = 0;
        currentRoomIdNotifier.value = null;
        // The cached notifier may already be released if its container was
        // torn down; guard before touching it.
        if (roomViewOwnerState case final state? when state.mounted) {
          state.value = null;
        }
      }
    });
    _setSubscriptionsDesired(false);
    _pickerResizeTimer?.cancel();
    _pickerExtent.dispose();
    _timelineBottomInset.dispose();
    _keyboardInsetsSubscription?.close();
    _sentNoticeTimer?.cancel();
    _forwardNoticeTimer?.cancel();
    _jumpHighlight.dispose();
    _floatingDateMessageTimestamps.dispose();
    _timelineAttached?.complete();
    _timelineAttached = null;
    _scrollController.dispose();
    super.dispose();
  }

  double _distanceFromLatest(ScrollMetrics metrics) {
    return math.max(0, metrics.pixels - metrics.minScrollExtent);
  }

  double _distanceFromOlderEdge(ScrollMetrics metrics) {
    return math.max(0, metrics.maxScrollExtent - metrics.pixels);
  }

  double _olderLoadTriggerDistance(ScrollMetrics metrics) {
    return math.max(
      _olderLoadTriggerMinDistance,
      metrics.viewportDimension * _olderLoadTriggerViewportMultiplier,
    );
  }

  void _updateLatestMessageControl(ScrollMetrics metrics) {
    final shouldShow = shouldShowLatestMessageControl(
      distanceFromLatest: _distanceFromLatest(metrics),
      viewportDimension: metrics.viewportDimension,
      currentlyVisible: _showLatestMessageControl,
    );
    if (shouldShow == _showLatestMessageControl) return;

    if (!shouldShow) {
      _sentNoticeTimer?.cancel();
    }
    setState(() {
      _showLatestMessageControl = shouldShow;
      if (!shouldShow) _showSentNotice = false;
    });
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    final metrics = notification.metrics;
    if (notification.depth != 0) return false;
    _scheduleUnreadPosition();
    _updateLatestMessageControl(metrics);
    if (notification is UserScrollNotification) {
      _userScrollActive = notification.direction != ScrollDirection.idle;
    }
    if (notification is ScrollStartNotification) {
      // Scrolling away ends a "select text" mode started from the menu.
      ref.read(textSelectionTargetProvider.notifier).clear();
      _userScrollActive = notification.dragDetails != null || _userScrollActive;
      if (_userScrollActive) {
        _newerLoadArmed = true;
        _olderLoadArmed = true;
      }
    }
    if (_userScrollActive) {
      final delta = switch (notification) {
        ScrollUpdateNotification() => notification.scrollDelta ?? 0,
        OverscrollNotification() => notification.overscroll,
        _ => 0.0,
      };
      if (delta < 0) _maybeLoadNewerMessages(metrics);
      if (delta > 0) _maybeLoadOlderMessages(metrics);
    } else if (_timelinePivotEndId == null) {
      _maybeLoadOlderMessages(metrics);
    }
    if (notification is ScrollEndNotification) _userScrollActive = false;
    return false;
  }

  void _maybeLoadOlderMessages(ScrollMetrics metrics) {
    if (_isJumpingToMessage) return;
    final distanceFromOlderEdge = _distanceFromOlderEdge(metrics);
    final triggerDistance = _olderLoadTriggerDistance(metrics);
    if (distanceFromOlderEdge > triggerDistance + _olderLoadRearmDistance) {
      // Re-arm the auto-load when the user scrolls away from the older
      // edge — but do NOT clear the automatic-load block: an all-ignored
      // page set it to stop auto-paginating through ignored history, and
      // scrolling away must not let each return to the top pull another
      // page. The manual retry entry and the ignore-list arrival re-arm
      // it instead.
      if (_timelinePivotEndId == null) _olderLoadArmed = true;
      if (_olderLoadBlockedByError) {
        _olderLoadBlockedByError = false;
        _automaticOlderLoadBlocked = false;
      }
    }

    if (_olderLoadArmed &&
        !_automaticOlderLoadBlocked &&
        !_isLoadingOlder &&
        _hasMoreMessages &&
        _paginationAnchorId() != null &&
        distanceFromOlderEdge <= triggerDistance) {
      _olderLoadArmed = false;
      if (_timelinePivotEndId != null) _newerLoadArmed = false;
      unawaited(_loadOlderMessages());
    }
  }

  void _maybeLoadNewerMessages(ScrollMetrics metrics) {
    if (!_focusedBrowsing ||
        _initialMessageJumpPending ||
        _isJumpingToMessage) {
      return;
    }
    final distance = _distanceFromLatest(metrics);
    final trigger = _olderLoadTriggerDistance(metrics);
    if (distance > trigger + _olderLoadRearmDistance) {
      if (_newerLoadBlockedByError) {
        _newerLoadBlocked = false;
        _newerLoadBlockedByError = false;
      }
    }
    if (_newerLoadArmed &&
        !_newerLoadBlocked &&
        !_isLoadingNewer &&
        _hasMoreNewerMessages &&
        distance <= trigger) {
      _newerLoadArmed = false;
      _olderLoadArmed = false;
      unawaited(_loadNewerMessages());
    }
  }

  bool _handleScrollMetricsNotification(
    ScrollMetricsNotification notification,
  ) {
    if (notification.depth != 0) return false;
    _scheduleUnreadPosition();
    _updateLatestMessageControl(notification.metrics);
    if (_timelinePivotEndId == null) {
      _maybeLoadOlderMessages(notification.metrics);
    }
    return false;
  }

  void _scrollToLatest() {
    if (_timelinePivotEndId != null) {
      setState(() => _setTimelinePivot(null));
    }
    _sentNoticeTimer?.cancel();
    if (_showSentNotice) {
      setState(() => _showSentNotice = false);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      final position = _scrollController.position;
      _scrollController.animateTo(
        position.minScrollExtent,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _mentionUser(String userId) {
    _messageInputKey.currentState?.insertMention(userId);
    _setInputPanelMode(InputPanelMode.keyboard);
  }

  String _messageLayoutId(ChatMessage message) =>
      messageSendFlightId(message.id, _remoteToLocalFlightId) ?? message.id;

  void _setTimelinePivot(ChatImageRun? run, {bool endsCluster = true}) {
    final ids = run?.messages.map(_messageLayoutId).toSet() ?? const <String>{};
    final endId = run == null ? null : _messageLayoutId(run.messages.last);
    final album = run?.album ?? false;
    if (_timelinePivotEndId == endId &&
        _timelinePivotEndsCluster == endsCluster &&
        _timelinePivotAlbum == album &&
        ids.length == _timelinePivotRunIds.length &&
        ids.every(_timelinePivotRunIds.contains)) {
      return;
    }
    _timelinePivotEndId = endId;
    _timelinePivotRunIds = ids;
    _timelinePivotAlbum = album;
    _timelinePivotEndsCluster = endsCluster;
    _lastDerivedMessagesInput = null;
  }

  void _anchorTimelineAtMessage(String messageId) {
    final runs = chatImageRuns(_displayedMessages);
    for (var i = 0; i < runs.length; i++) {
      final run = runs[i];
      if (!run.messages.any((message) => message.id == messageId)) continue;
      final last = run.messages.last;
      final next = i + 1 < runs.length ? runs[i + 1].messages.first : null;
      _setTimelinePivot(
        run,
        endsCluster:
            next == null ||
            next.senderId != last.senderId ||
            chatDateKey(next.timestamp) != chatDateKey(last.timestamp),
      );
      return;
    }
  }

  int? _timelineEntryIndexForMessage(String messageId) {
    for (var index = 0; index < _timelineEntries.length; index++) {
      if (_timelineEntries[index].group?.messages.any(
            (message) =>
                message.id == messageId ||
                _messageLayoutId(message) == messageId,
          ) ??
          false) {
        return index;
      }
    }
    return null;
  }

  List<int> _builtMessageEntryIndices() {
    final indices = <int>[];
    for (var index = 0; index < _timelineEntries.length; index++) {
      final group = _timelineEntries[index].group;
      if (group == null) continue;
      if (group.messages.any(
        (message) => _messageAnchorKeys[message.id]?.currentContext != null,
      )) {
        indices.add(index);
      }
    }
    return indices;
  }

  Future<bool> _loadMessageContext(String messageId, int generation) async {
    final contextMessages = await getMessagesAround(
      roomId: widget.roomId,
      eventId: messageId,
      limit: 60,
    );
    if (!contextMessages.any((message) => message.id == messageId)) {
      return false;
    }
    if (!mounted || generation != _messageJumpGeneration) return false;
    final history = ref.read(
      messageHistoryCursorProvider(activeRoomAccountKey(ref, widget.roomId)),
    );
    final knownIds = {
      ..._displayedMessages.map((message) => message.id),
      ..._olderMessages.map((message) => message.id),
      if (!_focusedBrowsing)
        ...ref
            .read(messageCacheProvider(widget.roomId))
            .where(
              (message) =>
                  history.anchorId == null ||
                  history.connectedEventIds.contains(message.id),
            )
            .map((message) => message.id),
    };
    final connected = contextMessages.any(
      (message) => knownIds.contains(message.id),
    );
    if (connected) {
      final additions = contextMessages
          .where((message) => !knownIds.contains(message.id))
          .toList();
      if (additions.isNotEmpty) {
        setState(() {
          _olderMessages.addAll(additions);
          _olderMessages.sort(compareChatMessages);
          _olderMessagesRevision++;
        });
        await WidgetsBinding.instance.endOfFrame;
      }
    } else {
      // Keep the detached slice separate until forward pages really overlap
      // the live window. The two pagination anchors use server order, not the
      // timestamp order used to lay out bubbles.
      setState(() {
        _setTimelinePivot(null);
        _focusedBrowsing = true;
        _focusedWindowGeneration++;
        _focusedOlderAnchorId = contextMessages.first.id;
        _focusedNewerAnchorId = contextMessages.last.id;
        _focusedLiveCursor = history;
        _isLoadingNewer = false;
        _hasMoreNewerMessages = true;
        _newerLoadArmed = true;
        _newerLoadBlocked = false;
        _newerLoadBlockedByError = false;
        _newerLoadBlockedWithUnknownList = false;
        _olderMessages
          ..clear()
          ..addAll(contextMessages);
        _olderMessages.sort(compareChatMessages);
        _olderMessagesRevision++;
        // The pagination anchor moves to the slice's oldest message; blocks
        // decided against the old window do not apply to it.
        _hasMoreMessages = true;
        _automaticOlderLoadBlocked = false;
        _olderLoadBlockedByError = false;
        _olderLoadArmed = true;
      });
      await WidgetsBinding.instance.endOfFrame;
    }
    return mounted && generation == _messageJumpGeneration;
  }

  void _exitFocusedBrowsing({
    bool scrollToLatest = true,
    bool cancelPendingJump = true,
  }) {
    if (cancelPendingJump) {
      _messageJumpGeneration++;
      _isJumpingToMessage = false;
    }
    if (!_focusedBrowsing) {
      if (_timelinePivotEndId != null) setState(() => _setTimelinePivot(null));
      return;
    }
    setState(() {
      _setTimelinePivot(null);
      _focusedBrowsing = false;
      _focusedWindowGeneration++;
      _focusedOlderAnchorId = null;
      _focusedNewerAnchorId = null;
      _isLoadingNewer = false;
      // Drop the detached slice so the merged timeline is the pure live
      // window again — keeping it would re-expose the gap below the slice.
      _olderMessages.clear();
      _olderMessagesRevision++;
      _automaticOlderLoadBlocked = false;
      _olderLoadBlockedByError = false;
    });
    if (scrollToLatest) _scrollToLatest();
  }

  Future<bool> _waitForTimeline(int generation) async {
    // Initial member/ignore-list/cache loads can keep the scroll view out of
    // the tree. Resume on its actual attachment, including after a rebuild.
    while (mounted &&
        generation == _messageJumpGeneration &&
        !_scrollController.hasClients) {
      await (_timelineAttached ??= Completer<void>()).future;
    }
    return mounted && generation == _messageJumpGeneration;
  }

  Future<bool> _jumpToMessage(
    String messageId, {
    bool unreadTarget = false,
  }) async {
    final generation = ++_messageJumpGeneration;
    _isJumpingToMessage = true;
    try {
      if (!await _waitForTimeline(generation)) return false;
      if (!_messageIndex.containsKey(messageId)) {
        final history = ref.read(
          messageHistoryCursorProvider(
            activeRoomAccountKey(ref, widget.roomId),
          ),
        );
        if (_focusedBrowsing &&
            ref
                .read(messageCacheProvider(widget.roomId))
                .any((message) => message.id == messageId) &&
            (history.anchorId == null ||
                history.connectedEventIds.contains(messageId))) {
          // The target lives in the live window that focused browsing hides:
          // return to the live timeline instead of detaching again.
          _exitFocusedBrowsing(scrollToLatest: false, cancelPendingJump: false);
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || generation != _messageJumpGeneration) return false;
        }
        if (!_messageIndex.containsKey(messageId)) {
          final loaded = await _loadMessageContext(messageId, generation);
          if (!mounted || generation != _messageJumpGeneration) return false;
          if (!loaded) throw StateError('目标消息不可用或已被删除');
        }
      }
      setState(() => _anchorTimelineAtMessage(messageId));
      if (_messageIndex[messageId]?.msgType == MessageType.image) {
        ref
            .read(
              imageViewHistoryProvider((
                account: ref.read(activeUserIdProvider) ?? 'anonymous',
                room: widget.roomId,
              )).notifier,
            )
            .viewed(messageId);
      }
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _messageJumpGeneration) return false;
      if (!await _waitForTimeline(generation)) return false;
      final targetIndex = _timelineEntryIndexForMessage(messageId);
      if (targetIndex == null) {
        throw StateError('目标消息不可用或已被删除');
      }

      BuildContext? targetContext =
          _messageAnchorKeys[messageId]?.currentContext;
      if (targetContext == null) {
        final position = _scrollController.position;
        final denominator = math.max(1, _timelineEntries.length - 1);
        final estimatedOffset = _timelinePivotEndId != null
            ? 0.0
            : position.minScrollExtent +
                  (position.maxScrollExtent - position.minScrollExtent) *
                      targetIndex /
                      denominator;
        _scrollController.jumpTo(
          estimatedOffset.clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
        );
        var previousOffset = double.nan;
        var previousMaxExtent = double.nan;
        for (var attempt = 0; attempt < 24; attempt++) {
          await WidgetsBinding.instance.endOfFrame;
          if (!mounted || generation != _messageJumpGeneration) return false;
          targetContext = _messageAnchorKeys[messageId]?.currentContext;
          if (targetContext != null) break;
          final builtIndices = _builtMessageEntryIndices();
          if (builtIndices.isEmpty) continue;
          final firstBuilt = builtIndices.first;
          final lastBuilt = builtIndices.last;
          final direction = targetIndex < firstBuilt
              ? -1.0
              : targetIndex > lastBuilt
              ? 1.0
              : 0.0;
          // The target's group is built but its row is not laid out yet —
          // give the next frame a chance instead of failing immediately.
          if (direction == 0) continue;
          final offset = _scrollController.offset;
          // Stuck at a scroll edge with no extent growth: further jumps move
          // nothing, so stop instead of burning the remaining attempts.
          if (offset == previousOffset &&
              position.maxScrollExtent == previousMaxExtent) {
            break;
          }
          previousOffset = offset;
          previousMaxExtent = position.maxScrollExtent;
          final distance = direction < 0
              ? firstBuilt - targetIndex
              : targetIndex - lastBuilt;
          final builtSpan = math.max(1, lastBuilt - firstBuilt + 1);
          final viewportSteps = (distance / builtSpan).clamp(0.75, 4.0);
          final nextOffset =
              offset + direction * position.viewportDimension * viewportSteps;
          _scrollController.jumpTo(
            nextOffset.clamp(
              position.minScrollExtent,
              position.maxScrollExtent,
            ),
          );
        }
      }
      if (targetContext == null) {
        throw StateError('无法定位目标消息');
      }
      if (!targetContext.mounted) {
        throw StateError('目标消息已离开时间线');
      }
      if (unreadTarget) {
        final navigation = _unreadNavigation;
        if (navigation == null) return false;
        final box = targetContext.findRenderObject();
        final viewport = _scrollViewportKey.currentContext?.findRenderObject();
        if (box is! RenderBox ||
            viewport is! RenderBox ||
            !box.hasSize ||
            !viewport.hasSize) {
          throw StateError('目标消息尚未完成布局');
        }
        final readableTop =
            _unreadTopInset + (_showUnreadNavigation ? _unreadBannerExtent : 0);
        final readableHeight =
            viewport.size.height - _unreadBottomInset - readableTop;
        if (readableHeight <= 0) return false;
        final fits = box.size.height <= readableHeight;
        // A successful entry jump opens the beginning, including long bodies.
        final destination =
            readableTop + (fits ? (readableHeight - box.size.height) / 2 : 0);
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        final position = _scrollController.position;
        await _scrollController.animateTo(
          (position.pixels + destination - top).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          ),
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      } else {
        await Scrollable.ensureVisible(
          targetContext,
          alignment: 0.5,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOutCubic,
        );
      }
      if (!mounted || generation != _messageJumpGeneration) return false;
      if (unreadTarget) {
        // animateTo completes before the final scroll offset is laid out.
        await WidgetsBinding.instance.endOfFrame;
        if (!mounted || generation != _messageJumpGeneration) return false;
        final box = _messageAnchorKeys[messageId]?.currentContext
            ?.findRenderObject();
        final viewport = _scrollViewportKey.currentContext?.findRenderObject();
        if (box is! RenderBox ||
            viewport is! RenderBox ||
            !box.attached ||
            !box.hasSize ||
            !viewport.hasSize) {
          return false;
        }
        final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
        final readableTop =
            _unreadTopInset + (_showUnreadNavigation ? _unreadBannerExtent : 0);
        final bottom = viewport.size.height - _unreadBottomInset;
        if (!_unreadMessagePainted(box, viewport) ||
            top < readableTop - 1 ||
            top >= bottom ||
            (box.size.height <= bottom - readableTop &&
                top + box.size.height > bottom + 1)) {
          return false;
        }
      }
      _jumpHighlight.value = null;
      _jumpHighlight.value = messageId;
      HapticFeedback.selectionClick();
      final showHistoryNotice = _hasSearchNavigation
          ? ref
                .read(searchNavigationProvider.notifier)
                .claimHistoryNotice(widget.roomId, messageId)
          : _focusedBrowsing;
      if (showHistoryNotice && _focusedBrowsing) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('正在浏览历史消息，可继续滚动或回到最新'),
            duration: Duration(seconds: 2),
          ),
        );
      }
      return true;
    } catch (error, stack) {
      if (!mounted || generation != _messageJumpGeneration) return false;
      logAppMessage(
        level: 'error',
        tag: 'message-jump',
        message: redactLogMessage(
          'jump_failed user_id=${ref.read(activeUserIdProvider)} '
          'room_id=${widget.roomId} event_id=$messageId '
          'timeline_attached=${_scrollController.hasClients} '
          'target_loaded=${_messageIndex.containsKey(messageId)}\n'
          '$error\n$stack',
        ),
      );
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('无法跳转到该消息: $error')));
      return false;
    } finally {
      if (mounted && generation == _messageJumpGeneration) {
        _isJumpingToMessage = false;
        _scheduleUnreadCandidateUpdate();
      }
    }
  }

  Future<void> _jumpToInitialMessage(String messageId) async {
    final generation = _messageJumpGeneration + 1;
    try {
      final located = await _jumpToMessage(messageId);
      if (mounted && generation == _messageJumpGeneration) {
        ref
            .read(searchNavigationProvider.notifier)
            .reportLocation(widget.roomId, messageId, located);
      }
    } finally {
      if (mounted) {
        if (generation == _messageJumpGeneration &&
            _focusedBrowsing &&
            !_messageIndex.containsKey(messageId)) {
          _exitFocusedBrowsing(scrollToLatest: false, cancelPendingJump: false);
        }
        setState(() => _initialMessageJumpPending = false);
      }
    }
  }

  Future<void> _openMessageSearch({
    bool sharedMedia = false,
    SearchNavigationSession? initialSearch,
  }) async {
    if (_searchRouteOpen) return;
    if (initialSearch?.returnToSearch == true &&
        widget.openedFromSearch &&
        Navigator.of(context).canPop()) {
      ref.read(searchNavigationProvider.notifier).close();
      Navigator.of(context).pop();
      return;
    }
    final account = ref.read(activeUserIdProvider);
    final roomId = widget.roomId;
    _searchRouteOpen = true;
    MessageSearchResult? selectedResult;
    try {
      final messageId = await ChatSearchPage.open(
        context,
        roomId: initialSearch == null ? widget.roomId : initialSearch.roomId,
        sharedMedia: sharedMedia,
        initialSearch: initialSearch,
        onResultSelected: (result) => selectedResult = result,
      );
      if (messageId != null &&
          mounted &&
          widget.roomId == roomId &&
          ref.read(activeUserIdProvider) == account) {
        final selected = selectedResult;
        if (selected != null && selected.roomId != roomId) {
          await openSearchResult(context, ref, selected, replace: true);
          return;
        }
        final located = await _jumpToMessage(messageId);
        if (mounted) {
          ref
              .read(searchNavigationProvider.notifier)
              .reportLocation(roomId, messageId, located);
        }
      }
    } finally {
      _searchRouteOpen = false;
    }
  }

  Future<void> _navigateSearchResult(int direction) async {
    await ref.read(searchNavigationProvider.notifier).navigate(direction, (
      result,
    ) async {
      if (!mounted) return false;
      if (result.roomId == widget.roomId) return _jumpToMessage(result.eventId);
      return openSearchResult(
        context,
        ref,
        result,
        replace: true,
        waitForLocation: true,
      );
    });
  }

  Widget _buildUnreadJumpControl({
    required unread.RoomUnreadState? entryUnread,
    required bool unreadLoading,
    required bool unreadUnavailable,
  }) {
    final unreadCountDisplay =
        _unreadNavigation?.candidateCount ?? entryUnread?.unreadCount ?? 0;
    return MaterialUnreadPill(
      label: _unreadScanError != null
          ? '加载失败 · 重试'
          : unreadUnavailable
          ? '暂无可定位的未读'
          : _unreadNeedsHistoryFallback
          ? '查看较早消息'
          : unreadLoading
          ? '正在定位未读…'
          : unreadCountDisplay > 0
          ? '$unreadCountDisplay 条新消息'
          : '未读消息',
      loading: unreadLoading,
      failed: _unreadScanError != null,
      below: _unreadDirection == AxisDirection.down,
      onMarkRead: _markingEntryRead ? null : _markEntryRead,
      onJump: unreadUnavailable || unreadLoading
          ? null
          : _unreadScanError != null
          ? _retryUnreadPages
          : _jumpToFirstUnread,
    );
  }

  Future<void> _openAudioSource() async {
    final track = ref.read(audioPlaybackSessionProvider).current;
    if (track?.roomId == null || track?.messageId == null) return;
    if (track!.roomId == widget.roomId) {
      await _jumpToMessage(track.messageId!);
      return;
    }
    final rooms =
        ref.read(allChatRoomsProvider).asData?.value ?? const <ChatRoom>[];
    final room = rooms.where((room) => room.id == track.roomId).firstOrNull;
    await MaterialListDetail.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ChatDetailPage(
          roomId: track.roomId!,
          roomName: room?.name ?? '音频消息',
          avatarUrl: room?.avatarUrl,
          isDm: room?.roomType == 'dm',
          initialMessageId: track.messageId,
        ),
      ),
    );
  }

  void _openPanelAction(RoomPanelAction action) {
    switch (action) {
      case RoomPanelAction.search:
        unawaited(_openMessageSearch());
      case RoomPanelAction.pins:
        unawaited(_openPinnedMessages());
      case RoomPanelAction.media:
        unawaited(_openMessageSearch(sharedMedia: true));
      case RoomPanelAction.manage:
        break;
    }
  }

  Future<void> _openPinnedMessages() async {
    final messageId = await MaterialListDetail.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => PinnedMessagesPage(roomId: widget.roomId),
      ),
    );
    if (messageId != null && mounted) {
      await _jumpToMessage(messageId);
    }
  }

  /// Narrow header: the pinned/details actions collapse into this sheet.
  void _showMoreActions() {
    showNeuSheet<void>(
      context: context,
      child: Builder(
        builder: (sheetContext) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NeuSheetItem(
              icon: Icons.push_pin_outlined,
              label: '置顶消息',
              onTap: () {
                Navigator.of(sheetContext).pop();
                unawaited(_openPinnedMessages());
              },
            ),
            if (!widget.embedded) ...[
              const NeuSheetDivider(),
              NeuSheetItem(
                icon: Icons.info_outline_rounded,
                label: '房间详情',
                onTap: () {
                  Navigator.of(sheetContext).pop();
                  _showRoomDetails(context);
                },
              ),
            ],
          ],
        ),
      ),
    );
  }

  MessageSendPresentation _resolveSendPresentation() {
    final presentation = !_scrollController.hasClients
        ? MessageSendPresentation.flight
        : resolveMessageSendPresentation(
            distanceFromLatest: _distanceFromLatest(_scrollController.position),
            viewportDimension: _scrollController.position.viewportDimension,
          );
    if (presentation == MessageSendPresentation.quiet) return presentation;

    final now = DateTime.now();
    if (hasOngoingSendFlight) {
      _sendFlightSuppressedUntil = now.add(_sendFlightBurstSuppression);
      cancelOngoingSendFlights();
      return MessageSendPresentation.insert;
    }
    if (presentation == MessageSendPresentation.flight &&
        now.isBefore(_sendFlightSuppressedUntil)) {
      _sendFlightSuppressedUntil = now.add(_sendFlightBurstSuppression);
      return MessageSendPresentation.insert;
    }
    return presentation;
  }

  void _handleMessageQueued(
    String stableMessageId,
    MessageSendPresentation presentation,
  ) {
    // A send commits to the live timeline: leave focused history browsing so
    // the optimistic bubble and its echo are actually visible.
    _exitFocusedBrowsing();
    if (presentation == MessageSendPresentation.quiet) return;
    setState(() {
      _insertionAnimationIds.add(stableMessageId);
      if (presentation == MessageSendPresentation.insert) {
        _lateralInsertionAnimationIds.add(stableMessageId);
      }
    });
    Future<void>.delayed(_insertionAnimationLifetime, () {
      if (!mounted || !_insertionAnimationIds.contains(stableMessageId)) {
        return;
      }
      setState(() {
        _insertionAnimationIds.remove(stableMessageId);
        _lateralInsertionAnimationIds.remove(stableMessageId);
      });
    });
    _scrollToLatest();
  }

  void _showMessageSentNotice() {
    _sentNoticeTimer?.cancel();
    setState(() {
      _showLatestMessageControl = true;
      _showSentNotice = true;
    });
    _sentNoticeTimer = Timer(_sentNoticeDuration, () {
      if (!mounted) return;
      setState(() => _showSentNotice = false);
    });
  }

  void _handleMessageSent(
    MessageSendPresentation presentation,
    bool insertedOptimistically,
  ) {
    if (presentation == MessageSendPresentation.quiet) {
      _showMessageSentNotice();
      return;
    }
    if (!insertedOptimistically) {
      _scrollToLatest();
    }
  }

  void _showForwardNotice(ChatRoom room) {
    _forwardNoticeTimer?.cancel();
    setState(() => _forwardNoticeRoom = room);
    _forwardNoticeTimer = Timer(_forwardNoticeDuration, () {
      if (!mounted) return;
      setState(() => _forwardNoticeRoom = null);
    });
  }

  void _openForwardNoticeRoom() {
    final room = _forwardNoticeRoom;
    if (room == null) return;
    _forwardNoticeTimer?.cancel();
    setState(() => _forwardNoticeRoom = null);
    if (room.id == widget.roomId) return;
    MaterialListDetail.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => ChatDetailPage(
          roomId: room.id,
          roomName: room.name,
          avatarUrl: room.avatarUrl,
          nameEventId: room.nameEventId,
          avatarEventId: room.avatarEventId,
          isDm: room.roomType == 'dm',
          // Override-aware like the room list (the pushed page's header
          // recomputes live, but the snapshot must not claim "在线" for a
          // marked-unread target).
          subtitle: (() {
            final unreadOverride = ref.read(
              roomUnreadOverrideProvider(room.id),
            );
            final overrideApplies = unreadOverride?.appliesTo(room) ?? false;
            final hasUnread = overrideApplies
                ? unreadOverride!.unread
                : room.unreadCount > 0 || room.isMarkedUnread;
            return hasUnread
                ? (room.unreadCount > 0 ? '${room.unreadCount} 条未读消息' : '已标记未读')
                : '在线';
          })(),
        ),
      ),
    );
  }

  Future<void> _loadOlderMessages() async {
    if (_isJumpingToMessage || _isLoadingOlder || !_hasMoreMessages) {
      return;
    }

    final fromEventId = _paginationAnchorId();
    if (fromEventId == null) return;
    final revisionAtStart = _olderMessagesRevision;
    final accountAtStart = ref.read(activeUserIdProvider);
    final historyKey = (
      roomId: widget.roomId,
      userId: accountAtStart ?? 'anonymous',
    );
    final historyAtStart = ref.read(messageHistoryCursorProvider(historyKey));
    final tracksLiveHistory =
        !_focusedBrowsing && historyAtStart.anchorId != null;
    setState(() => _isLoadingOlder = true);
    try {
      final older = await getMessagesBefore(
        roomId: widget.roomId,
        fromEventId: fromEventId,
        limit: 100,
      );
      if (!mounted) return;
      if (_olderMessagesRevision != revisionAtStart ||
          ref.read(activeUserIdProvider) != accountAtStart ||
          (tracksLiveHistory &&
              ref.read(messageHistoryCursorProvider(historyKey)).generation !=
                  historyAtStart.generation)) {
        // A jump entered/exited focused browsing mid-flight and replaced the
        // window: this page is relative to the old anchor and would not
        // connect to the new one. Drop it; the next trigger refetches.
        setState(() => _isLoadingOlder = false);
        return;
      }

      if (older.isNotEmpty && older.first.id == fromEventId) {
        throw StateError('历史分页没有前进，请重试');
      }
      final knownIds = {
        ..._displayedMessages.map((message) => message.id),
        ..._olderMessages.map((message) => message.id),
      };
      final newMessages = older
          .where((message) => !knownIds.contains(message.id))
          .toList();
      // A page that yields no visible messages (every sender is ignored) must
      // not keep auto-paginating: in a room dominated by ignored senders this
      // would pull the whole history page by page. Manual retries still work.
      // While the ignore list is unknown (first load with no snapshot) the
      // filtering is undefined, so behave as if nothing is visible: the page
      // stops auto-pagination instead of racing ahead of the filter.
      final ignoredUserIds = ref.read(ignoredUserIdsProvider).value;
      final producedVisibleMessages =
          ignoredUserIds != null &&
          (tracksLiveHistory || _focusedBrowsing ? older : newMessages).any(
            (message) =>
                message.isMe || !ignoredUserIds.contains(message.senderId),
          );
      final namespace = ref.read(activeUserIdProvider) ?? 'anonymous';
      // The encryption check only decides whether the page may be persisted
      // to disk; a failure there must not discard an already-fetched page.
      var allowDiskCache = false;
      try {
        allowDiskCache = !await isRoomEncrypted(roomId: widget.roomId);
      } catch (_) {
        allowDiskCache = false;
      }
      if (!mounted) return;
      if (_olderMessagesRevision != revisionAtStart ||
          ref.read(activeUserIdProvider) != accountAtStart ||
          (tracksLiveHistory &&
              ref.read(messageHistoryCursorProvider(historyKey)).generation !=
                  historyAtStart.generation)) {
        setState(() => _isLoadingOlder = false);
        return;
      }
      final currentCache = ref.read(messageCacheProvider(widget.roomId));
      // Pages fetched while focused-browsing are relative to the detached
      // slice, not the live window: persisting them into the live cache would
      // leave them stranded (with a gap up to the live edge) once the slice
      // is dropped on exit. Keep them local to _olderMessages instead.
      final mergedCache = _focusedBrowsing
          ? currentCache
          : mergeMessageSnapshotAdditions(currentCache, older);
      if (!identical(mergedCache, currentCache)) {
        ref.read(messageCacheOwnerProvider(widget.roomId).notifier).value =
            namespace;
        ref.read(messageCacheProvider(widget.roomId).notifier).value =
            mergedCache;
        unawaited(
          saveCachedMessages(
            namespace: namespace,
            roomId: widget.roomId,
            messages: mergedCache,
            persistToDisk: allowDiskCache,
          ),
        );
      }
      if (tracksLiveHistory) {
        ref.read(messageHistoryCursorProvider(historyKey).notifier).value = ref
            .read(messageHistoryCursorProvider(historyKey))
            .advanced(older.map((message) => message.id));
      }
      final progressed = tracksLiveHistory || _focusedBrowsing
          ? older.isNotEmpty
          : newMessages.isNotEmpty;
      setState(() {
        if (_focusedBrowsing && older.isNotEmpty) {
          _focusedOlderAnchorId = older.first.id;
        }
        _olderMessages.insertAll(0, newMessages);
        if (newMessages.isNotEmpty) {
          _olderMessagesRevision++;
        }
        if (progressed) _olderLoadArmed = _timelinePivotEndId == null;
        // Stop automatic back-pagination once a page yields nothing visible;
        // an empty timeline then shows the manual retry affordance instead of
        // looping through the whole room history.
        _olderLoadBlockedByError = false;
        _automaticOlderLoadBlocked = !producedVisibleMessages;
        // A decision made without the filter (ignore list still unknown)
        // must not stick: remember it so the build re-arms auto-pagination
        // once the list arrives.
        _olderLoadBlockedWithUnknownList =
            ignoredUserIds == null && _automaticOlderLoadBlocked;
        // Cached duplicates still advance the continuous history cursor.
        // Only an empty server page ends tracked pagination.
        _hasMoreMessages = older.isNotEmpty && progressed;
        _isLoadingOlder = false;
      });
      if (progressed && _timelinePivotEndId == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted ||
              !_scrollController.hasClients ||
              _timelinePivotEndId != null) {
            return;
          }
          _maybeLoadOlderMessages(_scrollController.position);
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _isLoadingOlder = false;
        _olderLoadArmed = false;
        _olderLoadBlockedByError = true;
        _automaticOlderLoadBlocked = true;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('加载更早消息失败: $error')));
    }
  }

  Future<void> _loadNewerMessages() async {
    final fromEventId = _focusedNewerAnchorId;
    if (!_focusedBrowsing ||
        _isLoadingNewer ||
        !_hasMoreNewerMessages ||
        fromEventId == null) {
      return;
    }
    final generation = _focusedWindowGeneration;
    final account = ref.read(activeUserIdProvider);
    final key = activeRoomAccountKey(ref, widget.roomId);
    final liveAtStart = ref.read(messageHistoryCursorProvider(key));
    setState(() => _isLoadingNewer = true);
    try {
      final page = await getMessagesAfter(
        roomId: widget.roomId,
        fromEventId: fromEventId,
        limit: 100,
      );
      if (!mounted ||
          !_focusedBrowsing ||
          generation != _focusedWindowGeneration ||
          ref.read(activeUserIdProvider) != account) {
        return;
      }
      final next = page.nextEventId;
      if (page.hasMore && (next == null || next == fromEventId)) {
        throw StateError('更新消息分页没有前进，请重试');
      }
      final ignored = ref.read(ignoredUserIdsProvider).value;
      final visible =
          ignored != null &&
          (ignored.isEmpty ||
              page.messages.any(
                (message) =>
                    message.isMe || !ignored.contains(message.senderId),
              ));
      final merged = mergeMessageSnapshotAdditions(
        _olderMessages,
        page.messages,
      );
      setState(() {
        if (!identical(merged, _olderMessages)) {
          _olderMessages
            ..clear()
            ..addAll(merged);
          _olderMessagesRevision++;
        }
        if (next != null) _focusedNewerAnchorId = next;
        _hasMoreNewerMessages =
            page.hasMore ||
            !identical(
              liveAtStart,
              ref.read(messageHistoryCursorProvider(key)),
            );
        _newerLoadArmed = false;
        _newerLoadBlockedByError = false;
        _newerLoadBlocked = !visible && _hasMoreNewerMessages;
        _newerLoadBlockedWithUnknownList = ignored == null && _newerLoadBlocked;
      });
      await _joinFocusedHistoryToLive();
    } catch (error) {
      if (!mounted ||
          generation != _focusedWindowGeneration ||
          ref.read(activeUserIdProvider) != account) {
        return;
      }
      setState(() {
        _newerLoadArmed = false;
        _newerLoadBlocked = true;
        _newerLoadBlockedByError = true;
      });
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('加载更新消息失败: $error')));
    } finally {
      if (mounted && generation == _focusedWindowGeneration) {
        setState(() => _isLoadingNewer = false);
      }
    }
  }

  Future<void> _joinFocusedHistoryToLive() async {
    if (!_focusedBrowsing || _isJoiningFocusedHistory) return;
    final generation = _focusedWindowGeneration;
    final account = ref.read(activeUserIdProvider);
    final key = activeRoomAccountKey(ref, widget.roomId);
    if (ref.read(messageCacheOwnerProvider(widget.roomId)) != key.userId) {
      return;
    }
    var history = ref.read(messageHistoryCursorProvider(key));
    if (!_olderMessages.any(
      (message) => history.connectedEventIds.contains(message.id),
    )) {
      return;
    }
    _isJoiningFocusedHistory = true;
    try {
      var allowDiskCache = false;
      try {
        allowDiskCache = !await isRoomEncrypted(roomId: widget.roomId);
      } catch (_) {
        // This only controls disk persistence, not the verified in-memory page.
      }
      if (!mounted ||
          !_focusedBrowsing ||
          generation != _focusedWindowGeneration ||
          ref.read(activeUserIdProvider) != account ||
          ref.read(messageCacheOwnerProvider(widget.roomId)) != key.userId) {
        return;
      }
      history = ref.read(messageHistoryCursorProvider(key));
      if (!_olderMessages.any(
        (message) => history.connectedEventIds.contains(message.id),
      )) {
        return;
      }
      final oldest = _focusedOlderAnchorId;
      if (oldest == null) return;
      final merged = mergeMessageSnapshotAdditions(
        ref.read(messageCacheProvider(widget.roomId)),
        _olderMessages,
      );
      final joined = history.joined(
        _olderMessages.map((message) => message.id),
        oldestEventId: oldest,
        hitStart: !_hasMoreMessages,
      );
      ref.read(messageCacheProvider(widget.roomId).notifier).value = merged;
      ref.read(messageHistoryCursorProvider(key).notifier).value = joined;
      setState(() {
        _focusedBrowsing = false;
        _focusedWindowGeneration++;
        _focusedOlderAnchorId = null;
        _focusedNewerAnchorId = null;
        _isLoadingNewer = false;
        _olderMessages.clear();
        _olderMessagesRevision++;
        _hasMoreMessages = !joined.reachedStart;
        _olderLoadArmed = _timelinePivotEndId == null;
        _automaticOlderLoadBlocked = false;
        _olderLoadBlockedByError = false;
      });
      unawaited(
        saveCachedMessages(
          namespace: key.userId,
          roomId: widget.roomId,
          messages: merged,
          persistToDisk: allowDiskCache,
        ),
      );
    } finally {
      if (mounted) setState(() => _isJoiningFocusedHistory = false);
    }
  }

  void _retryNewerMessages() {
    setState(() {
      _newerLoadBlocked = false;
      _newerLoadBlockedByError = false;
      _newerLoadBlockedWithUnknownList = false;
      _newerLoadArmed = true;
    });
    unawaited(_loadNewerMessages());
  }

  Future<({List<ChatMessage> messages, bool hasMore})>
  _loadImageHistory() async {
    await _loadOlderMessages();
    if (!mounted) return (messages: <ChatMessage>[], hasMore: false);
    if (_olderLoadBlockedByError) throw StateError('历史消息加载失败，请重试');
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return (messages: <ChatMessage>[], hasMore: false);
    return (messages: _messageIndex.values.toList(), hasMore: _hasMoreMessages);
  }

  void _retryOlderMessages() {
    setState(() {
      _olderLoadBlockedByError = false;
      _automaticOlderLoadBlocked = false;
      _olderLoadArmed = true;
    });
    unawaited(_loadOlderMessages());
  }

  String? _paginationAnchorId() {
    if (_focusedBrowsing && _focusedOlderAnchorId != null) {
      return _focusedOlderAnchorId;
    }
    if (!_focusedBrowsing) {
      final history = ref.read(
        messageHistoryCursorProvider(activeRoomAccountKey(ref, widget.roomId)),
      );
      if (history.anchorId != null) return history.anchorId;
    }
    if (_olderMessages.isNotEmpty) return _olderMessages.first.id;
    final cachedMessages = ref.read(messageCacheProvider(widget.roomId));
    if (cachedMessages.isNotEmpty) return cachedMessages.first.id;
    if (_displayedMessages.isNotEmpty) return _displayedMessages.first.id;
    return null;
  }

  List<ChatMessage> _mergeMessages(
    List<ChatMessage> latestMessages,
    Set<String> ignoredUserIds,
    Set<String> redactedIds,
    TimelineEventSettings eventSettings,
  ) {
    final latestById = {
      for (final message in latestMessages) message.id: message,
    };
    final byId = <String, ChatMessage>{
      for (final message in _olderMessages)
        if (!redactedIds.contains(message.id) &&
            (message.isMe || !ignoredUserIds.contains(message.senderId)) &&
            eventSettings.isEventVisible(message))
          message.id: latestById[message.id] == null
              ? message
              : chooseMessageForSameEvent(message, latestById[message.id]!),
      // Focused history browsing hides the live window: merging it back in
      // would show the unfillable gap between the slice and the live edge.
      if (!_focusedBrowsing)
        for (final message in latestMessages)
          if (!redactedIds.contains(message.id) &&
              (message.isMe || !ignoredUserIds.contains(message.senderId)) &&
              eventSettings.isEventVisible(message))
            message.id: message,
    };
    final messages = byId.values.toList()
      ..sort(
        (a, b) => compareChatMessagesWithOverrides(
          a,
          b,
          _remoteToLocalSortTimestamp,
          _remoteToLocalFlightId,
        ),
      );
    return messages;
  }

  List<ChatMessage> _mergeLocalOutgoingMessages(
    List<ChatMessage> latestMessages,
    List<LocalOutgoingMessage> localMessages,
    RoomAccountKey roomAccountKey,
  ) {
    if (localMessages.isEmpty) return latestMessages;
    final matchResult = _matchedLocalOutgoingIds(latestMessages, localMessages);
    final matchedLocalIds = matchResult.localIds;
    if (matchedLocalIds.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        for (final id in matchedLocalIds) {
          LocalOutgoingMessage? local;
          for (final message in localMessages) {
            if (message.message.id == id) {
              local = message;
              break;
            }
          }
          rememberResolvedMxcUrl(
            ref,
            local?.sourceImageUrl,
            local?.message.imageUrl,
          );
          removeLocalOutgoingMessage(ref, roomAccountKey, id);
        }
      });
    }

    return [
      ...latestMessages,
      ...localMessages
          .where((message) => !matchedLocalIds.contains(message.message.id))
          .map((message) => message.message),
    ];
  }

  List<ChatMessage> _timelineMessagesFor(
    List<ChatMessage> latestMessages,
    List<LocalOutgoingMessage> localMessages,
    RoomAccountKey roomAccountKey,
  ) {
    if (identical(latestMessages, _lastMessageMergeInput) &&
        identical(localMessages, _lastLocalMergeInput) &&
        roomAccountKey == _lastLocalRoomAccountKey) {
      return _lastTimelineMessages;
    }
    _lastMessageMergeInput = latestMessages;
    _lastLocalMergeInput = localMessages;
    _lastLocalRoomAccountKey = roomAccountKey;
    _lastTimelineMessages = _mergeLocalOutgoingMessages(
      latestMessages,
      localMessages,
      roomAccountKey,
    );
    return _lastTimelineMessages;
  }

  LocalOutgoingMatchResult _matchedLocalOutgoingIds(
    List<ChatMessage> latestMessages,
    List<LocalOutgoingMessage> localMessages,
  ) {
    final result = matchLocalOutgoingMessages(
      latestMessages,
      localMessages,
      _consumedRemoteIds,
    );
    _remoteToLocalFlightId.addAll(result.remoteToLocalFlightId);
    var sortOverridesChanged = false;
    for (final entry in result.remoteToLocalSortTimestamp.entries) {
      if (_remoteToLocalSortTimestamp[entry.key] != entry.value) {
        sortOverridesChanged = true;
      }
      _remoteToLocalSortTimestamp[entry.key] = entry.value;
    }
    if (sortOverridesChanged) {
      _sortOverrideRevision++;
    }
    return result;
  }

  List<MessageGroup> _groupMessages(List<ChatMessage> messages) =>
      clusterTimelineMessages(
        messages,
        layoutId: _messageLayoutId,
        pivotRunIds: _timelinePivotRunIds,
        pivotAlbum: _timelinePivotAlbum,
        pivotEndId: _timelinePivotEndId,
        pivotEndsCluster: _timelinePivotEndsCluster,
      );

  String _messagesFingerprint(
    List<ChatMessage> latestMessages,
    Set<String> ignoredUserIds,
    Set<String> redactedIds,
    TimelineEventSettings eventSettings,
  ) {
    final sortedIgnoredUserIds = ignoredUserIds.toList()..sort();
    final buffer = StringBuffer()
      ..write('older=')
      ..write(_olderMessages.length)
      ..write(';latest=')
      ..write(latestMessages.length)
      ..write(';focused=')
      ..write(_focusedBrowsing ? 1 : 0)
      ..write(';pivot=')
      ..writeAll(_timelinePivotRunIds, ',')
      ..write('/')
      ..write(_timelinePivotAlbum)
      ..write('/')
      ..write(_timelinePivotEndId)
      ..write('/')
      ..write(_timelinePivotEndsCluster)
      ..write(';ignored=')
      ..writeAll(sortedIgnoredUserIds, ',')
      ..write(';redacted=')
      ..writeAll(redactedIds.toList()..sort(), ',')
      ..write(';eventSettings=')
      ..write(eventSettings.hashCode);
    for (final message in _olderMessages) {
      buffer
        ..write('|o:')
        ..write(message.id)
        ..write('@')
        ..write(message.timestamp)
        ..write('#')
        ..write(message.content)
        ..write('#')
        ..write(message.formattedBody ?? '')
        ..write('#')
        ..write(message.caption ?? '')
        ..write('#')
        ..write(message.captionFormattedBody ?? '')
        ..write('#')
        ..write(message.sharedCaption ?? '')
        ..write(
          jsonEncode(
            message.imageMetadata == null
                ? null
                : [
                    message.imageMetadata!.albumRoot,
                    message.imageMetadata!.blurhash,
                    message.imageMetadata!.spoiler,
                    message.imageMetadata!.spoilerReason,
                  ],
          ),
        );
      final localSortTimestamp = _remoteToLocalSortTimestamp[message.id];
      if (localSortTimestamp != null) {
        buffer
          ..write('#localSort=')
          ..write(localSortTimestamp);
      }
    }
    for (final message in latestMessages) {
      buffer
        ..write('|l:')
        ..write(message.id)
        ..write('@')
        ..write(message.timestamp)
        ..write('#')
        ..write(message.content)
        ..write('#')
        ..write(message.formattedBody ?? '')
        ..write('#')
        ..write(message.caption ?? '')
        ..write('#')
        ..write(message.captionFormattedBody ?? '')
        ..write('#')
        ..write(message.sharedCaption ?? '')
        ..write(
          jsonEncode(
            message.imageMetadata == null
                ? null
                : [
                    message.imageMetadata!.albumRoot,
                    message.imageMetadata!.blurhash,
                    message.imageMetadata!.spoiler,
                    message.imageMetadata!.spoilerReason,
                  ],
          ),
        )
        ..write('#')
        ..write(message.isEdited ? 1 : 0)
        ..write('#')
        ..write(
          jsonEncode(
            message.reactions
                .map(
                  (reaction) => [
                    reaction.key,
                    reaction.senders,
                    reaction.myEventId,
                  ],
                )
                .toList(),
          ),
        )
        ..write('#')
        ..write(message.totalMembers)
        ..write('#')
        ..writeAll(message.readers.map((reader) => reader.userId), ',');
      final localSortTimestamp = _remoteToLocalSortTimestamp[message.id];
      if (localSortTimestamp != null) {
        buffer
          ..write('#localSort=')
          ..write(localSortTimestamp);
      }
    }
    return buffer.toString();
  }

  void _rebuildDerivedMessages(
    List<ChatMessage> latestMessages,
    Set<String> ignoredUserIds,
    Set<String> redactedIds,
    TimelineEventSettings eventSettings,
  ) {
    if (identical(_lastDerivedRedactedIds, redactedIds) &&
        identical(_lastDerivedMessagesInput, latestMessages) &&
        _lastDerivedEventSettings == eventSettings &&
        _lastDerivedOlderMessagesRevision == _olderMessagesRevision &&
        _lastDerivedSortOverrideRevision == _sortOverrideRevision) {
      return;
    }
    _lastDerivedRedactedIds = redactedIds;
    _lastDerivedEventSettings = eventSettings;
    final fingerprint = _messagesFingerprint(
      latestMessages,
      ignoredUserIds,
      redactedIds,
      eventSettings,
    );
    if (_derivedMessagesFingerprint == fingerprint) {
      _lastDerivedMessagesInput = latestMessages;
      _lastDerivedOlderMessagesRevision = _olderMessagesRevision;
      _lastDerivedSortOverrideRevision = _sortOverrideRevision;
      return;
    }
    _derivedMessagesFingerprint = fingerprint;
    _lastDerivedMessagesInput = latestMessages;
    _lastDerivedOlderMessagesRevision = _olderMessagesRevision;
    _lastDerivedSortOverrideRevision = _sortOverrideRevision;
    final displayedMessages = _mergeMessages(
      latestMessages,
      ignoredUserIds,
      redactedIds,
      eventSettings,
    );
    _displayedMessages = displayedMessages;
    _plusOneIds = plusOneEligibleIds(displayedMessages);
    _messageIndex
      ..clear()
      ..addEntries(
        displayedMessages.map((message) => MapEntry(message.id, message)),
      );
    final activeAnchorIds = <String>{};
    _messageAnchorKeys.clear();
    for (final message in displayedMessages) {
      final anchorId =
          messageSendFlightId(message.id, _remoteToLocalFlightId) ?? message.id;
      activeAnchorIds.add(anchorId);
      _messageAnchorKeys[message.id] = _stableMessageAnchorKeys.putIfAbsent(
        anchorId,
        GlobalKey.new,
      );
    }
    _stableMessageAnchorKeys.removeWhere(
      (anchorId, _) => !activeAnchorIds.contains(anchorId),
    );
    // Drop flight-id mappings for remote messages that are no longer on screen.
    _remoteToLocalFlightId.removeWhere(
      (remoteId, _) => !_messageIndex.containsKey(remoteId),
    );
    _remoteToLocalSortTimestamp.removeWhere(
      (remoteId, _) => !_messageIndex.containsKey(remoteId),
    );
    _groupedMessages
      ..clear()
      ..addAll(_groupMessages(displayedMessages));
    _timelineEntries
      ..clear()
      ..addAll(_buildTimelineEntries(_groupedMessages));
    _timelineEntryIndexByKey
      ..clear()
      ..addEntries(
        _timelineEntries.asMap().entries.map(
          (entry) => MapEntry(entry.value.itemKey, entry.key),
        ),
      );
    _hasTimelineGroups = _timelineEntries.any(
      (entry) => entry.type == _TimelineEntryType.group,
    );
    _floatingDateMessageTimestamps.value = {
      for (final message in displayedMessages)
        _messageAnchorKeys[message.id]!: message.timestamp,
    };
  }

  List<_TimelineEntry> _buildTimelineEntries(List<MessageGroup> groups) {
    final entries = <_TimelineEntry>[];
    final activeDateIds = <String>{};
    for (var i = groups.length - 1; i >= 0; i--) {
      final group = groups[i];
      final dateKey = chatDateKey(group.messages.first.timestamp);
      // Keep the sliver element alive across optimistic reconciliation.
      final firstMessageId =
          messageSendFlightId(
            group.messages.first.id,
            _remoteToLocalFlightId,
          ) ??
          group.messages.first.id;
      final anchorId = '$dateKey:${group.senderId}:$firstMessageId';
      entries.add(
        _TimelineEntry.group(
          group,
          formatChatDate(group.messages.first.timestamp),
          ValueKey(anchorId),
        ),
      );
      if (i == 0 ||
          chatDateKey(groups[i - 1].messages.first.timestamp) !=
              chatDateKey(group.messages.first.timestamp)) {
        activeDateIds.add(dateKey);
        entries.add(
          _TimelineEntry.date(
            formatChatDate(group.messages.first.timestamp),
            _dateSeparatorKeys.putIfAbsent(dateKey, GlobalKey.new),
          ),
        );
      }
    }
    _dateSeparatorKeys.removeWhere((key, _) => !activeDateIds.contains(key));
    return entries;
  }

  void _handlePickerHeightChanged(double height, double baseHeight) {
    if (!mounted ||
        (_inputPanelMode != InputPanelMode.emoji &&
            _inputPanelMode != InputPanelMode.attachment)) {
      return;
    }
    _pickerResizeTimer?.cancel();
    final nextHeight = math.max(baseHeight, height);
    if ((_expandedPickerHeight - nextHeight).abs() >= 0.5 ||
        !_isPickerResizing) {
      _pickerExtent.value = (height: nextHeight, resizing: true);
    }
    _pickerResizeTimer = Timer(const Duration(milliseconds: 80), () {
      if (mounted && _isPickerResizing) {
        _pickerExtent.value = (height: _expandedPickerHeight, resizing: false);
      }
    });
  }

  bool _isEventGroup(MessageGroup group) {
    return group.messages.every((m) => m.msgType == MessageType.event);
  }

  bool _needsStickyAvatar(MessageGroup group) {
    return ref.read(chatVisualSettingsProvider).stickyAvatarsEnabled &&
        !widget.isDm &&
        !group.isMe &&
        !_isEventGroup(group);
  }

  Widget _buildTimelineEntry(
    _TimelineEntry entry,
    Map<String, String?> avatarMap,
    Map<String, Contact> membersById,
    Map<String, ChatMessage> messageIndex,
    double stickyBottomInset,
    Set<String> plusOneIds,
  ) {
    switch (entry.type) {
      case _TimelineEntryType.group:
        final group = entry.group!;
        return MessageGroupWidget(
          key: entry.anchorKey,
          group: group,
          roomId: widget.roomId,
          messageIndex: messageIndex,
          messageAnchorKeys: _messageAnchorKeys,
          jumpHighlight: _jumpHighlight,
          remoteToLocalFlightId: _remoteToLocalFlightId,
          insertionAnimationIds: _insertionAnimationIds,
          lateralInsertionAnimationIds: _lateralInsertionAnimationIds,
          localImagePreviews: _localImagePreviews,
          plusOneIds: plusOneIds,
          membersById: membersById,
          showAvatar: _needsStickyAvatar(group),
          compact: widget.isDm,
          senderAvatarUrl: avatarMap[group.senderId],
          scrollController: _scrollController,
          scrollViewportKey: _scrollViewportKey,
          stickyBottomInset: stickyBottomInset,
          onReplyRequested: _requestReplyKeyboard,
          onMentionRequested: _mentionUser,
          onMessageJumpRequested: (messageId) =>
              unawaited(_jumpToMessage(messageId)),
          onMessageForwarded: _showForwardNotice,
          loadOlderImages: _loadImageHistory,
        );
      case _TimelineEntryType.date:
        return DateSeparator(
          key: entry.separatorKey,
          dateLabel: entry.dateLabel!,
        );
    }
  }

  int? _findTimelineEntryIndex(Key key) {
    return _timelineEntryIndexByKey[key is ValueKey<Key> ? key.value : key];
  }

  /// Keeps [_localImagePreviews] in step with the optimistic image rows. The
  /// bytes are cached here because the provider entries are rebuilt as the send
  /// moves through `pending` / `sent` / `failed`; a queued image must keep
  /// painting until its server echo replaces the row.
  void _syncLocalImagePreviews(List<LocalOutgoingMessage> localMessages) {
    final next = <String, Uint8List>{};
    for (final local in localMessages) {
      final bytes = local.localImageBytes;
      if (bytes != null) next[local.message.id] = bytes;
    }
    if (next.length == _localImagePreviews.length &&
        next.entries.every(
          (entry) => identical(_localImagePreviews[entry.key], entry.value),
        )) {
      return;
    }
    _localImagePreviews
      ..clear()
      ..addAll(next);
  }

  @override
  Widget build(BuildContext context) {
    // Watch the in-memory snapshot so the timeline never blanks during a
    // network fetch; the cache is primed from disk in initState and kept in
    // sync by refreshMessagesFromNetwork / syncStreamProvider.
    final cachedMessages = ref.watch(messageCacheProvider(widget.roomId));
    final messageCachePrimed = ref.watch(
      messageCachePrimedProvider(widget.roomId),
    );
    final messageCacheOwner = ref.watch(
      messageCacheOwnerProvider(widget.roomId),
    );
    final activeUserId = ref.watch(activeUserIdProvider) ?? 'anonymous';
    final searchNavigation = ref.watch(searchNavigationProvider);
    final showSearchNavigation =
        searchNavigation.session?.selectedRoomId == widget.roomId;
    final historyKey = (roomId: widget.roomId, userId: activeUserId);
    final history = ref.watch(messageHistoryCursorProvider(historyKey));
    if (_liveHistoryKey != historyKey ||
        (!_focusedBrowsing &&
            history.anchorId != null &&
            _liveHistoryGeneration != history.generation)) {
      _liveHistoryKey = historyKey;
      _liveHistoryGeneration = history.generation;
      _olderMessages.clear();
      _olderMessagesRevision++;
      _olderLoadArmed = true;
      _automaticOlderLoadBlocked = false;
      _olderLoadBlockedByError = false;
    }
    if (!_focusedBrowsing && history.anchorId != null) {
      _hasMoreMessages = !history.reachedStart;
    }
    final redactedIds = ref.watch(
      redactedMessageIdsProvider((roomId: widget.roomId, userId: activeUserId)),
    );
    final ignoredUserIdsAsync = ref.watch(ignoredUserIdsProvider);
    if (_focusedBrowsing) {
      if (!identical(_focusedLiveCursor, history)) {
        _focusedLiveCursor = history;
        _hasMoreNewerMessages = true;
        _newerLoadBlocked = false;
        _newerLoadBlockedByError = false;
      }
      if (_newerLoadBlockedWithUnknownList &&
          ignoredUserIdsAsync.value != null) {
        _newerLoadBlockedWithUnknownList = false;
        _newerLoadBlocked = false;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_focusedBrowsing) return;
        unawaited(_joinFocusedHistoryToLive());
      });
    }
    // Re-arm auto-pagination once the ignore list becomes known: the block
    // may have been decided without the filter (see _rebuildDerivedMessages),
    // and no further page load will happen on its own to re-decide it.
    if (_olderLoadBlockedWithUnknownList &&
        _automaticOlderLoadBlocked &&
        _hasMoreMessages &&
        ignoredUserIdsAsync.value != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        setState(() {
          _olderLoadBlockedWithUnknownList = false;
          _automaticOlderLoadBlocked = false;
          // The blocked load consumed the armed flag; re-arm it so the
          // immediate _maybeLoadOlderMessages below actually loads (the
          // user is at the top, where the scroll handler would otherwise
          // never re-arm).
          _olderLoadArmed = true;
        });
        if (_timelinePivotEndId == null) {
          _maybeLoadOlderMessages(_scrollController.position);
        }
      });
    }
    final membersAsync = ref.watch(roomMembersProvider(widget.roomId));
    // Follow server-side renames/avatar changes for this room. select() keeps
    // unrelated room list churn from rebuilding the timeline.
    final syncedRoom = ref.watch(
      allChatRoomsProvider.select((roomsAsync) {
        final rooms = roomsAsync.value;
        if (rooms == null) return null;
        for (final room in rooms) {
          if (room.id == widget.roomId) return room;
        }
        return null;
      }),
    );
    _applySyncedRoomMeta(
      syncedRoom == null
          ? null
          : (
              name: syncedRoom.name,
              avatarUrl: syncedRoom.avatarUrl,
              nameEventId: syncedRoom.nameEventId,
              avatarEventId: syncedRoom.avatarEventId,
            ),
    );
    // Match the room list's unread display (including the local override
    // for pending mark-read/unread writes) so the header subtitle and the
    // list's red dot never disagree during the echo window. syncedRoom can
    // be null while the room list is in its error state — the override
    // must not crash the page then.
    final unreadOverride = ref.watch(roomUnreadOverrideProvider(widget.roomId));
    final overrideApplies = syncedRoom == null
        ? false
        : unreadOverride?.appliesTo(syncedRoom) ?? false;
    final hasUnread = overrideApplies
        ? unreadOverride!.unread
        : (syncedRoom?.unreadCount ?? 0) > 0 ||
              (syncedRoom?.isMarkedUnread ?? false);
    final cachedTotalMembers = cachedMessages.fold<int>(
      0,
      (count, message) => math.max(count, message.totalMembers),
    );
    final totalMembers =
        membersAsync.asData?.value.length ?? cachedTotalMembers;
    ref.watch(typingStreamProvider);
    final roomAccountKey = activeRoomAccountKey(ref, widget.roomId);
    final localOutgoingMessages = ref.watch(
      localOutgoingMessagesProvider(roomAccountKey),
    );
    _syncLocalImagePreviews(localOutgoingMessages);
    final keyboardHeight = MediaQuery.viewInsetsOf(context).bottom;
    // The final zero-inset tick is still part of the system IME animation.
    // Do not turn it into a new application-side height animation.
    final keyboardHeightChanged = keyboardHeight != _lastKeyboardHeight;
    _lastKeyboardHeight = keyboardHeight;
    if (keyboardHeight > 0 &&
        !_keepPickerDuringKeyboardOpen &&
        keyboardHeight > _panelBaselineHeight) {
      _panelBaselineHeight = keyboardHeight;
    }
    final keyboardVisible = keyboardHeight > 0;
    if (_inputPanelMode != InputPanelMode.keyboard ||
        _keepPickerDuringKeyboardOpen) {
      _keyboardWasVisible = false;
    } else if (keyboardVisible) {
      _keyboardWasVisible = true;
    } else if (_keyboardWasVisible) {
      _keyboardWasVisible = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            _inputPanelMode != InputPanelMode.keyboard ||
            _keepPickerDuringKeyboardOpen ||
            MediaQuery.viewInsetsOf(context).bottom > 0) {
          return;
        }
        setState(() => _inputPanelMode = InputPanelMode.none);
      });
    }
    final keepsStablePicker =
        _inputPanelMode == InputPanelMode.emoji ||
        _inputPanelMode == InputPanelMode.attachment ||
        _keepPickerDuringKeyboardOpen;
    final pickerBaseHeight = _keepPickerDuringKeyboardOpen
        ? math.max(_transitionPickerBaselineHeight, keyboardHeight)
        : (_panelBaselineHeight > 0
              ? _panelBaselineHeight
              : ComposerPickerPanel.baseHeight);
    final pickerFullHeight = keepsStablePicker
        ? math.max(pickerBaseHeight, _expandedPickerHeight)
        : pickerBaseHeight;
    final mediaQuery = MediaQuery.of(context);
    final audioVisible = ref.watch(audioPlayerVisibleProvider);
    final audioHeight = audioVisible ? audioMessageBarHeight : 0.0;
    final entryUnread = _entryUnreadOwner == activeUserId ? _entryUnread : null;
    final unreadLoading =
        _jumpingToUnread ||
        (_unreadScanError == null &&
            !_unreadNeedsHistoryFallback &&
            _unreadRetryTargetId == null &&
            _unreadNavigation?.firstNavigableId == null &&
            (!(_unreadNavigation?.complete ?? false) ||
                (_unreadNavigation?.hasUnresolved ?? false)));
    final unreadUnavailable =
        _unreadScanError == null &&
        !_unreadNeedsHistoryFallback &&
        _unreadRetryTargetId == null &&
        _unreadNavigation?.firstNavigableId == null &&
        (_unreadNavigation?.complete ?? false) &&
        !(_unreadNavigation?.hasUnresolved ?? false);
    final showUnreadPill =
        context.isMaterial &&
        entryUnread != null &&
        _unreadDirection != null &&
        !unreadUnavailable &&
        !_initialMessageJumpPending &&
        _forwardNoticeRoom == null &&
        !(mediaQuery.size.width < 600 && keepsStablePicker);
    final showLatest =
        !_initialMessageJumpPending &&
        (_showLatestMessageControl || _focusedBrowsing) &&
        _forwardNoticeRoom == null;
    final unreadHeight = entryUnread != null && _showUnreadNavigation
        ? _unreadBannerExtent
        : 0.0;
    final audioSession = ref.read(audioPlaybackSessionProvider);
    final colors = context.neu;
    final visualSettings = ref.watch(chatVisualSettingsProvider);
    // The floating header hangs below the status bar; the pinned stack and
    // the timeline's oldest-end clearance are measured from its bottom edge.
    // Prefer the measured panel height (CJK title metrics can exceed the
    // estimate and would otherwise eat the gap above the pinned stack).
    final headerInset = context.isMaterial
        ? mediaQuery.padding.top + kToolbarHeight
        : _measuredHeaderHeight != null
        ? _measuredHeaderHeight! + _headerBottomGap
        : mediaQuery.padding.top + _headerChromeHeight;
    final baseInputChromeHeight =
        (_composerChromeHeight ?? _baseInputChromeHeight) + _typingChromeHeight;
    final inputChromeHeight = baseInputChromeHeight + mediaQuery.padding.bottom;
    final pickerMaxHeight = math.max(
      pickerBaseHeight,
      mediaQuery.size.height -
          mediaQuery.padding.top -
          mediaQuery.padding.bottom -
          _headerChromeHeight -
          audioHeight -
          baseInputChromeHeight -
          8,
    );
    final attachmentKeyboard =
        _inputPanelMode == InputPanelMode.attachment &&
        _attachmentInputFocused &&
        keyboardVisible;
    final pickerHeight = keepsStablePicker
        ? math.max(
            attachmentKeyboard ? attachmentCaptionClearance : 0.0,
            pickerFullHeight - keyboardHeight,
          )
        : 0.0;
    final animatePickerHeight =
        !keyboardVisible &&
        !keyboardHeightChanged &&
        !_keyboardHandoffActive &&
        !_isPickerResizing;
    final composerConfiguration = (
      widget.roomId,
      totalMembers,
      _inputPanelMode,
      keepsStablePicker
          ? (
              pickerHeight,
              pickerFullHeight,
              pickerBaseHeight,
              pickerMaxHeight,
              animatePickerHeight,
            )
          : null,
    );
    // Position and remembered heights of a closed picker do not affect editing.
    // Opening a picker refreshes all its metrics; provider, focus and inherited
    // theme updates still reach the retained MessageInput.
    if (_composerConfiguration != composerConfiguration) {
      _composerConfiguration = composerConfiguration;
      _composerContent = MessageInput(
        key: _messageInputKey,
        roomId: widget.roomId,
        totalMembers: totalMembers,
        panelMode: _inputPanelMode,
        pickerHeight: pickerHeight,
        pickerExtent: _pickerExtent,
        pickerFullHeight: pickerFullHeight,
        pickerBaseHeight: pickerBaseHeight,
        pickerMaxHeight: pickerMaxHeight,
        animatePickerHeight: animatePickerHeight,
        onPanelModeChanged: _setInputPanelMode,
        onAttachmentInputFocusChanged: (focused) {
          if (!mounted || _attachmentInputFocused == focused) {
            return;
          }
          setState(() => _attachmentInputFocused = focused);
        },
        onPickerHeightChanged: (height) =>
            _handlePickerHeightChanged(height, pickerBaseHeight),
        onChromeHeightChanged: (height) {
          if (!mounted) return;
          if (_composerChromeHeight != null &&
              (_composerChromeHeight! - height).abs() < 0.5) {
            return;
          }
          setState(() => _composerChromeHeight = height);
        },
        resolveSendPresentation: _resolveSendPresentation,
        onMessageQueued: _handleMessageQueued,
        onMessageSent: _handleMessageSent,
      );
    }
    final bottomOffset =
        (_inputPanelMode == InputPanelMode.keyboard || keepsStablePicker)
        ? keyboardHeight
        : 0.0;
    final panelReservedHeight = keepsStablePicker
        ? math.max(pickerFullHeight, keyboardHeight + pickerHeight)
        : (_inputPanelMode == InputPanelMode.keyboard ? keyboardHeight : 0.0);
    double messageBottomPaddingFor(double expandedHeight) {
      if (!keepsStablePicker) return inputChromeHeight + panelReservedHeight;
      final fullHeight = math.max(pickerBaseHeight, expandedHeight);
      final visibleHeight = math.max(
        attachmentKeyboard ? attachmentCaptionClearance : 0.0,
        fullHeight - keyboardHeight,
      );
      return inputChromeHeight +
          math.max(fullHeight, keyboardHeight + visibleHeight);
    }

    final pinnedStackHeight =
        (kPinnedMessageRowHeight + _noticeGap) * _pinnedStackVisibleCount;
    _unreadTopInset = headerInset + pinnedStackHeight + audioHeight;
    _unreadBottomInset =
        inputChromeHeight + math.max(panelReservedHeight, keyboardHeight);
    _scheduleUnreadCandidateUpdate();
    _scheduleUnreadPosition();
    // The timeline fills the whole screen and runs under the floating glass
    // header (like the prototype); its clip edge sits at the screen edge
    // where the gradient-blur layer is nearly opaque, so no hard clip line
    // shows inside the header gap. The pinned stack is a floating glass
    // layer as well, so messages scroll under it the same way instead of
    // being clipped at its bottom edge.

    _scheduleKeyboardHandoffCheck();

    // Live unread state (override-aware, matching the room list), not the
    // push-time snapshot: the snapshot would stay stale (e.g. "3 条未读消息")
    // after the auto-read fired or the user marked the room read/unread.
    final headerSubtitle = syncedRoom == null
        ? widget.subtitle
        : hasUnread
        ? (syncedRoom.unreadCount > 0
              ? '${syncedRoom.unreadCount} 条未读消息'
              : '已标记未读')
        : '在线';

    // Back leaves the bubble's text selection before it leaves the room.
    final selectingText = ref.watch(textSelectionTargetProvider) != null;
    return ChatVisualSettingsScope(
      settings: visualSettings,
      child: PopScope(
        canPop:
            !_paneVisible ||
            (!selectingText &&
                !showSearchNavigation &&
                (!widget.detailsPanelOpen || !widget.nativeChatRoute) &&
                (!widget.embedded &&
                    _inputPanelMode == InputPanelMode.none &&
                    !keyboardVisible)),
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) {
            if (_hasSearchNavigation) {
              ref.read(searchNavigationProvider.notifier).close();
            }
            return;
          }
          if (!_paneVisible) return;
          if (selectingText) {
            ref.read(textSelectionTargetProvider.notifier).clear();
            return;
          }
          if (showSearchNavigation &&
              _inputPanelMode == InputPanelMode.none &&
              !keyboardVisible) {
            _closeSearchNavigation();
            return;
          }
          if (widget.nativeChatRoute && widget.detailsPanelOpen) return;
          // The Material shell dispatches back once, after modal details.
          if (context.isMaterial && widget.onBack != null) return;
          SystemChannels.textInput.invokeMethod<void>('TextInput.hide');
          _setInputPanelMode(InputPanelMode.none);
        },
        child: Scaffold(
          resizeToAvoidBottomInset: false,
          extendBodyBehindAppBar: context.isMaterial,
          backgroundColor: colors.base,
          appBar: context.isMaterial
              ? _buildMaterialTopBar(headerSubtitle)
              : null,
          body: Stack(
            children: [
              Positioned.fill(child: ColoredBox(color: colors.base)),
              Positioned.fill(
                child: _TimelineEntrance(
                  enabled: widget.embedded && context.isMaterial,
                  builder: (context) {
                    final messages = messageCacheOwner == activeUserId
                        ? history.anchorId == null
                              ? cachedMessages
                              : cachedMessages
                                    .where(
                                      (message) => history.connectedEventIds
                                          .contains(message.id),
                                    )
                                    .toList()
                        : const <ChatMessage>[];
                    // The account switched while this page stayed mounted:
                    // the old account's messages must not render (the gate
                    // above) and the empty timeline must not mislead with its
                    // retry affordances — show a neutral placeholder instead
                    // (same discipline as the sibling pages).
                    if (messageCacheOwner != activeUserId &&
                        messageCacheOwner != null) {
                      return Center(
                        child: Text(
                          '账号已切换',
                          style: TextStyle(color: colors.textTertiary),
                        ),
                      );
                    }
                    final ignoredUserIds = ignoredUserIdsAsync.value;
                    // An unknown ignore list (first load, or a failed load
                    // without any snapshot) must not degrade into "nobody is
                    // ignored" and re-expose messages from ignored senders.
                    if (ignoredUserIds == null) {
                      if (ignoredUserIdsAsync.hasError) {
                        return Center(
                          child: TextButton.icon(
                            onPressed: () =>
                                ref.invalidate(ignoredUserIdsProvider),
                            icon: Icon(
                              Icons.refresh_rounded,
                              color: colors.accent,
                            ),
                            label: Text(
                              '无法加载忽略列表，消息已隐藏',
                              style: TextStyle(color: colors.textSecondary),
                            ),
                          ),
                        );
                      }
                      return Center(
                        child: CircularProgressIndicator(
                          color: colors.accent,
                          strokeWidth: 2,
                        ),
                      );
                    }
                    // Do not expose the timeline until its initial insets and
                    // member-dependent labels are stable enough for layout.
                    if ((!messageCachePrimed &&
                            messages.isEmpty &&
                            localOutgoingMessages.isEmpty) ||
                        _composerChromeHeight == null ||
                        (membersAsync.isLoading && !membersAsync.hasValue)) {
                      return Center(
                        child: CircularProgressIndicator(
                          color: colors.accent,
                          strokeWidth: 2,
                        ),
                      );
                    }
                    final visibleMessages = ignoredUserIds.isEmpty
                        ? messages
                        : messages
                              .where(
                                (message) =>
                                    message.isMe ||
                                    !ignoredUserIds.contains(message.senderId),
                              )
                              .toList();
                    final eventSettings = ref.watch(
                      roomTimelineEventSettingsProvider(widget.roomId),
                    );
                    final timelineMessages = _timelineMessagesFor(
                      visibleMessages,
                      localOutgoingMessages,
                      roomAccountKey,
                    );
                    _rebuildDerivedMessages(
                      timelineMessages,
                      ignoredUserIds,
                      redactedIds,
                      eventSettings,
                    );
                    if (_displayedMessages.isEmpty &&
                        !_initialMessageJumpPending &&
                        !_automaticOlderLoadBlocked &&
                        !_isLoadingOlder &&
                        _hasMoreMessages &&
                        _paginationAnchorId() != null) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted) unawaited(_loadOlderMessages());
                      });
                    }
                    final timelineEntries = _timelineEntries;
                    final pivot = _timelinePivotEndId == null
                        ? null
                        : _timelineEntryIndexForMessage(_timelinePivotEndId!);
                    final pivotIndex = pivot ?? 0;
                    final messageIndex = _messageIndex;
                    final avatarMap = membersAsync.maybeWhen(
                      data: _buildAvatarMap,
                      orElse: () => const <String, String?>{},
                    );
                    final membersById = <String, Contact>{
                      for (final member
                          in membersAsync.asData?.value ?? const <Contact>[])
                        member.id: member,
                    };
                    // Keyboard geometry is not a message-content input. Snapshot
                    // mutable send state so real changes still invalidate rows.
                    final rowPresentation = (
                      widget.roomId,
                      widget.isDm,
                      visualSettings.stickyAvatarsEnabled,
                    );
                    if (_rowPresentation != rowPresentation ||
                        !mapEquals(_rowMembers, membersById) ||
                        !mapEquals(_rowAvatars, avatarMap) ||
                        !setEquals(_rowInsertionIds, _insertionAnimationIds) ||
                        !setEquals(
                          _rowLateralInsertionIds,
                          _lateralInsertionAnimationIds,
                        ) ||
                        !mapEquals(_rowLocalPreviews, _localImagePreviews)) {
                      _rowPresentation = rowPresentation;
                      _rowMembers = Map.of(membersById);
                      _rowAvatars = Map.of(avatarMap);
                      _rowInsertionIds = Set.of(_insertionAnimationIds);
                      _rowLateralInsertionIds = Set.of(
                        _lateralInsertionAnimationIds,
                      );
                      _rowLocalPreviews = Map.of(_localImagePreviews);
                      _rowContentRevision++;
                    }
                    // Avatar and send-flight geometry follows the live inset scope.
                    Widget rowAt(int index) {
                      final entry = timelineEntries[index];
                      return _TimelineRowContent(
                        key: ValueKey(entry.itemKey),
                        entry: entry,
                        revision: _rowContentRevision,
                        builder: () => _buildTimelineEntry(
                          entry,
                          _rowAvatars,
                          _rowMembers,
                          messageIndex,
                          0,
                          _plusOneIds,
                        ),
                      );
                    }

                    final timeline = MaxContentWidth(
                      maxWidth: context.isMaterial ? 720 : double.infinity,
                      usePaneSize: context.isMaterial,
                      child: TimelineInsetScope(
                        inset: _timelineBottomInset,
                        child: ValueListenableBuilder(
                          valueListenable: _pickerExtent,
                          builder: (context, extent, _) => TweenAnimationBuilder<double>(
                            tween: Tween<double>(
                              end: messageBottomPaddingFor(extent.height),
                            ),
                            duration:
                                !keyboardVisible &&
                                    !keyboardHeightChanged &&
                                    !_keyboardHandoffActive &&
                                    !extent.resizing
                                ? const Duration(milliseconds: 180)
                                : Duration.zero,
                            curve: Curves.easeOutCubic,
                            builder: (context, animatedBottomPadding, _) {
                              return LayoutBuilder(
                                builder: (context, constraints) {
                                  final reserve = 8 + animatedBottomPadding;
                                  _timelineBottomInset.value = reserve;
                                  final anchor =
                                      pivot == null ||
                                          constraints.maxHeight <= 0
                                      ? 0.0
                                      : (reserve / constraints.maxHeight).clamp(
                                          0.0,
                                          1.0,
                                        );
                                  return NotificationListener<
                                    ScrollMetricsNotification
                                  >(
                                    onNotification:
                                        _handleScrollMetricsNotification,
                                    child: NotificationListener<ScrollNotification>(
                                      onNotification: _handleScrollNotification,
                                      child: CustomScrollView(
                                        key: _scrollViewportKey,
                                        reverse: true,
                                        controller: _scrollController,
                                        // Pages newer than the pivot grow below this
                                        // origin, without changing the reading offset.
                                        center: pivot == null
                                            ? null
                                            : _timelineCenterKey,
                                        // In reverse layout, move the reading origin up
                                        // with the real composer/keyboard reservation.
                                        anchor: anchor,
                                        slivers: [
                                          SliverPadding(
                                            padding: EdgeInsets.only(
                                              bottom: 8 + animatedBottomPadding,
                                            ),
                                          ),
                                          if (_focusedBrowsing &&
                                              _isLoadingNewer)
                                            const SliverToBoxAdapter(
                                              child: Padding(
                                                padding: EdgeInsets.all(12),
                                                child: Center(
                                                  child: SizedBox.square(
                                                    dimension: 20,
                                                    child:
                                                        CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                        ),
                                                  ),
                                                ),
                                              ),
                                            ),
                                          if (_focusedBrowsing &&
                                              !_isLoadingNewer &&
                                              _hasMoreNewerMessages)
                                            SliverToBoxAdapter(
                                              child: Center(
                                                child: TextButton.icon(
                                                  key: const ValueKey(
                                                    'newer-history-retry',
                                                  ),
                                                  onPressed:
                                                      _retryNewerMessages,
                                                  icon: const Icon(
                                                    Icons.refresh_rounded,
                                                    size: 16,
                                                  ),
                                                  label: Text(
                                                    _newerLoadBlockedByError
                                                        ? '重试加载更新消息'
                                                        : '加载更新消息',
                                                  ),
                                                ),
                                              ),
                                            ),
                                          if (pivot != null)
                                            SliverList(
                                              delegate: SliverChildBuilderDelegate(
                                                (context, index) => rowAt(
                                                  pivotIndex - 1 - index,
                                                ),
                                                childCount: pivotIndex,
                                                findChildIndexCallback: (key) {
                                                  final index =
                                                      _findTimelineEntryIndex(
                                                        key,
                                                      );
                                                  return index == null ||
                                                          index >= pivotIndex
                                                      ? null
                                                      : pivotIndex - 1 - index;
                                                },
                                              ),
                                            ),
                                          SliverList(
                                            key: _timelineCenterKey,
                                            delegate: SliverChildBuilderDelegate(
                                              (context, index) =>
                                                  rowAt(pivotIndex + index),
                                              childCount:
                                                  timelineEntries.length -
                                                  pivotIndex,
                                              findChildIndexCallback: (key) {
                                                final index =
                                                    _findTimelineEntryIndex(
                                                      key,
                                                    );
                                                return index == null ||
                                                        index < pivotIndex
                                                    ? null
                                                    : index - pivotIndex;
                                              },
                                            ),
                                          ),
                                          if (_automaticOlderLoadBlocked &&
                                              _hasMoreMessages)
                                            if (timelineEntries.isEmpty)
                                              SliverFillRemaining(
                                                hasScrollBody: false,
                                                child: Center(
                                                  child: TextButton.icon(
                                                    onPressed:
                                                        _retryOlderMessages,
                                                    icon: const Icon(
                                                      Icons.refresh_rounded,
                                                    ),
                                                    label: const Text(
                                                      '重试加载更早消息',
                                                    ),
                                                  ),
                                                ),
                                              )
                                            else
                                              SliverToBoxAdapter(
                                                child: Center(
                                                  child: TextButton.icon(
                                                    onPressed:
                                                        _retryOlderMessages,
                                                    icon: const Icon(
                                                      Icons.refresh_rounded,
                                                      size: 16,
                                                    ),
                                                    label: const Text('加载更早消息'),
                                                  ),
                                                ),
                                              ),
                                          SliverPadding(
                                            padding: EdgeInsets.only(
                                              // The timeline runs under the floating
                                              // header and the pinned stack; keep the
                                              // oldest end clear of both layers.
                                              top:
                                                  headerInset +
                                                  pinnedStackHeight +
                                                  audioHeight +
                                                  unreadHeight +
                                                  4,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                            child: const SizedBox.shrink(),
                          ),
                        ),
                      ),
                    );
                    if (!_initialMessageJumpPending) return timeline;
                    return Stack(
                      children: [
                        Positioned.fill(
                          child: Opacity(opacity: 0, child: timeline),
                        ),
                        Center(
                          child: CircularProgressIndicator(
                            color: colors.accent,
                            strokeWidth: 2,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
              // 渐变模糊层:柔和过渡从浮动顶栏下方滚过的消息,
              // 避免在视口上缘被硬裁切。
              if (!context.isMaterial)
                Positioned(
                  left: 0,
                  top: 0,
                  right: 0,
                  height: headerInset,
                  child: const TopFadeBlur(useShader: true),
                ),
              // Floating glass header — the only persistent glass layer.
              if (!context.isMaterial)
                Positioned(
                  left: 0,
                  top: 0,
                  right: 0,
                  child: _MeasuredSize(
                    onChanged: (size) {
                      if (_measuredHeaderHeight == size.height) return;
                      setState(() => _measuredHeaderHeight = size.height);
                    },
                    child: _buildTopBar(headerSubtitle),
                  ),
                ),
              Positioned(
                left: context.isMaterial ? 0 : 12,
                top: headerInset,
                right: context.isMaterial ? 0 : 12,
                child: PinnedMessagesStack(
                  roomId: widget.roomId,
                  onShowAll: () => unawaited(_openPinnedMessages()),
                  jumpTarget: _jumpHighlight,
                  onMessageTap: (messageId) =>
                      unawaited(_jumpToMessage(messageId)),
                  onVisibleCountChanged: (count) {
                    if (mounted && _pinnedStackVisibleCount != count) {
                      setState(() => _pinnedStackVisibleCount = count);
                    }
                  },
                ),
              ),
              if (audioVisible)
                Positioned(
                  left: context.isMaterial ? 0 : 12,
                  right: context.isMaterial ? 0 : 12,
                  top: headerInset + pinnedStackHeight,
                  child: AudioMessageBar(
                    session: audioSession,
                    onSourceTap: () => unawaited(_openAudioSource()),
                    onQueueTap: () =>
                        unawaited(showAudioPlayerPanel(context, audioSession)),
                  ),
                ),
              if (entryUnread != null && !context.isMaterial)
                Positioned(
                  left: 12,
                  right: 12,
                  top: headerInset + pinnedStackHeight + audioHeight,
                  child: UnreadMessagesBanner(
                    count: _unreadNavigation?.candidateCount,
                    loading: unreadLoading,
                    unavailable: unreadUnavailable,
                    historyFallback: _unreadNeedsHistoryFallback,
                    failed: _unreadScanError != null,
                    onPressed: () => unawaited(
                      _unreadScanError != null
                          ? _retryUnreadPages()
                          : _jumpToFirstUnread(),
                    ),
                    onDismiss: () => setState(_clearUnreadNavigation),
                  ),
                ),
              // Telegram-style floating date that tracks the day at the top edge
              // of the viewport while scrolling, then fades out.
              if (_hasTimelineGroups)
                FloatingDateHeader(
                  scrollController: _scrollController,
                  scrollViewportKey: _scrollViewportKey,
                  messageTimestamps: _floatingDateMessageTimestamps,
                  topInset:
                      headerInset +
                      pinnedStackHeight +
                      audioHeight +
                      unreadHeight,
                ),
              ValueListenableBuilder(
                valueListenable: _pickerExtent,
                builder: (context, extent, child) => AnimatedPositioned(
                  left: showSearchNavigation ? 16 : null,
                  right: 16,
                  bottom: messageBottomPaddingFor(extent.height) + 12,
                  duration:
                      !keyboardVisible &&
                          !keyboardHeightChanged &&
                          !_keyboardHandoffActive &&
                          !extent.resizing
                      ? const Duration(milliseconds: 180)
                      : Duration.zero,
                  curve: Curves.easeOutCubic,
                  child: child!,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (showSearchNavigation && showUnreadPill)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _buildUnreadJumpControl(
                          entryUnread: entryUnread,
                          unreadLoading: unreadLoading,
                          unreadUnavailable: unreadUnavailable,
                        ),
                      ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        if (showSearchNavigation) ...[
                          Expanded(
                            child: SearchNavigationControls(
                              state: searchNavigation,
                              onPrevious: () =>
                                  unawaited(_navigateSearchResult(-1)),
                              onNext: () => unawaited(_navigateSearchResult(1)),
                              onRetry: () => unawaited(
                                _navigateSearchResult(
                                  searchNavigation.retryDirection,
                                ),
                              ),
                              onResults: () => unawaited(
                                _openMessageSearch(
                                  sharedMedia:
                                      searchNavigation.session!.sharedMedia,
                                  initialSearch: searchNavigation.session,
                                ),
                              ),
                              onClose: _closeSearchNavigation,
                            ),
                          ),
                          if (showLatest || showUnreadPill)
                            const SizedBox(width: 8),
                        ],
                        if (!showSearchNavigation ||
                            showLatest ||
                            showUnreadPill)
                          LatestMessageControl(
                            compact: showSearchNavigation,
                            unreadControl:
                                showUnreadPill && !showSearchNavigation
                                ? ConstrainedBox(
                                    constraints: BoxConstraints(
                                      maxWidth: math.max(
                                        0,
                                        mediaQuery.size.width - 32,
                                      ),
                                    ),
                                    child: _buildUnreadJumpControl(
                                      entryUnread: entryUnread,
                                      unreadLoading: unreadLoading,
                                      unreadUnavailable: unreadUnavailable,
                                    ),
                                  )
                                : null,
                            visible: showUnreadPill || showLatest,
                            showSentNotice: _showSentNotice,
                            onPressed: () {
                              if (_focusedBrowsing) {
                                _exitFocusedBrowsing();
                              } else {
                                // A pin's context may still be in flight before focused
                                // browsing starts. Do not let it override this action.
                                _messageJumpGeneration++;
                                _isJumpingToMessage = false;
                                _scrollToLatest();
                              }
                            },
                          ),
                      ],
                    ),
                  ],
                ),
              ),
              if (_forwardNoticeRoom case final room?)
                ValueListenableBuilder(
                  valueListenable: _pickerExtent,
                  builder: (context, extent, _) => ForwardSuccessNoticeOverlay(
                    key: const ValueKey('forward-success-position'),
                    bottomInset: messageBottomPaddingFor(extent.height),
                    roomName: room.name,
                    onRoomTap: _openForwardNoticeRoom,
                  ),
                ),
              AnimatedPositioned(
                left: 0,
                right: 0,
                bottom: bottomOffset,
                duration: Duration.zero,
                curve: Curves.easeOutCubic,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _MeasuredSize(
                      onChanged: (size) {
                        if (!mounted ||
                            (_typingChromeHeight - size.height).abs() < 0.5) {
                          return;
                        }
                        setState(() => _typingChromeHeight = size.height);
                      },
                      child: _buildTypingIndicator(),
                    ),
                    // The input panel belongs to the account the page was
                    // opened under. After a switch-away the timeline is
                    // cleared (messageCacheOwner mismatch) and subscriptions
                    // are torn down, but the panel itself would remain
                    // usable — typing or sending then would act as the new
                    // account. Hide it until the switch-back listener
                    // re-activates the page.
                    if (_subscriptionsAccount == null ||
                        activeUserId == _subscriptionsAccount)
                      _composerContent!,
                  ],
                ),
              ),
              Positioned.fill(
                child: IgnorePointer(
                  child: DesktopFileDrop(
                    enabled:
                        _subscriptionsAccount == null ||
                        activeUserId == _subscriptionsAccount,
                    onFiles: (files) async => _messageInputKey.currentState
                        ?.previewExternalFiles(files),
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Floating glass top bar: back/avatar/title plus the room actions. The
  /// only persistent glass layer on this page (see GlassPanel discipline).
  AppBar _buildMaterialTopBar(String subtitle) {
    final theme = Theme.of(context);
    final route = ModalRoute.of(context);
    final backButton = widget.onBack != null
        ? BackButton(onPressed: widget.onBack)
        : (!widget.embedded && (route?.impliesAppBarDismissal ?? false))
        ? const BackButton()
        : null;
    return AppBar(
      actionsPadding: const EdgeInsetsDirectional.only(end: 12),
      automaticallyImplyLeading: false,
      leading: backButton == null
          ? null
          : Center(child: MaterialToolbar(child: backButton)),
      titleSpacing: backButton == null ? 16 : 4,
      title: Row(
        children: [
          AppAvatar(fallback: _roomName, size: 36, url: _avatarUrl),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _roomName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium,
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
      actions: [
        MaterialToolbar(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: 6,
            children: [
              IconButton(
                icon: const Icon(Icons.search_rounded),
                tooltip: '搜索消息',
                onPressed: () => unawaited(_openMessageSearch()),
              ),
              if (_pinnedStackVisibleCount == 0)
                IconButton(
                  icon: const Icon(Icons.push_pin_outlined),
                  tooltip: '置顶消息',
                  onPressed: () => unawaited(_openPinnedMessages()),
                ),
              IconButton(
                icon: const Icon(Icons.people_outline),
                tooltip: widget.onToggleDetailsPanel == null
                    ? '房间详情'
                    : widget.detailsPanelOpen
                    ? '隐藏详情'
                    : '显示详情',
                isSelected: widget.detailsPanelOpen,
                onPressed:
                    widget.onToggleDetailsPanel ??
                    () => _showRoomDetails(context),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildTopBar(String subtitle) {
    final colors = context.neu;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, _headerTopGap, 12, 0),
        child: GlassPanel(
          radius: NeuRadius.surface,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < _headerCompactBreakpoint;
              final hasDetailsToggle =
                  widget.embedded && widget.onToggleDetailsPanel != null;
              return Row(
                children: [
                  if (!widget.embedded) ...[
                    NeuIconButton(
                      icon: Icons.arrow_back_rounded,
                      size: 38,
                      tooltip: '返回',
                      onPressed:
                          widget.onBack ?? () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: 4),
                  ],
                  AppAvatar(
                    fallback: _roomName,
                    size: 36,
                    radius: NeuRadius.content,
                    url: _avatarUrl,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          _roomName,
                          style: Theme.of(context).textTheme.titleMedium,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        Text(
                          subtitle,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.textTertiary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  NeuIconButton(
                    icon: Icons.search_rounded,
                    size: 38,
                    tooltip: '搜索消息',
                    onPressed: () => unawaited(_openMessageSearch()),
                  ),
                  const SizedBox(width: 6),
                  if (compact) ...[
                    if (hasDetailsToggle) ...[
                      NeuIconButton(
                        icon: Icons.people_outline_rounded,
                        size: 38,
                        tooltip: widget.detailsPanelOpen ? '隐藏详情' : '显示详情',
                        selected: widget.detailsPanelOpen,
                        onPressed: widget.onToggleDetailsPanel,
                      ),
                      const SizedBox(width: 6),
                    ],
                    NeuIconButton(
                      icon: Icons.more_horiz_rounded,
                      size: 38,
                      tooltip: '更多',
                      onPressed: _showMoreActions,
                    ),
                  ] else ...[
                    NeuIconButton(
                      icon: Icons.push_pin_outlined,
                      size: 38,
                      tooltip: '置顶消息',
                      onPressed: () => unawaited(_openPinnedMessages()),
                    ),
                    const SizedBox(width: 6),
                    if (hasDetailsToggle)
                      NeuIconButton(
                        icon: Icons.people_outline_rounded,
                        size: 38,
                        tooltip: widget.detailsPanelOpen ? '隐藏详情' : '显示详情',
                        selected: widget.detailsPanelOpen,
                        onPressed: widget.onToggleDetailsPanel,
                      )
                    else
                      NeuIconButton(
                        icon: Icons.more_vert_rounded,
                        size: 38,
                        onPressed: () => _showRoomDetails(context),
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  /// "… is typing" indicator shown above the message input.
  Widget _buildTypingIndicator() {
    final activeUserId = ref.watch(activeUserIdProvider);
    final typing = ref
        .watch(typingUsersProvider(widget.roomId))
        .where((id) => id != activeUserId)
        .toSet();
    if (typing.isEmpty) return const SizedBox.shrink();

    final memberNames = {
      for (final member
          in ref.watch(roomMembersProvider(widget.roomId)).asData?.value ??
              const <Contact>[])
        member.id: member.name.trim(),
    };
    final names = typing.map((id) {
      final name = memberNames[id];
      if (name != null && name.isNotEmpty) return name;
      final part = id.split(':').first;
      return part.startsWith('@') ? part.substring(1) : part;
    }).toList();

    final String text;
    if (names.length == 1) {
      text = '${names.first} 正在输入…';
    } else if (names.length == 2) {
      text = '${names[0]} 和 ${names[1]} 正在输入…';
    } else {
      text = '${names.length} 人正在输入…';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 18,
            height: 14,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                for (var i = 0; i < 3; i++)
                  Container(
                    width: 4,
                    height: 4,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: context.neu.textTertiary.withValues(alpha: 0.6),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              text,
              style: TextStyle(
                color: context.neu.textTertiary,
                fontSize: 12.5,
                fontStyle: FontStyle.italic,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _showRoomDetails(BuildContext context) async {
    final roomId = widget.roomId;
    void openManagement() {
      if (!mounted || !context.mounted || widget.roomId != roomId) return;
      MaterialListDetail.push(
        context,
        MaterialPageRoute(
          builder: (_) => RoomManagementPage(
            roomId: roomId,
            roomName: _roomName,
            avatarUrl: _avatarUrl,
            onRoomClosed: widget.onRoomLeft,
            onRoomDetailsChanged: _handleRoomDetailsChanged,
            onTimelineAction: _openPanelAction,
          ),
        ),
      );
    }

    if (context.isMaterial) {
      final action = await showModalBottomSheet<RoomPanelAction>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        clipBehavior: Clip.antiAlias,
        constraints: const BoxConstraints(maxWidth: 420),
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .85,
          child: MaterialRoomDetailsPanel(
            roomId: roomId,
            roomName: _roomName,
            avatarUrl: _avatarUrl,
            onManage: () =>
                Navigator.of(sheetContext).pop(RoomPanelAction.manage),
            onTimelineAction: (action) =>
                Navigator.of(sheetContext).pop(action),
            onRoomLeft: () {
              if (sheetContext.mounted &&
                  ModalRoute.of(sheetContext)?.isCurrent == true) {
                Navigator.of(sheetContext).pop();
              }
              widget.onRoomLeft?.call();
            },
          ),
        ),
      );
      if (!mounted || widget.roomId != roomId || action == null) return;
      if (action == RoomPanelAction.manage) {
        openManagement();
      } else {
        _openPanelAction(action);
      }
      return;
    }

    await showNeuSheet<void>(
      context: context,
      child: Builder(
        builder: (sheetContext) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  AppAvatar(fallback: _roomName, size: 56, url: _avatarUrl),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _roomName,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          widget.roomId,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: context.neu.textTertiary),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            const NeuSheetDivider(),
            NeuSheetItem(
              icon: Icons.settings_rounded,
              label: '房间管理',
              onTap: () {
                Navigator.of(sheetContext).pop();
                openManagement();
              },
            ),
            NeuSheetItem(
              icon: Icons.perm_media_outlined,
              label: '聊天资料',
              onTap: () {
                Navigator.of(sheetContext).pop();
                unawaited(_openMessageSearch(sharedMedia: true));
              },
            ),
            NeuSheetItem(
              icon: Icons.collections_outlined,
              label: '贴纸包',
              onTap: () {
                Navigator.of(sheetContext).pop();
                openRoomStickerPacks(context, roomId);
              },
            ),
            NeuSheetItem(
              icon: Icons.flag_outlined,
              label: '举报房间',
              color: sheetContext.neu.error,
              onTap: () {
                final accountUserId = ref.read(activeUserIdProvider) ?? '';
                Navigator.of(sheetContext).pop();
                unawaited(
                  promptAndReportRoom(
                    context,
                    ref,
                    roomId: roomId,
                    roomName: _roomName,
                    accountUserId: accountUserId,
                    onRoomLeft: widget.onRoomLeft,
                  ),
                );
              },
            ),
            // Room members preview
            Consumer(
              builder: (context, ref, _) {
                final membersAsync = ref.watch(
                  roomMembersProvider(widget.roomId),
                );
                return membersAsync.when(
                  data: (members) {
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        NeuSheetItem(
                          icon: Icons.people_rounded,
                          label: '成员 (${members.length})',
                          onTap: () {
                            Navigator.of(sheetContext).pop();
                            openManagement();
                          },
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: SizedBox(
                            height: 44,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: members.length > 10
                                  ? 10
                                  : members.length,
                              separatorBuilder: (_, _) =>
                                  const SizedBox(width: 8),
                              itemBuilder: (context, index) {
                                final member = members[index];
                                return AppAvatar(
                                  fallback: member.name,
                                  size: 40,
                                  radius: 20,
                                );
                              },
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                  loading: () => Padding(
                    padding: const EdgeInsets.all(16),
                    child: CircularProgressIndicator(
                      color: context.neu.accent,
                      strokeWidth: 2,
                    ),
                  ),
                  error: (_, _) => const SizedBox.shrink(),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

enum _TimelineEntryType { group, date }

class _TimelineEntrance extends StatelessWidget {
  const _TimelineEntrance({required this.enabled, required this.builder});

  final bool enabled;
  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    final fade = enabled && !MediaQuery.disableAnimationsOf(context);
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: fade ? .8 : 1, end: 1),
      duration: fade ? context.tokens.motion.effectsDuration : Duration.zero,
      curve: Curves.easeOut,
      builder: (_, opacity, child) => Opacity(
        key: const ValueKey('room-timeline-opacity'),
        opacity: fade ? opacity : 1,
        child: child,
      ),
      child: Builder(builder: builder),
    );
  }
}

/// Cache only mounted rows; sliver eviction still releases message widgets.
class _TimelineRowContent extends StatefulWidget {
  const _TimelineRowContent({
    super.key,
    required this.entry,
    required this.revision,
    required this.builder,
  });

  final _TimelineEntry entry;
  final int revision;
  final Widget Function() builder;

  @override
  State<_TimelineRowContent> createState() => _TimelineRowContentState();
}

class _TimelineRowContentState extends State<_TimelineRowContent> {
  Widget? _content;

  @override
  void didUpdateWidget(covariant _TimelineRowContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entry != widget.entry ||
        oldWidget.revision != widget.revision) {
      _content = null;
    }
  }

  @override
  Widget build(BuildContext context) => _content ??= widget.builder();
}

class _TimelineEntry {
  final _TimelineEntryType type;
  final MessageGroup? group;
  final String? dateLabel;

  /// GlobalKey of the rendered [DateSeparator], used by the floating date
  /// header to read on-screen positions. Null for group entries.
  final GlobalKey? separatorKey;
  final Key? anchorKey;

  Key get itemKey => anchorKey ?? separatorKey!;

  const _TimelineEntry._({
    required this.type,
    this.group,
    this.dateLabel,
    this.separatorKey,
    this.anchorKey,
  });

  factory _TimelineEntry.group(
    MessageGroup group,
    String dateLabel,
    Key anchorKey,
  ) {
    return _TimelineEntry._(
      type: _TimelineEntryType.group,
      group: group,
      dateLabel: dateLabel,
      anchorKey: anchorKey,
    );
  }

  factory _TimelineEntry.date(String label, GlobalKey key) {
    return _TimelineEntry._(
      type: _TimelineEntryType.date,
      dateLabel: label,
      separatorKey: key,
    );
  }
}

class _MeasuredSize extends SingleChildRenderObjectWidget {
  final ValueChanged<Size> onChanged;

  const _MeasuredSize({required this.onChanged, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderMeasuredSize(onChanged);
  }

  @override
  void updateRenderObject(
    BuildContext context,
    covariant _RenderMeasuredSize renderObject,
  ) {
    renderObject.onChanged = onChanged;
  }
}

class _RenderMeasuredSize extends RenderProxyBox {
  ValueChanged<Size> onChanged;
  Size? _oldSize;

  _RenderMeasuredSize(this.onChanged);

  @override
  void performLayout() {
    super.performLayout();
    final newSize = child?.size ?? Size.zero;
    if (_oldSize == newSize) return;
    _oldSize = newSize;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      onChanged(newSize);
    });
  }
}
