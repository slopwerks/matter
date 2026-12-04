import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/theme/material_theme.dart';
import 'package:matter/widgets/material_adaptive_shell.dart';
import 'package:matter/widgets/selected_chat_navigator.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  for (final width in [420.0, 1000.0]) {
    testWidgets(
      'IME updates pane media without rebuilding navigation ($width)',
      (tester) async {
        tester.view.physicalSize = Size(width, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        var inset = 0.0;
        late StateSetter update;
        final observed = <MediaQueryData>[];
        final detail = Builder(
          builder: (context) {
            observed.add(MediaQuery.of(context));
            return const SizedBox.expand();
          },
        );
        final layout = MaterialConversationLayout(
          window: MaterialWindowClass.fromWidth(width),
          list: const SizedBox.expand(),
          detail: detail,
          roomId: '!room:example.org',
          navigator: GlobalKey<NavigatorState>(),
          routesOpen: false,
          active: true,
          onRoutesChanged: (_) {},
          onCloseSupporting: () {},
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildMaterialTheme(Brightness.light)
                .copyWith(platform: TargetPlatform.android),
            home: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(viewInsets: EdgeInsets.only(bottom: inset)),
                  child: layout,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final detailSize = observed.last.size;
        var navigationBuilds = 0;
        final old = debugOnRebuildDirtyWidget;
        debugOnRebuildDirtyWidget = (element, builtOnce) {
          old?.call(element, builtOnce);
          if (element.widget is SelectedChatNavigator) navigationBuilds++;
        };
        addTearDown(() => debugOnRebuildDirtyWidget = old);
        for (final height in [50.0, 150.0, 300.0, 150.0, 50.0, 0.0]) {
          update(() => inset = height);
          await tester.pump(const Duration(microseconds: 8333));
          expect(observed.last.viewInsets.bottom, height);
          expect(observed.last.size, detailSize);
        }
        expect(
          navigationBuilds,
          0,
          reason: 'IME-only changes must not rebuild the route/layout subtree',
        );
        debugOnRebuildDirtyWidget = old;
        tester.view.physicalSize = Size(width + 100, 900);
        await tester.pumpAndSettle();
        expect(observed.last.size.width, greaterThan(detailSize.width));
        expect(observed.last.size.height, greaterThan(detailSize.height));
      },
    );
  }
}
