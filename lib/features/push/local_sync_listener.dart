import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as matrix;
import '../../src/rust/api/matrix/desktop_notifications.dart' as rust;
import '../diagnostics/diagnostic_exporter.dart' show redactLogMessage;
import 'local_sync_runtime.dart';
import 'push_settings.dart';

/// Mirrors [DesktopNotificationListener] for Android accounts on
/// [PushBackend.sync]: shows notifications from the app's own sync stream and
/// dismisses them when the room is opened, muted or read. Taps are handled by
/// PushNotificationListener through the merged openedPushes stream.
final localSyncNotificationEventsProvider =
    StreamProvider<rust.DesktopNotification>((ref) {
      if (!localSyncSupported || !ref.watch(sessionReadyProvider)) {
        return const Stream.empty();
      }
      return rust.watchDesktopNotifications();
    });

class LocalSyncNotificationListener extends ConsumerStatefulWidget {
  const LocalSyncNotificationListener({
    super.key,
    required this.navigatorKey,
    required this.child,
  });
  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  @override
  ConsumerState<LocalSyncNotificationListener> createState() =>
      _LocalSyncNotificationListenerState();
}

class _LocalSyncNotificationListenerState
    extends ConsumerState<LocalSyncNotificationListener> {
  late LocalSyncNotificationRuntime _runtime;
  bool _failureShown = false;

  @override
  void initState() {
    super.initState();
    if (!localSyncSupported) return;
    // Reading the provider here also registers the runtime for the
    // room-event/cancel free functions used by push_runtime. Initialization is
    // deferred until after the first frame so PushNotificationListener has
    // subscribed to the merged opened stream before a launch tap is forwarded.
    _runtime = ref.read(localSyncNotificationRuntimeProvider);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_runtime.start());
    });
  }

  bool _current(rust.DesktopNotification event) {
    if (!mounted ||
        !ref.read(sessionReadyProvider) ||
        !ref.read(isLoggedInProvider) ||
        ref.read(activeUserIdProvider) != event.userId) {
      return false;
    }
    final room = ref
        .read(allChatRoomsProvider)
        .asData
        ?.value
        .where((room) => room.id == event.roomId)
        .firstOrNull;
    if (room?.isMuted == true ||
        (room?.lastEventId == event.eventId && room?.unreadCount == 0)) {
      return false;
    }
    return !(ref.read(currentRoomIdProvider) == event.roomId &&
        ref.read(roomViewOwnerProvider(event.roomId)) == event.userId &&
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed);
  }

  Future<void> _notify(rust.DesktopNotification event) async {
    try {
      final settings = await PushSettingsStore().load(event.userId);
      if (!settings.enabled ||
          settings.backend != PushBackend.sync ||
          !_current(event)) {
        return;
      }
      await _runtime.show(event, isCurrent: () => _current(event));
      _failureShown = false;
    } catch (error, stack) {
      _recordFailure(
        'show',
        error,
        stack,
        userId: event.userId,
        roomId: event.roomId,
        eventId: event.eventId,
      );
      if (mounted && !_failureShown) {
        _failureShown = true;
        _error('本地消息通知暂不可用：$error');
      }
    }
  }

  Future<void> _dismiss(Future<void> operation) async {
    try {
      await operation;
    } catch (error, stack) {
      _recordFailure('cleanup', error, stack);
    }
  }

  void _recordFailure(
    String operation,
    Object error,
    StackTrace stack, {
    String? userId,
    String? roomId,
    String? eventId,
  }) {
    matrix.logAppMessage(
      level: 'error',
      tag: 'local-sync-notifications',
      message: redactLogMessage(
        'notification_$operation failed '
        'user_id=$userId room_id=$roomId event_id=$eventId\n$error\n$stack',
      ),
    );
  }

  void _error(String message) {
    final context = widget.navigatorKey.currentContext;
    if (mounted && context != null) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!localSyncSupported) return widget.child;
    ref.listen(localSyncNotificationEventsProvider, (_, next) {
      final event = next.asData?.value;
      if (event != null && !next.isLoading) unawaited(_notify(event));
    });
    ref.listen(currentRoomIdProvider, (_, room) {
      final userId = ref.read(activeUserIdProvider);
      if (room != null &&
          userId != null &&
          ref.read(roomViewOwnerProvider(room)) == userId) {
        unawaited(_dismiss(_runtime.cancelRoom(userId, room)));
      }
    });
    ref.listen(allChatRoomsProvider, (_, next) {
      final userId = ref.read(activeUserIdProvider);
      if (userId == null || next.isLoading) return;
      final rooms = next.asData?.value;
      if (rooms == null) return;
      for (final room in rooms) {
        if (room.isMuted || room.unreadCount == 0) {
          unawaited(
            _dismiss(
              _runtime.cancelRoom(
                userId,
                room.id,
                eventIds: room.isMuted ? null : [room.lastEventId],
              ),
            ),
          );
        }
      }
    });
    ref.listen(sessionsProvider, (previous, next) {
      final removed = previous;
      if (removed == null) return;
      for (final session in removed) {
        if (!next.any((item) => item.userId == session.userId)) {
          unawaited(_dismiss(_runtime.cancelAccount(session.userId)));
        }
      }
    });
    return widget.child;
  }
}