import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/settings/font_settings_page.dart';
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:matter/theme/material_theme.dart';
import 'package:matter/theme/neu_colors.dart';
import 'package:matter/theme/neu_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  for (final material in [true, false]) {
    for (final brightness in Brightness.values) {
      testWidgets('media controls fit phone material=$material $brightness', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(390, 844);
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
              home: const FontSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('贴图显示大小'),
          200,
          scrollable: find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('贴图显示大小').hitTestable(), findsOneWidget);
        await tester.scrollUntilVisible(
          find.text('图片显示大小'),
          100,
          scrollable: find
              .descendant(
                of: find.byType(ListView).first,
                matching: find.byType(Scrollable),
              )
              .first,
        );
        await tester.pumpAndSettle();
        expect(find.text('图片显示大小').hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
    testWidgets(
      'media sliders edit and reset independently material=$material',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        tester.view.physicalSize = const Size(900, 2200);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final container = ProviderContainer();
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: material
                  ? buildMaterialTheme(Brightness.light)
                  : buildNeuTheme(NeuColors.light, Brightness.light),
              home: const FontSettingsPage(),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('媒体显示大小'), findsOneWidget);
        expect(find.text('贴图显示大小'), findsOneWidget);
        expect(find.text('图片显示大小'), findsOneWidget);
        final sliders = find.byType(Slider);
        expect(sliders, findsNWidgets(5));
        for (final slider in tester.widgetList<Slider>(sliders).skip(3)) {
          expect(slider.min, 0.5);
          expect(slider.max, 2.0);
          expect(slider.divisions, 15);
          expect(slider.value, 1.0);
          expect(slider.label, '100%');
        }
        if (material) {
          expect(
            tester
                .widget<OutlinedButton>(find.byType(OutlinedButton))
                .onPressed,
            isNull,
          );
        }
        await container
            .read(chatVisualSettingsProvider.notifier)
            .setBubbleGradientEnabled(false);
        await tester.pumpAndSettle();
        if (material) {
          expect(
            tester
                .widget<OutlinedButton>(find.byType(OutlinedButton))
                .onPressed,
            isNull,
            reason: 'Unrelated visual toggles do not affect font defaults',
          );
        }

        await tester.tapAt(
          tester.getRect(sliders.at(3)).centerRight - const Offset(30, 0),
        );
        await tester.pumpAndSettle();
        final sticker = container
            .read(chatVisualSettingsProvider)
            .stickerDisplayScale;
        expect(sticker, greaterThan(1.0));
        expect(
          container.read(chatVisualSettingsProvider).imageDisplayScale,
          1.0,
        );
        expect(
          tester.widget<Slider>(sliders.at(3)).label,
          '${(sticker * 100).round()}%',
        );
        await tester.tapAt(
          tester.getRect(sliders.at(4)).centerLeft + const Offset(30, 0),
        );
        await tester.pumpAndSettle();
        final image = container
            .read(chatVisualSettingsProvider)
            .imageDisplayScale;
        expect(image, lessThan(1.0));
        expect(
          container.read(chatVisualSettingsProvider).stickerDisplayScale,
          sticker,
        );

        await tester.tap(find.byTooltip('重置为 100%').first);
        await tester.pumpAndSettle();
        expect(
          container.read(chatVisualSettingsProvider).stickerDisplayScale,
          1.0,
        );
        expect(
          container.read(chatVisualSettingsProvider).imageDisplayScale,
          image,
        );
        await tester.tap(find.text('恢复默认字体设置'));
        await tester.pumpAndSettle();
        final reset = container.read(chatVisualSettingsProvider);
        expect(reset.stickerDisplayScale, 1.0);
        expect(reset.imageDisplayScale, 1.0);
        expect(reset.bubbleGradientEnabled, isFalse);
        if (material) {
          expect(
            tester
                .widget<OutlinedButton>(find.byType(OutlinedButton))
                .onPressed,
            isNull,
          );
        }
        expect(tester.takeException(), isNull);
      },
    );
  }
}
