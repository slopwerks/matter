import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/sticker_row_list.dart';

void main() {
  testWidgets(
    'indexed rows match framework geometry at boundaries and after resize',
    (tester) async {
      final extents = List.generate(80, (i) => i % 9 == 0 ? 31.25 : 74.3);
      List<double> offsetsFor(List<double> extents) {
        final offsets = <double>[0];
        for (final extent in extents) {
          offsets.add(offsets.last + extent);
        }
        return offsets;
      }

      Future<List<Object>> sample(
        bool indexed,
        List<double> sizes,
        double offset,
        double width,
      ) async {
        final controller = ScrollController(initialScrollOffset: offset);
        final offsets = offsetsFor(sizes);
        final delegate = SliverChildBuilderDelegate(
          (_, index) => SizedBox(key: ValueKey(index)),
          childCount: sizes.length,
        );
        double? extent(int i, SliverLayoutDimensions _) =>
            i < sizes.length ? sizes[i] : null;
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: Center(
              child: SizedBox(
                width: width,
                height: 300,
                child: CustomScrollView(
                  key: UniqueKey(),
                  controller: controller,
                  slivers: [
                    if (indexed)
                      StickerRowList(
                        delegate: delegate,
                        itemExtentBuilder: extent,
                        offsets: offsets,
                      )
                    else
                      SliverVariedExtentList(
                        delegate: delegate,
                        itemExtentBuilder: extent,
                      ),
                  ],
                ),
              ),
            ),
          ),
        );
        final render = tester.renderObject<RenderSliverVariedExtentList>(
          find.byWidgetPredicate((w) => w is SliverVariedExtentList),
        );
        final geometry = <Object>[controller.position.maxScrollExtent];
        RenderBox? child = render.firstChild;
        while (child != null) {
          final data = child.parentData! as SliverMultiBoxAdaptorParentData;
          geometry.add((data.index, data.layoutOffset, child.size));
          child = render.childAfter(child);
        }
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
        return geometry;
      }

      final starts = offsetsFor(extents);
      for (final width in [400.0, 700.0]) {
        for (final offset in [
          0.0,
          31.25,
          31.249,
          31.251,
          starts[35],
          starts[35] + .1,
          starts.last - 600,
        ]) {
          expect(
            await sample(true, extents, offset, width),
            await sample(false, extents, offset, width),
          );
        }
      }
      // A new measured catalog updates an existing render object in place.
      var sizes = <double>[40, 80, 80, 40, 80, 80, 80];
      final controller = ScrollController();
      Widget host() => Directionality(
        textDirection: TextDirection.ltr,
        child: CustomScrollView(
          controller: controller,
          slivers: [
            StickerRowList(
              offsets: offsetsFor(sizes),
              itemExtentBuilder: (i, _) => i < sizes.length ? sizes[i] : null,
              delegate: SliverChildBuilderDelegate(
                (_, i) => const SizedBox(),
                childCount: sizes.length,
              ),
            ),
          ],
        ),
      );
      await tester.pumpWidget(host());
      final before = tester.renderObject<RenderSliverVariedExtentList>(
        find.byType(StickerRowList),
      );
      sizes = [60, 120, 120];
      await tester.pumpWidget(host());
      final after = tester.renderObject<RenderSliverVariedExtentList>(
        find.byType(StickerRowList),
      );
      expect(after, same(before));
      expect(after.geometry!.scrollExtent, 300);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
      expect(tester.takeException(), isNull);
    },
  );
}
