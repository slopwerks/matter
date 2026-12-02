import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/downloads/download_manager.dart';
import '../../theme/material_theme.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/grouped_rows.dart';
import '../chat/chat_list_item.dart' show ChatListDivider;
import '../chat/file_download_saver.dart';
import 'storage_section.dart';

IconData _downloadTaskIcon(String filename, String? mimeType) {
  final dot = filename.lastIndexOf('.');
  final ext = dot > 0 && dot < filename.length - 1
      ? filename.substring(dot + 1).toLowerCase()
      : '';
  if (ext == 'pdf' || mimeType == 'application/pdf') {
    return Icons.picture_as_pdf_rounded;
  }
  if (const {'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz'}.contains(ext)) {
    return Icons.folder_zip_rounded;
  }
  if (const {'xls', 'xlsx', 'csv', 'ods'}.contains(ext)) {
    return Icons.table_chart_rounded;
  }
  if (const {'ppt', 'pptx', 'key', 'odp'}.contains(ext)) {
    return Icons.slideshow_rounded;
  }
  if (const {'doc', 'docx', 'odt', 'rtf'}.contains(ext)) {
    return Icons.description_rounded;
  }
  if (mimeType?.startsWith('audio/') == true ||
      const {'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav', 'flac'}.contains(ext)) {
    return Icons.audio_file_rounded;
  }
  if (mimeType?.startsWith('image/') == true) {
    return Icons.image_outlined;
  }
  if (mimeType?.startsWith('video/') == true) {
    return Icons.smart_display_outlined;
  }
  return Icons.insert_drive_file_rounded;
}

class StorageDownloadsSection extends ConsumerWidget {
  const StorageDownloadsSection({super.key, required this.onOpenAll});

  final VoidCallback onOpenAll;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tasks = ref.watch(fileDownloadManagerProvider);
    final managed = sortedManagedDownloadTasks(tasks);
    final activeCount = managed.where((task) => task.isActive).length;
    final title = activeCount > 0 ? '下载管理 · $activeCount 项进行中' : '下载管理';
    final tiles = managed.isEmpty
        ? [
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('下载任务与记录'),
              subtitle: const Text('暂无进行中或最近下载'),
              trailing: const Icon(Icons.chevron_right),
              onTap: onOpenAll,
            ),
          ]
        : [
            for (final task in managed.take(3))
              StorageDownloadTaskTile(task: task, compact: true),
          ];

    return StorageSection(
      title: title,
      action: TextButton(onPressed: onOpenAll, child: const Text('全部')),
      child: context.isMaterial
          ? Material(
              type: MaterialType.transparency,
              child: Column(
                children: [
                  for (var index = 0; index < tiles.length; index++) ...[
                    if (index > 0) const ChatListDivider(),
                    tiles[index],
                  ],
                ],
              ),
            )
          : GroupedRows(children: tiles),
    );
  }
}

class StorageDownloadTaskTile extends ConsumerWidget {
  const StorageDownloadTaskTile({
    super.key,
    required this.task,
    this.compact = false,
  });

  final FileDownloadTask task;
  final bool compact;

  String _statusSummary() {
    switch (task.phase) {
      case FileDownloadPhase.downloading:
        final received = task.receivedBytes;
        final total = task.totalBytes;
        final parts = <String>[
          if (total != null && total > 0)
            '${formatTransferBytes(received)} / ${formatTransferBytes(total)} · ${((received / total) * 100).clamp(0, 100).round()}%'
          else
            '已下载 ${formatTransferBytes(received)}',
          if (task.bytesPerSecond != null)
            formatTransferSpeed(task.bytesPerSecond!)
          else
            '正在连接…',
          ?formatTransferEta(task.etaSeconds),
        ];
        return parts.join(' · ');
      case FileDownloadPhase.decrypting:
        return '正在校验并解密…';
      case FileDownloadPhase.completed:
        final size = task.totalBytes ?? task.receivedBytes;
        return size > 0 ? '已完成 · ${formatTransferBytes(size)}' : '已完成';
      case FileDownloadPhase.failed:
        final error = task.errorMessage?.trim();
        return error == null || error.isEmpty ? '下载失败' : '下载失败：$error';
      case FileDownloadPhase.cancelled:
        return '已取消';
      case FileDownloadPhase.idle:
        return task.isCached ? '已缓存' : '等待中';
    }
  }

  Future<void> _runAction(
    BuildContext context,
    Future<void> Function() action, {
    String? failurePrefix,
  }) async {
    try {
      await action();
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${failurePrefix ?? '操作失败'}：$error'),
            duration: const Duration(seconds: 2),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final manager = ref.read(fileDownloadManagerProvider.notifier);
    final active = task.isActive;
    final decrypting = task.phase == FileDownloadPhase.decrypting;
    final failed = task.phase == FileDownloadPhase.failed;

    return ListTile(
      leading: CircleAvatar(
        radius: context.isMaterial ? materialListAvatarSize / 2 : null,
        child: Icon(
          active
              ? Icons.downloading_rounded
              : _downloadTaskIcon(task.filename, task.mimeType),
        ),
      ),
      title: Text(
        task.filename,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.isMaterial ? materialListTitleStyle(theme) : null,
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _statusSummary(),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: failed ? scheme.error : null,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (active) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: decrypting ? null : task.progressFraction,
                minHeight: 4,
              ),
            ),
          ],
        ],
      ),
      trailing: _trailing(context, manager),
      onTap: active
          ? null
          : task.canOpenOrSave
          ? () => _runAction(context, () async {
              final opened = await manager.openTask(task.taskKey);
              if (!opened && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('没有找到可打开此文件的应用，可选择保存到下载目录')),
                );
              }
            }, failurePrefix: '打开失败')
          : task.canRetry
          ? () => _runAction(
              context,
              () => manager.retryTask(task.taskKey),
              failurePrefix: '重试失败',
            )
          : null,
    );
  }

  Widget _trailing(BuildContext context, FileDownloadManager manager) {
    if (task.isActive) {
      return IconButton(
        tooltip: '取消下载',
        onPressed: () => manager.cancel(task.taskKey),
        icon: const Icon(Icons.close_rounded),
      );
    }
    if (task.canOpenOrSave) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '打开',
            onPressed: () => unawaited(
              _runAction(context, () async {
                final opened = await manager.openTask(task.taskKey);
                if (!opened && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('没有找到可打开此文件的应用')),
                  );
                }
              }, failurePrefix: '打开失败'),
            ),
            icon: const Icon(Icons.open_in_new_rounded),
          ),
          if (!compact)
            PopupMenuButton<String>(
              tooltip: '更多操作',
              onSelected: (action) {
                if (action == 'save') {
                  unawaited(
                    _runAction(context, () async {
                      if (await manager.saveTask(task.taskKey) &&
                          context.mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(const SnackBar(content: Text('文件已保存')));
                      }
                    }, failurePrefix: '保存失败'),
                  );
                } else if (action == 'save_as') {
                  unawaited(
                    _runAction(context, () async {
                      if (await manager.saveTask(
                            task.taskKey,
                            chooseLocation: true,
                          ) &&
                          context.mounted) {
                        ScaffoldMessenger.of(
                          context,
                        ).showSnackBar(const SnackBar(content: Text('文件已保存')));
                      }
                    }, failurePrefix: '保存失败'),
                  );
                } else if (action == 'remove') {
                  manager.removeTask(task.taskKey);
                }
              },
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'save', child: Text('保存到下载目录')),
                if (supportsSaveAs)
                  const PopupMenuItem(value: 'save_as', child: Text('另存为')),
                const PopupMenuItem(value: 'remove', child: Text('移除记录')),
              ],
            ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (task.canRetry)
          IconButton(
            tooltip: '重试下载',
            onPressed: () => unawaited(
              _runAction(
                context,
                () => manager.retryTask(task.taskKey),
                failurePrefix: '重试失败',
              ),
            ),
            icon: const Icon(Icons.refresh_rounded),
          ),
        if (!compact)
          IconButton(
            tooltip: '移除记录',
            onPressed: () => manager.removeTask(task.taskKey),
            icon: const Icon(Icons.delete_outline_rounded),
          ),
      ],
    );
  }
}
