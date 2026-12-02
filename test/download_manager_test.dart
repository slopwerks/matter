import 'package:flutter_test/flutter_test.dart';
import 'package:matter/features/downloads/download_manager.dart';
import 'package:matter/features/storage/storage_settings.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  test('TransferSpeedTracker smooths speed over sliding window', () {
    final tracker = TransferSpeedTracker();
    final t0 = DateTime(2026, 1, 1, 12, 0, 0);

    // Burst within minSampleDuration should not emit noisy speed.
    expect(tracker.record(1024, now: t0), isNull);
    expect(
      tracker.record(
        1024 * 1024,
        now: t0.add(const Duration(milliseconds: 50)),
      ),
      isNull,
    );

    // 1 MB over 1 second -> ~1 MB/s.
    final speed1 = tracker.record(
      1024 * 1024,
      now: t0.add(const Duration(seconds: 1)),
    );
    expect(speed1, isNotNull);
    expect(speed1!, closeTo(1023 * 1024, 2048));

    // Additional 2 MB over next 1 second -> ~1.5 MB/s over 2s window.
    final speed2 = tracker.record(
      3 * 1024 * 1024,
      now: t0.add(const Duration(seconds: 2)),
    );
    expect(speed2, isNotNull);
    expect(speed2!, closeTo(1.5 * 1024 * 1024, 2048));

    // Stalled for 3 seconds -> speed drops to 0.
    final speedStalled = tracker.record(
      3 * 1024 * 1024,
      now: t0.add(const Duration(seconds: 5)),
    );
    expect(speedStalled, 0);
  });

  test('transfer formatters output compact readable strings', () {
    expect(formatTransferBytes(512), '512 B');
    expect(formatTransferBytes(2048), '2.0 KB');
    expect(formatTransferBytes(15 * 1024 * 1024), '15.0 MB');
    expect(formatTransferSpeed(500), '500 B/s');
    expect(formatTransferSpeed(150 * 1024), '150 KB/s');
    expect(formatTransferSpeed(2.5 * 1024 * 1024), '2.5 MB/s');
    expect(formatTransferEta(null), isNull);
    expect(formatTransferEta(0), isNull);
    expect(formatTransferEta(9), '约 9s');
    expect(formatTransferEta(75), '约 1m 15s');
    expect(formatTransferEta(3660), '约 1h 1m');
  });

  test(
    'StorageSettings persists imageSaveTarget with gallery default',
    () async {
      SharedPreferences.setMockInitialValues({});
      final defaults = await loadStorageSettings();
      expect(defaults.imageSaveTarget, ImageSaveTarget.gallery);

      await saveStorageSettings(
        defaults.copyWith(imageSaveTarget: ImageSaveTarget.downloads),
      );
      final updated = await loadStorageSettings();
      expect(updated.imageSaveTarget, ImageSaveTarget.downloads);
    },
  );

  test('sortedManagedDownloadTasks filters probes and prioritizes active', () {
    final base = DateTime(2026, 1, 1, 12, 0, 0);
    final tasks = {
      'probe': const FileDownloadTask(
        taskKey: 'probe',
        filename: 'cached-only.pdf',
        isCached: true,
        hasTransfer: false,
      ),
      'done_old': FileDownloadTask(
        taskKey: 'done_old',
        filename: 'old.zip',
        phase: FileDownloadPhase.completed,
        hasTransfer: true,
        updatedAt: base,
      ),
      'done_new': FileDownloadTask(
        taskKey: 'done_new',
        filename: 'new.zip',
        phase: FileDownloadPhase.completed,
        hasTransfer: true,
        updatedAt: base.add(const Duration(minutes: 5)),
      ),
      'active': FileDownloadTask(
        taskKey: 'active',
        filename: 'downloading.bin',
        phase: FileDownloadPhase.downloading,
        hasTransfer: true,
        updatedAt: base.subtract(const Duration(minutes: 1)),
      ),
    };
    final sorted = sortedManagedDownloadTasks(tasks);
    expect(sorted.map((t) => t.taskKey).toList(), [
      'active',
      'done_new',
      'done_old',
    ]);
  });
}
