import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/widgets/image_loading_indicator.dart';

import 'helpers/neu_test_theme.dart';

void main() {
  for (final material in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets(
        'loading animation repaints without rebuild or layout ($material/$dark)',
        (tester) async {
          await tester.pumpWidget(
            MaterialApp(
              theme: neuTestTheme(material: material, dark: dark),
              home: _WorkProbe(
                child: Wrap(
                  children: List.generate(
                    20,
                    (_) => const SizedBox.square(
                      dimension: 48,
                      child: Center(
                        child: ImageLoadingIndicator(color: Colors.blue),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pump(const Duration(microseconds: 8333));
          final probe = tester.renderObject<_WorkProbeRenderBox>(
            find.byType(_WorkProbe),
          );
          probe.layouts = 0;
          probe.paints = 0;
          var rebuilt = 0;
          final previous = debugOnRebuildDirtyWidget;
          debugOnRebuildDirtyWidget = (_, _) => rebuilt++;
          addTearDown(() => debugOnRebuildDirtyWidget = previous);
          final paints = tester
              .renderObjectList<RenderCustomPaint>(find.byType(CustomPaint))
              .toList();
          for (var frame = 0; frame < 30; frame++) {
            await tester.pump(const Duration(microseconds: 8333));
          }
          expect(
            rebuilt,
            0,
            reason: 'animation should repaint, not rebuild each loading cell',
          );
          expect(
            tester.binding.hasScheduledFrame,
            isTrue,
            reason: 'loading animation must remain active',
          );
          expect(paints, isNotEmpty);
          expect(
            probe.layouts,
            0,
            reason: 'animation must not invalidate layout',
          );
          expect(
            probe.paints,
            greaterThan(0),
            reason: 'arc must still animate',
          );
          // No layout/paint work may survive disposal.
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
          expect(tester.binding.hasScheduledFrame, isFalse);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

class _WorkProbe extends SingleChildRenderObjectWidget {
  const _WorkProbe({required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _WorkProbeRenderBox();
}

class _WorkProbeRenderBox extends RenderProxyBox {
  int layouts = 0;
  int paints = 0;

  @override
  void performLayout() {
    layouts++;
    super.performLayout();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    paints++;
    super.paint(context, offset);
  }
}
