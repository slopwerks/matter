import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../src/rust/api/matrix.dart' as rust;
import 'desktop_notification_runtime.dart';
import 'fcm_push_runtime.dart';
import 'local_sync_runtime.dart';
import 'local_sync_service.dart';
import 'push_read_state.dart';
import 'push_settings.dart';
import 'web_push_runtime_stub.dart'
    if (dart.library.js_interop) 'web_push_runtime_web.dart'
    as web_push;

bool get pushSupported => kIsWeb || fcmPushSupported;
bool supportsPushBackend(PushBackend backend) => switch (backend) {
  PushBackend.web => kIsWeb,
  PushBackend.sync => localSyncSupported,
  PushBackend.android => fcmPushSupported,
};

Future<void> initializePush() =>
    kIsWeb ? web_push.initialize() : fcmPushRuntime.initialize();
Future<void> requestPushPermission(PushBackend backend) {
  if (!supportsPushBackend(backend)) throw StateError('当前平台不支持此推送接入方式');
  if (backend == PushBackend.sync) return LocalSyncService.requestPermission();
  return kIsWeb
      ? web_push.requestPermission()
      : fcmPushRuntime.requestPermission();
}

Future<String> getPushToken(PushSettings settings) {
  if (!supportsPushBackend(settings.backend)) {
    throw StateError('当前平台不支持保存的推送接入方式');
  }
  if (settings.backend == PushBackend.sync) {
    // Local delivery rides the device's own sync; there is no token to fetch.
    throw StateError('本地同步通道不需要推送令牌');
  }
  return kIsWeb ? web_push.getToken(settings) : fcmPushRuntime.getToken();
}

Future<String?> webSubscription(PushSettings settings) async =>
    settings.backend == PushBackend.web
    ? await web_push.subscriptionJson()
    : null;

Stream<PushTarget>? _androidOpened;
Stream<PushTarget> get openedPushes {
  if (kIsWeb) return web_push.opened;
  if (!localSyncSupported) return fcmPushRuntime.opened;
  // Local-sync taps navigate through the same PushNotificationListener path
  // as FCM ones. The module-level sink exists before any runtime is created,
  // so merging does not depend on widget initialization order.
  final merged = _androidOpened ??= () {
    final controller = StreamController<PushTarget>.broadcast();
    // App-lifetime fan-in; the subscriptions live as long as the process.
    // ignore: cancel_subscriptions
    fcmPushRuntime.opened.listen(controller.add);
    // ignore: cancel_subscriptions
    localSyncOpened.listen(controller.add);
    return controller.stream;
  }();
  return merged;
}
PushTarget? takeInitialPushTarget() {
  if (kIsWeb) return web_push.takeInitialTarget();
  final target = fcmPushRuntime.initialTarget;
  fcmPushRuntime.initialTarget = null;
  return target;
}

Future<List<String>> _roomNotificationEvents(
  String userId,
  String roomId,
) async {
  if (desktopNotificationsSupported) {
    return desktopRoomNotificationEvents(userId, roomId);
  }
  if (!pushSupported) return [];
  final events = <String>[];
  try {
    events.addAll(
      kIsWeb
          ? await web_push.roomNotificationEvents(userId, roomId)
          : await fcmPushRuntime.roomNotificationEvents(userId, roomId),
    );
  } catch (error) {
    debugPrint(
      'Failed to enumerate Matrix notifications: ${error.runtimeType}',
    );
  }
  if (localSyncSupported) {
    events.addAll(localSyncRoomNotificationEvents(userId, roomId));
  }
  return events;
}

Future<void> _cancelRoomNotifications(
  String userId,
  String roomId,
  List<String> eventIds,
) async {
  if (desktopNotificationsSupported) {
    try {
      await cancelDesktopRoomNotifications(userId, roomId, eventIds);
    } catch (error) {
      debugPrint('Failed to cancel Matrix notifications: ${error.runtimeType}');
    }
    return;
  }
  try {
    if (kIsWeb) {
      await web_push.cancelRoomNotifications(userId, roomId, eventIds);
    } else if (fcmPushSupported) {
      await fcmPushRuntime.cancelRoomNotifications(userId, roomId, eventIds);
    }
  } catch (error) {
    debugPrint('Failed to cancel Matrix notifications: ${error.runtimeType}');
  }
  if (localSyncSupported) {
    try {
      await cancelLocalSyncRoomNotifications(userId, roomId, eventIds);
    } catch (error) {
      debugPrint('Failed to cancel Matrix notifications: ${error.runtimeType}');
    }
  }
}

/// Snapshot before sending receipts so messages arriving during the write keep
/// their notifications. A failed receipt write must leave notifications intact.
Future<bool> markRoomAsReadWithPushCleanup({
  required String accountUserId,
  required String roomId,
  required bool explicit,
}) {
  Future<bool> writeReceipt() => rust.markRoomAsRead(
    accountUserId: accountUserId,
    roomId: roomId,
    explicit: explicit,
  );
  if (!pushSupported && !desktopNotificationsSupported) {
    return writeReceipt();
  }
  return () async {
    final events = await _roomNotificationEvents(accountUserId, roomId);
    final cleared = await writeReceipt();
    await _cancelRoomNotifications(accountUserId, roomId, events);
    return cleared;
  }();
}

Future<void> dismissReadRoomPushes(
  String userId,
  String roomId, {
  String? throughEventId,
}) async {
  var events = await _roomNotificationEvents(userId, roomId);
  if (!kIsWeb && throughEventId != null) {
    final boundary = events.indexOf(throughEventId);
    if (boundary >= 0) {
      // A sync snapshot must not clear pushes for messages newer than it.
      events = events.take(boundary + 1).toList();
    } else {
      final readRooms = <String>{};
      final read = await fetchReadPushEvents(
        userId,
        events.toSet(),
        roomByEvent: {for (final event in events) event: roomId},
        roomIds: {roomId},
        onReadRoom: readRooms.add,
      );
      if (!readRooms.contains(roomId)) {
        events = events.where(read.contains).toList();
        if (events.isEmpty) return;
      }
    }
  }
  await _cancelRoomNotifications(userId, roomId, events);
}

Future<void> updatePushDeliveryState(String userId, PushSettings settings) =>
    web_push.updateAccount(userId, settings);

/// Publish room metadata to the browser push worker.
///
/// A worker cannot read the app's local storage, so the direct/group flag and
/// room names the notification needs are forwarded explicitly. No-op off Web.
Future<void> updateWebPushRoomDirectory(String userId, String roomsJson) =>
    web_push.updateRoomDirectory(userId, roomsJson);
