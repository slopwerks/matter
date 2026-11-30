import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_media.dart';
import 'package:matter/pages/chat/image_message_bubble.dart';
import 'package:matter/pages/chat/image_message_collection.dart';
import 'package:matter/pages/chat/image_stack_layout.dart';
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:matter/theme/material_theme.dart';
import 'package:matter/theme/neu_colors.dart';
import 'package:matter/theme/neu_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _pixels = Uint8List.fromList(
  img.encodePng(img.Image(width: 2, height: 2)),
);

rust.ChatMessage _picture(String id) => rust.ChatMessage(
  id: id,
  senderId: 'alice',
  senderName: 'Alice',
  content: 'photo.png',
  timestamp: '1000',
  isMe: false,
  msgType: rust.MessageType.image,
  imageWidth: 1200,
  imageHeight: 800,
  mentionedUserIds: const [],
  mentionsRoom: false,
  isEdited: false,
  editHistory: const [],
  reactions: const [],
  readers: const [],
  totalMembers: 2,
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  ChatVisualSettings settings = const ChatVisualSettings(),
  bool material = true,
  double width = 800,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: material
            ? buildMaterialTheme(Brightness.light)
            : buildNeuTheme(NeuColors.light, Brightness.light),
        home: ChatVisualSettingsScope(
          settings: settings,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Align(alignment: Alignment.centerLeft, child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Widget _bubble({
  bool sticker = false,
  int width = 1200,
  int height = 800,
  Size? displaySize,
}) => ImageMessageBubble(
  previewBytes: _pixels,
  imageWidth: width,
  imageHeight: height,
  isMe: false,
  isSticker: sticker,
  heroTag: 'scaled-media',
  metadata: const SizedBox.shrink(),
  displaySize: displaySize,
);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  for (final material in [true, false]) {
    testWidgets(
      'default geometry and independent live scaling material=$material',
      (tester) async {
        Future<Size> measure(bool sticker, ChatVisualSettings settings) async {
          await _pump(
            tester,
            _bubble(sticker: sticker),
            settings: settings,
            material: material,
          );
          expect(tester.takeException(), isNull);
          return tester.getSize(find.byType(ChatMediaImage));
        }

        const defaults = ChatVisualSettings();
        final image = await measure(false, defaults);
        final sticker = await measure(true, defaults);
        expect(image.width, closeTo(420, .001));
        expect(image.height, closeTo(280, .001));
        expect(sticker.width, closeTo(160, .001));
        expect(sticker.height, closeTo(160 / 1.5, .001));
        final halfImage = defaults.copyWith(imageDisplayScale: .5);
        expect(await measure(false, halfImage), image * .5);
        expect(await measure(true, halfImage), sticker);
        final doubleSticker = defaults.copyWith(stickerDisplayScale: 2);
        expect(await measure(true, doubleSticker), sticker * 2);
        expect(await measure(false, doubleSticker), image);
        expect(
          await measure(false, defaults.copyWith(imageDisplayScale: 2)),
          Size(800, 800 / 1.5),
        );
      },
    );

    testWidgets(
      'narrow parent preserves image and sticker ratios material=$material',
      (tester) async {
        for (final sticker in [false, true]) {
          for (final ratio in [(1200, 800), (800, 1200)]) {
            await _pump(
              tester,
              _bubble(sticker: sticker, width: ratio.$1, height: ratio.$2),
              settings: const ChatVisualSettings(
                imageDisplayScale: 2,
                stickerDisplayScale: 2,
              ),
              material: material,
              width: 120,
            );
            final size = tester.getSize(find.byType(ChatMediaImage));
            expect(size.width, lessThanOrEqualTo(120));
            expect(
              size.width / size.height,
              closeTo(ratio.$1 / ratio.$2, .001),
            );
            expect(tester.takeException(), isNull);
          }
        }
      },
    );

    testWidgets(
      'short-image floor and explicit collection tile stay intact material=$material',
      (tester) async {
        await _pump(
          tester,
          _bubble(width: 10000, height: 100),
          settings: const ChatVisualSettings(imageDisplayScale: .5),
          material: material,
        );
        expect(
          tester
              .getSize(find.byKey(const ValueKey('msg-image:scaled-media')))
              .height,
          72,
        );
        await _pump(
          tester,
          _bubble(displaySize: const Size(130, 90)),
          settings: const ChatVisualSettings(imageDisplayScale: 2),
          material: material,
        );
        expect(
          tester.getSize(find.byType(ChatMediaImage)),
          const Size(130, 90),
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'collapsed mosaic and stack scale at owner material=$material',
      (tester) async {
        final messages = [_picture('a'), _picture('b'), _picture('c')];
        for (final album in [false, true]) {
          Widget collection() => ImageMessageCollection(
            messages: messages,
            selected: messages.last,
            album: album,
            isMe: false,
            borderRadius: BorderRadius.circular(12),
            shadows: const [],
            anchors: const {},
            tileBuilder: (message, size, radius) =>
                SizedBox(width: size.width, height: size.height),
            captionBuilder: (_) => null,
            metadata: const SizedBox.shrink(),
            collapsedBuilder: (child) => child,
            expandedBuilder: (_) => const SizedBox.shrink(),
          );
          final finder = find.byKey(
            ValueKey(album ? 'image-mosaic' : 'image-stack'),
          );
          await _pump(tester, collection(), material: material);
          final normal = tester.getSize(finder);
          await _pump(
            tester,
            collection(),
            material: material,
            settings: const ChatVisualSettings(imageDisplayScale: .5),
          );
          final half = tester.getSize(finder);
          expect(half.width, closeTo(normal.width * .5, .001));
          expect(half.height, closeTo(normal.height * .5, album ? 3 : .001));
          await _pump(
            tester,
            collection(),
            material: material,
            settings: const ChatVisualSettings(stickerDisplayScale: 2),
          );
          expect(tester.getSize(finder), normal);
          await _pump(
            tester,
            collection(),
            material: material,
            width: 180,
            settings: const ChatVisualSettings(imageDisplayScale: 2),
          );
          expect(tester.getSize(finder).width, lessThanOrEqualTo(180));
          expect(tester.takeException(), isNull);
        }
      },
    );
  }

  test('stack percentage scales peek geometry and respects width', () {
    final normal = imageStackLayout(3, 800);
    for (final scale in [.5, 1.0, 2.0]) {
      final layout = imageStackLayout(3, 800, displayScale: scale);
      expect(layout.size, normal.size * scale);
      expect(
        layout.layers.last.rect,
        Rect.fromLTWH(
          normal.layers.last.rect.left * scale,
          normal.layers.last.rect.top * scale,
          normal.layers.last.rect.width * scale,
          normal.layers.last.rect.height * scale,
        ),
      );
      final narrow = imageStackLayout(3, 120, displayScale: scale);
      expect(narrow.size.width, lessThanOrEqualTo(120));
    }
  });
}
