import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/disabled_sticker_packs_provider.dart';
import '../../src/rust/api/matrix.dart' as rust_api show StickerPack;
import '../../src/rust/api/matrix.dart'
    show setStickerPacksCollected, StickerPackKey;
import '../../widgets/sheets.dart';
import '../../theme/neu_colors.dart';
import '../../theme/material_theme.dart';
import '../../widgets/image_pacing.dart';
import 'sticker_catalog.dart';
import 'sticker_preview.dart';
import 'desktop_picker_preview.dart';

class StickerPackPanel extends ConsumerStatefulWidget {
  final String roomId;
  final void Function(StickerItem sticker, Rect? sourceRect) onStickerSelected;
  final Future<void> Function() onPackNavigation;
  final ScrollController scrollController;
  final bool packStripAtBottom;
  final String query;
  final bool active;

  const StickerPackPanel({
    super.key,
    required this.roomId,
    required this.onStickerSelected,
    required this.onPackNavigation,
    required this.scrollController,
    this.packStripAtBottom = false,
    this.query = '',
    this.active = true,
  });

  @override
  ConsumerState<StickerPackPanel> createState() => _StickerPackPanelState();
}

class _StickerPackPanelState extends ConsumerState<StickerPackPanel> {
  final GlobalKey _scrollViewportKey = GlobalKey();
  final ScrollController _packStripController = ScrollController();
  final List<GlobalKey> _headerKeys = [];
  final Map<String, GlobalKey> _stickerKeys = {};
  final Map<String, StickerItem> _visibleStickers = {};
  // Scroll updates must not rebuild the panel: only the pack strip and the
  // section headers listen to the active pack.
  final ValueNotifier<int> _activePackIndex = ValueNotifier<int>(0);
  final ImagePaintBudget _paintBudget = ImagePaintBudget(maxPerFrame: 2);
  final ImageDecodeLimiter _decodeLimiter = ImageDecodeLimiter(
    maxConcurrent: 2,
  );
  bool _isJumpingToPack = false;

  int _gridColumnsForWidth(double width) {
    if (width < 450) return 5;
    return (width / 84).floor().clamp(5, 10);
  }

  int _jumpGeneration = 0;
  List<StickerPack> _packs = const [];
  List<rust_api.StickerPack>? _remotePacks;
  Set<StickerPackKey>? _disabledPacks;
  String? _catalogQuery;
  List<_StickerRow> _rows = const [];
  final List<double> _packOffsets = [];
  double _rowsExtent = 0;
  double _rowsCellSize = 0;
  double _rowsHeaderExtent = 0;
  List<StickerPack>? _rowsPacks;
  int _rowsColumns = 0;
  OverlayEntry? _holdPreviewOverlay;
  StickerItem? _holdPreviewSticker;

  void _syncPackKeys(int count) {
    while (_headerKeys.length < count) {
      _headerKeys.add(GlobalKey());
    }
    while (_headerKeys.length > count) {
      _headerKeys.removeLast();
    }
  }

  GlobalKey _stickerKeyFor(StickerItem sticker) {
    return _stickerKeys.putIfAbsent(sticker.id, GlobalKey.new);
  }

  void _syncVisibleStickers(List<StickerPack> packs) {
    _visibleStickers
      ..clear()
      ..addEntries(
        packs.expand(
          (pack) =>
              pack.stickers.map((sticker) => MapEntry(sticker.id, sticker)),
        ),
      );
  }

  // Converting and filtering the catalog is O(stickers), so keep it out of
  // rebuilds that only change layout (window resize, theme, parent updates).
  List<StickerPack> _resolvePacks(
    List<rust_api.StickerPack> remotePacks,
    Set<StickerPackKey>? disabledPacks,
  ) {
    if (identical(remotePacks, _remotePacks) &&
        identical(disabledPacks, _disabledPacks) &&
        widget.query == _catalogQuery) {
      return _packs;
    }
    _remotePacks = remotePacks;
    _disabledPacks = disabledPacks;
    _catalogQuery = widget.query;
    final packs = searchStickerPacks(
      stickerPacksFromRemote(remotePacks)
          .where((pack) => disabledPacks?.contains(pack.key) != true)
          .toList(),
      widget.query,
    );
    _packs = packs;
    _rows = const [];
    _syncPackKeys(packs.length);
    _syncVisibleStickers(packs);
    return packs;
  }

  /// One list item per pack header or grid row. A sliver list then builds only
  /// the rows near the viewport instead of one sliver tree per pack.
  void _measureRows(
    List<StickerPack> packs,
    int columns,
    double cellSize,
    double headerExtent,
  ) {
    if (identical(packs, _rowsPacks) &&
        columns == _rowsColumns &&
        cellSize == _rowsCellSize &&
        headerExtent == _rowsHeaderExtent) {
      return;
    }
    _rowsPacks = packs;
    _rowsColumns = columns;
    _rowsCellSize = cellSize;
    _rowsHeaderExtent = headerExtent;
    final rows = <_StickerRow>[];
    final packOffsets = <double>[];
    var offset = 8.0; // SliverPadding above the first pack.
    for (var i = 0; i < packs.length; i++) {
      packOffsets.add(offset);
      rows.add(_PackHeaderRow(i));
      offset += headerExtent;
      final count = packs[i].stickers.length;
      for (var start = 0; start < count; start += columns) {
        final end = math.min(start + columns, count);
        final last = end == count;
        rows.add(_PackStickerRow(i, start, end, last: last));
        offset += cellSize + (last ? 8 : 4);
      }
    }
    _rows = rows;
    _packOffsets
      ..clear()
      ..addAll(packOffsets);
    _rowsExtent = offset - 8;
  }

  // Row extents are declared up front so the scroll extent is exact instead of
  // estimated; estimates drift during a fling and make the viewport jump.
  double _packHeaderExtent(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(text: 'X', style: Theme.of(context).textTheme.bodySmall),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    )..layout();
    final height = painter.height;
    painter.dispose();
    // The remove button is 16px tall and sets a floor for the row.
    return math.max(height, 16.0) + 12;
  }

  Future<void> _jumpToPack(int index) async {
    if (index < 0 || index >= _packs.length) return;
    final generation = ++_jumpGeneration;
    _setActivePack(index, revealThumbnail: false);
    _isJumpingToPack = true;
    try {
      await widget.onPackNavigation();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _jumpGeneration) return;
      if (!widget.scrollController.hasClients) return;
      var targetOffset =
          _offsetForBuiltHeader(index) ?? _packScrollOffset(index);
      await widget.scrollController.animateTo(
        targetOffset.clamp(
          widget.scrollController.position.minScrollExtent,
          widget.scrollController.position.maxScrollExtent,
        ),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );

      // A distant lazy sliver may only exist after the approximate jump.
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || generation != _jumpGeneration) return;
      final correctedOffset = _offsetForBuiltHeader(index);
      if (correctedOffset != null &&
          (correctedOffset - widget.scrollController.offset).abs() > 1) {
        await widget.scrollController.animateTo(
          correctedOffset.clamp(
            widget.scrollController.position.minScrollExtent,
            widget.scrollController.position.maxScrollExtent,
          ),
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
        );
      }
    } catch (error) {
      debugPrint('Jump to sticker pack failed: $error');
    } finally {
      if (mounted && generation == _jumpGeneration) {
        _isJumpingToPack = false;
        _updateActivePackByViewport();
      }
    }
  }

  double? _offsetForBuiltHeader(int index) {
    if (!widget.scrollController.hasClients) return null;
    final viewportBox =
        _scrollViewportKey.currentContext?.findRenderObject() as RenderBox?;
    final headerBox =
        _headerKeys[index].currentContext?.findRenderObject() as RenderBox?;
    if (viewportBox == null ||
        !viewportBox.hasSize ||
        headerBox == null ||
        !headerBox.hasSize) {
      return null;
    }
    final top = headerBox.localToGlobal(Offset.zero, ancestor: viewportBox).dy;
    return widget.scrollController.offset + top - 8;
  }

  /// Offset of a pack header from the row extents, so a pack that has never been
  /// laid out can still be reached in one step.
  double _packScrollOffset(int index) {
    if (index >= 0 && index < _packOffsets.length) {
      return math.max(0, _packOffsets[index] - 8);
    }
    return 0;
  }

  void _setActivePack(int index, {bool revealThumbnail = true}) {
    if (index == _activePackIndex.value) return;
    _activePackIndex.value = index;
    if (revealThumbnail) {
      unawaited(_revealPackThumbnail(index));
    }
  }

  Future<void> _revealPackThumbnail(int index) async {
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || !_packStripController.hasClients) return;
    final itemStride = widget.packStripAtBottom
        ? desktopPickerGroupSize + desktopPickerGroupGap
        : 48.0;
    final horizontalPadding = widget.packStripAtBottom
        ? desktopPickerGroupInset
        : 10.0;
    final itemWidth = widget.packStripAtBottom ? desktopPickerGroupSize : 40.0;
    final position = _packStripController.position;
    final itemStart = horizontalPadding + index * itemStride;
    final itemEnd = itemStart + itemWidth;
    var target = position.pixels;
    if (itemStart < position.pixels + horizontalPadding) {
      target = itemStart - horizontalPadding;
    } else if (itemEnd > position.pixels + position.viewportDimension) {
      target = itemEnd - position.viewportDimension + horizontalPadding;
    } else {
      return;
    }
    await _packStripController.animateTo(
      target.clamp(position.minScrollExtent, position.maxScrollExtent),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
    );
  }

  void _updateActivePackByViewport() {
    if (_isJumpingToPack || !mounted) return;
    if (!widget.scrollController.hasClients) return;
    // Headers are lazy, so a viewport deep inside a tall pack may have no
    // header widget built at all. The measured row offsets are exact, so use
    // them instead of the built headers; otherwise the indicator falls back to
    // pack 0.
    final offsets = _packOffsets;
    if (offsets.isEmpty || offsets.length != _packs.length) return;
    const activationLine = 20.0;
    final line = widget.scrollController.offset + activationLine;
    var index = 0;
    for (var i = 0; i < offsets.length; i++) {
      if (offsets[i] > line) break;
      index = i;
    }
    if (index != _activePackIndex.value) {
      _setActivePack(index);
    }
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollUpdateNotification ||
        notification is OverscrollNotification) {
      _hideHoldPreview();
    }
    if (notification is ScrollUpdateNotification) {
      _paintBudget.poke();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _updateActivePackByViewport();
      });
    }
    return false;
  }

  void _showHoldPreview(StickerItem sticker) {
    if (!widget.active) return;
    _holdPreviewSticker = sticker;
    final overlay = Overlay.of(context);
    _holdPreviewOverlay ??= OverlayEntry(
      builder: (context) {
        final sticker = _holdPreviewSticker;
        if (sticker == null) return const SizedBox.shrink();
        return StickerHoldPreviewOverlay(sticker: sticker);
      },
    );
    if (!_holdPreviewOverlay!.mounted) {
      overlay.insert(_holdPreviewOverlay!);
    } else {
      _holdPreviewOverlay!.markNeedsBuild();
    }
  }

  void _updateHoldPreviewAt(Offset globalPosition) {
    final sticker = _stickerAt(globalPosition);
    if (sticker == null || sticker.id == _holdPreviewSticker?.id) return;
    _holdPreviewSticker = sticker;
    _holdPreviewOverlay?.markNeedsBuild();
  }

  StickerItem? _stickerAt(Offset globalPosition) {
    for (final entry in _stickerKeys.entries) {
      final context = entry.value.currentContext;
      final box = context?.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) continue;
      final topLeft = box.localToGlobal(Offset.zero);
      if ((topLeft & box.size).contains(globalPosition)) {
        return _visibleStickerById(entry.key);
      }
    }
    return null;
  }

  StickerItem? _visibleStickerById(String id) {
    return _visibleStickers[id];
  }

  Rect? _globalRectFor(GlobalKey key) {
    final box = key.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  void _hideHoldPreview() {
    _holdPreviewSticker = null;
    _holdPreviewOverlay?.remove();
    _holdPreviewOverlay = null;
  }

  @override
  void dispose() {
    _hideHoldPreview();
    _paintBudget.dispose();
    _activePackIndex.dispose();
    _packStripController.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant StickerPackPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active || widget.query != oldWidget.query) _hideHoldPreview();
    if (widget.query != oldWidget.query) {
      _jumpGeneration++;
      _isJumpingToPack = false;
      _activePackIndex.value = 0;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.scrollController.hasClients) {
          widget.scrollController.jumpTo(0);
        }
        if (_packStripController.hasClients) _packStripController.jumpTo(0);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final packsAsync = ref.watch(stickerPacksProvider(widget.roomId));
    final rooms = widget.packStripAtBottom
        ? ref.watch(allChatRoomsProvider).asData?.value
        : null;
    final roomNames = <String, String>{
      if (rooms != null)
        for (final room in rooms) room.id: room.name,
    };

    final account = ref.watch(activeUserIdProvider);
    final disabledPacks = account == null
        ? null
        : ref
              .watch(
                disabledStickerPacksProvider((
                  account: account,
                  roomId: widget.roomId,
                )),
              )
              .value;

    return Listener(
      // Own release handling above lazy cells: their recognizers may be disposed
      // while the panel-owned overlay is still visible.
      onPointerUp: (_) => _hideHoldPreview(),
      onPointerCancel: (_) => _hideHoldPreview(),
      onPointerSignal: (_) => _hideHoldPreview(),
      child: packsAsync.when(
        data: (remotePacks) {
          final packs = _resolvePacks(remotePacks, disabledPacks);
          final maxPackIndex = packs.isEmpty ? 0 : packs.length - 1;
          if (_activePackIndex.value > maxPackIndex) {
            // Notifier listeners rebuild below this build scope, so the clamp
            // has to wait for the frame to finish.
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (_activePackIndex.value > maxPackIndex) {
                _activePackIndex.value = maxPackIndex;
              }
            });
          }
          return _buildPackStream(packs, roomNames);
        },
        loading: () => Center(
          child: CircularProgressIndicator(
            color: context.neu.accent,
            strokeWidth: 2,
          ),
        ),
        error: (error, _) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
              child: Text(
                '加载贴纸包失败',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            Expanded(
              child: Center(
                child: Text(
                  '当前无法读取可用贴纸包',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _removePack(
    BuildContext context,
    StickerPack pack,
    String account,
  ) async {
    final scope = importedPackScope(pack, roomId: widget.roomId);
    if (scope == null) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messengerContext = Overlay.of(context, rootOverlay: true).context;
    try {
      await setStickerPacksCollected(
        accountUserId: account,
        packs: [StickerPackKey(roomId: scope.roomId, stateKey: scope.stateKey)],
        collected: false,
      );
      if (!messengerContext.mounted ||
          container.read(activeUserIdProvider) != account) {
        return;
      }
      neuToast(messengerContext, '已移除贴纸包「${pack.title}」');
      container.invalidate(stickerPacksProvider);
    } catch (error) {
      if (!messengerContext.mounted ||
          container.read(activeUserIdProvider) != account) {
        return;
      }
      neuToast(messengerContext, '移除贴纸包失败: $error');
    }
  }

  Widget _buildPackStream(
    List<StickerPack> packs,
    Map<String, String> roomNames,
  ) {
    final account = ref.watch(activeUserIdProvider);
    final colors = context.neu;
    if (packs.isEmpty) {
      return Center(
        child: Text(
          widget.query.trim().isEmpty ? '当前房间没有可用贴纸包' : '没有匹配的贴纸包或贴纸',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      );
    }

    return Column(
      verticalDirection: widget.packStripAtBottom
          ? VerticalDirection.up
          : VerticalDirection.down,
      children: [
        SizedBox(
          height: widget.packStripAtBottom ? desktopPickerFooterHeight : 58,
          child: NotificationListener<OverscrollIndicatorNotification>(
            onNotification: (notification) {
              notification.disallowIndicator();
              return false;
            },
            child: ListView.separated(
              controller: _packStripController,
              padding: widget.packStripAtBottom
                  ? const EdgeInsets.all(desktopPickerGroupInset)
                  : const EdgeInsets.fromLTRB(10, 10, 10, 8),
              scrollDirection: Axis.horizontal,
              itemCount: packs.length,
              separatorBuilder: (_, _) => SizedBox(
                width: widget.packStripAtBottom ? desktopPickerGroupGap : 8,
              ),
              itemBuilder: (context, index) {
                final pack = packs[index];
                return _PackThumb(
                  desktop: widget.packStripAtBottom,
                  label: pack.title,
                  sticker: pack.stickers.isEmpty ? null : pack.stickers.first,
                  fallback: pack.accent,
                  activeIndex: _activePackIndex,
                  index: index,
                  onTap: () => _jumpToPack(index),
                );
              },
            ),
          ),
        ),
        Divider(height: 1, color: colors.hairline),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              final columns = _gridColumnsForWidth(constraints.maxWidth);
              final cellSize = math.max(
                1.0,
                (constraints.maxWidth - 16 - (columns - 1) * 4) / columns,
              );
              final headerExtent = _packHeaderExtent(context);
              _measureRows(packs, columns, cellSize, headerExtent);
              _paintBudget.poke();
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _updateActivePackByViewport();
              });
              final rows = _rows;
              return KeyedSubtree(
                key: _scrollViewportKey,
                child: NotificationListener<OverscrollIndicatorNotification>(
                  onNotification: (notification) {
                    notification.disallowIndicator();
                    return false;
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _handleScrollNotification,
                    child: CustomScrollView(
                      controller: widget.scrollController,
                      physics: const BouncingScrollPhysics(),
                      slivers: [
                        const SliverPadding(padding: EdgeInsets.only(top: 8)),
                        SliverVariedExtentList(
                          delegate: _StickerRowsDelegate(
                            childCount: rows.length,
                            totalExtent: _rowsExtent,
                            builder: (context, index) => _buildPackRow(
                              context,
                              rows[index],
                              packs,
                              columns,
                              cellSize,
                              roomNames,
                              account,
                            ),
                          ),
                          itemExtentBuilder: (index, _) {
                            final row = rows[index];
                            return switch (row) {
                              _PackHeaderRow() => headerExtent,
                              _PackStickerRow(:final last) =>
                                cellSize + (last ? 8 : 4),
                            };
                          },
                        ),
                        const SliverPadding(
                          padding: EdgeInsets.only(bottom: 10),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildPackRow(
    BuildContext context,
    _StickerRow row,
    List<StickerPack> packs,
    int columns,
    double cellSize,
    Map<String, String> roomNames,
    String? account,
  ) {
    switch (row) {
      case _PackHeaderRow(:final packIndex):
        return _buildPackHeader(context, packs[packIndex], packIndex, account);
      case _PackStickerRow(
        :final packIndex,
        :final start,
        :final end,
        :final last,
      ):
        final pack = packs[packIndex];
        final cacheWidth = _stickerCacheWidth(context, cellSize);
        return Padding(
          padding: EdgeInsets.fromLTRB(8, 0, 8, last ? 8 : 4),
          child: SizedBox(
            height: cellSize,
            child: Row(
              children: [
                for (var slot = 0; slot < columns; slot++) ...[
                  if (slot > 0) const SizedBox(width: 4),
                  Expanded(
                    child: slot < end - start
                        ? _buildStickerCell(
                            context,
                            pack,
                            start + slot,
                            roomNames,
                            cacheWidth,
                          )
                        : const SizedBox.shrink(),
                  ),
                ],
              ],
            ),
          ),
        );
    }
  }

  Widget _buildPackHeader(
    BuildContext context,
    StickerPack pack,
    int index,
    String? account,
  ) {
    final colors = context.neu;
    return Padding(
      key: _headerKeys[index],
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Row(
        children: [
          _ActivePackItem(
            activeIndex: _activePackIndex,
            index: index,
            builder: (context, active, _) => Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: active
                    ? colors.accent
                    : colors.textTertiary.withValues(alpha: 0.65),
                shape: BoxShape.circle,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: _ActivePackItem(
              activeIndex: _activePackIndex,
              index: index,
              builder: (context, active, _) => Text(
                pack.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  color: active ? colors.text : colors.textSecondary,
                ),
              ),
            ),
          ),
          if (account != null &&
              importedPackScope(pack, roomId: widget.roomId) != null)
            GestureDetector(
              onTap: () => unawaited(_removePack(context, pack, account)),
              child: Padding(
                padding: const EdgeInsets.only(left: 8),
                child: Icon(
                  Icons.remove_circle_outline,
                  size: 16,
                  color: colors.textTertiary,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStickerCell(
    BuildContext context,
    StickerPack pack,
    int index,
    Map<String, String> roomNames,
    int cacheWidth,
  ) {
    final sticker = pack.stickers[index];
    final stickerKey = _stickerKeyFor(sticker);
    final card = _StickerCard(
      key: stickerKey,
      sticker: sticker,
      cacheWidth: cacheWidth,
      paintBudget: _paintBudget,
      decodeLimiter: _decodeLimiter,
      onTap: () {
        _hideHoldPreview();
        final sourceRect = _globalRectFor(stickerKey);
        widget.onStickerSelected(sticker, sourceRect);
      },
      onLongPressStart: (_) => _showHoldPreview(sticker),
      onLongPressMoveUpdate: (details) =>
          _updateHoldPreviewAt(details.globalPosition),
      onLongPressEnd: (_) => _hideHoldPreview(),
      onLongPressCancel: _hideHoldPreview,
    );
    return widget.packStripAtBottom
        ? DesktopPickerPreview(
            preview: RemoteStickerPreview(
              sticker: sticker,
              cacheDimension: 256,
            ),
            name: sticker.shortcode == null
                ? sticker.body
                : ':${sticker.shortcode}:',
            details:
                '${sticker.body}\n${pack.title}\n${stickerPackSourceLabel(pack, roomNames)}',
            child: card,
          )
        : card;
  }

  /// Matches the decoded bitmap to the cell's device pixels. Decoding a large
  /// preview for every visible cell makes a fling upload far more pixels than
  /// the panel can ever show.
  int _stickerCacheWidth(BuildContext context, double cellSize) {
    final contentSize = math.max(1.0, cellSize - 8); // _StickerCard padding.
    final devicePixels = (contentSize * MediaQuery.devicePixelRatioOf(context))
        .ceil();
    return devicePixels.clamp(48, 256);
  }
}

/// Declares the exact extent of every row, so scroll extent and pack
/// navigation do not depend on estimates derived from the rows built so far.
class _StickerRowsDelegate extends SliverChildBuilderDelegate {
  _StickerRowsDelegate({
    required NullableIndexedWidgetBuilder builder,
    required int childCount,
    required this.totalExtent,
  }) : super(builder, childCount: childCount);

  final double totalExtent;

  @override
  double? estimateMaxScrollOffset(
    int firstIndex,
    int lastIndex,
    double leadingScrollOffset,
    double trailingScrollOffset,
  ) => totalExtent;
}

sealed class _StickerRow {
  const _StickerRow(this.packIndex);

  final int packIndex;
}

class _PackHeaderRow extends _StickerRow {
  const _PackHeaderRow(super.packIndex);
}

class _PackStickerRow extends _StickerRow {
  const _PackStickerRow(
    super.packIndex,
    this.start,
    this.end, {
    required this.last,
  });

  final int start;
  final int end;
  final bool last;
}

/// Rebuilds only when [index] starts or stops being the active pack, so a pack
/// boundary crossed while scrolling does not touch every header or thumbnail.
typedef _ActivePackItemBuilder = Widget Function(
  BuildContext context,
  bool active,
  Widget? child,
);

class _ActivePackItem extends StatefulWidget {
  final ValueListenable<int> activeIndex;
  final int index;
  final _ActivePackItemBuilder builder;
  final Widget? child;

  const _ActivePackItem({
    required this.activeIndex,
    required this.index,
    required this.builder,
    this.child,
  });

  @override
  State<_ActivePackItem> createState() => _ActivePackItemState();
}

class _ActivePackItemState extends State<_ActivePackItem> {
  late int _activeValue = widget.activeIndex.value;

  @override
  void initState() {
    super.initState();
    widget.activeIndex.addListener(_activeChanged);
  }

  @override
  void didUpdateWidget(covariant _ActivePackItem oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.activeIndex != widget.activeIndex) {
      oldWidget.activeIndex.removeListener(_activeChanged);
      widget.activeIndex.addListener(_activeChanged);
    }
    _activeValue = widget.activeIndex.value;
  }

  void _activeChanged() {
    final next = widget.activeIndex.value;
    if (next == _activeValue) return;
    final wasActive = _activeValue == widget.index;
    final isActive = next == widget.index;
    _activeValue = next;
    if (wasActive || isActive) setState(() {});
  }

  @override
  void dispose() {
    widget.activeIndex.removeListener(_activeChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(context, _activeValue == widget.index, widget.child);
}

class _PackThumb extends StatelessWidget {
  final String label;
  final bool desktop;
  final StickerItem? sticker;
  final String fallback;
  final ValueListenable<int> activeIndex;
  final int index;
  final VoidCallback onTap;

  const _PackThumb({
    required this.desktop,
    required this.label,
    required this.sticker,
    required this.fallback,
    required this.activeIndex,
    required this.index,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final preview = sticker == null
        ? Center(child: Text(fallback))
        : RemoteStickerPreview(
            sticker: sticker!,
            fallback: fallback,
            cacheDimension: 96,
          );
    if (desktop) {
      return _ActivePackItem(
        activeIndex: activeIndex,
        index: index,
        builder: (context, active, child) {
          return Semantics(
            selected: active,
            button: true,
            child: IconButton(
              tooltip: label,
              onPressed: onTap,
              isSelected: active,
              style: desktopPickerGroupButtonStyle(context, selected: active),
              icon: child ?? const SizedBox.shrink(),
            ),
          );
        },
        child: Padding(padding: const EdgeInsets.all(6), child: preview),
      );
    }
    return Tooltip(
      message: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(NeuRadius.button),
        onTap: onTap,
        child: _ActivePackItem(
          activeIndex: activeIndex,
          index: index,
          builder: (context, active, child) {
            return Semantics(
              selected: active,
              button: true,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                width: 40,
                height: 40,
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                  color: active ? colors.accentSoft : colors.card,
                  borderRadius: BorderRadius.circular(NeuRadius.button),
                  border: Border.all(
                    color: active
                        ? colors.accent.withValues(alpha: 0.5)
                        : colors.hairline,
                  ),
                ),
                child: child,
              ),
            );
          },
          child: ClipRRect(
            borderRadius: BorderRadius.circular(NeuRadius.tag),
            child: preview,
          ),
        ),
      ),
    );
  }
}

class _StickerCard extends StatelessWidget {
  final StickerItem sticker;
  final int? cacheWidth;
  final ImagePaintBudget? paintBudget;
  final ImageDecodeLimiter? decodeLimiter;
  final VoidCallback onTap;
  final GestureLongPressStartCallback onLongPressStart;
  final GestureLongPressMoveUpdateCallback onLongPressMoveUpdate;
  final GestureLongPressEndCallback onLongPressEnd;
  final VoidCallback onLongPressCancel;

  const _StickerCard({
    super.key,
    required this.sticker,
    this.cacheWidth,
    this.paintBudget,
    this.decodeLimiter,
    required this.onTap,
    required this.onLongPressStart,
    required this.onLongPressMoveUpdate,
    required this.onLongPressEnd,
    required this.onLongPressCancel,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    return GestureDetector(
      onTap: onTap,
      onLongPressStart: onLongPressStart,
      onLongPressMoveUpdate: onLongPressMoveUpdate,
      onLongPressEnd: onLongPressEnd,
      onLongPressCancel: onLongPressCancel,
      behavior: HitTestBehavior.opaque,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          borderRadius: BorderRadius.circular(NeuRadius.button),
          border: Border.all(color: colors.hairline, width: 0.6),
        ),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: AspectRatio(
            aspectRatio: sticker.aspectRatio,
            child: RemoteStickerPreview(
              sticker: sticker,
              cacheDimension: cacheWidth,
              paintBudget: paintBudget,
              decodeLimiter: decodeLimiter,
            ),
          ),
        ),
      ),
    );
  }
}
