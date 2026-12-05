import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../../providers/auth_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import 'chat_media_source.dart';
import 'file_message_bubble.dart' show sanitizeAttachmentFilename;
import 'media_playback.dart';
import 'media_preparation.dart';
import 'prepared_media_source.dart';
import 'video_controls.dart';

class SearchVideoViewer extends ConsumerStatefulWidget {
  const SearchVideoViewer({
    super.key,
    required this.message,
    required this.roomId,
    required this.onMessageJump,
  });

  final rust.ChatMessage message;
  final String roomId;
  final VoidCallback onMessageJump;

  @override
  ConsumerState<SearchVideoViewer> createState() => _SearchVideoViewerState();
}

class _SearchVideoViewerState extends ConsumerState<SearchVideoViewer> {
  final _preparation = MediaPreparation();
  MediaPlayback? _playback;
  PreparedMediaSource? _source;
  VideoController? _video;
  Object? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    MediaPlayback? playback;
    PreparedMediaSource? source;
    try {
      final message = widget.message;
      source = await prepareChatMediaSource(
        ref: ref,
        url: message.imageUrl,
        mediaSourceJson: message.mediaSourceJson,
        filename: sanitizeAttachmentFilename(message.filename ?? 'video.mp4'),
        roomId: widget.roomId,
        preparation: _preparation,
      );
      _preparation.throwIfCancelled();
      playback = MediaPlayback();
      final video = VideoController(playback.player);
      await video.platform.future;
      _preparation.throwIfCancelled();
      await playback.open(source.media, durationMs: message.durationMs);
      _preparation.throwIfCancelled();
      await playback.play();
      _preparation.throwIfCancelled();
      setState(() {
        _playback = playback;
        _source = source;
        _video = video;
      });
    } catch (error) {
      await _release(playback, source);
      if (mounted && !_preparation.isCancelled) setState(() => _error = error);
    }
  }

  Future<void> _release(
    MediaPlayback? playback,
    PreparedMediaSource? source,
  ) async {
    try {
      await playback?.close();
    } finally {
      await source?.cleanup();
    }
  }

  @override
  void dispose() {
    _preparation.cancel();
    unawaited(_release(_playback, _source));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(activeUserIdProvider, (previous, next) {
      if (previous != next) {
        _preparation.cancel();
        Navigator.of(context).pop();
      }
    });
    final playback = _playback;
    final video = _video;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.message.filename ?? '视频'),
        actions: [
          IconButton(
            tooltip: '在聊天中查看',
            icon: const Icon(Icons.chat_bubble_outline_rounded),
            onPressed: () {
              Navigator.of(context).pop();
              widget.onMessageJump();
            },
          ),
        ],
      ),
      body: playback != null && video != null
          ? VideoControls(
              playback: playback,
              videoBuilder: (_, fit) =>
                  Video(controller: video, fit: fit, controls: NoVideoControls),
              onClose: () => Navigator.of(context).pop(),
            )
          : Center(
              child: _error == null
                  ? const CircularProgressIndicator()
                  : const Text('视频加载失败，请关闭后重试'),
            ),
    );
  }
}
