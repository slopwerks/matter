import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

/// Caps how many images may start painting in a single frame.
class ImagePaintBudget {
  ImagePaintBudget({this.maxPerFrame = 4}) : assert(maxPerFrame > 0);

  /// Maximum number of newly visible images allowed to paint per frame.
  final int maxPerFrame;

  final List<_PaintWaiter> _waiters = <_PaintWaiter>[];
  bool _drainScheduled = false;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  /// Queues [onGrant] until this image may start painting.
  ///
  /// [isValid] should turn false once the requesting widget is gone, so stale
  /// requests can be dropped. [isVisible] should report whether the widget is
  /// currently inside the viewport; offscreen rows keep their slot queued until
  /// they scroll into view.
  void request({
    required bool Function() isValid,
    required bool Function() isVisible,
    required VoidCallback onGrant,
  }) {
    if (_disposed) return;
    _waiters.add(_PaintWaiter(isValid, isVisible, onGrant));
    _scheduleDrain();
  }

  /// Restarts the queue after a scroll, when queued rows may have become
  /// visible.
  void poke() {
    if (_disposed || _waiters.isEmpty) return;
    _scheduleDrain();
  }

  void _scheduleDrain() {
    if (_disposed || _drainScheduled) return;
    _drainScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _drainScheduled = false;
      _drain();
    });
    SchedulerBinding.instance.scheduleFrame();
  }

  void _drain() {
    if (_disposed || _waiters.isEmpty) return;
    var granted = 0;
    for (var index = 0; index < _waiters.length && granted < maxPerFrame;) {
      final waiter = _waiters[index];
      if (!waiter.isValid()) {
        _waiters.removeAt(index);
        continue;
      }
      if (!waiter.isVisible()) {
        index++;
        continue;
      }
      _waiters.removeAt(index);
      granted++;
      waiter.onGrant();
    }
    if (granted > 0 && _waiters.isNotEmpty) _scheduleDrain();
  }

  void dispose() {
    _disposed = true;
    _waiters.clear();
  }
}

class _PaintWaiter {
  _PaintWaiter(this.isValid, this.isVisible, this.onGrant);

  final bool Function() isValid;
  final bool Function() isVisible;
  final VoidCallback onGrant;
}

/// Limits how many image codec operations run at the same time.
///
/// The engine already decodes off the UI isolate, but a burst of concurrent
/// decodes still competes with the raster thread for CPU, memory bandwidth and,
/// on OpenGLES, the shared GL context used for texture uploads. Capping
/// concurrency keeps that work from arriving in one spike.
class ImageDecodeLimiter {
  ImageDecodeLimiter({this.maxConcurrent = 2}) : assert(maxConcurrent > 0);

  final int maxConcurrent;

  int _active = 0;
  final Queue<Completer<void>> _waiting = Queue<Completer<void>>();

  Future<T> run<T>(Future<T> Function() task) async {
    if (_active >= maxConcurrent) {
      final waiter = Completer<void>();
      _waiting.add(waiter);
      await waiter.future;
    } else {
      _active++;
    }
    try {
      return await task();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}

/// Routes every frame decode of [inner] through [limiter].
///
/// The wrapped provider keeps the inner provider's cache key, so it still
/// shares Flutter's decoded image cache with unpaced call sites.
class PacedImageProvider<T extends Object> extends ImageProvider<T> {
  const PacedImageProvider(this.inner, this.limiter);

  final ImageProvider<T> inner;
  final ImageDecodeLimiter limiter;

  @override
  Future<T> obtainKey(ImageConfiguration configuration) =>
      inner.obtainKey(configuration);

  @override
  ImageStreamCompleter loadImage(T key, ImageDecoderCallback decode) {
    return inner.loadImage(key, (buffer, {getTargetSize}) async {
      final codec = await limiter.run(
        () => decode(buffer, getTargetSize: getTargetSize),
      );
      return _PacedCodec(codec, limiter);
    });
  }

  @override
  bool operator ==(Object other) =>
      other is PacedImageProvider<T> &&
      other.inner == inner &&
      other.limiter == limiter;

  @override
  int get hashCode => Object.hash(inner, limiter);
}

class _PacedCodec implements ui.Codec {
  _PacedCodec(this.inner, this.limiter);

  final ui.Codec inner;
  final ImageDecodeLimiter limiter;
  bool _disposed = false;
  bool _decoding = false;

  @override
  int get frameCount => inner.frameCount;

  @override
  int get repetitionCount => inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() => limiter.run(() async {
    if (_disposed) throw StateError('Image codec has been disposed');
    _decoding = true;
    try {
      return await inner.getNextFrame();
    } finally {
      _decoding = false;
      if (_disposed) inner.dispose();
    }
  });

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (!_decoding) inner.dispose();
  }
}
