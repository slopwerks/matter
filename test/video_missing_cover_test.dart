import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/pages/chat/video_message_bubble.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/mutable_state.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/neu_test_theme.dart';

class _PendingPath extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final path = Completer<String?>();
  int calls = 0;
  @override
  Future<String?> getTemporaryPath() {
    calls++;
    return path.future;
  }
}

void main() {
  for (final tap in [false, true]) {
    testWidgets(
      'automatic cover failure is silent; tap upgrades pending playback (tap=$tap)',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        final previous = PathProviderPlatform.instance;
        final paths = _PendingPath();
        PathProviderPlatform.instance = paths;
        addTearDown(() => PathProviderPlatform.instance = previous);
        const connection = MethodChannel(
          'dev.fluttercommunity.plus/connectivity',
        );
        const events = MethodChannel(
          'dev.fluttercommunity.plus/connectivity_status',
        );
        for (final channel in [connection, events]) {
          tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            channel,
            (_) async => channel == connection ? ['wifi'] : null,
          );
          addTearDown(
            () => tester.binding.defaultBinaryMessenger
                .setMockMethodCallHandler(channel, null),
          );
        }
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sessionReadyProvider.overrideWith(() => MutableState(false)),
              currentUserProvider.overrideWith(
                () => MutableState(
                  const CurrentUser(
                    id: '@alice:example.org',
                    displayName: 'Alice',
                    homeserver: 'https://example.org',
                  ),
                ),
              ),
            ],
            child: MaterialApp(
              theme: neuTestTheme(),
              home: Scaffold(
                body: VideoMessageBubble(
                  videoUrl: 'https://example.org/video.mp4',
                  filename: 'clip.mp4',
                  fileSize: 1024,
                  isMe: false,
                  heroTag: 'video',
                  metadata: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          paths.calls,
          1,
          reason: 'cover preparation is pending at the cache lookup',
        );
        expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
        expect(find.text('正在缓冲…'), findsNothing);
        if (tap) {
          await tester.tap(find.byIcon(Icons.play_arrow_rounded));
          await tester.pump();
          expect(find.text('正在缓冲…'), findsOneWidget);
          expect(
            paths.calls,
            1,
            reason: 'upgrade the preparation, do not restart it',
          );
        }
        paths.path.completeError(StateError('Cache lookup failed'));
        await tester.pumpAndSettle();
        expect(find.text('无法播放，点击重试'), tap ? findsOneWidget : findsNothing);
        final container = ProviderScope.containerOf(
          tester.element(find.byType(VideoMessageBubble)),
        );
        final calls = paths.calls;
        container.read(sessionReadyProvider.notifier).value = true;
        await tester.pumpAndSettle();
        expect(
          paths.calls,
          greaterThan(calls),
          reason: 'legacy cover preparation resumes with the session',
        );
        expect(find.text('无法播放，点击重试'), findsNothing);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
