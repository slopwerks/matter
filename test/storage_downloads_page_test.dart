import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matter/features/downloads/download_manager.dart';
import 'package:matter/features/storage/storage_models.dart';
import 'package:matter/features/storage/storage_providers.dart';
import 'package:matter/features/storage/storage_settings.dart';
import 'package:matter/pages/settings/storage_downloads_page.dart';
import 'package:matter/pages/settings/storage_downloads_section.dart';
import 'package:matter/pages/settings/storage_page.dart';

import 'helpers/neu_test_theme.dart';

class _MockDownloadManager extends FileDownloadManager {
  _MockDownloadManager(
    this._initial, {
    this.onCancel,
    this.onRetry,
    this.onOpen,
  });

  final Map<String, FileDownloadTask> _initial;
  final void Function(String key)? onCancel;
  final void Function(String key)? onRetry;
  final void Function(String key)? onOpen;

  @override
  Map<String, FileDownloadTask> build() => _initial;

  @override
  void cancel(String taskKey) => onCancel?.call(taskKey);

  @override
  Future<void> retryTask(String taskKey) async => onRetry?.call(taskKey);

  @override
  Future<bool> openTask(String taskKey) async {
    onOpen?.call(taskKey);
    return true;
  }
}

void main() {
  final base = DateTime(2026, 1, 1, 12, 0, 0);

  testWidgets(
    'StorageDownloadsSection renders empty state and opens full page',
    (tester) async {
      var opened = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            fileDownloadManagerProvider.overrideWith(
              () => _MockDownloadManager(const {}),
            ),
          ],
          child: MaterialApp(
            theme: neuTestTheme(dark: false, material: true),
            home: Scaffold(
              body: StorageDownloadsSection(onOpenAll: () => opened = true),
            ),
          ),
        ),
      );
      expect(find.text('下载管理'), findsOneWidget);
      expect(find.text('暂无进行中或最近下载'), findsOneWidget);

      await tester.tap(find.text('全部'));
      expect(opened, isTrue);
    },
  );

  testWidgets('StorageDownloadsPage filters, cancels, retries, and clears', (
    tester,
  ) async {
    String? cancelledKey;
    String? retriedKey;
    final tasks = {
      'active': FileDownloadTask(
        taskKey: 'active',
        filename: 'sdk-archive.tar.gz',
        phase: FileDownloadPhase.downloading,
        receivedBytes: 5 * 1024 * 1024,
        totalBytes: 10 * 1024 * 1024,
        bytesPerSecond: 1024 * 1024,
        hasTransfer: true,
        updatedAt: base,
      ),
      'failed': FileDownloadTask(
        taskKey: 'failed',
        filename: 'report.pdf',
        phase: FileDownloadPhase.failed,
        hasTransfer: true,
        accountId: '@alice:example.org',
        homeserver: 'https://example.org',
        mediaSourceJson: '{"url":"mxc://example.org/f1"}',
        errorMessage: 'timeout',
        updatedAt: base.add(const Duration(minutes: 1)),
      ),
      'done': FileDownloadTask(
        taskKey: 'done',
        filename: 'notes.md',
        phase: FileDownloadPhase.completed,
        receivedBytes: 2048,
        totalBytes: 2048,
        isCached: true,
        hasTransfer: true,
        accountId: '@alice:example.org',
        homeserver: 'https://example.org',
        mediaSourceJson: '{"url":"mxc://example.org/f2"}',
        updatedAt: base.add(const Duration(minutes: 2)),
      ),
    };

    for (final material in [true, false]) {
      cancelledKey = null;
      retriedKey = null;
      String? openedKey;
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey('scope-$material'),
          overrides: [
            fileDownloadManagerProvider.overrideWith(
              () => _MockDownloadManager(
                tasks,
                onCancel: (key) => cancelledKey = key,
                onRetry: (key) => retriedKey = key,
                onOpen: (key) => openedKey = key,
              ),
            ),
          ],
          child: MaterialApp(
            theme: neuTestTheme(dark: false, material: material),
            home: const StorageDownloadsPage(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('sdk-archive.tar.gz'), findsOneWidget);
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('notes.md'), findsOneWidget);

      await tester.tap(find.byTooltip('取消下载'));
      expect(cancelledKey, 'active');

      await tester.tap(find.byTooltip('重试下载'));
      expect(retriedKey, 'failed');

      await tester.tap(find.byTooltip('打开'));
      expect(openedKey, 'done');

      await tester.tap(find.widgetWithText(ChoiceChip, '进行中'));
      await tester.pump();
      expect(find.text('sdk-archive.tar.gz'), findsOneWidget);
      expect(find.text('report.pdf'), findsNothing);

      await tester.tap(find.widgetWithText(ChoiceChip, '已结束'));
      await tester.pump();
      expect(find.text('sdk-archive.tar.gz'), findsNothing);
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('notes.md'), findsOneWidget);

      await tester.tap(find.byTooltip('清空已完成'));
      await tester.pump();
      expect(find.text('暂无已结束的下载记录'), findsOneWidget);

      await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
      await tester.pump();
      expect(find.text('sdk-archive.tar.gz'), findsOneWidget);
    }
  });

  testWidgets(
    'StoragePage integrates StorageDownloadsSection and navigates to StorageDownloadsPage',
    (tester) async {
      final tasks = {
        'active': FileDownloadTask(
          taskKey: 'active',
          filename: 'bundle.zip',
          phase: FileDownloadPhase.downloading,
          receivedBytes: 256 * 1024,
          totalBytes: 1024 * 1024,
          bytesPerSecond: 128 * 1024,
          hasTransfer: true,
          updatedAt: base,
        ),
      };
      final snapshot = StorageSnapshot(
        files: const [],
        rooms: const {},
        measuredAt: base,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            fileDownloadManagerProvider.overrideWith(
              () => _MockDownloadManager(tasks),
            ),
            storageSnapshotProvider.overrideWith((ref) async => snapshot),
            storageSettingsProvider.overrideWith(() => _MockStorageSettings()),
          ],
          child: MaterialApp(
            theme: neuTestTheme(dark: false, material: true),
            home: const StoragePage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.scrollUntilVisible(
        find.text('下载管理 · 1 项进行中'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('bundle.zip'), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(StorageDownloadsSection),
          matching: find.widgetWithText(TextButton, '全部'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(StorageDownloadsPage), findsOneWidget);
      expect(find.text('bundle.zip'), findsOneWidget);
    },
  );
}

class _MockStorageSettings extends StorageSettingsNotifier {
  @override
  Future<StorageSettings> build() async => const StorageSettings();
}
