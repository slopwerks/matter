import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import 'push_settings.dart';

/// Runs a foreground data-sync service while the app is in the background, so
/// Android keeps the process alive and the app's own Matrix sync can still
/// deliver notifications for accounts on [PushBackend.sync]. Android-only.
bool get localSyncServiceSupported =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const String _serviceChannelId = 'matrix_local_sync_service';

/// Controls the foreground service and whether the local sync channel is
/// currently expected to deliver notifications.
class LocalSyncService {
  const LocalSyncService._();

  static bool _initialized = false;

  static void _initialize() {
    if (_initialized) return;
    FlutterForegroundTask.init(
      androidNotificationOptions: AndroidNotificationOptions(
        channelId: _serviceChannelId,
        channelName: '本地消息同步',
        channelDescription: '应用退到后台时继续接收 Matrix 消息',
        channelImportance: NotificationChannelImportance.LOW,
        priority: NotificationPriority.LOW,
        onlyAlertOnce: true,
      ),
      iosNotificationOptions: const IOSNotificationOptions(),
      foregroundTaskOptions: ForegroundTaskOptions(
        eventAction: ForegroundTaskEventAction.nothing(),
        autoRunOnBoot: false,
        // A killed process is not restarted from the background; the service
        // resumes the next time the app starts normally.
        allowAutoRestart: false,
      ),
    );
    _initialized = true;
  }

  static Future<bool> _syncEnabled() async {
    final store = PushSettingsStore();
    for (final userId in await store.storedUserIds()) {
      final settings = await store.load(userId);
      if (settings.enabled && settings.backend == PushBackend.sync) {
        return true;
      }
    }
    return false;
  }

  /// Starts the service when the app is in the background and at least one
  /// account uses the local sync channel; otherwise stops it.
  static Future<void> reconcile({required bool background}) async {
    if (!localSyncServiceSupported) return;
    try {
      final desired = background && await _syncEnabled();
      if (desired) {
        if (await FlutterForegroundTask.isRunningService) return;
        _initialize();
        final result = await FlutterForegroundTask.startService(
          serviceTypes: const [ForegroundServiceTypes.dataSync],
          notificationTitle: '正在接收消息',
          notificationText: '本地同步通知已开启',
        );
        if (result is ServiceRequestFailure) {
          debugPrint(
            'Failed to start local sync service: ${result.error.runtimeType}',
          );
        }
      } else {
        if (!await FlutterForegroundTask.isRunningService) return;
        final result = await FlutterForegroundTask.stopService();
        if (result is ServiceRequestFailure) {
          debugPrint(
            'Failed to stop local sync service: ${result.error.runtimeType}',
          );
        }
      }
    } catch (error) {
      debugPrint('Failed to reconcile local sync service: ${error.runtimeType}');
    }
  }

  /// Reconciles against the current app lifecycle: the service only runs
  /// while the app is in the background.
  static Future<void> reconcileForLifecycle() {
    final state = WidgetsBinding.instance.lifecycleState;
    return reconcile(
      background:
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.hidden,
    );
  }

  /// Requests POST_NOTIFICATIONS for the local sync channel without touching
  /// Firebase, which the sync backend does not use.
  static Future<void> requestPermission() async {
    if (!localSyncServiceSupported) return;
    _initialize();
    final permission = await FlutterForegroundTask
        .requestNotificationPermission();
    if (permission != NotificationPermission.granted) {
      throw StateError('需要通知权限才能接收消息通知');
    }
  }
}

/// Starts and stops [LocalSyncService] as the app moves between foreground and
/// background, so battery is only spent while notifications can actually
/// arrive in the background.
class LocalSyncServiceRoot extends StatefulWidget {
  const LocalSyncServiceRoot({super.key, required this.child});
  final Widget child;

  @override
  State<LocalSyncServiceRoot> createState() => _LocalSyncServiceRootState();
}

class _LocalSyncServiceRootState extends State<LocalSyncServiceRoot>
    with WidgetsBindingObserver {
  @override
  void initState() {
    super.initState();
    if (!localSyncServiceSupported) return;
    WidgetsBinding.instance.addObserver(this);
    unawaited(LocalSyncService.reconcileForLifecycle());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!localSyncServiceSupported) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.resumed) {
      unawaited(LocalSyncService.reconcileForLifecycle());
    }
  }

  @override
  void dispose() {
    if (localSyncServiceSupported) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}