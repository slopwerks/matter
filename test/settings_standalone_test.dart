import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/login/login_page.dart';
import 'package:matter/features/desktop/linux_tray_listener.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:matter/pages/settings/encryption_page.dart';
import 'package:matter/pages/settings/profile_edit_page.dart';
import 'package:matter/pages/settings/settings_page.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/src/rust/frb_generated.dart';
import 'package:matter/theme/material_theme.dart';
import 'package:matter/theme/neu_colors.dart';
import 'package:matter/theme/neu_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _LoggedOutRustApi implements RustLibApi {
  int profileCalls = 0;
  final encryptionCalls = <Symbol>[];

  @override
  Future<List<rust.AccountInfo>> crateApiMatrixListAccounts() async => [];

  @override
  Future<rust.UserProfile> crateApiMatrixGetProfile() async {
    profileCalls++;
    throw StateError('No active account');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    if (invocation.memberName.toString().contains('Device') ||
        invocation.memberName.toString().contains('Encryption')) {
      encryptionCalls.add(invocation.memberName);
    }
    throw StateError(
      'Unexpected logged-out Rust call: ${invocation.memberName}',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final api = _LoggedOutRustApi();
  setUpAll(() => RustLib.initMock(api: api));
  tearDownAll(RustLib.dispose);
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    api.profileCalls = 0;
    api.encryptionCalls.clear();
  });

  test('tray settings builder does not wrap the native Settings header', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(
      source,
      contains(
        'settingsBuilder: (_) => const SettingsPage(showBackButton: true)',
      ),
      reason: 'An outer Scaffold/AppBar duplicates the SettingsPage title',
    );
  });

  test('failed or empty startup restore cancels deferred tray settings', () {
    final source = File('lib/main.dart').readAsStringSync();
    for (final branch in [
      'if (sessions.isEmpty) {',
      'if (restoredActiveId == null) {',
    ]) {
      final body = source.substring(source.indexOf(branch));
      expect(
        body.split('\n')[1].trim(),
        'ref.read(desktopSettingsNavigationProvider).cancelPending();',
      );
    }
  });

  for (final material in [false, true]) {
    testWidgets(
      'tray login success clears login and standalone settings material=$material',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.linux;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        const channel = MethodChannel('moe.aks.matter/tray');
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (_) async => null,
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            null,
          ),
        );
        final key = GlobalKey<NavigatorState>();
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: Consumer(
              builder: (_, ref, _) {
                final loggedIn = ref.watch(isLoggedInProvider);
                return MaterialApp(
                  navigatorKey: key,
                  theme: material
                      ? buildMaterialTheme(Brightness.light)
                      : buildNeuTheme(NeuColors.light, Brightness.light),
                  builder: (_, child) => LinuxTrayListener(
                    navigatorKey: key,
                    showMainApp: () => container.read(isLoggedInProvider),
                    settingsBuilder: (_) =>
                        const SettingsPage(showBackButton: true),
                    child: child!,
                  ),
                  home: Scaffold(
                    body: Text(loggedIn ? 'Authenticated home' : 'Login home'),
                  ),
                );
              },
            ),
          ),
        );
        await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          channel.name,
          const StandardMethodCodec().encodeMethodCall(
            const MethodCall('openSettings'),
          ),
          (_) {},
        );
        await tester.pumpAndSettle();
        await tester.tap(find.text('未登录'));
        await tester.pumpAndSettle();
        expect(find.byType(LoginPage), findsOneWidget);
        container.read(isLoggedInProvider.notifier).value = true;
        await tester.pumpAndSettle();
        expect(find.byType(LoginPage), findsNothing);
        expect(find.byType(SettingsPage), findsNothing);
        expect(find.text('Authenticated home'), findsOneWidget);
        expect(key.currentState!.canPop(), isFalse);
        await tester.pumpWidget(const SizedBox());
      },
    );

    for (final brightness in Brightness.values) {
      for (final width in [390.0, 1100.0]) {
        final variant = 'material=$material $brightness width=$width';
        Future<void> openSettings(
          WidgetTester tester, {
          bool showBackButton = false,
        }) async {
          tester.view.physicalSize = Size(width, 844);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.resetPhysicalSize);
          addTearDown(tester.view.resetDevicePixelRatio);
          await tester.pumpWidget(
            ProviderScope(
              child: MaterialApp(
                theme: material
                    ? buildMaterialTheme(brightness)
                    : buildNeuTheme(
                        brightness == Brightness.light
                            ? NeuColors.light
                            : NeuColors.dark,
                        brightness,
                      ),
                home: Builder(
                  builder: (context) => Scaffold(
                    body: TextButton(
                      onPressed: () => Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              SettingsPage(showBackButton: showBackButton),
                        ),
                      ),
                      child: const Text('Open settings'),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.tap(find.text('Open settings'));
          await tester.pumpAndSettle();
        }

        testWidgets('standalone owns one header and returns $variant', (
          tester,
        ) async {
          await openSettings(tester, showBackButton: true);
          expect(find.text('设置'), findsOneWidget);
          expect(find.byType(Scaffold), findsOneWidget);
          expect(find.byType(BackButton), findsOneWidget);
          if (material) {
            final appBar = tester.widget<AppBar>(
              find.descendant(
                of: find.byType(SettingsPage),
                matching: find.byType(AppBar),
              ),
            );
            expect(appBar.leading, isA<BackButton>());
            expect(
              tester.getCenter(find.byType(BackButton)).dx,
              lessThan(tester.getCenter(find.text('设置')).dx),
            );
            expect(find.byType(SearchBar), findsOneWidget);
            await tester.enterText(find.byType(SearchBar), '主题');
            await tester.pumpAndSettle();
            expect(find.text('主题', findRichText: true).last, findsOneWidget);
            expect(find.text('设备与加密'), findsNothing);
          }
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsPage), findsNothing);
          expect(find.text('Open settings'), findsOneWidget);
          expect(api.profileCalls, 0);
          expect(api.encryptionCalls, isEmpty);
          expect(tester.takeException(), isNull);
        });

        testWidgets('logged-out profile opens login without Rust $variant', (
          tester,
        ) async {
          await openSettings(tester);
          expect(find.text('设置'), findsOneWidget);
          expect(find.byType(BackButton), findsNothing);
          if (material) {
            expect(find.byIcon(Icons.edit_outlined), findsNothing);
            expect(find.byIcon(Icons.login_rounded), findsOneWidget);
          }
          await tester.tap(find.text('未登录'));
          await tester.pumpAndSettle();
          expect(find.byType(LoginPage), findsOneWidget);
          expect(find.byType(ProfileEditPage), findsNothing);
          expect(api.profileCalls, 0);
          expect(api.encryptionCalls, isEmpty);
          expect(find.byType(BackButton), findsOneWidget);
          await tester.tap(find.byType(BackButton));
          await tester.pumpAndSettle();
          expect(find.byType(SettingsPage), findsOneWidget);
          expect(find.text('未登录'), findsOneWidget);
          await tester.tap(find.text('未登录'));
          await tester.pumpAndSettle();
          if (material) {
            await tester.tap(find.text('登录已有账号'));
            await tester.pumpAndSettle();
            expect(find.byType(TextField), findsWidgets);
            await tester.tap(find.byType(BackButton));
          } else {
            await tester.tap(find.byType(TextField).last);
            await tester.sendKeyEvent(LogicalKeyboardKey.escape);
          }
          await tester.pumpAndSettle();
          expect(find.byType(LoginPage), findsNothing);
          expect(find.byType(SettingsPage), findsOneWidget);
          expect(tester.takeException(), isNull);
        });

        testWidgets('logged-out session entries are disabled $variant', (
          tester,
        ) async {
          await openSettings(tester);
          final scrollable = find
              .descendant(
                of: find.byType(SettingsPage),
                matching: find.byType(Scrollable),
              )
              .last;
          for (final title in ['通知', '设备与加密']) {
            await tester.scrollUntilVisible(
              find.text(title).hitTestable(),
              180,
              scrollable: scrollable,
            );
            await tester.tap(find.text(title));
            await tester.pumpAndSettle();
            expect(find.byType(EncryptionPage), findsNothing);
            expect(find.byType(SettingsPage), findsOneWidget);
          }
          await tester.pump(const Duration(seconds: 5));
          expect(api.profileCalls, 0);
          expect(api.encryptionCalls, isEmpty);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
