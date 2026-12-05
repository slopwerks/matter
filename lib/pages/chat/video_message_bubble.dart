import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../features/storage/storage_download_policy.dart';
import '../../features/storage/storage_models.dart';
import 'video_thumbnail.dart';
import '../../providers/auth_provider.dart';
import '../../theme/neu_colors.dart';
import '../../theme/tokens.dart';
import 'cached_chat_media_source.dart';
import 'chat_media_source.dart';
import 'media_preparation.dart';
import 'prepared_media_source.dart';
import 'media_playback.dart';
import 'media_progress_bar.dart';
import 'video_controls.dart';
import 'timeline/timeline_bubble_frame.dart'
    show enabledNeuBubbleShadows, messageBubbleFill, outgoingBubbleForeground;

class VideoMessageBubble extends ConsumerStatefulWidget {
  final String? videoUrl;
  final String? mediaSourceJson;
  final String? thumbnailSourceJson;
  final String filename;
  final String? roomId;
  final int? fileSize;
  final int? videoWidth;
  final int? videoHeight;
  final int? durationMs;
  final bool isMe;
  final Object heroTag;
  final Widget metadata;
  final VoidCallback? onLoaded;

  const VideoMessageBubble({
    super.key,
    this.videoUrl,
    this.mediaSourceJson,
    this.thumbnailSourceJson,
    required this.filename,
    this.roomId,
    this.fileSize,
    this.videoWidth,
    this.videoHeight,
    this.durationMs,
    required this.isMe,
    required this.heroTag,
    required this.metadata,
    this.onLoaded,
  });

  @override
  ConsumerState<VideoMessageBubble> createState() => _VideoMessageBubbleState();
}

class _VideoMessageBubbleState extends ConsumerState<VideoMessageBubble> {
  MediaPlayback? _controller;
  VideoController? _videoController;
  bool _openingPreview = false;
  PreparedMediaSource? _preparedSource;
  Object? _error;
  bool _preparing = false;
  bool _openWhenReady = false;
  int _initializationId = 0;
  Future<void>? _initializing;
  double _previewVolume = 1.0;
  MediaPreparation? _preparation;
  Route<void>? _previewRoute;

  @override
  void initState() {
    super.initState();
    ref.listenManual(
      currentUserProvider.select((user) => (user?.id, user?.homeserver)),
      (previous, next) => _accountChanged(),
    );
    ref.listenManual(sessionReadyProvider, (previous, next) {
      if (previous == true && !next) {
        _accountChanged();
      } else if (next && previous != true) {
        unawaited(_resumeSession());
      }
    });
    unawaited(_prepareMissingCover());
  }

  @override
  void didUpdateWidget(covariant VideoMessageBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.videoUrl != widget.videoUrl ||
        oldWidget.mediaSourceJson != widget.mediaSourceJson) {
      _resetPlayback();
      unawaited(_prepareMissingCover());
    } else if (oldWidget.durationMs != widget.durationMs) {
      _controller?.setDurationMetadata(widget.durationMs);
    }
  }

  void _resetPlayback() {
    _initializationId++;
    _preparation?.cancel();
    _closePreview();
    final controller = _controller;
    final source = _preparedSource;
    _controller = null;
    _videoController = null;
    _preparedSource = null;
    unawaited(_disposeVideoSource(controller, source));
    if (mounted) {
      setState(() {
        _preparing = false;
        _openWhenReady = false;
        _error = null;
      });
    }
  }

  void _accountChanged() => _resetPlayback();

  void _closePreview() {
    final route = _previewRoute;
    _previewRoute = null;
    if (route != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        route.navigator?.removeRoute(route);
      });
    }
  }

  Future<void> _resumeSession() async {
    final generation = _initializationId;
    await _initializing;
    if (mounted && generation == _initializationId) {
      await _prepareMissingCover();
    }
  }

  Future<void> _prepareMissingCover() async {
    if (widget.thumbnailSourceJson != null) return;
    final generation = _initializationId;
    // Legacy events have no cover. Respect the existing automatic-download
    // policy, particularly before decrypting an encrypted video in full.
    final allowed = await mayAutoDownload(StorageKind.video, widget.fileSize);
    if (!mounted || generation != _initializationId || !allowed) return;
    await _initialize(openPreview: false);
  }

  Future<void> _initialize({bool openPreview = true}) {
    if (_preparing) {
      if (openPreview) setState(() => _openWhenReady = true);
      return _initializing ?? Future<void>.value();
    }
    return _initializing = _initializeVideo(openPreview: openPreview);
  }

  Future<void> _initializeVideo({bool openPreview = true}) async {
    setState(() {
      _preparing = true;
      _openWhenReady = openPreview;
    });
    final initializationId = ++_initializationId;
    _preparation?.cancel();
    _closePreview();
    final preparation = _preparation = MediaPreparation();
    final oldController = _controller;
    final oldPreparedSource = _preparedSource;
    final videoUrl = widget.videoUrl;
    final mediaSourceJson = widget.mediaSourceJson;
    final filename = widget.filename;
    _controller = null;
    _videoController = null;
    _preparedSource = null;
    _error = null;
    await _disposeVideoSource(oldController, oldPreparedSource);
    if (!mounted || initializationId != _initializationId) return;
    MediaPlayback? controller;
    PreparedMediaSource? preparedSource;
    try {
      preparedSource = await cachedChatMediaSource(
        ref: ref,
        url: videoUrl,
        mediaSourceJson: mediaSourceJson,
        filename: filename,
        roomId: widget.roomId,
      );
      if (!mounted || initializationId != _initializationId) {
        await preparedSource?.cleanup();
        return;
      }
      preparedSource ??= await prepareChatMediaSource(
        ref: ref,
        url: videoUrl,
        mediaSourceJson: mediaSourceJson,
        filename: filename,
        roomId: widget.roomId,
        preparation: preparation,
        preferStreaming: true,
      );
      if (!mounted || initializationId != _initializationId) {
        await preparedSource.cleanup();
        return;
      }
      controller = MediaPlayback();
      final videoController = VideoController(controller.player);
      await videoController.platform.future;
      await controller.setVolume(0);
      await controller.open(
        preparedSource.media,
        durationMs: widget.durationMs,
      );
      if (!mounted || initializationId != _initializationId) {
        await _disposeVideoSource(controller, preparedSource);
        return;
      }
      setState(() {
        _preparedSource = preparedSource;
        _controller = controller;
        _videoController = videoController;
        _preparing = false;
      });
      widget.onLoaded?.call();
      if (_openWhenReady) unawaited(_openPreview(context, controller));
    } catch (error) {
      await _disposeVideoSource(controller, preparedSource);
      if (mounted && initializationId == _initializationId) {
        setState(() {
          if (_openWhenReady) _error = error;
          _preparing = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _initializationId++;
    _preparation?.cancel();
    _closePreview();
    final controller = _controller;
    final preparedSource = _preparedSource;
    _controller = null;
    _preparedSource = null;
    unawaited(_disposeVideoSource(controller, preparedSource));
    super.dispose();
  }

  Future<void> _disposeVideoSource(
    MediaPlayback? controller,
    PreparedMediaSource? preparedSource,
  ) async {
    try {
      await controller?.close();
    } finally {
      await preparedSource?.cleanup();
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return ListenableBuilder(
      listenable: controller ?? const AlwaysStoppedAnimation(0),
      builder: (context, child) {
        final size = _bubbleSize(
          context,
          controller?.player.state.width == null
              ? null
              : controller?.aspectRatio,
        );
        final colors = context.neu;
        final material = context.isMaterial;
        final radius = BorderRadius.circular(
          material ? context.tokens.radii.bubble : NeuRadius.button,
        );
        final foreground = material
            ? widget.isMe
                  ? outgoingBubbleForeground(context)
                  : Theme.of(context).colorScheme.onSurface
            : null;
        return Container(
          width: size.width,
          height: size.height,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: material
                ? messageBubbleFill(context, isMe: widget.isMe)
                : widget.isMe
                ? colors.accent.withValues(alpha: 0.3)
                : colors.card,
            borderRadius: radius,
            boxShadow: material
                ? null
                : enabledNeuBubbleShadows(context, colors),
          ),
          child: Stack(
            children: [
              Positioned.fill(
                child: controller == null
                    ? _buildPlaceholder(_error != null, foreground)
                    : controller.error != null
                    ? _buildPlaceholder(_openWhenReady, foreground)
                    : _buildPlayer(context, controller, radius),
              ),
              widget.metadata,
            ],
          ),
        );
      },
    );
  }

  Widget _buildPlayer(
    BuildContext context,
    MediaPlayback controller,
    BorderRadius radius,
  ) {
    return Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: Hero(
            tag: widget.heroTag,
            createRectTween: (begin, end) => RectTween(begin: begin, end: end),
            child: _VideoHeroSurface(
              videoController: _videoController!,
              fit: BoxFit.contain,
              borderRadius: radius,
              showPlayButton: !controller.isPlaying,
            ),
          ),
        ),
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openPreview(context, controller),
          ),
        ),
        if (!controller.isPlaying)
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _openPreview(context, controller),
            child: const SizedBox.square(dimension: 72),
          ),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 3,
          child: MediaProgressBar(controller: controller),
        ),
      ],
    );
  }

  Widget _buildPlaceholder(bool failed, Color? foreground) {
    final seconds = (widget.durationMs ?? 0) ~/ 1000;
    return Semantics(
      button: true,
      label: failed ? '重试播放视频' : '播放视频',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _preparing && _openWhenReady
            ? null
            : () => unawaited(_initialize()),
        child: Stack(
          fit: StackFit.expand,
          children: [
            VideoThumbnail(
              sourceJson: widget.thumbnailSourceJson,
              roomId: widget.roomId,
              onLoaded: widget.onLoaded,
            ),
            Center(
              child: Container(
                width: 52,
                height: 52,
                decoration: const BoxDecoration(
                  color: Colors.black54,
                  shape: BoxShape.circle,
                ),
                child: _preparing && _openWhenReady
                    ? const Padding(
                        padding: EdgeInsets.all(14),
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Icon(
                        failed
                            ? Icons.refresh_rounded
                            : Icons.play_arrow_rounded,
                        color: Colors.white,
                        size: 34,
                      ),
              ),
            ),
            if (failed || (_preparing && _openWhenReady))
              Positioned(
                left: 8,
                top: 8,
                child: Text(
                  failed ? '无法播放，点击重试' : '正在缓冲…',
                  style: const TextStyle(
                    color: Colors.white,
                    backgroundColor: Colors.black54,
                    fontSize: 12,
                  ),
                ),
              ),
            if (seconds > 0)
              Positioned(
                left: 8,
                bottom: 8,
                child: Text(
                  '${seconds ~/ 60}:${(seconds % 60).toString().padLeft(2, '0')}',
                  style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()],
                    color: Colors.white,
                    backgroundColor: Colors.black54,
                    fontSize: 12,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _openPreview(
    BuildContext context,
    MediaPlayback controller,
  ) async {
    if (_openingPreview ||
        _previewRoute != null ||
        !identical(_controller, controller)) {
      return;
    }
    _openingPreview = true;
    try {
      await controller.setVolume(_previewVolume);
      if (!mounted || !identical(_controller, controller)) return;
      await controller.play();
      if (!context.mounted || !identical(_controller, controller)) return;
      final videoController = _videoController!;
      final route = _previewRoute = PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 320),
        reverseTransitionDuration: const Duration(milliseconds: 280),
        pageBuilder: (context, animation, secondaryAnimation) =>
            AnimatedBuilder(
              animation: animation,
              builder: (context, child) => Material(
                type: MaterialType.transparency,
                child: ColoredBox(
                  color: Colors.black.withValues(
                    alpha: Curves.easeOut.transform(animation.value),
                  ),
                  child: VideoControls(
                    playback: controller,
                    onClose: () => Navigator.of(context).pop(),
                    videoBuilder: (context, fit) => Hero(
                      tag: widget.heroTag,
                      createRectTween: (begin, end) =>
                          RectTween(begin: begin, end: end),
                      child: _VideoHeroSurface(
                        videoController: videoController,
                        fit: fit,
                        borderRadius: BorderRadius.zero,
                        showPlayButton: false,
                      ),
                    ),
                  ),
                ),
              ),
            ),
      );
      await Navigator.of(context, rootNavigator: true).push(route);
      if (identical(_previewRoute, route)) _previewRoute = null;
      final previewVolume = controller.volume;
      if (mounted && identical(_controller, controller)) {
        _previewVolume = previewVolume;
        await controller.pause();
        if (!mounted || !identical(_controller, controller)) return;
        await controller.setVolume(0);
      }
    } catch (error) {
      if (mounted && identical(_controller, controller)) {
        setState(() => _error = error);
      }
    } finally {
      _openingPreview = false;
    }
  }

  Size _bubbleSize(BuildContext context, double? playerAspectRatio) {
    const maxHeight = 320.0;
    final maxWidth = (MediaQuery.sizeOf(context).width * 0.68).clamp(
      180.0,
      360.0,
    );
    final metadataWidth = widget.videoWidth?.toDouble();
    final metadataHeight = widget.videoHeight?.toDouble();
    final metadataAspectRatio =
        metadataWidth != null &&
            metadataHeight != null &&
            metadataWidth > 0 &&
            metadataHeight > 0
        ? metadataWidth / metadataHeight
        : 16 / 9;
    final aspectRatio =
        playerAspectRatio != null &&
            playerAspectRatio.isFinite &&
            playerAspectRatio > 0
        ? playerAspectRatio
        : metadataAspectRatio;
    var width = maxWidth;
    var height = width / aspectRatio;
    if (height > maxHeight) {
      height = maxHeight;
      width = height * aspectRatio;
    }
    return Size(width, height);
  }
}

class _VideoHeroSurface extends StatelessWidget {
  final VideoController videoController;
  final BoxFit fit;
  final BorderRadius borderRadius;
  final bool showPlayButton;

  const _VideoHeroSurface({
    required this.videoController,
    required this.fit,
    required this.borderRadius,
    required this.showPlayButton,
  });

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: borderRadius,
    child: Stack(
      fit: StackFit.expand,
      alignment: Alignment.center,
      children: [
        // media_kit owns the reference-counted wakelock while this video plays.
        Video(controller: videoController, fit: fit, controls: NoVideoControls),
        if (showPlayButton)
          Center(
            child: Container(
              width: 52,
              height: 52,
              decoration: const BoxDecoration(
                color: Colors.black54,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.play_arrow_rounded,
                color: Colors.white,
                size: 34,
              ),
            ),
          ),
      ],
    ),
  );
}
