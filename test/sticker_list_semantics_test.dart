import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/sticker_pack_panel.dart';
import 'package:matter/pages/chat/sticker_preview.dart';
import 'package:matter/providers/chat_provider.dart';
import 'package:matter/src/rust/api/matrix.dart' as rust;
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final material in [false, true]) {
    testWidgets('virtual sticker list semantics and row reuse ($material)', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();

      final controller = ScrollController();
      addTearDown(controller.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            stickerPacksProvider('room').overrideWith(
              (_) async => [
                rust.StickerPack(
                  id: 'pack',
                  roomId: 'room',
                  stateKey: 'pack',
                  collected: true,
                  title: 'Pack',
                  source: 'room',
                  stickers: List.generate(
                    500,
                    (i) => rust.Sticker(
                      id: 's$i',
                      shortcode: 's$i',
                      body: 'Sticker $i',
                      imageUrl: '',
                      width: 100,
                      height: 100,
                    ),
                  ),
                ),
              ],
            ),
          ],
          child: MaterialApp(
            theme: neuTestTheme(material: material),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 400,
                  height: 450,
                  child: StickerPackPanel(
                    roomId: 'room',
                    scrollController: controller,
                    onStickerSelected: (_, _) {},
                    onPackNavigation: () async {},
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(RemoteStickerPreview), findsWidgets);
      await tester.pump();
      final previews = find.byType(RemoteStickerPreview, skipOffstage: false);
      expect(previews.evaluate().length, lessThan(70));
      Element cell(String id) => previews.evaluate().firstWhere(
        (e) => (e.widget as RemoteStickerPreview).sticker.id == 'pack:$id',
      );
      final retained = cell('s10');
      controller.jumpTo(30);
      await tester.pump();
      expect(cell('s10'), same(retained));
      final root = tester
          .binding
          .renderViews
          .single
          .owner!
          .semanticsOwner!
          .rootSemanticsNode!;
      final nodes = <SemanticsNode>[];
      void collect(SemanticsNode node) {
        nodes.add(node);
        node.visitChildren((child) {
          collect(child);
          return true;
        });
      }

      collect(root);
      final cells = previews
          .evaluate()
          .where(
            (e) =>
                e.widget is RemoteStickerPreview &&
                (e.widget as RemoteStickerPreview).paintBudget != null,
          )
          .toList();
      final actionable = nodes
          .where(
            (node) =>
                node.getSemanticsData().hasAction(SemanticsAction.longPress),
          )
          .toList();
      expect(
        actionable.length,
        cells.length,
        reason: 'one actionable node per mounted sticker, not duplicate nodes',
      );
      expect(nodes.length, lessThan(100));
      final retainedNodeIds = actionable.map((node) => node.id).toSet();
      controller.jumpTo(40);
      await tester.pump();
      nodes.clear();
      collect(
        tester
            .binding
            .renderViews
            .single
            .owner!
            .semanticsOwner!
            .rootSemanticsNode!,
      );
      final nextNodeIds = nodes
          .where(
            (node) =>
                node.getSemanticsData().hasAction(SemanticsAction.longPress),
          )
          .map((node) => node.id)
          .toSet();
      expect(nextNodeIds.intersection(retainedNodeIds).length, greaterThan(20));
      controller.jumpTo(5000);
      await tester.pump();
      await tester.pump();
      expect(retained.mounted, isFalse);
      expect(previews.evaluate().length, lessThan(70));
      final list = tester.renderObject<RenderSliverVariedExtentList>(
        find.byWidgetPredicate((w) => w is SliverVariedExtentList),
      );
      final extent = list.itemExtentBuilder;
      var queries = 0;
      list.itemExtentBuilder = (index, dimensions) {
        queries++;
        return extent(index, dimensions);
      };
      controller.jumpTo(controller.offset + 10);
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      semantics.dispose();
      expect(
        queries,
        lessThan(200),
        reason:
            'small scroll deep in a pack must not rescan all preceding rows',
      );
    });
  }
}
