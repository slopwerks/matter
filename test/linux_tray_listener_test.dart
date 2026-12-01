import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/features/desktop/linux_tray_listener.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/navigation_provider.dart';

const _channel = MethodChannel('moe.aks.matter/tray');

Future<void> _openSettings(WidgetTester tester) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _channel.name,
    const StandardMethodCodec().encodeMethodCall(
      const MethodCall('openSettings'),
    ),
    (_) {},
  );
  await tester.pumpAndSettle();
}

Widget _app({
  required GlobalKey<NavigatorState> navigatorKey,
  required bool Function() showMainApp,
  ProviderContainer? container,
}) {
  addTearDown(() => debugDefaultTargetPlatformOverride = null);
  final app = MaterialApp(
    navigatorKey: navigatorKey,
    builder: (_, child) => LinuxTrayListener(
      navigatorKey: navigatorKey,
      showMainApp: showMainApp,
      settingsBuilder: (_) => Scaffold(
        appBar: AppBar(leading: const BackButton()),
        body: const Text('standalone settings'),
      ),
      child: child!,
    ),
    home: const Scaffold(body: Text('home')),
  );
  return container == null
      ? ProviderScope(child: app)
      : UncontrolledProviderScope(container: container, child: app);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <String>[];

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    calls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      call,
    ) async {
      calls.add(call.method);
      return null;
    });
  });

  tearDown(() {
    debugDefaultTargetPlatformOverride = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
  });

  testWidgets('installs handler, signals ready, disposes and reinstalls', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(_app(navigatorKey: key, showMainApp: () => false));
    expect(calls, ['ready']);
    await _openSettings(tester);
    expect(find.text('standalone settings'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(calls, ['ready', 'dispose']);
    await tester.pumpWidget(_app(navigatorKey: key, showMainApp: () => false));
    await _openSettings(tester);
    expect(calls, ['ready', 'dispose', 'ready']);
    expect(find.text('standalone settings'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(calls.last, 'dispose');
  });

  for (final platform in TargetPlatform.values.where(
    (platform) => platform != TargetPlatform.linux,
  )) {
    testWidgets('does not register tray on $platform', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      await tester.pumpWidget(
        _app(
          navigatorKey: GlobalKey<NavigatorState>(),
          showMainApp: () => false,
        ),
      );
      await _openSettings(tester);
      expect(find.text('home'), findsOneWidget);
      expect(find.text('standalone settings'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(calls, isEmpty);
    });
  }

  testWidgets('optional native tray plugin may be missing', (tester) async {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, null);
    await tester.pumpWidget(
      _app(navigatorKey: GlobalKey<NavigatorState>(), showMainApp: () => false),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('show is Linux-only and optional without native tray', (
    tester,
  ) async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await showLinuxWindow();
    expect(calls, ['show']);
    calls.clear();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await showLinuxWindow();
    expect(calls, isEmpty);
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(_channel, (
      _,
    ) async {
      throw MissingPluginException();
    });
    await showLinuxWindow();
    expect(tester.takeException(), isNull);
  });

  testWidgets('shell callback runs after returning to first route', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    final container = ProviderContainer();
    addTearDown(container.dispose);
    var opened = 0;
    var mainApp = false;
    container.read(desktopSettingsNavigationProvider).open = () {
      expect(key.currentState!.canPop(), isFalse);
      opened++;
    };
    await tester.pumpWidget(
      _app(navigatorKey: key, showMainApp: () => mainApp, container: container),
    );
    // Read current root state, not the value captured when the listener mounted.
    mainApp = true;
    key.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('detail')),
      ),
    );
    await tester.pumpAndSettle();
    await _openSettings(tester);
    expect(opened, 1);
    expect(find.text('detail'), findsNothing);
    expect(find.text('standalone settings'), findsNothing);
    await _openSettings(tester);
    expect(opened, 2);
  });

  testWidgets('mounting shell does not fall back to a login settings route', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(navigatorKey: GlobalKey<NavigatorState>(), showMainApp: () => true),
    );
    await _openSettings(tester);
    expect(find.text('home'), findsOneWidget);
    expect(find.text('standalone settings'), findsNothing);
  });

  testWidgets('mounting shell delivers the pending request once registered', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      _app(
        navigatorKey: GlobalKey<NavigatorState>(),
        showMainApp: () => true,
        container: container,
      ),
    );
    await _openSettings(tester);
    await _openSettings(tester);
    var opened = 0;
    container.read(desktopSettingsNavigationProvider).open = () => opened++;
    await tester.pump();
    expect(opened, 1);
    await tester.pump();
    expect(opened, 1);
  });

  for (final registerBeforeCancellation in [false, true]) {
    testWidgets(
      'restore failure cancels pending settings before later login registration=$registerBeforeCancellation',
      (tester) async {
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final container = ProviderContainer();
        addTearDown(container.dispose);
        final restoring = ValueNotifier(true);
        addTearDown(restoring.dispose);
        final key = GlobalKey<NavigatorState>();
        final navigation = container.read(desktopSettingsNavigationProvider);
        var opened = 0;
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: ValueListenableBuilder<bool>(
              valueListenable: restoring,
              builder: (_, restoring, _) => Consumer(
                builder: (_, ref, _) {
                  final loggedIn = ref.watch(isLoggedInProvider);
                  return MaterialApp(
                    navigatorKey: key,
                    builder: (_, child) => LinuxTrayListener(
                      navigatorKey: key,
                      showMainApp: () => restoring || loggedIn,
                      settingsBuilder: (_) => const Text('standalone settings'),
                      child: child!,
                    ),
                    home: Text(restoring || loggedIn ? 'shell' : 'login'),
                  );
                },
              ),
            ),
          ),
        );
        await _openSettings(tester);
        if (registerBeforeCancellation) {
          // Registration queues delivery; the failed restore must cancel it
          // before that microtask gets a chance to navigate.
          navigation.open = () => opened++;
          // _AppRoot cancels synchronously when restore fails, before a
          // queued callback or the next frame can run.
          navigation.cancelPending();
        }
        restoring.value = false;
        await tester.pump();
        expect(find.text('login'), findsOneWidget);
        expect(calls, ['ready']); // Same root listener, not disposed.
        navigation.open = null;
        container.read(isLoggedInProvider.notifier).value = true;
        await tester.pump();
        navigation.open = () => opened++;
        await tester.pump();
        expect(opened, 0);
        expect(find.text('shell'), findsOneWidget);
        await _openSettings(tester);
        expect(opened, 1); // A new explicit request still works.
      },
    );
  }

  testWidgets('disposing listener cancels pending settings request', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await tester.pumpWidget(
      _app(
        navigatorKey: GlobalKey<NavigatorState>(),
        showMainApp: () => true,
        container: container,
      ),
    );
    await _openSettings(tester);
    await tester.pumpWidget(const SizedBox());
    var opened = 0;
    container.read(desktopSettingsNavigationProvider).open = () => opened++;
    await tester.pump();
    expect(opened, 0);
  });

  testWidgets('logged-out settings deduplicates and can reopen after Back', (
    tester,
  ) async {
    final key = GlobalKey<NavigatorState>();
    await tester.pumpWidget(_app(navigatorKey: key, showMainApp: () => false));
    await _openSettings(tester);
    key.currentState!.push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('settings detail')),
      ),
    );
    await tester.pumpAndSettle();
    await _openSettings(tester);
    await _openSettings(tester);
    expect(find.text('settings detail'), findsNothing);
    expect(find.text('standalone settings'), findsOneWidget);
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(key.currentState!.canPop(), isFalse);
    expect(find.text('home'), findsOneWidget);
    await _openSettings(tester);
    expect(find.text('standalone settings'), findsOneWidget);
  });
}
