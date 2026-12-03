import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/downloads/download_manager.dart';
import '../../features/downloads/download_transfer.dart';
import '../../features/storage/automatic_attachment_cache.dart';
import '../../features/storage/storage_models.dart';
import '../../providers/auth_provider.dart';
import '../../theme/material_theme.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/sheets.dart';
import 'attachment_media_utils.dart';
import 'audio_attachment_player.dart';
import 'file_download_saver.dart';
import 'markdown_attachment_page.dart';
import 'timeline/timeline_bubble_frame.dart'
    show
        TimelineBubbleFrame,
        enabledNeuBubbleShadows,
        neuBubbleShape,
        timelineBubbleBorderRadius;

/// Converts an untrusted attachment name into a portable suggested filename.
String sanitizeAttachmentFilename(String filename) {
  var name = filename.replaceAll('\\', '/').split('/').last.trim();
  name = name.replaceAll(RegExp(r'[\x00-\x1f<>:"|?*]'), '_');
  name = name.replaceAll(
    RegExp(r'[\u061C\u200E\u200F\u202A-\u202E\u2066-\u2069]'),
    '',
  );
  name = name.replaceAll(RegExp(r'[. ]+$'), '');
  if (name.isEmpty || name == '.' || name == '..') name = 'attachment.bin';

  final stem = name.split('.').first.toUpperCase();
  const reserved = {
    'CON',
    'PRN',
    'AUX',
    'NUL',
    'COM1',
    'COM2',
    'COM3',
    'COM4',
    'COM5',
    'COM6',
    'COM7',
    'COM8',
    'COM9',
    'LPT1',
    'LPT2',
    'LPT3',
    'LPT4',
    'LPT5',
    'LPT6',
    'LPT7',
    'LPT8',
    'LPT9',
  };
  if (reserved.contains(stem)) name = '_$name';

  if (name.length <= 120) return name;
  final dot = name.lastIndexOf('.');
  final extension = dot > 0 && name.length - dot <= 16
      ? name.substring(dot)
      : '';
  return '${name.substring(0, 120 - extension.length)}$extension';
}

enum _FileBadgeCategory {
  pdf,
  archive,
  spreadsheet,
  presentation,
  document,
  code,
  audio,
  package,
  generic,
}

({IconData icon, String? extensionLabel, Color accent}) _describeFileVisual(
  BuildContext context,
  String filename,
  String? mimeType,
) {
  final dot = filename.lastIndexOf('.');
  final rawExt = dot > 0 && dot < filename.length - 1
      ? filename.substring(dot + 1).toUpperCase()
      : null;
  final extLabel = rawExt != null && rawExt.length <= 5 ? rawExt : null;
  final ext = rawExt?.toLowerCase() ?? '';
  final resolvedMime = resolveAttachmentMime(filename, mimeType) ?? '';

  final _FileBadgeCategory category;
  if (ext == 'pdf' || resolvedMime == 'application/pdf') {
    category = _FileBadgeCategory.pdf;
  } else if (const {
    'zip',
    'rar',
    '7z',
    'tar',
    'gz',
    'bz2',
    'xz',
    'zst',
  }.contains(ext)) {
    category = _FileBadgeCategory.archive;
  } else if (const {'xls', 'xlsx', 'csv', 'ods'}.contains(ext)) {
    category = _FileBadgeCategory.spreadsheet;
  } else if (const {'ppt', 'pptx', 'key', 'odp'}.contains(ext)) {
    category = _FileBadgeCategory.presentation;
  } else if (const {'doc', 'docx', 'odt', 'rtf'}.contains(ext)) {
    category = _FileBadgeCategory.document;
  } else if (const {
    'md',
    'markdown',
    'txt',
    'json',
    'yaml',
    'yml',
    'xml',
    'dart',
    'rs',
    'py',
    'js',
    'ts',
    'html',
    'css',
    'log',
    'sh',
  }.contains(ext)) {
    category = _FileBadgeCategory.code;
  } else if (resolvedMime.startsWith('audio/') ||
      const {'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav', 'flac'}.contains(ext)) {
    category = _FileBadgeCategory.audio;
  } else if (const {
    'apk',
    'ipa',
    'dmg',
    'exe',
    'msi',
    'deb',
    'rpm',
    'appimage',
  }.contains(ext)) {
    category = _FileBadgeCategory.package;
  } else {
    category = _FileBadgeCategory.generic;
  }

  final isDark = Theme.of(context).brightness == Brightness.dark;
  final icon = switch (category) {
    _FileBadgeCategory.pdf => Icons.picture_as_pdf_rounded,
    _FileBadgeCategory.archive => Icons.folder_zip_rounded,
    _FileBadgeCategory.spreadsheet => Icons.table_chart_rounded,
    _FileBadgeCategory.presentation => Icons.slideshow_rounded,
    _FileBadgeCategory.document => Icons.description_rounded,
    _FileBadgeCategory.code => Icons.article_rounded,
    _FileBadgeCategory.audio => Icons.audio_file_rounded,
    _FileBadgeCategory.package => Icons.inventory_2_rounded,
    _FileBadgeCategory.generic => Icons.insert_drive_file_rounded,
  };
  final accent = switch (category) {
    _FileBadgeCategory.pdf =>
      isDark ? const Color(0xFFFF8A80) : const Color(0xFFD32F2F),
    _FileBadgeCategory.archive =>
      isDark ? const Color(0xFFFFD180) : const Color(0xFFE65100),
    _FileBadgeCategory.spreadsheet =>
      isDark ? const Color(0xFF81C784) : const Color(0xFF2E7D32),
    _FileBadgeCategory.presentation =>
      isDark ? const Color(0xFFFFAB91) : const Color(0xFFD84315),
    _FileBadgeCategory.document =>
      isDark ? const Color(0xFF90CAF9) : const Color(0xFF1565C0),
    _FileBadgeCategory.code =>
      isDark ? const Color(0xFF9FA8DA) : const Color(0xFF3949AB),
    _FileBadgeCategory.audio => Theme.of(context).colorScheme.primary,
    _FileBadgeCategory.package =>
      isDark ? const Color(0xFF80DEEA) : const Color(0xFF00838F),
    _FileBadgeCategory.generic => Theme.of(context).colorScheme.primary,
  };
  return (icon: icon, extensionLabel: extLabel, accent: accent);
}

/// Displays a generic document / audio attachment as a distinct file card with
/// live download progress, transfer speed, caching, and open/save actions.
class FileMessageBubble extends ConsumerStatefulWidget {
  final String filename;
  final String? caption;
  final int? fileSize;
  final String? mimeType;
  final int? durationMs;
  final String? roomId;
  final String? messageId;

  /// Serialized Matrix MediaSource ([rust.ChatMessage.mediaSourceJson]);
  /// preferred because it also works for encrypted media.
  final String? mediaSourceJson;
  final String? imageUrl;
  final bool isMe;
  final Widget metadata;
  final Widget? reactions;
  final double maxWidth;
  final BorderRadius? borderRadius;
  final bool compact;
  final bool autoCache;

  const FileMessageBubble({
    super.key,
    required this.filename,
    this.caption,
    this.fileSize,
    this.mimeType,
    this.durationMs,
    this.roomId,
    this.messageId,
    this.mediaSourceJson,
    this.imageUrl,
    required this.isMe,
    required this.metadata,
    this.reactions,
    this.maxWidth = 312,
    this.borderRadius,
    this.compact = false,
    this.autoCache = true,
  });

  @override
  ConsumerState<FileMessageBubble> createState() => _FileMessageBubbleState();
}

class _FileMessageBubbleState extends ConsumerState<FileMessageBubble> {
  static const _largeDownloadWarningBytes = 64 * 1024 * 1024;
  static const _maximumMarkdownPreviewBytes = 2 * 1024 * 1024;

  String get _safeFilename => sanitizeAttachmentFilename(widget.filename);
  String get _mediaKey => widget.mediaSourceJson ?? widget.imageUrl ?? '';
  String? get _resolvedMime =>
      resolveAttachmentMime(_safeFilename, widget.mimeType);

  bool get _isAudio => _resolvedMime?.startsWith('audio/') == true;
  bool get _isMarkdown {
    final name = _safeFilename.toLowerCase();
    return name.endsWith('.md') || name.endsWith('.markdown');
  }

  @override
  void initState() {
    super.initState();
    _scheduleCacheProbe();
  }

  @override
  void didUpdateWidget(covariant FileMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.mediaSourceJson != widget.mediaSourceJson ||
        oldWidget.imageUrl != widget.imageUrl ||
        oldWidget.filename != widget.filename) {
      _scheduleCacheProbe();
    }
  }

  void _scheduleCacheProbe() {
    Future.microtask(() {
      if (!mounted) return;
      final account = ref.read(currentUserProvider);
      if (account == null || _mediaKey.isEmpty) return;
      unawaited(
        ref
            .read(fileDownloadManagerProvider.notifier)
            .checkCached(
              accountId: account.id,
              homeserver: account.homeserver,
              mediaKey: _mediaKey,
              filename: _safeFilename,
            ),
      );
    });
  }

  Future<void> _startAction({
    required bool openAfterDownload,
    bool previewMarkdown = false,
    bool saveAs = false,
  }) async {
    final account = ref.read(currentUserProvider);
    if (account == null) {
      _showMessage('请先登录后再下载文件');
      return;
    }
    if (_mediaKey.isEmpty) {
      _showMessage('文件不可用');
      return;
    }
    final taskKey = fileDownloadTaskKey(
      accountId: account.id,
      homeserver: account.homeserver,
      mediaKey: _mediaKey,
    );
    final existingTask = ref.read(fileDownloadManagerProvider)[taskKey];
    if (existingTask?.isActive == true) return;

    final fileSize = widget.fileSize;
    if (previewMarkdown &&
        fileSize != null &&
        fileSize > _maximumMarkdownPreviewBytes) {
      _showMessage('文件超过 2 MB，请点击下载按钮保存后用其他应用打开');
      return;
    }

    final alreadyCached = existingTask?.isCached == true;
    if (!alreadyCached &&
        fileSize != null &&
        fileSize > _largeDownloadWarningBytes &&
        !await _confirmLargeDownload(fileSize)) {
      return;
    }
    if (!mounted) return;

    final manager = ref.read(fileDownloadManagerProvider.notifier);
    try {
      await manager.runDownload<void>(
        accountId: account.id,
        homeserver: account.homeserver,
        roomId: widget.roomId,
        filename: _safeFilename,
        kind: _isAudio ? StorageKind.audio : StorageKind.document,
        mediaSourceJson: widget.mediaSourceJson,
        imageUrl: widget.imageUrl,
        mimeType: _resolvedMime,
        expectedFileSize: fileSize,
        showSystemNotification: !previewMarkdown && !openAfterDownload,
        onReady: (result) async {
          if (previewMarkdown) {
            final bytes = await readDownloadedResultBytes(
              result,
              maxBytes: _maximumMarkdownPreviewBytes,
            );
            if (!mounted) return;
            final page = MarkdownAttachmentPage(
              filename: _safeFilename,
              bytes: bytes,
            );
            await Navigator.of(context, rootNavigator: true).push(
              MaterialPageRoute<void>(
                fullscreenDialog: true,
                builder: (_) => page,
              ),
            );
            return;
          }

          if (openAfterDownload) {
            final opened = await manager.openFile(
              result,
              filename: _safeFilename,
              mimeType: _resolvedMime,
            );
            if (!opened && mounted) {
              _showMessage('没有找到可打开此文件的应用，可点击右侧下载保存');
            }
            return;
          }

          final saved = await manager.saveToDownloads(
            result,
            filename: _safeFilename,
            chooseLocation: saveAs,
          );
          if (saved && mounted) {
            _showMessage('文件已保存');
          }
        },
      );
    } catch (error) {
      if (!mounted) return;
      final label = previewMarkdown
          ? '预览'
          : openAfterDownload
          ? '打开'
          : '下载';
      _showMessage('$label失败: $error');
    }
  }

  Future<bool> _confirmLargeDownload(int fileSize) => showNeuConfirm(
    context,
    title: '下载大文件？',
    message: '文件大小约 ${formatTransferBytes(fileSize)}，下载会消耗较多流量和存储空间。',
    confirmLabel: '继续下载',
  );

  void _showMessage(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
    );
  }

  String _subtitleText({
    required FileDownloadTask? task,
    required String? extensionLabel,
  }) {
    final phase = task?.phase ?? FileDownloadPhase.idle;
    if (phase == FileDownloadPhase.downloading) {
      final received = task!.receivedBytes;
      final total = task.totalBytes ?? widget.fileSize;
      if (total != null && total > 0) {
        final pct = ((received / total) * 100).clamp(0, 100).round();
        return '${formatTransferBytes(received)} / ${formatTransferBytes(total)} · $pct%';
      }
      return '已下载 ${formatTransferBytes(received)}';
    }
    if (phase == FileDownloadPhase.decrypting) {
      return '正在校验并解密…';
    }
    if (phase == FileDownloadPhase.failed) {
      return '下载失败 · 点击重试';
    }

    final parts = <String>[
      if (widget.fileSize != null && widget.fileSize! > 0)
        formatTransferBytes(widget.fileSize!),
      ?extensionLabel,
      if (task?.isCached == true) '已缓存' else if (_isMarkdown) '可预览',
    ];
    return parts.isEmpty ? '点击下载并打开' : parts.join(' · ');
  }

  @override
  Widget build(BuildContext context) {
    final account = ref.watch(currentUserProvider);
    final taskKey = account == null || _mediaKey.isEmpty
        ? null
        : fileDownloadTaskKey(
            accountId: account.id,
            homeserver: account.homeserver,
            mediaKey: _mediaKey,
          );
    final task = taskKey == null
        ? null
        : ref.watch(fileDownloadManagerProvider.select((map) => map[taskKey]));

    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final colors = context.neu;
    final isMaterial = context.isMaterial;
    final materialStyle = isMaterial
        ? materialFileCardStyle(theme, isMe: widget.isMe)
        : null;

    final foreground = materialStyle?.foreground ?? colors.text;
    final secondary = materialStyle?.secondary ?? colors.textTertiary;
    final accent = materialStyle?.accent ?? colors.accent;
    final progressTrack =
        materialStyle?.progressTrack ??
        colors.textTertiary.withValues(alpha: 0.16);
    final cardFill = materialStyle != null
        ? materialStyle.fill
        : widget.isMe
        ? Color.alphaBlend(colors.accent.withValues(alpha: 0.12), colors.card)
        : colors.card;
    final cardBorder = materialStyle != null
        ? materialStyle.border
        : widget.isMe
        ? colors.accent.withValues(alpha: 0.35)
        : colors.shadowDark.withValues(alpha: 0.12);

    final borderRadius = isMaterial
        ? widget.borderRadius ??
              timelineBubbleBorderRadius(
                context,
                isMe: widget.isMe,
                isFirst: true,
                isLast: true,
              )
        : BorderRadius.circular(NeuRadius.content);
    final baseShape = neuBubbleShape(context, borderRadius);
    final shape = baseShape is OutlinedBorder
        ? baseShape.copyWith(side: BorderSide(color: cardBorder, width: 1))
        : baseShape;
    final decoration = ShapeDecoration(
      color: cardFill,
      shape: shape,
      shadows: enabledNeuBubbleShadows(context, colors),
    );

    final visual = _describeFileVisual(context, _safeFilename, widget.mimeType);
    final active = task?.isActive == true;
    final decrypting = task?.phase == FileDownloadPhase.decrypting;
    final failed = task?.phase == FileDownloadPhase.failed;
    final caption = widget.caption?.trim();
    final effectiveMaxWidth = widget.compact
        ? widget.maxWidth
        : math.min(widget.maxWidth, TimelineBubbleFrame.maxWidth(context));
    final minWidth = math.min(220.0, effectiveMaxWidth);

    final subtitle = _subtitleText(
      task: task,
      extensionLabel: visual.extensionLabel,
    );
    final speed = task?.bytesPerSecond;
    final eta = formatTransferEta(task?.etaSeconds);

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: minWidth,
        maxWidth: effectiveMaxWidth,
      ),
      child: Container(
        decoration: widget.compact ? null : decoration,
        child: ClipPath.shape(
          shape: shape,
          child: Stack(
            children: [
              Material(
                type: MaterialType.transparency,
                child: InkWell(
                  onTap: active
                      ? null
                      : () => _startAction(
                          openAfterDownload: !_isMarkdown,
                          previewMarkdown: _isMarkdown,
                        ),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      12,
                      12,
                      widget.compact
                          ? 12
                          : widget.reactions != null
                          ? 26
                          : 24,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            _FileTypeBadge(
                              icon: visual.icon,
                              accent: visual.accent,
                              active: active,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _safeFilename,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style:
                                        (isMaterial
                                                ? theme.textTheme.titleSmall
                                                : theme.textTheme.bodyMedium)
                                            ?.copyWith(
                                              color: foreground,
                                              fontWeight: FontWeight.w600,
                                            ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    subtitle,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: failed
                                          ? scheme.error
                                          : task?.isCached == true && !active
                                          ? accent
                                          : secondary,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 4),
                            if (active && taskKey != null)
                              IconButton(
                                tooltip: '取消下载',
                                onPressed: () => ref
                                    .read(fileDownloadManagerProvider.notifier)
                                    .cancel(taskKey),
                                icon: SizedBox(
                                  width: 24,
                                  height: 24,
                                  child: Stack(
                                    alignment: Alignment.center,
                                    children: [
                                      CircularProgressIndicator(
                                        value: decrypting
                                            ? null
                                            : task?.progressFraction,
                                        strokeWidth: 2.2,
                                        color: accent,
                                        backgroundColor: progressTrack,
                                      ),
                                      Icon(
                                        Icons.close_rounded,
                                        size: 14,
                                        color: secondary,
                                      ),
                                    ],
                                  ),
                                ),
                              )
                            else ...[
                              if (supportsSaveAs)
                                IconButton(
                                  tooltip: '另存为',
                                  onPressed: () => _startAction(
                                    openAfterDownload: false,
                                    saveAs: true,
                                  ),
                                  icon: Icon(
                                    Icons.save_alt_rounded,
                                    size: 18,
                                    color: secondary,
                                  ),
                                ),
                              IconButton(
                                tooltip: '保存到下载目录',
                                onPressed: () =>
                                    _startAction(openAfterDownload: false),
                                icon: Icon(
                                  Icons.download_rounded,
                                  size: 18,
                                  color: secondary,
                                ),
                              ),
                            ],
                          ],
                        ),
                        if (active) ...[
                          const SizedBox(height: 10),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: LinearProgressIndicator(
                              value: decrypting ? null : task?.progressFraction,
                              minHeight: 4,
                              color: accent,
                              backgroundColor: progressTrack,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  decrypting
                                      ? '校验文件完整性'
                                      : speed != null
                                      ? formatTransferSpeed(speed)
                                      : '正在连接…',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: secondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                              if (!decrypting && eta != null)
                                Text(
                                  eta,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: secondary,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        ],
                        if (_isAudio) ...[
                          const SizedBox(height: 8),
                          AudioAttachmentPlayer(
                            url: widget.imageUrl,
                            mediaSourceJson: widget.mediaSourceJson,
                            filename: _safeFilename,
                            durationMs: widget.durationMs,
                            roomId: widget.roomId,
                            messageId: widget.messageId,
                            foreground: foreground,
                          ),
                        ],
                        if (caption != null && caption.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            caption,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: foreground,
                            ),
                          ),
                        ],
                        if (widget.reactions != null) ...[
                          const SizedBox(height: 8),
                          widget.reactions!,
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (widget.roomId != null && widget.autoCache)
                AutomaticAttachmentCache(
                  filename: _safeFilename,
                  url: widget.imageUrl,
                  source: widget.mediaSourceJson,
                  roomId: widget.roomId!,
                  bytes: widget.fileSize,
                  kind: _isAudio ? StorageKind.audio : StorageKind.document,
                ),
              widget.metadata,
            ],
          ),
        ),
      ),
    );
  }
}

class _FileTypeBadge extends StatelessWidget {
  const _FileTypeBadge({
    required this.icon,
    required this.accent,
    required this.active,
  });

  final IconData icon;
  final Color accent;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: accent.withValues(alpha: isDark ? 0.18 : 0.12),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Icon(
        active ? Icons.downloading_rounded : icon,
        size: 22,
        color: accent,
      ),
    );
  }
}
