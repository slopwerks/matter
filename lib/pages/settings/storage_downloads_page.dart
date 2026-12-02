import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/downloads/download_manager.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/grouped_rows.dart';
import '../../widgets/max_content_width.dart';
import '../chat/chat_list_item.dart' show ChatListDivider;
import 'storage_downloads_section.dart';

enum _DownloadFilter {
  all('全部'),
  active('进行中'),
  finished('已结束');

  const _DownloadFilter(this.label);
  final String label;
}

class StorageDownloadsPage extends ConsumerStatefulWidget {
  const StorageDownloadsPage({super.key});

  @override
  ConsumerState<StorageDownloadsPage> createState() =>
      _StorageDownloadsPageState();
}

class _StorageDownloadsPageState extends ConsumerState<StorageDownloadsPage> {
  _DownloadFilter _filter = _DownloadFilter.all;

  @override
  Widget build(BuildContext context) {
    final tasks = ref.watch(fileDownloadManagerProvider);
    final managed = sortedManagedDownloadTasks(tasks);
    final hasActive = managed.any((task) => task.isActive);
    final hasFinished = managed.any((task) => !task.isActive);
    final filtered = switch (_filter) {
      _DownloadFilter.all => managed,
      _DownloadFilter.active => managed.where((task) => task.isActive).toList(),
      _DownloadFilter.finished =>
        managed.where((task) => !task.isActive).toList(),
    };
    final manager = ref.read(fileDownloadManagerProvider.notifier);

    return Scaffold(
      backgroundColor: context.neu.base,
      appBar: buildFloatingAppBar(
        title: const Text('下载管理'),
        actions: [
          if (hasActive)
            IconButton(
              tooltip: '全部取消',
              onPressed: manager.cancelActive,
              icon: const Icon(Icons.cancel_outlined),
            ),
          if (hasFinished)
            IconButton(
              tooltip: '清空已完成',
              onPressed: manager.clearFinished,
              icon: const Icon(Icons.cleaning_services_outlined),
            ),
        ],
      ),
      body: MaxContentWidth(
        maxWidth: 720,
        child: managed.isEmpty
            ? Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.download_for_offline_outlined,
                        size: 48,
                        color: context.isMaterial
                            ? Theme.of(context).colorScheme.onSurfaceVariant
                            : context.neu.textTertiary,
                      ),
                      const SizedBox(height: 12),
                      Text(
                        '暂无下载任务',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '在聊天中下载或打开文件后，可在此查看实时进度、速率或重试与导出。',
                        textAlign: TextAlign.center,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              )
            : ListView(
                padding: EdgeInsets.fromLTRB(
                  16,
                  12,
                  16,
                  24 +
                      (context.isMaterial
                          ? MediaQuery.paddingOf(context).bottom
                          : 0),
                ),
                children: [
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final option in _DownloadFilter.values)
                        ChoiceChip(
                          label: Text(option.label),
                          selected: _filter == option,
                          onSelected: (_) => setState(() => _filter = option),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (filtered.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 32),
                      child: Center(
                        child: Text(
                          _filter == _DownloadFilter.active
                              ? '暂无进行中的下载'
                              : '暂无已结束的下载记录',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                      ),
                    )
                  else if (context.isMaterial)
                    Material(
                      type: MaterialType.transparency,
                      child: Column(
                        children: [
                          for (var i = 0; i < filtered.length; i++) ...[
                            if (i > 0) const ChatListDivider(),
                            StorageDownloadTaskTile(task: filtered[i]),
                          ],
                        ],
                      ),
                    )
                  else
                    GroupedRows(
                      children: [
                        for (final task in filtered)
                          StorageDownloadTaskTile(task: task),
                      ],
                    ),
                ],
              ),
      ),
    );
  }
}
