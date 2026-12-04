import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/matrix_html/matrix_link_router.dart';
import '../../features/storage/storage_providers.dart';
import '../../providers/auth_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/tokens.dart';
import 'file_message_bubble.dart';
import 'image_media.dart';
import 'image_message_loader.dart';
import 'image_placeholders.dart';
import 'image_viewer.dart';
import 'search_video_viewer.dart';

final List<Future<void>?> _thumbnailLanes = [null, null];
int _nextThumbnailLane = 0;

class SearchMediaPreview extends ConsumerStatefulWidget {
  const SearchMediaPreview({
    super.key,
    required this.result,
    required this.gallery,
    required this.onMessageJump,
    this.grid = false,
    this.linksOnly = false,
  });

  final rust.MessageSearchResult result;
  final List<rust.MessageSearchResult> gallery;
  final ValueChanged<rust.MessageSearchResult> onMessageJump;
  final bool grid;
  final bool linksOnly;

  @override
  ConsumerState<SearchMediaPreview> createState() => _SearchMediaPreviewState();
}

class _SearchMediaPreviewState extends ConsumerState<SearchMediaPreview> {
  late final ImageMessageLoader _loader;
  bool _revealed = false;
  bool _queued = false;
  bool _active = true;
  int? _pendingPixels;
  bool get _hidden =>
      widget.result.media?.imageMetadata?.spoiler == true && !_revealed;

  @override
  void initState() {
    super.initState();
    _loader = ImageMessageLoader(
      ref: ref,
      onLoaded: () {},
      thumbnailOnly: true,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _active = TickerMode.valuesOf(context).enabled;
    if (!_active) _loader.pause();
  }

  @override
  void didUpdateWidget(covariant SearchMediaPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.result.eventId != widget.result.eventId ||
        oldWidget.result.media?.imageMetadata?.spoiler !=
            widget.result.media?.imageMetadata?.spoiler ||
        oldWidget.result.media?.mediaSourceJson !=
            widget.result.media?.mediaSourceJson ||
        oldWidget.result.thumbnailSourceJson !=
            widget.result.thumbnailSourceJson) {
      _revealed = false;
      _loader.reset();
    }
  }

  @override
  void dispose() {
    _loader.dispose();
    super.dispose();
  }

  Future<void> _resolve(int pixels) async {
    if (!mounted || !_active) return;
    final result = widget.result;
    final media = result.media;
    if (media == null || _hidden) return;
    final thumbnail = result.thumbnailSourceJson;
    String? url;
    if (thumbnail != null) {
      final source = jsonDecode(thumbnail);
      if (source is String) url = source;
      if (source is Map && source['url'] is String) {
        url = source['url'] as String;
      }
    } else if (media.msgType == rust.MessageType.image) {
      url = media.imageUrl;
    }
    if (thumbnail == null && url == null) return;
    _loader.updateThumbnailSize(pixels, pixels);
    await _loader.resolve(
      source: ImageBubbleSource(
        imageUrl: url,
        mediaSourceJson: thumbnail ?? jsonEncode(url),
        fileSize: thumbnail != null ? result.thumbnailSize : media.fileSize,
        filename: 'thumbnail-${media.id}.jpg',
        roomId: result.roomId,
        isSticker: false,
        hasPreview: false,
        spoilerHidden: _hidden,
      ),
    );
  }

  void _queueResolve(int pixels) {
    if (!mounted || !_active || _hidden) return;
    if (widget.result.thumbnailSourceJson == null &&
        (widget.result.media?.msgType != rust.MessageType.image ||
            widget.result.media?.imageUrl == null)) {
      return;
    }
    if (_loader.policy != null &&
        _loader.thumbnailWidth == pixels &&
        _loader.thumbnailHeight == pixels) {
      return;
    }
    if (_queued) {
      _pendingPixels = pixels;
      return;
    }
    _queued = true;
    final lane = _nextThumbnailLane;
    _nextThumbnailLane = (lane + 1) % _thumbnailLanes.length;
    late final Future<void> queued;
    queued = (_thumbnailLanes[lane] ?? Future<void>.value()).then((_) async {
      try {
        if (mounted) await _resolve(pixels);
      } catch (_) {
        if (mounted) _loader.reset();
      } finally {
        if (identical(_thumbnailLanes[lane], queued)) {
          _thumbnailLanes[lane] = null;
        }
        _queued = false;
        final pending = _pendingPixels;
        _pendingPixels = null;
        if (pending != null && mounted) _queueResolve(pending);
      }
    });
    _thumbnailLanes[lane] = queued;
  }

  void _open() {
    final result = widget.result;
    final media = result.media;
    if (media == null) return;
    if (media.msgType == rust.MessageType.video) {
      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => SearchVideoViewer(
            message: media,
            roomId: result.roomId,
            onMessageJump: () {
              if (mounted) widget.onMessageJump(result);
            },
          ),
        ),
      );
      return;
    }
    final results = widget.gallery
        .where(
          (entry) =>
              entry.roomId == result.roomId &&
              entry.media?.msgType == rust.MessageType.image,
        )
        .toList();
    Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, animation, secondaryAnimation) => ChatImageViewer(
          initialSource: ImageViewerSource(
            heroTag: 'search-image:${result.roomId}:${result.eventId}',
            message: media,
            roomId: result.roomId,
            imageUrl: media.imageUrl,
            mediaSourceJson: media.mediaSourceJson,
            width: media.imageWidth,
            height: media.imageHeight,
            filename: media.filename,
            fileSize: media.fileSize,
            mimeType: media.mimeType,
            spoilerRevealed: _revealed,
          ),
          animation: animation,
          roomId: result.roomId,
          messages: results
              .map((entry) => entry.media)
              .whereType<rust.ChatMessage>(),
          onMessageJumpRequested: (id) {
            if (!mounted) return;
            for (final entry in results) {
              if (entry.eventId == id) {
                widget.onMessageJump(entry);
                return;
              }
            }
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final result = widget.result;
    final media = widget.linksOnly ? null : result.media;
    if (media == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final link in result.links.where((link) {
            final uri = Uri.tryParse(link);
            return uri != null &&
                (uri.scheme == 'http' || uri.scheme == 'https') &&
                uri.host.isNotEmpty;
          }))
            TextButton.icon(
              onPressed: () => const MatrixLinkRouter().open(Uri.parse(link)),
              icon: const Icon(Icons.link_rounded),
              label: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    Uri.parse(link).host,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                  Text(link, maxLines: 2, overflow: TextOverflow.ellipsis),
                ],
              ),
            ),
        ],
      );
    }
    if (media.msgType != rust.MessageType.image &&
        media.msgType != rust.MessageType.video) {
      return LayoutBuilder(
        builder: (context, constraints) => FileMessageBubble(
          filename: media.filename ?? media.content,
          fileSize: media.fileSize,
          mimeType: media.mimeType,
          durationMs: media.durationMs,
          roomId: result.roomId,
          messageId: result.eventId,
          mediaSourceJson: media.mediaSourceJson,
          imageUrl: media.imageUrl,
          isMe: false,
          metadata: const SizedBox.shrink(),
          compact: true,
          autoCache: false,
          maxWidth: constraints.maxWidth,
        ),
      );
    }
    ref.listen(storageAutoDownloadPolicyProvider, (_, next) {
      _loader.reset();
      if (mounted) setState(() {});
    });
    ref.listen(activeUserIdProvider, (_, next) {
      _loader.reset();
      _revealed = false;
      if (mounted) setState(() {});
    });
    final preview = LayoutBuilder(
      builder: (context, constraints) {
        final pixels =
            (constraints.maxWidth * MediaQuery.devicePixelRatioOf(context))
                .round()
                .clamp(1, 768);
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _queueResolve(pixels),
        );
        return ListenableBuilder(
          listenable: _loader,
          builder: (context, _) {
            if (_hidden) {
              return SpoilerImageCover(
                hash: media.imageMetadata?.blurhash,
                reason: media.imageMetadata?.spoilerReason,
                color: context.tokens.surfaces.card,
                onReveal: () => setState(() => _revealed = true),
              );
            }
            return Semantics(
              button: true,
              label: media.msgType == rust.MessageType.video ? '播放视频' : '查看图片',
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _open,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    ChatMediaImage(
                      imageUrl: _loader.resolvedUrl,
                      imageBytes: _loader.decryptedBytes,
                      cacheWidth: pixels,
                      cacheHeight: pixels,
                      blurhash: media.imageMetadata?.blurhash,
                    ),
                    if (_loader.isLoadingEncrypted)
                      const Center(child: CircularProgressIndicator()),
                    if (_loader.resolveFailed)
                      Center(
                        child: IconButton(
                          tooltip: '重试预览',
                          icon: const Icon(Icons.refresh_rounded),
                          onPressed: () {
                            _loader.reset();
                            _queueResolve(pixels);
                          },
                        ),
                      )
                    else if (_loader.resolvedUrl == null &&
                        _loader.decryptedBytes == null)
                      Center(
                        child: Icon(
                          media.msgType == rust.MessageType.video
                              ? Icons.play_circle_outline_rounded
                              : Icons.image_outlined,
                        ),
                      ),
                    if (media.msgType == rust.MessageType.video &&
                        (_loader.resolvedUrl != null ||
                            _loader.decryptedBytes != null))
                      const Center(
                        child: Icon(Icons.play_circle_filled_rounded, size: 40),
                      ),
                    if (media.msgType == rust.MessageType.video &&
                        media.durationMs != null)
                      Positioned(
                        right: context.tokens.spacing.xs,
                        top: context.tokens.spacing.xs,
                        child: Material(
                          color: context.tokens.surfaces.overlay,
                          borderRadius: BorderRadius.circular(
                            context.tokens.radii.tag,
                          ),
                          child: Padding(
                            padding: EdgeInsets.all(context.tokens.spacing.xs),
                            child: Text(
                              '${Duration(milliseconds: media.durationMs!).inMinutes}:${(Duration(milliseconds: media.durationMs!).inSeconds % 60).toString().padLeft(2, '0')}',
                              style: Theme.of(context).textTheme.labelSmall
                                  ?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(context.tokens.radii.thumbnail),
      child: widget.grid ? preview : SizedBox(height: 180, child: preview),
    );
  }
}
