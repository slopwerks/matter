import 'package:flutter/widgets.dart';

/// Web stub: no foreground service can run, so local sync is unavailable.
bool get localSyncServiceSupported => false;

class LocalSyncService {
  const LocalSyncService._();

  static Future<void> reconcile({required bool background}) async {}

  static Future<void> reconcileForLifecycle() async {}

  static Future<void> requestPermission() async =>
      throw UnsupportedError('本地同步通道仅在 Android 上可用');
}

class LocalSyncServiceRoot extends StatelessWidget {
  const LocalSyncServiceRoot({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
