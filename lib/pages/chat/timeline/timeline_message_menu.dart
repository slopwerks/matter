import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../../../src/rust/api/matrix.dart';
import '../../../theme/neu_colors.dart';
import '../../../theme/material_theme.dart';
import '../../../widgets/glass.dart';
import '../../../widgets/material_press.dart';

/// The message action keeps each skin's own menu presentation.
class _IconTextAction extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool destructive;

  const _IconTextAction({
    required this.icon,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final theme = Theme.of(context);
    final material = context.isMaterial;
    if (material) {
      return MaterialPress(
        builder: (states) => TextButton.icon(
          statesController: states,
          style: materialMessageMenuActionStyle(
            theme,
            destructive: destructive,
          ),
          onPressed: onTap,
          icon: Icon(icon, size: 22),
          label: Text(label),
        ),
      );
    }
    final color = destructive ? colors.error : null;
    final iconColor = color ?? colors.textSecondary;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(NeuRadius.tag),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: iconColor, size: 22),
            const SizedBox(height: 3),
            Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: color ?? colors.text,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A floating popover menu anchored near a long-pressed message bubble.
///
/// Renders as an [OverlayEntry] with a full-screen dismiss barrier. It measures
/// its own size on the first frame (off-screen, invisible), then repositions
/// itself above or below the bubble and fades in.
class TimelineMessageMenu extends StatefulWidget {
  final ChatMessage message;
  final bool isMe;
  final Rect? bubbleRect;
  final VoidCallback onClose;
  final VoidCallback onCopy;
  final VoidCallback? onSelectText;
  final VoidCallback onReply;

  /// Repeats the message content as a new event; null when not repeatable.
  final VoidCallback? onPlusOne;

  /// Adds the sticker pack behind a sticker message to the account.
  final VoidCallback? onAddStickerPack;
  final VoidCallback onForward;
  final VoidCallback onEdit;
  final VoidCallback onRecall;
  final bool canRedactOther;
  final VoidCallback? onReport;
  final bool? isPinned;
  final bool pinStateLoading;
  final VoidCallback? onPin;
  final void Function(String emoji) onReact;
  final VoidCallback onShowFullEmojiPicker;
  final VoidCallback? onViewReactions;
  final VoidCallback? onReadFullScreen;

  const TimelineMessageMenu({
    super.key,
    required this.message,
    required this.isMe,
    required this.bubbleRect,
    required this.onClose,
    required this.onCopy,
    this.onSelectText,
    required this.onReply,
    this.onPlusOne,
    this.onAddStickerPack,
    required this.onForward,
    required this.onEdit,
    required this.onRecall,
    this.canRedactOther = false,
    this.onReport,
    required this.isPinned,
    required this.pinStateLoading,
    required this.onPin,
    required this.onReact,
    required this.onShowFullEmojiPicker,
    this.onViewReactions,
    this.onReadFullScreen,
  });

  @override
  State<TimelineMessageMenu> createState() => TimelineMessageMenuState();
}

class TimelineMessageMenuState extends State<TimelineMessageMenu> {
  static const _quickEmojis = ['👍', '❤️', '😂', '😮', '😢', '🙏'];
  static const _gap = 8.0;

  final _menuKey = GlobalKey();
  final _viewportKey = GlobalKey();
  final _focusNode = FocusNode();
  double? _left;
  double? _top;
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _focusNode.requestFocus();
      _measureAndPosition();
    });
  }

  @override
  void dispose() {
    _focusNode.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant TimelineMessageMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pinStateLoading != widget.pinStateLoading) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _measureAndPosition(),
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_ready && context.isMaterial) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _measureAndPosition(),
      );
    }
  }

  void _measureAndPosition() {
    final ro = _menuKey.currentContext?.findRenderObject();
    if (ro is! RenderBox || !ro.hasSize) return;
    final pos = _resolvePosition(ro.size);
    if (mounted) {
      setState(() {
        _left = pos.left;
        _top = pos.top;
        _ready = true;
      });
    }
  }

  ({double left, double top}) _resolvePosition(Size size) {
    final mq = MediaQuery.of(context);
    final material = context.isMaterial;
    final viewport = _viewportKey.currentContext?.findRenderObject();
    final available = material && viewport is RenderBox && viewport.hasSize
        ? viewport.size
        : mq.size;
    final w = available.width;
    final h = available.height;
    final safe = mq.padding;
    final mLeft = safe.left + 8;
    final mRight = w - safe.right - 8;

    final b = widget.bubbleRect;
    final minTop = safe.top + _gap;
    final maxTop = (h - safe.bottom - _gap - size.height).clamp(
      minTop,
      double.infinity,
    );
    if (b == null) {
      final left = (w - size.width) / 2;
      return (
        left: left.clamp(mLeft, mRight - size.width),
        top: material ? (safe.top + 16).clamp(minTop, maxTop) : safe.top + 16,
      );
    }

    final spaceAbove = b.top - safe.top;
    final spaceBelow = h - b.bottom - safe.bottom;
    final placeAbove =
        spaceAbove >= size.height + _gap || spaceAbove >= spaceBelow;
    final top = placeAbove ? b.top - _gap - size.height : b.bottom + _gap;

    var left = widget.isMe ? b.right - size.width : b.left;
    if (left < mLeft) left = mLeft;
    if (left + size.width > mRight) left = mRight - size.width;
    if (left < mLeft) left = mLeft;

    return (left: left, top: material ? top.clamp(minTop, maxTop) : top);
  }

  /// Closes the menu, then runs the selected action.
  void _select(VoidCallback action) {
    widget.onClose();
    action();
  }

  Widget _buildEmojiRow() {
    final material = context.isMaterial;
    final more = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        borderRadius: material ? null : BorderRadius.circular(NeuRadius.tag),
        onTap: () => _select(widget.onShowFullEmojiPicker),
        child: Padding(
          padding: EdgeInsets.all(material ? 6 : 8),
          child: Icon(
            Icons.add_rounded,
            color: material
                ? Theme.of(context).colorScheme.onSurfaceVariant
                : context.neu.textTertiary,
            size: 22,
          ),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: _menuItems([
        ..._quickEmojis.map(_emojiButton),
        material ? Tooltip(message: '选择表情', child: more) : more,
      ]),
    );
  }

  Widget _emojiButton(String emoji) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: InkWell(
        borderRadius: context.isMaterial
            ? null
            : BorderRadius.circular(NeuRadius.tag),
        onTap: () => _select(() => widget.onReact(emoji)),
        child: Padding(
          padding: EdgeInsets.all(context.isMaterial ? 6 : 8),
          child: Text(emoji, style: const TextStyle(fontSize: 22)),
        ),
      ),
    );
  }

  Widget _buildActionRow() {
    final msg = widget.message;
    final isEvent = msg.msgType == MessageType.event;
    final isText = msg.msgType == MessageType.text;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 6),
      child: _menuItems([
        if (isText)
          _IconTextAction(
            icon: Icons.copy_rounded,
            label: '复制',
            onTap: () => _select(widget.onCopy),
          ),
        if (isText && widget.onSelectText != null)
          _IconTextAction(
            icon: Icons.text_fields_rounded,
            label: '选择文字',
            onTap: () => _select(widget.onSelectText!),
          ),
        if (widget.onReadFullScreen != null)
          _IconTextAction(
            icon: Icons.article_outlined,
            label: '全屏阅读',
            onTap: () => _select(widget.onReadFullScreen!),
          ),
        _IconTextAction(
          icon: Icons.reply_rounded,
          label: '回复',
          onTap: () => _select(widget.onReply),
        ),
        if (widget.onPlusOne != null)
          _IconTextAction(
            icon: Icons.plus_one_rounded,
            label: '+1',
            onTap: () => _select(widget.onPlusOne!),
          ),
        if (widget.onAddStickerPack != null)
          _IconTextAction(
            icon: Icons.emoji_emotions_outlined,
            label: '添加贴纸包',
            onTap: () => _select(widget.onAddStickerPack!),
          ),
        if (!isEvent && widget.onViewReactions != null)
          _IconTextAction(
            icon: Icons.people_outline_rounded,
            label: '回应详情',
            onTap: () => _select(widget.onViewReactions!),
          ),
        if (!isEvent)
          _IconTextAction(
            icon: Icons.forward_rounded,
            label: '转发',
            onTap: () => _select(widget.onForward),
          ),
        if (!isEvent && widget.onPin != null)
          _IconTextAction(
            icon: widget.isPinned!
                ? Icons.push_pin_rounded
                : Icons.push_pin_outlined,
            label: widget.isPinned! ? '取消置顶' : '置顶',
            onTap: () => _select(widget.onPin!),
          ),
        if (!isEvent && widget.pinStateLoading)
          context.isMaterial
              ? TextButton.icon(
                  onPressed: null,
                  style: materialMessageMenuActionStyle(Theme.of(context)),
                  icon: const SizedBox.square(
                    dimension: 16,
                    child: CircularProgressIndicator(strokeWidth: 1.6),
                  ),
                  label: const Text('正在读取置顶状态'),
                )
              : SizedBox(
                  width: 56,
                  height: 48,
                  child: Center(
                    child: SizedBox.square(
                      dimension: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: context.isMaterial
                            ? null
                            : context.neu.textTertiary,
                      ),
                    ),
                  ),
                ),
        if (widget.isMe && isText)
          _IconTextAction(
            icon: Icons.edit_outlined,
            label: '编辑',
            onTap: () => _select(widget.onEdit),
          ),
        if (!widget.isMe && !isEvent && widget.onReport != null)
          _IconTextAction(
            icon: Icons.flag_outlined,
            label: '举报',
            destructive: true,
            onTap: () => _select(widget.onReport!),
          ),
        if (widget.isMe || (!isEvent && widget.canRedactOther))
          _IconTextAction(
            icon: Icons.delete_outline_rounded,
            label: widget.isMe ? '撤回' : '删除',
            destructive: true,
            onTap: () => _select(widget.onRecall),
          ),
      ], vertical: true),
    );
  }

  Widget _menuItems(List<Widget> children, {bool vertical = false}) =>
      context.isMaterial
      ? vertical
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              )
            : Wrap(children: children)
      : SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(mainAxisSize: MainAxisSize.min, children: children),
        );

  Widget _buildMenu(BoxConstraints viewport) {
    final isEvent = widget.message.msgType == MessageType.event;
    final material = context.isMaterial;
    final body = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (!isEvent) _buildEmojiRow(),
        if (!isEvent)
          Divider(color: material ? null : context.neu.hairline, height: 0.5),
        _buildActionRow(),
      ],
    );
    if (material) {
      final theme = Theme.of(context);
      final menu = theme.popupMenuTheme;
      final safe = MediaQuery.paddingOf(context);
      return ConstrainedBox(
        key: _menuKey,
        constraints: BoxConstraints(
          maxWidth: (viewport.maxWidth - safe.horizontal - 2 * _gap).clamp(
            0.0,
            materialMessageMenuMaxWidth,
          ),
          maxHeight: (viewport.maxHeight - safe.vertical - 2 * _gap).clamp(
            0.0,
            double.infinity,
          ),
        ),
        child: Material(
          color: menu.color ?? theme.colorScheme.surfaceContainerHigh,
          elevation: menu.elevation ?? 0,
          shape: menu.shape,
          surfaceTintColor: menu.surfaceTintColor,
          clipBehavior: Clip.antiAlias,
          child: SingleChildScrollView(child: body),
        ),
      );
    }
    return Material(
      type: MaterialType.transparency,
      child: GlassPanel(
        key: _menuKey,
        radius: NeuRadius.surface,
        padding: EdgeInsets.zero,
        child: body,
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      LayoutBuilder(builder: (context, viewport) => _buildOverlay(viewport));

  Widget _buildOverlay(BoxConstraints viewport) {
    return Focus(
      focusNode: _focusNode,
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.escape) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) widget.onClose();
        return KeyEventResult.handled;
      },
      child: Stack(
        key: _viewportKey,
        children: [
          // Full-screen dismiss barrier.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.onClose,
              child: const SizedBox.expand(),
            ),
          ),
          Positioned(
            left: _left ?? 0,
            top: _top ?? 0,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: _ready ? 1 : 0),
              duration: const Duration(milliseconds: 90),
              curve: Curves.easeOutCubic,
              builder: (_, v, child) => Opacity(
                opacity: v,
                child: Transform.scale(
                  scale: 0.88 + 0.12 * v,
                  alignment: widget.isMe
                      ? Alignment.centerRight
                      : Alignment.centerLeft,
                  child: child,
                ),
              ),
              child: _buildMenu(viewport),
            ),
          ),
        ],
      ),
    );
  }
}
