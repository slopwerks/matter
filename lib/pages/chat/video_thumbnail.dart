import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/storage/storage_providers.dart';
import '../../providers/auth_provider.dart';
import 'image_media.dart';
import 'image_message_loader.dart';

/// Loads only the event's small cover, never the video, while scrolling.
class VideoThumbnail extends ConsumerStatefulWidget {
  final String? sourceJson;
  final String? roomId;
  final VoidCallback? onLoaded;

  const VideoThumbnail({
    super.key,
    this.sourceJson,
    this.roomId,
    this.onLoaded,
  });

  @override
  ConsumerState<VideoThumbnail> createState() => _VideoThumbnailState();
}

class _VideoThumbnailState extends ConsumerState<VideoThumbnail> {
  late final ImageMessageLoader _loader;
  final _resolving = <Future<void>>{};
  int _sessionGeneration = 0;

  @override
  void initState() {
    super.initState();
    _loader = ImageMessageLoader(ref: ref, onLoaded: () {});
    _loader.addListener(_changed);
    ref.listenManual(
      currentUserProvider.select((user) => (user?.id, user?.homeserver)),
      (_, _) => _reset(),
    );
    ref.listenManual(storageAutoDownloadPolicyProvider, (_, _) => _resolve());
    ref.listenManual(sessionReadyProvider, (previous, next) {
      final generation = ++_sessionGeneration;
      if (previous == true && !next) {
        _loader.reset();
        _changed();
      } else if (next && previous != true) {
        unawaited(_resumeSession(generation));
      }
    });
    _resolve();
  }

  @override
  void didUpdateWidget(covariant VideoThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.sourceJson != widget.sourceJson ||
        oldWidget.roomId != widget.roomId) {
      _reset();
    }
  }

  Future<void> _resumeSession(int generation) async {
    // An old account-bound fill may still be settling. Do not rejoin it.
    await Future.wait(_resolving.toList());
    if (mounted && generation == _sessionGeneration) _reset();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _reset() {
    _loader.reset();
    _changed();
    _resolve();
  }

  void _resolve() {
    final json = widget.sourceJson;
    if (json == null) return;
    final Object? source;
    try {
      source = jsonDecode(json);
    } catch (_) {
      return;
    }
    final url = source is String
        ? source
        : source is Map && source['url'] is String
        ? source['url'] as String
        : null;
    final resolving = _loader.resolve(
      source: ImageBubbleSource(
        imageUrl: url,
        mediaSourceJson: json,
        fileSize: null,
        filename: 'video-cover.jpg',
        roomId: widget.roomId,
        hasPreview: false,
        isSticker: false,
        boundedPreview: true,
        spoilerHidden: false,
      ),
    );
    _resolving.add(resolving);
    unawaited(resolving.whenComplete(() => _resolving.remove(resolving)));
  }

  @override
  void dispose() {
    _loader.removeListener(_changed);
    _loader.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final url = _loader.resolvedUrl;
    final bytes = _loader.decryptedBytes;
    if (url == null && bytes == null) {
      return const ColoredBox(
        color: Colors.black,
        child: Center(
          child: Icon(Icons.videocam_outlined, color: Colors.white38, size: 48),
        ),
      );
    }
    return ChatMediaImage(
      imageUrl: url,
      imageBytes: bytes,
      cacheWidth: 640,
      fit: BoxFit.cover,
      onLoaded: widget.onLoaded,
    );
  }
}
