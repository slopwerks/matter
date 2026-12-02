import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/image_message_collection.dart';
import 'package:matter/pages/chat/timeline/timeline_clustering.dart';
import 'package:matter/pages/chat/timeline/timeline_message_group.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

rust.ChatMessage _message(
  String id, {
  bool image = true,
  bool sticker = false,
  bool isMe = false,
  String? albumRoot,
}) => rust.ChatMessage(
  id: id,
  senderId: '@alice:example.org',
  senderName: 'Alice',
  content: image ? '$id.png' : 'Following text',
  timestamp: '1700000000000',
  isMe: isMe,
  msgType: sticker
      ? rust.MessageType.sticker
      : image
      ? rust.MessageType.image
      : rust.MessageType.text,
  imageUrl: image ? 'mxc://example.org/$id' : null,
  imageWidth: image ? 160 : null,
  imageHeight: image ? 120 : null,
  imageMetadata: albumRoot == null
      ? null
      : rust.ImageMessageMetadata(albumRoot: albumRoot, spoiler: false),
  mentionedUserIds: const [],
  mentionsRoom: false,
  isEdited: false,
  editHistory: const [],
  reactions: const [],
  readers: const [],
  totalMembers: 2,
);

Future<void> _pumpGroup(
  WidgetTester tester,
  List<rust.ChatMessage> messages, {
  required bool material,
  bool dark = false,
  bool startsCluster = true,
}) async {
  final pixels = Uint8List.fromList(
    img.encodePng(img.Image(width: 2, height: 2)),
  );
  final groups = clusterTimelineMessages(messages, layoutId: (m) => m.id);
  expect(groups, hasLength(1));
  final group = groups.single;
  await tester.pumpWidget(
    ProviderScope(
      child: MaterialApp(
        theme: neuTestTheme(material: material, dark: dark),
        home: Scaffold(
          body: SingleChildScrollView(
            child: MessageGroupWidget(
              group: MessageGroup(
                senderId: group.senderId,
                senderName: group.senderName,
                isMe: group.isMe,
                messages: group.messages,
                imageRuns: group.imageRuns,
                startsCluster: startsCluster,
              ),
              roomId: '!room:example.org',
              messageIndex: {for (final m in messages) m.id: m},
              localImagePreviews: {for (final m in messages) m.id: pixels},
              showAvatar: false,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final material in [false, true]) {
    for (final dark in [false, true]) {
      final skin =
          '${material ? 'Material' : 'Neu'} ${dark ? 'dark' : 'light'}';
      for (final count in [1, 3]) {
        testWidgets('$skin: $count images first show sender once before text', (
          tester,
        ) async {
          final images = [for (var i = 0; i < count; i++) _message('image-$i')];
          await _pumpGroup(
            tester,
            [...images, _message('text', image: false)],
            material: material,
            dark: dark,
          );
          expect(find.text('Alice'), findsOneWidget);
          expect(find.text('Following text'), findsOneWidget);
          expect(
            tester.getTopLeft(find.text('Alice')).dy,
            lessThan(tester.getTopLeft(find.text('Following text')).dy),
          );
          if (count > 1) {
            expect(find.byType(ImageMessageCollection), findsOneWidget);
            final toggle = find.byKey(
              const ValueKey('image-stack-toggle:image-0'),
            );
            await tester.tap(toggle);
            await tester.pumpAndSettle();
            expect(find.text('Alice'), findsOneWidget);
            await tester.ensureVisible(toggle);
            await tester.tap(toggle);
            await tester.pumpAndSettle();
            expect(find.text('Alice'), findsOneWidget);
          }
          expect(tester.takeException(), isNull);
        });
      }
      for (final count in [1, 3]) {
        testWidgets(
          '$skin: $count stickers first show sender once before text',
          (tester) async {
            await _pumpGroup(
              tester,
              [
                for (var i = 0; i < count; i++)
                  _message('sticker-$i', sticker: true),
                _message('text', image: false),
              ],
              material: material,
              dark: dark,
            );
            expect(find.text('Alice'), findsOneWidget);
            expect(find.text('Following text'), findsOneWidget);
            expect(
              tester.getTopLeft(find.text('Alice')).dy,
              lessThan(
                tester
                    .getTopLeft(
                      find.byKey(const ValueKey('image-bubble:sticker-0')),
                    )
                    .dy,
              ),
            );
            expect(find.byType(ImageMessageCollection), findsNothing);
            expect(tester.takeException(), isNull);
          },
        );
      }
      testWidgets('$skin: own stickers and cluster continuation omit sender', (
        tester,
      ) async {
        await _pumpGroup(
          tester,
          [_message('own-sticker', sticker: true, isMe: true)],
          material: material,
          dark: dark,
        );
        expect(find.text('Alice'), findsNothing);
        await _pumpGroup(
          tester,
          [_message('sticker-continuation', sticker: true)],
          material: material,
          dark: dark,
          startsCluster: false,
        );
        expect(find.text('Alice'), findsNothing);
        expect(tester.takeException(), isNull);
      });
      testWidgets('$skin: album first shows sender once', (tester) async {
        await _pumpGroup(
          tester,
          [
            _message('root'),
            _message('child', albumRoot: 'root'),
            _message('text', image: false),
          ],
          material: material,
          dark: dark,
        );
        expect(find.byKey(const ValueKey('image-mosaic')), findsOneWidget);
        expect(find.text('Alice'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
      testWidgets('$skin: text first retains one sender header', (
        tester,
      ) async {
        await _pumpGroup(
          tester,
          [_message('text', image: false), _message('image')],
          material: material,
          dark: dark,
        );
        expect(find.text('Alice'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
      testWidgets('$skin: own images and cluster continuation omit sender', (
        tester,
      ) async {
        await _pumpGroup(
          tester,
          [_message('own', isMe: true)],
          material: material,
          dark: dark,
        );
        expect(find.text('Alice'), findsNothing);
        await _pumpGroup(
          tester,
          [_message('continuation')],
          material: material,
          dark: dark,
          startsCluster: false,
        );
        expect(find.text('Alice'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
