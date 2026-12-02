import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../pages/chat/file_download_saver.dart';
import '../../pages/chat/media_preparation.dart';
import '../../providers/auth_provider.dart';
import '../storage/managed_media.dart';
import '../storage/storage_models.dart';
import 'download_notification.dart';
import 'download_transfer.dart';

export 'download_transfer.dart'
    show FileDownloadPhase, DownloadCancelledException;

String fileDownloadTaskKey({
  required String accountId,
  required String homeserver,
  required String mediaKey,
}) => '${storageAccountKey(accountId, homeserver)}|$mediaKey';

class FileDownloadTask {
  final String taskKey;
  final String filename;
  final FileDownloadPhase phase;
  final int receivedBytes;
  final int? totalBytes;
  final double? bytesPerSecond;
  final bool isCached;
  final bool hasTransfer;
  final String? errorMessage;
  final String? accountId;
  final String? homeserver;
  final String? roomId;
  final StorageKind kind;
  final String? mediaSourceJson;
  final String? imageUrl;
  final String? mimeType;
  final DateTime? updatedAt;

  const FileDownloadTask({
    required this.taskKey,
    required this.filename,
    this.phase = FileDownloadPhase.idle,
    this.receivedBytes = 0,
    this.totalBytes,
    this.bytesPerSecond,
    this.isCached = false,
    this.hasTransfer = false,
    this.errorMessage,
    this.accountId,
    this.homeserver,
    this.roomId,
    this.kind = StorageKind.document,
    this.mediaSourceJson,
    this.imageUrl,
    this.mimeType,
    this.updatedAt,
  });

  bool get isActive =>
      phase == FileDownloadPhase.downloading ||
      phase == FileDownloadPhase.decrypting;

  bool get canRetry =>
      !isActive &&
      hasTransfer &&
      accountId != null &&
      homeserver != null &&
      (mediaSourceJson != null || imageUrl != null);

  bool get canOpenOrSave =>
      (phase == FileDownloadPhase.completed || isCached) &&
      accountId != null &&
      homeserver != null &&
      (mediaSourceJson != null || imageUrl != null);

  double? get progressFraction {
    final total = totalBytes;
    if (total == null || total <= 0) return null;
    return (receivedBytes / total).clamp(0.0, 1.0);
  }

  int? get etaSeconds {
    final total = totalBytes;
    final speed = bytesPerSecond;
    if (total == null || speed == null || speed <= 1) return null;
    final remaining = total - receivedBytes;
    if (remaining <= 0) return 0;
    return (remaining / speed).ceil();
  }

  FileDownloadTask copyWith({
    FileDownloadPhase? phase,
    int? receivedBytes,
    int? totalBytes,
    bool clearTotalBytes = false,
    double? bytesPerSecond,
    bool clearSpeed = false,
    bool? isCached,
    bool? hasTransfer,
    String? errorMessage,
    bool clearError = false,
    String? accountId,
    String? homeserver,
    String? roomId,
    StorageKind? kind,
    String? mediaSourceJson,
    String? imageUrl,
    String? mimeType,
    DateTime? updatedAt,
  }) => FileDownloadTask(
    taskKey: taskKey,
    filename: filename,
    phase: phase ?? this.phase,
    receivedBytes: receivedBytes ?? this.receivedBytes,
    totalBytes: clearTotalBytes ? null : totalBytes ?? this.totalBytes,
    bytesPerSecond: clearSpeed ? null : bytesPerSecond ?? this.bytesPerSecond,
    isCached: isCached ?? this.isCached,
    hasTransfer: hasTransfer ?? this.hasTransfer,
    errorMessage: clearError ? null : errorMessage ?? this.errorMessage,
    accountId: accountId ?? this.accountId,
    homeserver: homeserver ?? this.homeserver,
    roomId: roomId ?? this.roomId,
    kind: kind ?? this.kind,
    mediaSourceJson: mediaSourceJson ?? this.mediaSourceJson,
    imageUrl: imageUrl ?? this.imageUrl,
    mimeType: mimeType ?? this.mimeType,
    updatedAt: updatedAt ?? this.updatedAt,
  );
}

List<FileDownloadTask> sortedManagedDownloadTasks(
  Map<String, FileDownloadTask> tasks,
) {
  final list = tasks.values.where((task) => task.hasTransfer).toList();
  list.sort((a, b) {
    if (a.isActive != b.isActive) return a.isActive ? -1 : 1;
    final aTime = a.updatedAt?.millisecondsSinceEpoch ?? 0;
    final bTime = b.updatedAt?.millisecondsSinceEpoch ?? 0;
    return bTime.compareTo(aTime);
  });
  return list;
}

class TransferSpeedTracker {
  TransferSpeedTracker({
    this.window = const Duration(seconds: 2),
    this.minSampleDuration = const Duration(milliseconds: 200),
  });

  final Duration window;
  final Duration minSampleDuration;
  final _samples = <({DateTime time, int bytes})>[];

  double? record(int totalReceivedBytes, {DateTime? now}) {
    final timestamp = now ?? DateTime.now();
    if (_samples.isNotEmpty && totalReceivedBytes < _samples.last.bytes) {
      _samples.clear();
    }
    _samples.add((time: timestamp, bytes: totalReceivedBytes));
    final cutoff = timestamp.subtract(window);
    while (_samples.length > 2 && _samples[1].time.isBefore(cutoff)) {
      _samples.removeAt(0);
    }
    final first = _samples.first;
    final elapsedMs = timestamp.difference(first.time).inMilliseconds;
    if (elapsedMs < minSampleDuration.inMilliseconds) return null;
    final deltaBytes = totalReceivedBytes - first.bytes;
    if (deltaBytes <= 0) return 0;
    return deltaBytes / (elapsedMs / 1000.0);
  }

  void reset() => _samples.clear();
}

final fileDownloadManagerProvider =
    NotifierProvider<FileDownloadManager, Map<String, FileDownloadTask>>(
      FileDownloadManager.new,
    );

class FileDownloadManager extends Notifier<Map<String, FileDownloadTask>> {
  final _preparations = <String, MediaPreparation>{};
  final _speedTrackers = <String, TransferSpeedTracker>{};

  @override
  Map<String, FileDownloadTask> build() {
    ref.listen(
      currentUserProvider.select((user) => (user?.id, user?.homeserver)),
      (_, _) => cancelAll(),
    );
    return const {};
  }

  Future<bool> checkCached({
    required String accountId,
    required String homeserver,
    required String mediaKey,
    required String filename,
  }) async {
    if (mediaKey.isEmpty) return false;
    final accountKey = storageAccountKey(accountId, homeserver);
    final path = await cachedManagedMediaPath(
      account: accountKey,
      key: mediaKey,
      filename: filename,
    );
    final cached = path != null;
    final taskKey = fileDownloadTaskKey(
      accountId: accountId,
      homeserver: homeserver,
      mediaKey: mediaKey,
    );
    final existing = state[taskKey];
    if (existing == null ||
        (!existing.isActive && existing.isCached != cached)) {
      state = {
        ...state,
        taskKey:
            (existing ?? FileDownloadTask(taskKey: taskKey, filename: filename))
                .copyWith(isCached: cached),
      };
    }
    return cached;
  }

  void cancel(String taskKey) {
    _preparations[taskKey]?.cancel();
  }

  void cancelActive() {
    for (final entry in state.entries) {
      if (entry.value.isActive) {
        _preparations[entry.key]?.cancel();
      }
    }
  }

  void cancelAll() {
    for (final preparation in _preparations.values.toList()) {
      preparation.cancel();
    }
    _preparations.clear();
    _speedTrackers.clear();
    state = const {};
  }

  void removeTask(String taskKey) {
    final existing = state[taskKey];
    if (existing == null || existing.isActive) return;
    if (existing.isCached) {
      state = {
        ...state,
        taskKey: existing.copyWith(
          phase: FileDownloadPhase.idle,
          hasTransfer: false,
          receivedBytes: 0,
          clearSpeed: true,
          clearError: true,
        ),
      };
    } else {
      final next = Map<String, FileDownloadTask>.from(state);
      next.remove(taskKey);
      state = next;
    }
  }

  void clearFinished() {
    final next = <String, FileDownloadTask>{};
    for (final entry in state.entries) {
      final task = entry.value;
      if (task.isActive || !task.hasTransfer) {
        next[entry.key] = task;
      } else if (task.isCached) {
        next[entry.key] = task.copyWith(
          phase: FileDownloadPhase.idle,
          hasTransfer: false,
          receivedBytes: 0,
          clearSpeed: true,
          clearError: true,
        );
      }
    }
    state = next;
  }

  Future<void> retryTask(String taskKey) async {
    final task = state[taskKey];
    if (task == null || !task.canRetry) return;
    await runDownload<void>(
      accountId: task.accountId!,
      homeserver: task.homeserver!,
      roomId: task.roomId,
      filename: task.filename,
      kind: task.kind,
      mediaSourceJson: task.mediaSourceJson,
      imageUrl: task.imageUrl,
      mimeType: task.mimeType,
      expectedFileSize: task.totalBytes,
      showSystemNotification: true,
      onReady: (_) async {},
    );
  }

  Future<bool> openTask(String taskKey) async {
    final task = state[taskKey];
    if (task == null || !task.canOpenOrSave) return false;
    final opened = await runDownload<bool>(
      accountId: task.accountId!,
      homeserver: task.homeserver!,
      roomId: task.roomId,
      filename: task.filename,
      kind: task.kind,
      mediaSourceJson: task.mediaSourceJson,
      imageUrl: task.imageUrl,
      mimeType: task.mimeType,
      expectedFileSize: task.totalBytes,
      showSystemNotification: false,
      onReady: (result) =>
          openFile(result, filename: task.filename, mimeType: task.mimeType),
    );
    return opened == true;
  }

  Future<bool> saveTask(String taskKey, {bool chooseLocation = false}) async {
    final task = state[taskKey];
    if (task == null || !task.canOpenOrSave) return false;
    final saved = await runDownload<bool>(
      accountId: task.accountId!,
      homeserver: task.homeserver!,
      roomId: task.roomId,
      filename: task.filename,
      kind: task.kind,
      mediaSourceJson: task.mediaSourceJson,
      imageUrl: task.imageUrl,
      mimeType: task.mimeType,
      expectedFileSize: task.totalBytes,
      showSystemNotification: true,
      onReady: (result) => saveToDownloads(
        result,
        filename: task.filename,
        chooseLocation: chooseLocation,
      ),
    );
    return saved == true;
  }

  Future<T?> runDownload<T>({
    required String accountId,
    required String homeserver,
    required String? roomId,
    required String filename,
    required StorageKind kind,
    required String? mediaSourceJson,
    required String? imageUrl,
    String? mimeType,
    int? expectedFileSize,
    bool showSystemNotification = false,
    required Future<T> Function(DownloadedFileResult result) onReady,
  }) async {
    final mediaKey = mediaSourceJson ?? imageUrl ?? '';
    if (mediaKey.isEmpty) throw StateError('文件不可用');
    final taskKey = fileDownloadTaskKey(
      accountId: accountId,
      homeserver: homeserver,
      mediaKey: mediaKey,
    );
    if (_preparations.containsKey(taskKey)) return null;

    final preparation = MediaPreparation();
    final tracker = TransferSpeedTracker();
    _preparations[taskKey] = preparation;
    _speedTrackers[taskKey] = tracker;

    final now = DateTime.now();
    state = {
      ...state,
      taskKey: FileDownloadTask(
        taskKey: taskKey,
        filename: filename,
        phase: FileDownloadPhase.downloading,
        receivedBytes: 0,
        totalBytes: expectedFileSize,
        isCached: state[taskKey]?.isCached ?? false,
        hasTransfer: true,
        accountId: accountId,
        homeserver: homeserver,
        roomId: roomId,
        kind: kind,
        mediaSourceJson: mediaSourceJson,
        imageUrl: imageUrl,
        mimeType: mimeType,
        updatedAt: now,
      ),
    };

    DownloadNotification? notification;
    DownloadedFileResult? result;
    try {
      if (showSystemNotification) {
        notification = await DownloadNotification.start(filename);
      }
      result = await downloadAttachmentWithProgress(
        accountId: accountId,
        homeserver: homeserver,
        roomId: roomId,
        filename: filename,
        kind: kind,
        mediaSourceJson: mediaSourceJson,
        imageUrl: imageUrl,
        preparation: preparation,
        onProgress: (phase, received, total) {
          final resolvedTotal = total ?? expectedFileSize;
          final speed = phase == FileDownloadPhase.downloading
              ? tracker.record(received)
              : null;
          if (phase == FileDownloadPhase.downloading && resolvedTotal != null) {
            notification?.progress(received, resolvedTotal);
          }
          state = {
            ...state,
            taskKey:
                (state[taskKey] ??
                        FileDownloadTask(taskKey: taskKey, filename: filename))
                    .copyWith(
                      phase: phase,
                      receivedBytes: received,
                      totalBytes: resolvedTotal,
                      bytesPerSecond: speed,
                      clearSpeed: phase != FileDownloadPhase.downloading,
                      isCached: phase == FileDownloadPhase.completed
                          ? !kIsWeb
                          : null,
                      hasTransfer: true,
                      clearError: true,
                      updatedAt: DateTime.now(),
                    ),
          };
        },
      );
      final value = await onReady(result);
      await notification?.complete();
      state = {
        ...state,
        taskKey:
            (state[taskKey] ??
                    FileDownloadTask(taskKey: taskKey, filename: filename))
                .copyWith(
                  phase: FileDownloadPhase.completed,
                  isCached: !kIsWeb,
                  hasTransfer: true,
                  clearSpeed: true,
                  clearError: true,
                  updatedAt: DateTime.now(),
                ),
      };
      return value;
    } on DownloadCancelledException {
      await notification?.cancel();
      state = {
        ...state,
        taskKey:
            (state[taskKey] ??
                    FileDownloadTask(taskKey: taskKey, filename: filename))
                .copyWith(
                  phase: FileDownloadPhase.cancelled,
                  hasTransfer: true,
                  clearSpeed: true,
                  clearError: true,
                  updatedAt: DateTime.now(),
                ),
      };
      return null;
    } catch (error) {
      if (preparation.isCancelled) {
        await notification?.cancel();
        state = {
          ...state,
          taskKey:
              (state[taskKey] ??
                      FileDownloadTask(taskKey: taskKey, filename: filename))
                  .copyWith(
                    phase: FileDownloadPhase.cancelled,
                    hasTransfer: true,
                    clearSpeed: true,
                    clearError: true,
                    updatedAt: DateTime.now(),
                  ),
        };
        return null;
      }
      await notification?.fail(error);
      state = {
        ...state,
        taskKey:
            (state[taskKey] ??
                    FileDownloadTask(taskKey: taskKey, filename: filename))
                .copyWith(
                  phase: FileDownloadPhase.failed,
                  hasTransfer: true,
                  clearSpeed: true,
                  errorMessage: error.toString(),
                  updatedAt: DateTime.now(),
                ),
      };
      rethrow;
    } finally {
      await result?.release();
      _preparations.remove(taskKey);
      _speedTrackers.remove(taskKey);
    }
  }

  Future<bool> saveToDownloads(
    DownloadedFileResult result, {
    required String filename,
    bool chooseLocation = false,
  }) async {
    if (result.cachedPath != null) {
      return saveCachedFile(
        path: result.cachedPath!,
        filename: filename,
        chooseLocation: chooseLocation,
      );
    }
    if (result.bytes != null) {
      return saveDownloadedFile(
        filename: filename,
        bytes: result.bytes!,
        chooseLocation: chooseLocation,
      );
    }
    throw StateError('文件不可用');
  }

  Future<bool> openFile(
    DownloadedFileResult result, {
    required String filename,
    String? mimeType,
  }) async {
    if (result.cachedPath != null) {
      return openCachedFile(
        path: result.cachedPath!,
        filename: filename,
        mimeType: mimeType,
      );
    }
    if (result.bytes != null) {
      return openDownloadedFile(
        filename: filename,
        bytes: result.bytes!,
        mimeType: mimeType,
      );
    }
    throw StateError('文件不可用');
  }
}

String formatTransferBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  const kb = 1024;
  const mb = 1024 * kb;
  const gb = 1024 * mb;
  if (bytes < mb) {
    final value = bytes / kb;
    return '${value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1)} KB';
  }
  if (bytes < gb) return '${(bytes / mb).toStringAsFixed(1)} MB';
  return '${(bytes / gb).toStringAsFixed(2)} GB';
}

String formatTransferSpeed(double bytesPerSecond) {
  if (bytesPerSecond < 1024) return '${bytesPerSecond.round()} B/s';
  const kb = 1024.0;
  const mb = 1024.0 * kb;
  if (bytesPerSecond < mb) {
    final value = bytesPerSecond / kb;
    return '${value >= 100 ? value.toStringAsFixed(0) : value.toStringAsFixed(1)} KB/s';
  }
  return '${(bytesPerSecond / mb).toStringAsFixed(1)} MB/s';
}

String? formatTransferEta(int? etaSeconds) {
  if (etaSeconds == null || etaSeconds <= 0) return null;
  if (etaSeconds < 60) return '约 ${etaSeconds}s';
  final minutes = etaSeconds ~/ 60;
  final seconds = etaSeconds % 60;
  if (minutes < 60) {
    return seconds == 0 ? '约 ${minutes}m' : '约 ${minutes}m ${seconds}s';
  }
  final hours = minutes ~/ 60;
  final remMinutes = minutes % 60;
  return '约 ${hours}h ${remMinutes}m';
}
