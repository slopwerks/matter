import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/chat_timestamp.dart';
import 'package:matter/pages/chat/floating_date_header.dart';

import 'helpers/neu_test_theme.dart';

void main() {
  testWidgets('date follows visible keyed messages and the header inset', (
    tester,
  ) async {
    final scroll = ScrollController();
    final viewport = GlobalKey();
    final recentKey = GlobalKey();
    final olderKey = GlobalKey();
    final now = DateTime.now();
    final recent = DateTime(
      now.year,
      now.month,
      now.day - 1,
    ).millisecondsSinceEpoch.toString();
    final older = DateTime(
      now.year,
      now.month - 1,
      12,
    ).millisecondsSinceEpoch.toString();
    final timestamps = ValueNotifier<Map<GlobalKey, String>>({
      recentKey: recent,
      olderKey: older,
    });
    Widget timeline(double inset) => MaterialApp(
      theme: neuTestTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            height: 200,
            child: Stack(
              key: viewport,
              children: [
                ListView(
                  controller: scroll,
                  reverse: true,
                  padding: EdgeInsets.zero,
                  children: [
                    SizedBox(key: recentKey, height: 100),
                    SizedBox(key: olderKey, height: 100),
                  ],
                ),
                FloatingDateHeader(
                  scrollController: scroll,
                  scrollViewportKey: viewport,
                  messageTimestamps: timestamps,
                  topInset: inset,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(timeline(0));
    await tester.pump();
    expect(find.text(formatChatDate(older)), findsOneWidget);
    await tester.pumpWidget(timeline(110));
    await tester.pump();
    expect(find.text(formatChatDate(recent)), findsOneWidget);
    timestamps.value = {recentKey: older};
    await tester.pump();
    await tester.pump();
    expect(find.text(formatChatDate(older)), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    timestamps.dispose();
    scroll.dispose();
  });
}
