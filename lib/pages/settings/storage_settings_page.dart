import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/storage/storage_locations.dart';
import '../../features/storage/storage_models.dart';
import '../../features/storage/storage_providers.dart';
import '../../features/storage/storage_settings.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/max_content_width.dart';
import 'storage_actions.dart';
import 'storage_appearance_sheet.dart';
import 'storage_download_settings.dart';
import 'storage_number_picker.dart';
import 'storage_policy_page.dart';
import 'storage_section.dart';

class StorageSettingsPage extends ConsumerStatefulWidget {
  const StorageSettingsPage({super.key});
  @override
  ConsumerState<StorageSettingsPage> createState() =>
      _StorageSettingsPageState();
}

class _StorageSettingsPageState extends ConsumerState<StorageSettingsPage> {
  bool _saving = false;
  Future<void> _save(StorageSettings settings) async {
    setState(() => _saving = true);
    try {
      await ref.read(storageSettingsProvider.notifier).save(settings);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editLimit(
    StorageSettings settings,
    DownloadProfile profile,
    StorageKind kind,
  ) async {
    final rules = settings.downloads(profile);
    final value = await pickStorageNumber(
      context,
      '${profile.label} · ${kind == StorageKind.image ? '图片原图' : kind.label}',
      (rules.limits[kind] ?? 0) ~/ storageMiB,
      {
        0: '点击下载',
        1: '1 MiB',
        5: '5 MiB',
        10: '10 MiB',
        20: '20 MiB',
        50: '50 MiB',
        100: '100 MiB',
        500: '500 MiB',
      },
      zeroLabel: '关闭自动下载',
    );
    if (value == null || !mounted) return;
    final updated = rules.copyWith(
      limits: {...rules.limits, kind: value * storageMiB},
    );
    await _save(
      profile == DownloadProfile.wifi
          ? settings.copyWith(wifiDownloads: updated)
          : settings.copyWith(mobileDownloads: updated),
    );
  }

  Future<void> _pickImageSaveTarget(StorageSettings settings) async {
    final selected = await showModalBottomSheet<ImageSaveTarget>(
      context: context,
      useSafeArea: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  '图片保存位置',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              RadioGroup<ImageSaveTarget>(
                groupValue: settings.imageSaveTarget,
                onChanged: (value) => Navigator.pop(context, value),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (final target in ImageSaveTarget.values)
                      RadioListTile<ImageSaveTarget>(
                        value: target,
                        title: Text(target.label),
                        subtitle: Text(
                          target == ImageSaveTarget.gallery
                              ? '保存到系统相册（图库），便于在相册中查看'
                              : '保存到文件下载目录，保留原始文件',
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    if (selected != null && selected != settings.imageSaveTarget && mounted) {
      await _save(settings.copyWith(imageSaveTarget: selected));
    }
  }

  Widget _body(StorageSettings settings) => ListView(
    padding: EdgeInsets.fromLTRB(
      16,
      0,
      16,
      24 + (context.isMaterial ? MediaQuery.paddingOf(context).bottom : 0),
    ),
    children: [
      // Keep list indices stable so saving cannot recreate the network controls.
      SizedBox(
        height: 4,
        child: _saving ? const LinearProgressIndicator() : null,
      ),
      StorageSettingsSection(
        title: '自动下载',
        description: '手动点开附件始终可以下载，自动下载按网络规则执行。',
        child: StorageDownloadSettings(
          settings: settings,
          saving: _saving,
          onChanged: _save,
          onEditLimit: (profile, kind) => _editLimit(settings, profile, kind),
        ),
      ),
      StorageSettingsSection(
        title: '保存位置',
        child: StorageSettingsRows(
          children: [
            ListTile(
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('下载目录'),
              subtitle: Text(
                settings.downloadDirectoryLabel ??
                    (supportsPersistentDownloadDirectory ? '系统下载目录' : '由系统选择'),
              ),
              trailing: supportsPersistentDownloadDirectory
                  ? const Icon(Icons.unfold_more)
                  : null,
              onTap: !supportsPersistentDownloadDirectory || _saving
                  ? null
                  : () async {
                      try {
                        final directory = await chooseDownloadDirectory();
                        if (directory != null && mounted) {
                          await _save(
                            settings.copyWith(
                              downloadDirectory: directory.path,
                              downloadDirectoryLabel: directory.label,
                            ),
                          );
                        }
                      } catch (error) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text('选择目录失败：$error')),
                          );
                        }
                      }
                    },
            ),
            if (settings.downloadDirectory != null)
              ListTile(
                leading: const Icon(Icons.restore),
                title: const Text('恢复系统目录'),
                onTap: _saving
                    ? null
                    : () => _save(settings.copyWith(resetDirectory: true)),
              ),
            if (supportsPersistentDownloadDirectory)
              SwitchListTile(
                title: const Text('每次询问保存位置'),
                value: settings.askSaveLocation,
                onChanged: _saving
                    ? null
                    : (value) =>
                          _save(settings.copyWith(askSaveLocation: value)),
              ),
            if (supportsImageGallerySave)
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('图片保存位置'),
                subtitle: Text(settings.imageSaveTarget.label),
                trailing: const Icon(Icons.unfold_more),
                enabled: !_saving,
                onTap: _saving ? null : () => _pickImageSaveTarget(settings),
              ),
          ],
        ),
      ),
      StorageSettingsSection(
        title: '缓存管理',
        description: '设置本机缓存上限与按聊天类型保留的时长。',
        child: StorageSettingsRows(
          children: [
            ListTile(
              leading: const Icon(Icons.storage_outlined),
              title: const Text('空间上限'),
              subtitle: Text(
                settings.maxCacheBytes == 0
                    ? '不限制'
                    : formatStorageBytes(settings.maxCacheBytes),
              ),
              trailing: const Icon(Icons.unfold_more),
              onTap: _saving
                  ? null
                  : () async {
                      final value = await pickStorageNumber(
                        context,
                        '缓存空间上限',
                        settings.maxCacheBytes ~/ storageMiB,
                        storageCachePresets,
                      );
                      if (value != null && mounted) {
                        await _save(
                          settings.copyWith(maxCacheBytes: value * storageMiB),
                        );
                      }
                    },
            ),
            ListTile(
              leading: const Icon(Icons.auto_delete_outlined),
              title: const Text('保留策略'),
              subtitle: const Text('按聊天类型管理'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => const StoragePolicyPage(),
                ),
              ),
            ),
          ],
        ),
      ),
      StorageSettingsSection(
        title: '外观',
        child: StorageSettingsRows(
          children: [
            ListTile(
              leading: const Icon(Icons.palette_outlined),
              title: const Text('图表配色'),
              subtitle: Text(settings.chartPalette.label),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => showStorageAppearance(
                context,
                snapshot: ref.read(storageSnapshotProvider).asData?.value,
              ),
            ),
          ],
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: context.neu.base,
    appBar: buildFloatingAppBar(
      title: const Text('下载与存储设置'),
      actions: [
        IconButton(
          tooltip: '设置说明',
          onPressed: () => showStorageHelp(
            context,
            '下载与存储',
            '自动下载的文件进入应用缓存。\n未知大小需手动下载，未知网络采用更严格的规则。\n保存目录仅影响之后保存的文件。',
          ),
          icon: const Icon(Icons.info_outline),
        ),
      ],
    ),
    body: MaxContentWidth(
      maxWidth: 720,
      child: ref
          .watch(storageSettingsProvider)
          .when(
            data: _body,
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (error, _) => Center(
              child: TextButton(
                onPressed: () => ref.invalidate(storageSettingsProvider),
                child: const Text('加载失败，重试'),
              ),
            ),
          ),
    ),
  );
}
