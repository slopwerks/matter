import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/navigation_provider.dart';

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
  static const _channel = MethodChannel('moe.aks.matter/tray');
  late final bool _enabled;
  Route<void>? _settingsRoute;

  @override
  void initState() {
    super.initState();
    _enabled = !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;
    if (!_enabled) return;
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
      final open = ref.read(desktopSettingsNavigationProvider).open;
      // The shell may still be mounting during startup/session restoration.
      if (open == null) return;
      navigator.popUntil((route) => route.isFirst);
      open();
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
      _channel.setMethodCallHandler(null);
      unawaited(_notifyNative('dispose'));
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
