import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../src/rust/api/matrix/desktop_notifications.dart' as rust;
import 'push_settings.dart';

/// Notifications for accounts on [PushBackend.sync] are posted by the app's
/// own Matrix sync instead of a remote push gateway. Android-only.
bool get localSyncSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const String _syncChannelId = 'matrix_local_sync';

/// Taps on notifications posted by [LocalSyncNotificationRuntime] land here,
/// so [openedPushes] can merge them with FCM opens without depending on the
/// order in which the runtime is instantiated.
final StreamController<PushTarget> _openedSink =
    StreamController<PushTarget>.broadcast();

Stream<PushTarget> get localSyncOpened => _openedSink.stream;

LocalSyncNotificationRuntime? _activeRuntime;

List<String> localSyncRoomNotificationEvents(String userId, String roomId) =>
    _activeRuntime?.roomEvents(userId, roomId) ?? const [];

Future<void> cancelLocalSyncRoomNotifications(
  String userId,
  String roomId,
  List<String> eventIds,
) =>
    _activeRuntime?.cancelRoom(userId, roomId, eventIds: eventIds) ??
    Future.value();

final localSyncNotificationRuntimeProvider =
    Provider<LocalSyncNotificationRuntime>((ref) {
      final runtime = LocalSyncNotificationRuntime();
      _activeRuntime = runtime;
      ref.onDispose(() {
        if (identical(_activeRuntime, runtime)) _activeRuntime = null;
        runtime.dispose();
      });
      return runtime;
    });

class LocalSyncNotificationRuntime {
  LocalSyncNotificationRuntime({FlutterLocalNotificationsPlugin? plugin})
    : _plugin = plugin ?? FlutterLocalNotificationsPlugin();
  final FlutterLocalNotificationsPlugin _plugin;
  final _roomIds = <(String, String), int>{};
  final _targets = <int, PushTarget>{};
  final _seen = <(String, String, String)>{};
  Future<void>? _initialization;
  Future<void> _tail = Future.value();
  int _nextId = 1;
  bool _disposed = false;

  Future<void> _serial(Future<void> Function() operation) {
    final next = _tail.then((_) => operation());
    _tail = next.then((_) {}, onError: (Object _, StackTrace _) {});
    return next;
  }

  Future<void> _initialize() async {
    try {
      final android = _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();
      await android?.createNotificationChannel(
        AndroidNotificationChannel(
          _syncChannelId,
          '本地同步消息',
          description: '由应用自身连接接收的 Matrix 消息通知',
          importance: Importance.high,
        ),
      );
      final ready = await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('ic_notification'),
        ),
        onDidReceiveNotificationResponse: (response) {
          final target = _targets[response.id];
          if (!_disposed &&
              target != null &&
              response.payload == jsonEncode(target.toData())) {
            _openedSink.add(target);
          }
        },
      );
      if (ready == false) throw StateError('系统通知服务不可用');
    } catch (_) {
      _initialization = null;
      rethrow;
    }
  }

  Future<void> start() async {
    try {
      await (_initialization ??= _initialize());
    } catch (error) {
      debugPrint(
        'Failed to initialize local sync notifications: ${error.runtimeType}',
      );
      return;
    }
    try {
      // A notification can outlive the process that posted it. The tap payload
      // is the only thing available after a cold start, so forward it to the
      // shared open sink once the runtime is initialized.
      final details = await _plugin.getNotificationAppLaunchDetails();
      if (details?.didNotificationLaunchApp != true) return;
      final payload = details!.notificationResponse?.payload;
      if (payload == null) return;
      final target = PushTarget.fromData(
        jsonDecode(payload) as Map<String, dynamic>,
      );
      if (target != null &&
          target.registrationId == localSyncRegistrationId &&
          !_disposed) {
        _openedSink.add(target);
      }
    } catch (error) {
      debugPrint('Failed to read notification launch: ${error.runtimeType}');
    }
  }

  Future<void> show(
    rust.DesktopNotification event, {
    required bool Function() isCurrent,
  }) => _serial(() async {
    final key = (event.userId, event.roomId, event.eventId);
    if (_disposed || _seen.contains(key) || !isCurrent()) return;
    await (_initialization ??= _initialize());
    if (_disposed || !isCurrent()) return;
    // Identity is stable per room so a conversation updates in place instead
    // of piling up one notification per message, like the FCM channel.
    final id = _roomIds.putIfAbsent((
      event.userId,
      event.roomId,
    ), () => _nextId++);
    final target = PushTarget(
      userId: event.userId,
      roomId: event.roomId,
      eventId: event.eventId,
      registrationId: localSyncRegistrationId,
    );
    await _plugin.show(
      id: id,
      title: event.roomName,
      body: const HtmlEscape(HtmlEscapeMode.element)
          .convert('${event.senderName}: ${event.body}'),
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          _syncChannelId,
          '本地同步消息',
          channelDescription: '由应用自身连接接收的 Matrix 消息通知',
          importance: Importance.high,
          priority: Priority.high,
          groupKey: 'matrix:${event.userId}:${event.roomId}',
        ),
      ),
      payload: jsonEncode(target.toData()),
    );
    _targets[id] = target;
    _seen.add(key);
    if (_seen.length > 256) _seen.remove(_seen.first);
    if (!isCurrent()) {
      await _plugin.cancel(id: id);
      _targets.remove(id);
    }
  });

  List<String> roomEvents(String userId, String roomId) => [
    for (final target in _targets.values)
      if (target.userId == userId && target.roomId == roomId) target.eventId,
  ];

  Future<void> cancelRoom(
    String userId,
    String roomId, {
    List<String>? eventIds,
  }) => _serial(() async {
    final id = _roomIds[(userId, roomId)];
    final target = _targets[id];
    if (id == null ||
        target == null ||
        (eventIds != null && !eventIds.contains(target.eventId))) {
      return;
    }
    await _plugin.cancel(id: id);
    _targets.remove(id);
  });

  Future<void> cancelAccount(String userId) => _serial(() async {
    final ids = _targets.entries
        .where((entry) => entry.value.userId == userId)
        .map((entry) => entry.key)
        .toList();
    for (final id in ids) {
      await _plugin.cancel(id: id);
      _targets.remove(id);
    }
  });

  void dispose() {
    _disposed = true;
  }
}