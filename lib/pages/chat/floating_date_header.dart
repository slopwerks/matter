import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';

import '../../theme/neu_colors.dart';
import 'chat_timestamp.dart';
import 'date_separator.dart';

/// Telegram-style floating date chip pinned to the top of the chat viewport.
///
/// Appears (fades in) while the list is scrolling and fades out ~1.6s after
/// scrolling stops. The displayed date is the day of whichever message is
/// currently at the top edge of the viewport. Works with the reversed
/// (`reverse: true`) timeline because it inspects rendered geometry rather
/// than relying on scroll offset direction.
class FloatingDateHeader extends StatefulWidget {
  final ScrollController scrollController;
  final GlobalKey scrollViewportKey;

  final ValueListenable<Map<GlobalKey, String>> messageTimestamps;
  final double topInset;

  const FloatingDateHeader({
    super.key,
    required this.scrollController,
    required this.scrollViewportKey,
    required this.messageTimestamps,
    this.topInset = 0,
  });

  @override
  State<FloatingDateHeader> createState() => _FloatingDateHeaderState();
}

class _FloatingDateHeaderState extends State<FloatingDateHeader> {
  String? _currentLabel;
  bool _visible = false;
  bool _updateScheduled = false;
  bool _showOnUpdate = false;
  Timer? _hideTimer;

  static const _hideDelay = Duration(milliseconds: 1600);

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScroll);
    widget.messageTimestamps.addListener(_scheduleUpdate);
    _scheduleUpdate();
  }

  @override
  void didUpdateWidget(covariant FloatingDateHeader oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollController, widget.scrollController)) {
      oldWidget.scrollController.removeListener(_onScroll);
      widget.scrollController.addListener(_onScroll);
    }
    if (!identical(oldWidget.messageTimestamps, widget.messageTimestamps)) {
      oldWidget.messageTimestamps.removeListener(_scheduleUpdate);
      widget.messageTimestamps.addListener(_scheduleUpdate);
    }
    if (!identical(oldWidget.messageTimestamps, widget.messageTimestamps) ||
        oldWidget.topInset != widget.topInset ||
        oldWidget.scrollController != widget.scrollController) {
      _scheduleUpdate();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    widget.scrollController.removeListener(_onScroll);
    widget.messageTimestamps.removeListener(_scheduleUpdate);
    super.dispose();
  }

  void _onScroll() {
    _hideTimer?.cancel();
    _showOnUpdate = true;
    _scheduleUpdate();
  }

  void _scheduleUpdate() {
    // Scroll listeners can run while keyed sliver children are being moved.
    // Their layout offsets are only safe to inspect after the frame's layout.
    if (_updateScheduled) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (!mounted) return;
      final label = _computeCurrentLabel();
      final show = _showOnUpdate;
      _showOnUpdate = false;
      if (show || label != _currentLabel) {
        setState(() {
          if (show) _visible = true;
          _currentLabel = label;
        });
      }
      if (!show) return;
      _hideTimer?.cancel();
      _hideTimer = Timer(_hideDelay, () {
        if (mounted) setState(() => _visible = false);
      });
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  String? _computeCurrentLabel() {
    final viewportBox =
        widget.scrollViewportKey.currentContext?.findRenderObject()
            as RenderBox?;
    if (viewportBox == null || !viewportBox.attached || !viewportBox.hasSize) {
      return null;
    }

    final activationLine = widget.topInset;
    String? timestamp;
    var bestTop = double.infinity;
    for (final entry in widget.messageTimestamps.value.entries) {
      final box = entry.key.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final top = box.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
      final bottom = top + box.size.height;
      if (bottom <= activationLine || top >= viewportBox.size.height) continue;
      if (top < bestTop) {
        bestTop = top;
        timestamp = entry.value;
      }
    }
    return timestamp == null ? null : formatChatDate(timestamp);
  }

  @override
  Widget build(BuildContext context) {
    final label = _currentLabel;
    final show = _visible && label != null;
    return Positioned(
      top: 10 + widget.topInset,
      left: 0,
      right: 0,
      child: Center(
        child: AnimatedOpacity(
          opacity: show ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
          child: IgnorePointer(
            child: label == null
                ? const SizedBox.shrink()
                : _DateChip(label: label),
          ),
        ),
      ),
    );
  }
}

class _DateChip extends StatelessWidget {
  final String label;
  const _DateChip({required this.label});

  @override
  Widget build(BuildContext context) {
    if (context.isMaterial) {
      return MaterialTimelineDateLabel(label: label, floating: true);
    }
    final colors = context.neu;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: colors.surfaceStrong.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(NeuRadius.tag),
        border: Border.all(color: colors.hairline, width: 0.6),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.12),
            blurRadius: 12,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Text(
        label,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 12,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}
