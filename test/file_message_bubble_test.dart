import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/features/downloads/download_manager.dart';
import 'package:matter/pages/chat/file_message_bubble.dart';
import 'package:matter/providers/auth_provider.dart';
import 'package:matter/providers/chat_visual_settings_provider.dart';
import 'package:matter/providers/mutable_state.dart';

import 'helpers/neu_test_theme.dart';

class _TestDownloadManager extends FileDownloadManager {
  _TestDownloadManager(this._initial, {this.onCancel});

  final Map<String, FileDownloadTask> _initial;
  final void Function(String taskKey)? onCancel;

  @override
  Map<String, FileDownloadTask> build() => _initial;

  @override
  Future<bool> checkCached({
    required String accountId,
    required String homeserver,
    required String mediaKey,
    required String filename,
  }) async =>
      state[fileDownloadTaskKey(
            accountId: accountId,
            homeserver: homeserver,
            mediaKey: mediaKey,
          )]
          ?.isCached ??
      false;

  @override
  void cancel(String taskKey) {
    onCancel?.call(taskKey);
  }
}

void main() {
  const user = CurrentUser(
    id: '@alice:example.org',
    displayName: 'Alice',
    homeserver: 'https://example.org',
  );
  const sourceJson = '{"url":"mxc://example.org/file1"}';
  final taskKey = fileDownloadTaskKey(
    accountId: user.id,
    homeserver: user.homeserver,
    mediaKey: sourceJson,
  );

  Widget wrapBubble({
    required bool isMe,
    required bool material,
    required bool dark,
    Map<String, FileDownloadTask> tasks = const {},
    void Function(String taskKey)? onCancel,
    int? fileSize = 24 * 1024 * 1024,
  }) {
    return ProviderScope(
      key: ObjectKey(tasks),
      overrides: [
        currentUserProvider.overrideWith(() => MutableState(user)),
        fileDownloadManagerProvider.overrideWith(
          () => _TestDownloadManager(tasks, onCancel: onCancel),
        ),
      ],
      child: MaterialApp(
        theme: neuTestTheme(dark: dark, material: material),
        home: ChatVisualSettingsScope(
          settings: const ChatVisualSettings(),
          child: Scaffold(
            body: Center(
              child: FileMessageBubble(
                filename: 'quarterly-report.pdf',
                fileSize: fileSize,
                mimeType: 'application/pdf',
                mediaSourceJson: sourceJson,
                isMe: isMe,
                metadata: const Positioned(
                  right: 7,
                  bottom: 6,
                  child: Text('12:00'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('renders file type, size, and cached state in Material and Neu', (
    tester,
  ) async {
    for (final material in [true, false]) {
      for (final dark in [false, true]) {
        await tester.pumpWidget(
          wrapBubble(
            isMe: true,
            material: material,
            dark: dark,
            tasks: {
              taskKey: FileDownloadTask(
                taskKey: taskKey,
                filename: 'quarterly-report.pdf',
                isCached: true,
              ),
            },
          ),
        );
        await tester.pump();
        expect(find.text('quarterly-report.pdf'), findsOneWidget);
        expect(find.text('24.0 MB · PDF · 已缓存'), findsOneWidget);
        expect(find.byIcon(Icons.picture_as_pdf_rounded), findsOneWidget);
      }
    }
  });

  testWidgets('renders live download progress, speed, ETA, and cancel action', (
    tester,
  ) async {
    String? cancelledKey;
    await tester.pumpWidget(
      wrapBubble(
        isMe: false,
        material: true,
        dark: false,
        onCancel: (key) => cancelledKey = key,
        tasks: {
          taskKey: FileDownloadTask(
            taskKey: taskKey,
            filename: 'quarterly-report.pdf',
            phase: FileDownloadPhase.downloading,
            receivedBytes: 12 * 1024 * 1024,
            totalBytes: 24 * 1024 * 1024,
            bytesPerSecond: 2 * 1024 * 1024,
          ),
        },
      ),
    );
    await tester.pump();

    expect(find.text('12.0 MB / 24.0 MB · 50%'), findsOneWidget);
    expect(find.text('2.0 MB/s'), findsOneWidget);
    expect(find.text('约 6s'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    await tester.tap(find.byTooltip('取消下载'));
    expect(cancelledKey, taskKey);
  });

  testWidgets('renders decrypting and failed states clearly', (tester) async {
    await tester.pumpWidget(
      wrapBubble(
        isMe: true,
        material: true,
        dark: true,
        tasks: {
          taskKey: FileDownloadTask(
            taskKey: taskKey,
            filename: 'quarterly-report.pdf',
            phase: FileDownloadPhase.decrypting,
            receivedBytes: 24 * 1024 * 1024,
            totalBytes: 24 * 1024 * 1024,
          ),
        },
      ),
    );
    await tester.pump();
    expect(find.text('正在校验并解密…'), findsOneWidget);
    expect(find.text('校验文件完整性'), findsOneWidget);

    await tester.pumpWidget(
      wrapBubble(
        isMe: true,
        material: true,
        dark: true,
        tasks: {
          taskKey: FileDownloadTask(
            taskKey: taskKey,
            filename: 'quarterly-report.pdf',
            phase: FileDownloadPhase.failed,
            errorMessage: 'network error',
          ),
        },
      ),
    );
    await tester.pump();
    expect(find.text('下载失败 · 点击重试'), findsOneWidget);
  });
}
