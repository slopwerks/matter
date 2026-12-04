import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

/// The sticker catalog already measures rows for pack navigation. Reuse those
/// offsets instead of summing every preceding extent during each scroll layout.
class StickerRowList extends SliverVariedExtentList {
  const StickerRowList({
    super.key,
    required super.delegate,
    required super.itemExtentBuilder,
    required this.offsets,
  }) : assert(offsets.length >= 2);

  /// Row starts followed by the total extent. Immutable for a measured layout.
  final List<double> offsets;

  @override
  RenderSliverVariedExtentList createRenderObject(BuildContext context) =>
      _RenderStickerRowList(
        offsets,
        childManager: context as SliverMultiBoxAdaptorElement,
        itemExtentBuilder: itemExtentBuilder,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderSliverVariedExtentList renderObject,
  ) {
    super.updateRenderObject(context, renderObject);
    (renderObject as _RenderStickerRowList).offsets = offsets;
  }
}

class _RenderStickerRowList extends RenderSliverVariedExtentList {
  _RenderStickerRowList(
    this._offsets, {
    required super.childManager,
    required super.itemExtentBuilder,
  });

  List<double> _offsets;
  set offsets(List<double> value) {
    if (identical(value, _offsets)) return;
    _offsets = value;
    markNeedsLayout();
  }

  @override
  double indexToLayoutOffset(double itemExtent, int index) =>
      _offsets[index.clamp(0, _offsets.length - 1)];

  int _indexForOffset(double offset) {
    // Match the framework's varied-extent boundary convention: an exact row
    // end still includes the preceding row (also used for the cache boundary).
    var lower = 0;
    var upper = _offsets.length;
    while (lower < upper) {
      final middle = (lower + upper) ~/ 2;
      if (_offsets[middle] < offset) {
        lower = middle + 1;
      } else {
        upper = middle;
      }
    }
    return math.max(0, math.min(lower - 1, _offsets.length - 2));
  }

  @override
  int getMinChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexForOffset(scrollOffset);

  @override
  int getMaxChildIndexForScrollOffset(double scrollOffset, double itemExtent) =>
      _indexForOffset(scrollOffset);

  @override
  double computeMaxScrollOffset(
    SliverConstraints constraints,
    double itemExtent,
  ) => _offsets.last;
}
