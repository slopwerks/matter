import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/attachment_picker_controls.dart';
import 'package:matter/pages/chat/composer/composer_input.dart';
import 'package:matter/pages/chat/latest_message_control.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/composer_attachment_provider.dart';
import 'package:matter/src/rust/frb_generated.dart';
import 'package:matter/theme/material_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

const _key = (roomId: '!room:example.org', userId: '@me:example.org');
const _clipboard = MethodChannel('moe.aks.matter/clipboard');
final _pixels = Uint8List.fromList(
  img.encodePng(img.Image(width: 2, height: 2)),
);

class _Api implements RustLibApi {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('Unexpected Rust call: ${invocation.memberName}');
}

Future<ProviderContainer> _pumpComposer(
  WidgetTester tester,
  GlobalKey<MessageInputState> key,
) async {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  container.read(activeUserIdProvider.notifier).value = _key.userId;
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildMaterialTheme(Brightness.light)
            .copyWith(platform: TargetPlatform.android),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MessageInput(
              key: key,
              roomId: _key.roomId,
              totalMembers: 2,
              panelMode: InputPanelMode.attachment,
              pickerHeight: 250,
              pickerFullHeight: 250,
              pickerBaseHeight: 250,
              pickerMaxHeight: 350,
              animatePickerHeight: false,
              onPanelModeChanged: (_) {},
              onPickerHeightChanged: (_) {},
              resolveSendPresentation: () => MessageSendPresentation.quiet,
              onMessageQueued: (_, _) {},
              onMessageSent: (_, _) {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return container;
}

Future<void> _settleClipboard(WidgetTester tester) async {
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 10)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUpAll(() => RustLib.initMock(api: _Api()));
  tearDownAll(RustLib.dispose);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  tearDown(() => messenger.setMockMethodCallHandler(_clipboard, null));

  Future<void> asAndroid(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  void clipboardReturns(List<Map<String, Object?>> items) {
    messenger.setMockMethodCallHandler(_clipboard, (call) async {
      expect(call.method, 'readFiles');
      return items;
    });
  }

  testWidgets('dock hides the paste action when the host cannot paste', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMaterialTheme(Brightness.light),
        home: Scaffold(
          body: AttachmentTabBar(
            tab: AttachmentTab.media,
            isFileBusy: false,
            onTabChanged: (_) {},
          ),
        ),
      ),
    );
    expect(find.text('粘贴'), findsNothing);
    expect(find.text('地址'), findsOneWidget);
  });

  for (final material in [false, true]) {
    testWidgets('paste dock invokes its own callback (material=$material)', (
      tester,
    ) async {
      var pastes = 0;
      final tabs = <AttachmentTab>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: neuTestTheme(material: material),
          home: Scaffold(
            body: AttachmentTabBar(
              tab: AttachmentTab.media,
              isFileBusy: false,
              onPaste: () => pastes++,
              onTabChanged: tabs.add,
            ),
          ),
        ),
      );
      await tester.tap(find.text('粘贴'));
      expect(pastes, 1);
      expect(tabs, isEmpty);
      await tester.tap(find.text('图片'));
      expect(tabs, [AttachmentTab.media]);
    });
  }

  testWidgets('panel paste stages the clipboard image and keeps the panel', (
    tester,
  ) async {
    await asAndroid(() async {
      clipboardReturns([
        {'name': 'clip.png', 'mime': 'image/png', 'bytes': _pixels},
      ]);
      final key = GlobalKey<MessageInputState>();
      final container = await _pumpComposer(tester, key);

      expect(find.text('粘贴'), findsOneWidget);
      await tester.tap(find.text('粘贴'));
      await _settleClipboard(tester);

      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(1),
        reason: 'pasted image should join the composer draft',
      );
      expect(
        find.byKey(const ValueKey('attachment-panel-drag-handle')),
        findsOneWidget,
        reason: 'panel stays open',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('a selected image keeps paste reachable from the caption bar', (
    tester,
  ) async {
    await asAndroid(() async {
      clipboardReturns([
        {'name': 'clip.png', 'mime': 'image/png', 'bytes': _pixels},
      ]);
      final container = await _pumpComposer(
        tester,
        GlobalKey<MessageInputState>(),
      );
      await tester.tap(find.text('粘贴'));
      await _settleClipboard(tester);
      expect(
        find.text('粘贴'),
        findsNothing,
        reason: 'caption bar replaces tabs',
      );
      final again = find.byKey(const ValueKey('attachment-caption-paste'));
      expect(again, findsOneWidget);
      await tester.tap(again);
      await _settleClipboard(tester);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(2),
        reason: 'pasting again adds a second image instead of replacing it',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('pasting from the poll tab returns to the media tab', (
    tester,
  ) async {
    await asAndroid(() async {
      clipboardReturns([
        {'name': 'clip.png', 'mime': 'image/png', 'bytes': _pixels},
      ]);
      final container = await _pumpComposer(
        tester,
        GlobalKey<MessageInputState>(),
      );
      await tester.tap(find.text('投票'));
      await tester.pumpAndSettle();
      expect(
        find.text('粘贴'),
        findsOneWidget,
        reason: 'dock stays on tab pages',
      );
      await tester.tap(find.text('粘贴'));
      await _settleClipboard(tester);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(1),
      );
      expect(
        find.byKey(const ValueKey('attachment-caption-paste')),
        findsOneWidget,
        reason: 'pasted image must be visible with its action bar',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets(
    'panel paste reports an empty clipboard instead of doing nothing',
    (tester) async {
      await asAndroid(() async {
        clipboardReturns(const []);
        final key = GlobalKey<MessageInputState>();
        final container = await _pumpComposer(tester, key);

        await tester.tap(find.text('粘贴'));
        await _settleClipboard(tester);

        expect(find.text('剪贴板中没有可粘贴的图片'), findsOneWidget);
        expect(
          container.read(composerAttachmentDraftProvider(_key)).selected,
          isEmpty,
        );
      });
    },
  );

  testWidgets('panel paste reports unsupported clipboard files', (
    tester,
  ) async {
    await asAndroid(() async {
      clipboardReturns([
        {
          'name': 'report.pdf',
          'mime': 'application/pdf',
          'bytes': Uint8List.fromList([37, 80, 68, 70]),
        },
      ]);
      final key = GlobalKey<MessageInputState>();
      final container = await _pumpComposer(tester, key);

      await tester.tap(find.text('粘贴'));
      await _settleClipboard(tester);

      expect(find.text('暂不支持粘贴该类型的图片'), findsOneWidget);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        isEmpty,
      );
    });
  });

  testWidgets('panel paste surfaces clipboard read failures', (tester) async {
    await asAndroid(() async {
      messenger.setMockMethodCallHandler(_clipboard, (call) async {
        throw PlatformException(code: 'clipboard_read_failed', message: '拒绝访问');
      });
      final key = GlobalKey<MessageInputState>();
      await _pumpComposer(tester, key);

      await tester.tap(find.text('粘贴'));
      await _settleClipboard(tester);

      expect(find.textContaining('粘贴失败'), findsOneWidget);
    });
  });
}
