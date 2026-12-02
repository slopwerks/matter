import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/composer/composer_input.dart';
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

ContentInsertionConfiguration _insertionConfig(WidgetTester tester) {
  final field = tester.widget<TextField>(find.byType(TextField).first);
  final config = field.contentInsertionConfiguration;
  expect(config, isNotNull, reason: 'IME image insertion must be advertised');
  return config!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() => RustLib.initMock(api: _Api()));
  tearDownAll(RustLib.dispose);

  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> asAndroid(Future<void> Function() body) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('advertises the image MIME types keyboards insert', (
    tester,
  ) async {
    await asAndroid(() async {
      await _pumpComposer(tester, GlobalKey<MessageInputState>());
      final config = _insertionConfig(tester);
      expect(config.allowedMimeTypes, contains('image/png'));
      expect(config.allowedMimeTypes, contains('image/gif'));
    });
  });

  testWidgets('an image from the keyboard joins the composer draft', (
    tester,
  ) async {
    await asAndroid(() async {
      final container = await _pumpComposer(
        tester,
        GlobalKey<MessageInputState>(),
      );
      _insertionConfig(tester).onContentInserted(
        KeyboardInsertedContent(
          mimeType: 'image/png',
          uri: 'content://com.keyboard/image/1',
          data: _pixels,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        hasLength(1),
        reason: 'keyboard images should stage like a copied image',
      );
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets(
    'keyboard insertion during an upload reports busy instead of silently dropping',
    (tester) async {
      await asAndroid(() async {
        final container = await _pumpComposer(
          tester,
          GlobalKey<MessageInputState>(),
        );
        final draft = container.read(composerAttachmentDraftProvider(_key));
        draft.setSending(true);
        _insertionConfig(tester).onContentInserted(
          KeyboardInsertedContent(
            mimeType: 'image/png',
            uri: 'content://keyboard/b',
            data: _pixels,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('正在发送，请完成后再插入图片'), findsOneWidget);
        expect(draft.selected, isEmpty);
        draft.setSending(false);
      });
    },
  );

  testWidgets('non-image keyboard content is reported, not silently dropped', (
    tester,
  ) async {
    await asAndroid(() async {
      final container = await _pumpComposer(
        tester,
        GlobalKey<MessageInputState>(),
      );
      _insertionConfig(tester).onContentInserted(
        KeyboardInsertedContent(
          mimeType: 'application/pdf',
          uri: 'content://com.keyboard/doc/1',
          data: Uint8List.fromList([37, 80, 68, 70]),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('暂不支持插入该类型的文件'), findsOneWidget);
      expect(
        container.read(composerAttachmentDraftProvider(_key)).selected,
        isEmpty,
      );
    });
  });
}
