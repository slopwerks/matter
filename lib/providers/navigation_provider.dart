import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../src/rust/api/matrix.dart' as rust;

import 'mutable_state.dart';

final navigationIndexProvider = NotifierProvider<MutableState<int>, int>(
  () => MutableState(0),
);

/// Routes opened above the app shell (search and contact profiles) can still
/// select its desktop pane. A missing handler preserves standalone/mobile routes.
typedef OpenDesktopRoom = bool Function(
  rust.ChatRoom room, {
  String? messageId,
});

class DesktopRoomNavigation {
  OpenDesktopRoom? open;
}

final desktopRoomNavigationProvider = Provider<DesktopRoomNavigation>(
  (ref) => DesktopRoomNavigation(),
);

/// Allows background notification opens to select a room inside the app shell
/// instead of pushing a duplicate chat route onto the root navigator.
typedef OpenNotificationRoom = Future<bool> Function(
  rust.ChatRoom room, {
  String? messageId,
});

class NotificationRoomNavigation {
  OpenNotificationRoom? open;
}

final notificationRoomNavigationProvider = Provider<NotificationRoomNavigation>(
  (ref) => NotificationRoomNavigation(),
);

/// Allows root-level desktop integrations to select the shell's Settings tab.
class DesktopSettingsNavigation {
  void Function()? _open;
  bool _pending = false;

  void Function()? get open => _open;
  set open(void Function()? callback) {
    _open = callback;
    if (callback != null && _pending) {
      scheduleMicrotask(() {
        if (_pending && _open != null) {
          _pending = false;
          _open!();
        }
      });
    }
  }

  void openSettings() {
    final callback = _open;
    _pending = callback == null;
    callback?.call();
  }

  void cancelPending() => _pending = false;
}

final desktopSettingsNavigationProvider = Provider<DesktopSettingsNavigation>(
  (ref) => DesktopSettingsNavigation(),
);
