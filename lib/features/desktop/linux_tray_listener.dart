import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/navigation_provider.dart';
import '../../providers/auth_provider.dart' show isLoggedInProvider;

const _trayChannel = MethodChannel('moe.aks.matter/tray');

Future<void> showLinuxWindow() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.linux) return;
  try {
    await _trayChannel.invokeMethod<void>('show');
  } on MissingPluginException {
    // Builds without optional tray support never hide the window.
  }
}

/// Owns the Linux tray channel for the lifetime of the root navigator.
class LinuxTrayListener extends ConsumerStatefulWidget {
  const LinuxTrayListener({
    super.key,
    required this.navigatorKey,
    required this.showMainApp,
    required this.settingsBuilder,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final bool Function() showMainApp;
  final WidgetBuilder settingsBuilder;
  final Widget child;

  @override
  ConsumerState<LinuxTrayListener> createState() => _LinuxTrayListenerState();
}

class _LinuxTrayListenerState extends ConsumerState<LinuxTrayListener> {
  static const _channel = _trayChannel;
  late final bool _enabled;
  late final DesktopSettingsNavigation _settingsNavigation;
  Route<void>? _settingsRoute;

  @override
  void initState() {
    super.initState();
    _enabled = !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
    if (!_enabled) return;
    _settingsNavigation = ref.read(desktopSettingsNavigationProvider);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'openSettings' && mounted) _openSettings();
    });
    unawaited(_notifyNative('ready'));
  }

  Future<void> _notifyNative(String method) async {
    try {
      await _channel.invokeMethod<void>(method);
    } on MissingPluginException {
      // Linux builds without optional tray support have no channel handler.
    }
  }

  void _openSettings() {
    final navigator = widget.navigatorKey.currentState;
    if (navigator == null) return;
    if (widget.showMainApp()) {
      navigator.popUntil((route) => route.isFirst);
      // The shell may still be mounting during startup/session restoration.
      ref.read(desktopSettingsNavigationProvider).openSettings();
      return;
    }
    final existing = _settingsRoute;
    if (existing != null && existing.isActive) {
      navigator.popUntil((route) => route == existing || route.isFirst);
      return;
    }
    final route = MaterialPageRoute<void>(builder: widget.settingsBuilder);
    _settingsRoute = route;
    unawaited(
      navigator.push(route).whenComplete(() {
        if (identical(_settingsRoute, route)) _settingsRoute = null;
      }),
    );
  }

  @override
  void dispose() {
    if (_enabled) {
      _settingsNavigation.cancelPending();
      _channel.setMethodCallHandler(null);
      unawaited(_notifyNative('dispose'));
    }
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant LinuxTrayListener oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_enabled && !widget.showMainApp()) {
      _settingsNavigation.cancelPending();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_enabled) {
      ref.listen(isLoggedInProvider, (_, loggedIn) {
        final route = _settingsRoute;
        if (!loggedIn || route == null || !route.isActive) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              ref.read(isLoggedInProvider) &&
              identical(_settingsRoute, route) &&
              route.isActive) {
            widget.navigatorKey.currentState?.popUntil(
              (route) => route.isFirst,
            );
          }
        });
      });
    }
    return widget.child;
  }
}
