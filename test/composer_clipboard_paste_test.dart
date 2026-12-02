import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/composer/composer_input.dart';
import 'package:matter/pages/chat/composer/composer_text_field.dart';
import 'package:matter/pages/chat/latest_message_control.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/composer_attachment_provider.dart';
import 'package:matter/src/rust/frb_generated.dart';
import 'package:matter/theme/material_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _key = (roomId: '!room:example.org', userId: '@me:example.org');
final _pixels = Uint8List.fromList(
  img.encodePng(img.Image(width: 2, height: 2)),
);

class _Api implements RustLibApi {
  @override
  Future<void> crateApiMatrixSendTypingNotice({
    required String accountUserId,
    required String roomId,
    required bool typing,
  }) async {}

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
            .copyWith(platform: TargetPlatform.linux),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: MessageInput(
              key: key,
              roomId: _key.roomId,
              totalMembers: 2,
              panelMode: InputPanelMode.keyboard,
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

Future<void> _paste(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  expect(HardwareKeyboard.instance.isControlPressed, isTrue);
  await tester.sendKeyDownEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 10)),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pasteboard = MethodChannel('pasteboard');
  const linuxIme = MethodChannel('moe.aks.matter/linux_ime');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var fileReads = 0;

  setUpAll(() => RustLib.initMock(api: _Api()));
  tearDownAll(RustLib.dispose);

  setUp(() {
    fileReads = 0;
    SharedPreferences.setMockInitialValues({});
    messenger.setMockMethodCallHandler(pasteboard, (call) async {
      if (call.method == 'files') {
        fileReads++;
        return <String>[];
      }
      if (call.method == 'image') return _pixels;
      return null;
    });
    messenger.setMockMethodCallHandler(linuxIme, (call) async => null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(pasteboard, null);
    messenger.setMockMethodCallHandler(linuxIme, null);
  });

  testWidgets('Android menu paste falls back to slash-command text', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    const native = MethodChannel('moe.aks.matter/clipboard');
    try {
      messenger.setMockMethodCallHandler(native, (_) async => <dynamic>[]);
      messenger.setMockMethodCallHandler(pasteboard, (_) async => null);
      var clipboardText = '';
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.getData') return {'text': clipboardText};
        if (call.method == 'Clipboard.hasStrings') return {'value': true};
        return null;
      });
      await _pumpComposer(tester, GlobalKey<MessageInputState>());
      final field = tester.widget<ComposerTextField>(
        find.byType(ComposerTextField),
      );
      await tester.tap(find.byType(TextField));
      await tester.pump();
      for (final text in ['/me', '/shrug', 'call /api/messages now']) {
        field.controller.clear();
        clipboardText = text;
        expect(field.controller.selection.isValid, isTrue);
        field.onPaste!(
          tester.state<EditableTextState>(find.byType(EditableText)),
        );
        for (
          var frame = 0;
          frame < 20 && field.controller.text != text;
          frame++
        ) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
        expect(field.controller.text, text);
        expect(find.textContaining('粘贴失败'), findsNothing);
      }
    } finally {
      messenger.setMockMethodCallHandler(native, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('inline image paste does not block the next paste', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      final key = GlobalKey<MessageInputState>();
      final container = await _pumpComposer(tester, key);
      await tester.tap(find.byType(TextField));
      await tester.pump();
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText))
            .focusNode
            .hasFocus,
        isTrue,
      );

      await _paste(tester);
      expect(fileReads, 1);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(1),
      );

      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await _paste(tester);
      expect(fileReads, 2);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(2),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
