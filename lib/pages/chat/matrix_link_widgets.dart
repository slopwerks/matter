import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../features/matrix_html/matrix_link_preview.dart';
import '../../features/matrix_html/matrix_link_router.dart';
import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../providers/interaction_mode_provider.dart';
import '../../providers/navigation_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/material_theme.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/glass.dart';
import '../../widgets/material_list_detail.dart';
import '../../widgets/sheets.dart';
import 'chat_detail_page.dart';
import 'message_text.dart';
import 'space_detail_page.dart';
import 'timeline/timeline_bubble_frame.dart' show outgoingBubbleForeground;

/// Builds an inline entity pill [InlineSpan] for room, space, and event links.
InlineSpan buildMatrixInlineLinkSpan({
  required MatrixLinkTarget target,
  required String displayText,
  required TextStyle style,
  required Color accentColor,
  String? currentRoomId,
  Map<String, rust.Contact> membersById = const {},
  Map<String, rust.ChatMessage> messageIndex = const {},
  Map<String, String> mentionDisplayNames = const {},
  ValueChanged<String>? onMessageJumpRequested,
  MessageMentionTapHandler? onMentionTap,
}) {
  return WidgetSpan(
    alignment: PlaceholderAlignment.middle,
    child: SelectionContainer.disabled(
      child: MatrixInlineEntityChip(
        target: target,
        displayText: displayText,
        style: style,
        accentColor: accentColor,
        currentRoomId: currentRoomId,
        membersById: membersById,
        messageIndex: messageIndex,
        mentionDisplayNames: mentionDisplayNames,
        onMessageJumpRequested: onMessageJumpRequested,
        onMentionTap: onMentionTap,
      ),
    ),
  );
}

/// Compact inline pill rendered inside mixed-text messages for Matrix links.
class MatrixInlineEntityChip extends ConsumerWidget {
  final MatrixLinkTarget target;
  final String displayText;
  final TextStyle style;
  final Color accentColor;
  final String? currentRoomId;
  final Map<String, rust.Contact> membersById;
  final Map<String, rust.ChatMessage> messageIndex;
  final Map<String, String> mentionDisplayNames;
  final ValueChanged<String>? onMessageJumpRequested;
  final MessageMentionTapHandler? onMentionTap;

  const MatrixInlineEntityChip({
    super.key,
    required this.target,
    required this.displayText,
    required this.style,
    required this.accentColor,
    this.currentRoomId,
    this.membersById = const {},
    this.messageIndex = const {},
    this.mentionDisplayNames = const {},
    this.onMessageJumpRequested,
    this.onMentionTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final previewAsync = target is MatrixUserLinkTarget
        ? const AsyncData<rust.DirectoryRoom?>(null)
        : ref.watch(matrixRoomPreviewProvider(target));
    final room = previewAsync.asData?.value;
    final label = _resolveChipLabel(room);
    final icon = _kindIcon(target, isSpace: room?.isSpace ?? false);
    final avatarUrl = room?.avatarUrl;
    final chipFontSize = ((style.fontSize ?? 15) * 0.92).clamp(12.0, 18.0);

    final chip = Container(
      constraints: const BoxConstraints(maxWidth: 230),
      margin: const EdgeInsets.symmetric(horizontal: 1),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
      decoration: BoxDecoration(
        color: accentColor.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (avatarUrl != null && avatarUrl.isNotEmpty)
            AppAvatar(
              url: avatarUrl,
              fallback: label,
              size: 15,
              radius: 4,
              materialRadius: 4,
            )
          else
            Icon(icon, size: 13.5, color: accentColor),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: style.copyWith(
                fontSize: chipFontSize,
                height: 1.25,
                color: accentColor,
                fontWeight: FontWeight.w700,
                decoration: TextDecoration.none,
              ),
            ),
          ),
        ],
      ),
    );

    return MatrixLinkInteraction(
      target: target,
      currentRoomId: currentRoomId,
      membersById: membersById,
      messageIndex: messageIndex,
      mentionDisplayNames: mentionDisplayNames,
      onMessageJumpRequested: onMessageJumpRequested,
      onMentionTap: onMentionTap,
      child: chip,
    );
  }

  String _resolveChipLabel(rust.DirectoryRoom? room) {
    if (target case MatrixUserLinkTarget(:final userId)) {
      return matrixMentionLabel(userId, mentionDisplayNames[userId]);
    }
    final roomName = room?.name?.trim();
    if (roomName != null && roomName.isNotEmpty) {
      return target is MatrixEventLinkTarget ? '$roomName · 消息' : roomName;
    }
    final alias = room?.alias?.trim();
    if (alias != null && alias.isNotEmpty) {
      return target is MatrixEventLinkTarget ? '$alias · 消息' : alias;
    }
    final trimmed = displayText.trim();
    if (trimmed.isNotEmpty && !_looksLikeRawMatrixUrl(trimmed)) {
      return trimmed;
    }
    return target.fallbackLabel;
  }
}

/// Rich card rendered when a message consists solely of a Matrix link.
class MatrixLinkCard extends ConsumerWidget {
  final MatrixLinkTarget target;
  final String? label;
  final bool isMe;
  final double width;
  final String? currentRoomId;
  final Map<String, rust.Contact> membersById;
  final Map<String, rust.ChatMessage> messageIndex;
  final Map<String, String> mentionDisplayNames;
  final ValueChanged<String>? onMessageJumpRequested;
  final MessageMentionTapHandler? onMentionTap;

  const MatrixLinkCard({
    super.key,
    required this.target,
    this.label,
    required this.isMe,
    required this.width,
    this.currentRoomId,
    this.membersById = const {},
    this.messageIndex = const {},
    this.mentionDisplayNames = const {},
    this.onMessageJumpRequested,
    this.onMentionTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final previewAsync = target is MatrixUserLinkTarget
        ? const AsyncData<rust.DirectoryRoom?>(null)
        : ref.watch(matrixRoomPreviewProvider(target));
    final room = previewAsync.asData?.value;
    final isLoading = previewAsync.isLoading && room == null;
    final info = _resolveMatrixEntityInfo(
      target: target,
      room: room,
      loading: isLoading,
      membersById: membersById,
      messageIndex: messageIndex,
      mentionDisplayNames: mentionDisplayNames,
      labelOverride: label,
    );

    final colors = context.neu;
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final style = context.isMaterial
        ? materialTimelinePreviewStyle(theme)
        : null;
    final background = isMe
        ? Colors.white.withValues(alpha: 0.14)
        : colors.base.withValues(alpha: 0.55);
    final border = isMe
        ? Colors.white.withValues(alpha: 0.16)
        : colors.hairline;
    final titleColor =
        style?.foreground ??
        (isMe ? outgoingBubbleForeground(context) : colors.text);
    final secondaryColor =
        style?.supporting ??
        (isMe
            ? outgoingBubbleForeground(context).withValues(alpha: 0.74)
            : colors.textTertiary);
    final accentColor =
        style?.accent ??
        (isMe
            ? outgoingBubbleForeground(context).withValues(alpha: 0.92)
            : colors.accent);
    final radius = style?.radius ?? BorderRadius.circular(NeuRadius.tag);

    final leading = _buildLeadingAvatar(
      context,
      info: info,
      accentColor: accentColor,
      size: 44,
    );

    final cardBody = Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          leading,
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        info.kindLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: textTheme.labelSmall?.copyWith(
                          color: accentColor,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    if (info.statusLabel != null) ...[
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1.5,
                        ),
                        decoration: BoxDecoration(
                          color: accentColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          info.statusLabel!,
                          style: textTheme.labelSmall?.copyWith(
                            color: accentColor,
                            fontWeight: FontWeight.w600,
                            fontSize: 10.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  info.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: textTheme.titleSmall?.copyWith(
                    color: titleColor,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                  ),
                ),
                if (info.subtitle != null && info.subtitle!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    info.subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: secondaryColor,
                      height: 1.3,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 6),
          Icon(Icons.chevron_right_rounded, size: 18, color: secondaryColor),
        ],
      ),
    );

    final framed = style == null
        ? Container(
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              color: background,
              borderRadius: radius,
              border: Border.all(color: border),
            ),
            child: cardBody,
          )
        : Material(
            color: style.fill,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: cardBody,
          );

    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: math.min(width, 220),
        maxWidth: width,
      ),
      child: MatrixLinkInteraction(
        target: target,
        currentRoomId: currentRoomId,
        membersById: membersById,
        messageIndex: messageIndex,
        mentionDisplayNames: mentionDisplayNames,
        onMessageJumpRequested: onMessageJumpRequested,
        onMentionTap: onMentionTap,
        child: framed,
      ),
    );
  }
}

/// Handles tap entry/confirmation, desktop hover overlay preview, and touch
/// long-press bottom-sheet preview for any Matrix entity widget.
class MatrixLinkInteraction extends ConsumerStatefulWidget {
  final MatrixLinkTarget target;
  final Widget child;
  final String? currentRoomId;
  final Map<String, rust.Contact> membersById;
  final Map<String, rust.ChatMessage> messageIndex;
  final Map<String, String> mentionDisplayNames;
  final ValueChanged<String>? onMessageJumpRequested;
  final MessageMentionTapHandler? onMentionTap;

  const MatrixLinkInteraction({
    super.key,
    required this.target,
    required this.child,
    this.currentRoomId,
    this.membersById = const {},
    this.messageIndex = const {},
    this.mentionDisplayNames = const {},
    this.onMessageJumpRequested,
    this.onMentionTap,
  });

  @override
  ConsumerState<MatrixLinkInteraction> createState() =>
      _MatrixLinkInteractionState();
}

class _MatrixLinkInteractionState extends ConsumerState<MatrixLinkInteraction> {
  Timer? _hoverOpenTimer;
  Timer? _hoverCloseTimer;
  OverlayEntry? _hoverOverlay;
  bool _pointerInAnchor = false;
  bool _pointerInOverlay = false;

  @override
  void dispose() {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _removeHoverOverlay();
    super.dispose();
  }

  void _removeHoverOverlay() {
    _hoverOverlay?.remove();
    _hoverOverlay = null;
  }

  void _scheduleOpenHover() {
    _hoverCloseTimer?.cancel();
    if (_hoverOverlay != null || _hoverOpenTimer?.isActive == true) return;
    _hoverOpenTimer = Timer(const Duration(milliseconds: 280), () {
      if (!mounted || !_pointerInAnchor) return;
      _showHoverOverlay();
    });
  }

  void _scheduleCloseHover() {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _hoverCloseTimer = Timer(const Duration(milliseconds: 160), () {
      if (_pointerInAnchor || _pointerInOverlay) return;
      _removeHoverOverlay();
    });
  }

  void _showHoverOverlay() {
    if (_hoverOverlay != null) return;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    final renderBox = context.findRenderObject() as RenderBox?;
    if (overlay == null || renderBox == null || !renderBox.hasSize) return;

    final overlayBox = overlay.context.findRenderObject() as RenderBox?;
    final anchorRect =
        renderBox.localToGlobal(Offset.zero, ancestor: overlayBox) &
        renderBox.size;
    const cardWidth = 304.0;
    const estimatedHeight = 168.0;
    const margin = 12.0;

    late OverlayEntry entry;
    entry = OverlayEntry(
      builder: (overlayContext) => LayoutBuilder(
        builder: (layoutContext, viewport) {
          final maxLeft = math.max(
            margin,
            viewport.maxWidth - cardWidth - margin,
          );
          final preferredLeft =
              anchorRect.left + cardWidth <= viewport.maxWidth - margin
              ? anchorRect.left
              : anchorRect.right - cardWidth;
          final left = preferredLeft.clamp(margin, maxLeft).toDouble();
          final showBelow =
              anchorRect.bottom + 8 + estimatedHeight <=
              viewport.maxHeight - margin;
          final top = showBelow
              ? anchorRect.bottom + 8
              : math.max(margin, anchorRect.top - estimatedHeight - 8);

          return Stack(
            children: [
              Positioned(
                left: left,
                top: top,
                width: cardWidth,
                child: MouseRegion(
                  onEnter: (_) {
                    _pointerInOverlay = true;
                    _hoverCloseTimer?.cancel();
                  },
                  onExit: (_) {
                    _pointerInOverlay = false;
                    _scheduleCloseHover();
                  },
                  child: _MatrixHoverPreviewCard(
                    target: widget.target,
                    membersById: widget.membersById,
                    messageIndex: widget.messageIndex,
                    mentionDisplayNames: widget.mentionDisplayNames,
                    onPrimaryAction: () {
                      _removeHoverOverlay();
                      unawaited(_handleTap());
                    },
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
    overlay.insert(entry);
    _hoverOverlay = entry;
  }

  Future<void> _handleTap() async {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _removeHoverOverlay();

    final target = widget.target;
    if (target is MatrixUserLinkTarget) {
      if (widget.onMentionTap != null) {
        widget.onMentionTap!(target.userId);
        return;
      }
      await _showUserPreviewModal(
        context,
        userId: target.userId,
        member: widget.membersById[target.userId],
        mentionDisplayName: widget.mentionDisplayNames[target.userId],
      );
      return;
    }

    if (target is MatrixEventLinkTarget &&
        target.roomIdOrAlias == widget.currentRoomId &&
        widget.onMessageJumpRequested != null) {
      widget.onMessageJumpRequested!(target.eventId);
      return;
    }

    rust.DirectoryRoom? preview = ref
        .read(matrixRoomPreviewProvider(target))
        .asData
        ?.value;

    if (target is MatrixEventLinkTarget &&
        preview != null &&
        preview.id == widget.currentRoomId &&
        widget.onMessageJumpRequested != null) {
      widget.onMessageJumpRequested!(target.eventId);
      return;
    }

    if (preview != null && preview.state == 'joined') {
      final eventId = target is MatrixEventLinkTarget ? target.eventId : null;
      await _navigateToRoom(context, ref, room: preview, messageId: eventId);
      return;
    }

    await showMatrixRoomPreviewModal(
      context,
      ref,
      target: target,
      currentRoomId: widget.currentRoomId,
      membersById: widget.membersById,
      messageIndex: widget.messageIndex,
      mentionDisplayNames: widget.mentionDisplayNames,
      onMessageJumpRequested: widget.onMessageJumpRequested,
      onMentionTap: widget.onMentionTap,
    );
  }

  Future<void> _handleLongPress() async {
    _hoverOpenTimer?.cancel();
    _hoverCloseTimer?.cancel();
    _removeHoverOverlay();

    await showMatrixRoomPreviewModal(
      context,
      ref,
      target: widget.target,
      currentRoomId: widget.currentRoomId,
      membersById: widget.membersById,
      messageIndex: widget.messageIndex,
      mentionDisplayNames: widget.mentionDisplayNames,
      onMessageJumpRequested: widget.onMessageJumpRequested,
      onMentionTap: widget.onMentionTap,
      includeCopyLink: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final usesKeyboardMouse = ref
        .watch(interactionModeProvider)
        .usesKeyboardMouse(Theme.of(context).platform);

    final tappable = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => unawaited(_handleTap()),
      onLongPress: usesKeyboardMouse
          ? null
          : () => unawaited(_handleLongPress()),
      child: widget.child,
    );

    if (!usesKeyboardMouse) {
      return tappable;
    }

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) {
        _pointerInAnchor = true;
        _scheduleOpenHover();
      },
      onExit: (_) {
        _pointerInAnchor = false;
        _scheduleCloseHover();
      },
      child: tappable,
    );
  }
}

class _MatrixHoverPreviewCard extends ConsumerWidget {
  final MatrixLinkTarget target;
  final Map<String, rust.Contact> membersById;
  final Map<String, rust.ChatMessage> messageIndex;
  final Map<String, String> mentionDisplayNames;
  final VoidCallback onPrimaryAction;

  const _MatrixHoverPreviewCard({
    required this.target,
    required this.membersById,
    required this.messageIndex,
    required this.mentionDisplayNames,
    required this.onPrimaryAction,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final previewAsync = target is MatrixUserLinkTarget
        ? const AsyncData<rust.DirectoryRoom?>(null)
        : ref.watch(matrixRoomPreviewProvider(target));
    final room = previewAsync.asData?.value;
    final info = _resolveMatrixEntityInfo(
      target: target,
      room: room,
      loading: previewAsync.isLoading && room == null,
      membersById: membersById,
      messageIndex: messageIndex,
      mentionDisplayNames: mentionDisplayNames,
    );
    final colors = context.neu;
    final theme = Theme.of(context);
    final material = context.isMaterial;

    final body = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildLeadingAvatar(
              context,
              info: info,
              accentColor: colors.accent,
              size: 40,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        info.kindLabel,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colors.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (info.statusLabel != null) ...[
                        const SizedBox(width: 6),
                        Text(
                          '· ${info.statusLabel}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colors.textTertiary,
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    info.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (info.subtitle != null && info.subtitle!.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            info.subtitle!,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
              height: 1.35,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            FilledButton.tonal(
              onPressed: onPrimaryAction,
              child: Text(info.hoverActionLabel),
            ),
          ],
        ),
      ],
    );

    if (material) {
      return Material(
        elevation: 6,
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: Padding(padding: const EdgeInsets.all(14), child: body),
      );
    }
    return Material(
      color: Colors.transparent,
      child: GlassPanel(
        radius: NeuRadius.nav,
        padding: const EdgeInsets.all(14),
        child: body,
      ),
    );
  }
}

/// Shows a preview + join/enter confirmation modal (bottom sheet on touch,
/// dialog on desktop/pointer input).
Future<void> showMatrixRoomPreviewModal(
  BuildContext context,
  WidgetRef ref, {
  required MatrixLinkTarget target,
  String? currentRoomId,
  Map<String, rust.Contact> membersById = const {},
  Map<String, rust.ChatMessage> messageIndex = const {},
  Map<String, String> mentionDisplayNames = const {},
  ValueChanged<String>? onMessageJumpRequested,
  MessageMentionTapHandler? onMentionTap,
  bool includeCopyLink = false,
}) async {
  if (target is MatrixUserLinkTarget && !includeCopyLink) {
    if (onMentionTap != null) {
      onMentionTap(target.userId);
      return;
    }
    await _showUserPreviewModal(
      context,
      userId: target.userId,
      member: membersById[target.userId],
      mentionDisplayName: mentionDisplayNames[target.userId],
    );
    return;
  }

  final usesKeyboardMouse = ref
      .read(interactionModeProvider)
      .usesKeyboardMouse(Theme.of(context).platform);

  if (usesKeyboardMouse) {
    await showDialog<void>(
      context: context,
      builder: (modalContext) {
        final content = _MatrixPreviewConfirmBody(
          target: target,
          currentRoomId: currentRoomId,
          membersById: membersById,
          messageIndex: messageIndex,
          mentionDisplayNames: mentionDisplayNames,
          onMessageJumpRequested: onMessageJumpRequested,
          onMentionTap: onMentionTap,
          includeCopyLink: includeCopyLink,
          onClose: () => Navigator.of(modalContext).pop(),
        );
        if (modalContext.isMaterial) {
          return Dialog(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 400),
              child: Padding(padding: const EdgeInsets.all(20), child: content),
            ),
          );
        }
        return Dialog(
          backgroundColor: Colors.transparent,
          elevation: 0,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: GlassPanel(
              radius: NeuRadius.nav,
              padding: const EdgeInsets.all(20),
              child: content,
            ),
          ),
        );
      },
    );
    return;
  }

  await showNeuSheet<void>(
    context: context,
    child: Builder(
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: _MatrixPreviewConfirmBody(
          target: target,
          currentRoomId: currentRoomId,
          membersById: membersById,
          messageIndex: messageIndex,
          mentionDisplayNames: mentionDisplayNames,
          onMessageJumpRequested: onMessageJumpRequested,
          onMentionTap: onMentionTap,
          includeCopyLink: includeCopyLink,
          onClose: () => Navigator.of(sheetContext).pop(),
        ),
      ),
    ),
  );
}

class _MatrixPreviewConfirmBody extends ConsumerStatefulWidget {
  final MatrixLinkTarget target;
  final String? currentRoomId;
  final Map<String, rust.Contact> membersById;
  final Map<String, rust.ChatMessage> messageIndex;
  final Map<String, String> mentionDisplayNames;
  final ValueChanged<String>? onMessageJumpRequested;
  final MessageMentionTapHandler? onMentionTap;
  final bool includeCopyLink;
  final VoidCallback onClose;

  const _MatrixPreviewConfirmBody({
    required this.target,
    required this.currentRoomId,
    required this.membersById,
    required this.messageIndex,
    required this.mentionDisplayNames,
    required this.onMessageJumpRequested,
    required this.onMentionTap,
    required this.includeCopyLink,
    required this.onClose,
  });

  @override
  ConsumerState<_MatrixPreviewConfirmBody> createState() =>
      _MatrixPreviewConfirmBodyState();
}

class _MatrixPreviewConfirmBodyState
    extends ConsumerState<_MatrixPreviewConfirmBody> {
  bool _submitting = false;
  String? _actionError;

  Future<void> _onPrimaryPressed(rust.DirectoryRoom? room) async {
    final target = widget.target;
    if (target is MatrixUserLinkTarget) {
      widget.onClose();
      if (widget.onMentionTap != null) {
        widget.onMentionTap!(target.userId);
      } else {
        await _showUserPreviewModal(
          context,
          userId: target.userId,
          member: widget.membersById[target.userId],
          mentionDisplayName: widget.mentionDisplayNames[target.userId],
        );
      }
      return;
    }

    if (target is MatrixEventLinkTarget &&
        (target.roomIdOrAlias == widget.currentRoomId ||
            room?.id == widget.currentRoomId) &&
        widget.onMessageJumpRequested != null) {
      widget.onClose();
      widget.onMessageJumpRequested!(target.eventId);
      return;
    }

    if (room == null) return;

    final eventId = target is MatrixEventLinkTarget ? target.eventId : null;
    if (room.state == 'joined') {
      final navContext =
          Overlay.maybeOf(context, rootOverlay: true)?.context ?? context;
      widget.onClose();
      if (navContext.mounted) {
        await _navigateToRoom(navContext, ref, room: room, messageId: eventId);
      }
      return;
    }

    final accountUserId = ref.read(activeUserIdProvider);
    if (accountUserId == null || accountUserId.isEmpty) {
      setState(() => _actionError = '请先登录账号');
      return;
    }

    final knock =
        room.state != 'invited' &&
        (room.joinRule == 'knock' || room.joinRule == 'knock_restricted');
    setState(() {
      _submitting = true;
      _actionError = null;
    });
    try {
      await ref.read(matrixRoomEnterProvider)(
        accountUserId: accountUserId,
        roomId: room.id,
        via: room.via,
        knock: knock,
      );
      MatrixLinkPreviewRepository.invalidateRoom(accountUserId, room.id);
      if (room.alias != null) {
        MatrixLinkPreviewRepository.invalidateRoom(accountUserId, room.alias!);
      }
      if (target is MatrixRoomLinkTarget) {
        MatrixLinkPreviewRepository.invalidateRoom(
          accountUserId,
          target.roomIdOrAlias,
        );
      } else if (target is MatrixEventLinkTarget) {
        MatrixLinkPreviewRepository.invalidateRoom(
          accountUserId,
          target.roomIdOrAlias,
        );
      }
      ref.invalidate(matrixRoomPreviewProvider(target));
      ref.invalidate(allChatRoomsProvider);
      ref.invalidate(allUngroupedRoomsProvider);
      ref.invalidate(spacesProvider);
      ref.invalidate(searchRoomsProvider);

      if (!mounted) return;
      final navContext =
          Overlay.maybeOf(context, rootOverlay: true)?.context ?? context;
      widget.onClose();
      if (knock) {
        if (navContext.mounted) {
          ScaffoldMessenger.of(navContext)
              .showSnackBar(const SnackBar(content: Text('已发送加入申请')));
        }
        return;
      }
      if (navContext.mounted) {
        await _navigateToRoom(
          navContext,
          ref,
          room: rust.DirectoryRoom(
            id: room.id,
            name: room.name,
            alias: room.alias,
            topic: room.topic,
            avatarUrl: room.avatarUrl,
            isSpace: room.isSpace,
            state: 'joined',
            joinRule: room.joinRule,
            via: room.via,
          ),
          messageId: eventId,
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _actionError = error.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final previewAsync = widget.target is MatrixUserLinkTarget
        ? const AsyncData<rust.DirectoryRoom?>(null)
        : ref.watch(matrixRoomPreviewProvider(widget.target));
    final room = previewAsync.asData?.value;
    final loading = previewAsync.isLoading && room == null;
    final loadError = previewAsync.hasError
        ? previewAsync.error.toString()
        : null;

    final info = _resolveMatrixEntityInfo(
      target: widget.target,
      room: room,
      loading: loading,
      membersById: widget.membersById,
      messageIndex: widget.messageIndex,
      mentionDisplayNames: widget.mentionDisplayNames,
    );
    final colors = context.neu;
    final theme = Theme.of(context);

    final actionSpec = _resolveModalAction(
      target: widget.target,
      room: room,
      loading: loading,
      submitting: _submitting,
      currentRoomId: widget.currentRoomId,
    );

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            _buildLeadingAvatar(
              context,
              info: info,
              accentColor: colors.accent,
              size: 52,
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Text(
                        info.kindLabel,
                        style: theme.textTheme.labelMedium?.copyWith(
                          color: colors.accent,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (info.statusLabel != null) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: colors.accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            info.statusLabel!,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colors.accent,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    info.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        SelectableText(
          info.identifierLabel,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.textTertiary,
          ),
        ),
        if (info.subtitle != null &&
            info.subtitle!.isNotEmpty &&
            info.subtitle != info.identifierLabel) ...[
          const SizedBox(height: 8),
          Text(
            info.subtitle!,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.textSecondary,
              height: 1.4,
            ),
          ),
        ],
        if (loading) ...[
          const SizedBox(height: 12),
          const LinearProgressIndicator(minHeight: 2),
        ],
        if (loadError != null || _actionError != null) ...[
          const SizedBox(height: 10),
          Text(
            _actionError ?? loadError!,
            style: theme.textTheme.bodySmall?.copyWith(color: colors.error),
          ),
        ],
        const SizedBox(height: 18),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            if (widget.includeCopyLink) ...[
              TextButton(
                onPressed: () {
                  Clipboard.setData(
                    ClipboardData(text: widget.target.uri.toString()),
                  );
                  widget.onClose();
                  ScaffoldMessenger.of(context)
                      .showSnackBar(const SnackBar(content: Text('已复制链接')));
                },
                child: const Text('复制链接'),
              ),
              const SizedBox(width: 4),
            ],
            TextButton(onPressed: widget.onClose, child: const Text('关闭')),
            const SizedBox(width: 8),
            FilledButton(
              onPressed: actionSpec.enabled
                  ? () => unawaited(_onPrimaryPressed(room))
                  : null,
              child: Text(actionSpec.label),
            ),
          ],
        ),
      ],
    );
  }
}

Future<void> _navigateToRoom(
  BuildContext context,
  WidgetRef ref, {
  required rust.DirectoryRoom room,
  String? messageId,
}) async {
  final name = room.name?.trim().isNotEmpty == true
      ? room.name!.trim()
      : room.alias?.trim().isNotEmpty == true
      ? room.alias!.trim()
      : room.id;

  if (room.isSpace) {
    await MaterialListDetail.push(
      context,
      MaterialPageRoute<void>(
        builder: (_) => SpaceDetailPage(
          space: rust.Space(id: room.id, name: name, avatarUrl: room.avatarUrl),
        ),
      ),
    );
    return;
  }

  final cached = ref
      .read(allChatRoomsProvider)
      .asData
      ?.value
      .where((r) => r.id == room.id)
      .firstOrNull;
  final destination =
      cached ??
      rust.ChatRoom(
        id: room.id,
        name: name,
        avatarUrl: room.avatarUrl,
        lastMessage: '',
        lastMessageTime: '',
        lastEventId: '',
        unreadCount: 0,
        isMarkedUnread: false,
        roomType: 'group',
        isEncrypted: false,
        isMuted: false,
        roomState: room.state,
      );

  if (ref
          .read(desktopRoomNavigationProvider)
          .open
          ?.call(destination, messageId: messageId) ??
      false) {
    return;
  }

  await MaterialListDetail.push(
    context,
    MaterialPageRoute<void>(
      builder: (_) => ChatDetailPage(
        roomId: room.id,
        roomName: name,
        avatarUrl: room.avatarUrl,
        isDm: cached?.roomType == 'dm',
        initialMessageId: messageId,
      ),
    ),
  );
}

Future<void> _showUserPreviewModal(
  BuildContext context, {
  required String userId,
  rust.Contact? member,
  String? mentionDisplayName,
}) async {
  final rawName = member?.name.trim() ?? mentionDisplayName?.trim();
  final displayName = rawName == null || rawName.isEmpty ? userId : rawName;
  await showDialog<void>(
    context: context,
    builder: (dialogContext) {
      final theme = Theme.of(dialogContext);
      final profile = Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppAvatar(
            fallback: displayName,
            size: 64,
            radius: 20,
            url: member?.avatarUrl,
          ),
          const SizedBox(height: 14),
          Text(
            displayName,
            textAlign: TextAlign.center,
            style: theme.textTheme.titleLarge,
          ),
          const SizedBox(height: 5),
          SelectableText(
            userId,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium,
          ),
        ],
      );
      final close = TextButton(
        onPressed: () => Navigator.of(dialogContext).pop(),
        child: const Text('关闭'),
      );
      if (dialogContext.isMaterial) {
        return AlertDialog(
          scrollable: true,
          content: profile,
          actions: [close],
        );
      }
      return Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        child: GlassPanel(
          radius: NeuRadius.nav,
          padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              profile,
              const SizedBox(height: 12),
              Align(alignment: Alignment.centerRight, child: close),
            ],
          ),
        ),
      );
    },
  );
}

class _MatrixEntityInfo {
  final String kindLabel;
  final String? statusLabel;
  final String title;
  final String? subtitle;
  final String identifierLabel;
  final String? avatarUrl;
  final IconData icon;
  final String hoverActionLabel;

  const _MatrixEntityInfo({
    required this.kindLabel,
    required this.statusLabel,
    required this.title,
    required this.subtitle,
    required this.identifierLabel,
    required this.avatarUrl,
    required this.icon,
    required this.hoverActionLabel,
  });
}

_MatrixEntityInfo _resolveMatrixEntityInfo({
  required MatrixLinkTarget target,
  required rust.DirectoryRoom? room,
  required bool loading,
  required Map<String, rust.Contact> membersById,
  required Map<String, rust.ChatMessage> messageIndex,
  required Map<String, String> mentionDisplayNames,
  String? labelOverride,
}) {
  switch (target) {
    case MatrixUserLinkTarget(:final userId):
      final member = membersById[userId];
      final rawName =
          member?.name.trim() ?? mentionDisplayNames[userId]?.trim();
      final displayName = rawName == null || rawName.isEmpty ? userId : rawName;
      return _MatrixEntityInfo(
        kindLabel: '用户',
        statusLabel: null,
        title: displayName,
        subtitle: displayName == userId ? null : userId,
        identifierLabel: userId,
        avatarUrl: member?.avatarUrl,
        icon: Icons.alternate_email_rounded,
        hoverActionLabel: '查看资料',
      );
    case MatrixRoomLinkTarget(:final roomIdOrAlias):
      final isSpace = room?.isSpace ?? false;
      final roomName = room?.name?.trim();
      final alias = room?.alias?.trim();
      final fallback =
          labelOverride != null && !_looksLikeRawMatrixUrl(labelOverride)
          ? labelOverride
          : roomIdOrAlias;
      final title = roomName != null && roomName.isNotEmpty
          ? roomName
          : (alias != null && alias.isNotEmpty ? alias : fallback);
      final subtitle = room?.topic?.trim().isNotEmpty == true
          ? room!.topic!.trim()
          : (alias != null && alias.isNotEmpty && alias != title
                ? alias
                : (room != null && room.id != title ? room.id : null));
      final status = _roomStatusLabel(room, loading: loading);
      return _MatrixEntityInfo(
        kindLabel: isSpace ? '空间' : '群聊',
        statusLabel: status,
        title: title,
        subtitle: subtitle,
        identifierLabel: alias ?? room?.id ?? roomIdOrAlias,
        avatarUrl: room?.avatarUrl,
        icon: isSpace ? Icons.workspaces_rounded : Icons.tag_rounded,
        hoverActionLabel: room?.state == 'joined'
            ? (isSpace ? '打开空间' : '进入群聊')
            : '查看详情',
      );
    case MatrixEventLinkTarget(:final roomIdOrAlias, :final eventId):
      final roomName = room?.name?.trim();
      final alias = room?.alias?.trim();
      final roomLabel = roomName != null && roomName.isNotEmpty
          ? roomName
          : (alias != null && alias.isNotEmpty ? alias : roomIdOrAlias);
      final indexedMessage = messageIndex[eventId];
      final title = indexedMessage != null
          ? '${indexedMessage.senderName} · $roomLabel'
          : '$roomLabel · 消息';
      final subtitle = indexedMessage != null
          ? indexedMessage.content
          : eventId;
      return _MatrixEntityInfo(
        kindLabel: '消息定位',
        statusLabel: _roomStatusLabel(room, loading: loading),
        title: title,
        subtitle: subtitle,
        identifierLabel: '$roomLabel ($eventId)',
        avatarUrl: room?.avatarUrl,
        icon: Icons.chat_bubble_outline_rounded,
        hoverActionLabel: room?.state == 'joined' ? '定位消息' : '查看详情',
      );
  }
}

String? _roomStatusLabel(rust.DirectoryRoom? room, {required bool loading}) {
  if (room == null) return loading ? '加载中' : null;
  switch (room.state) {
    case 'joined':
      return '已加入';
    case 'invited':
      return '待接受邀请';
    case 'knocked':
      return '已申请';
    case 'banned':
      return '无法加入';
    default:
      if (room.joinRule == 'knock' || room.joinRule == 'knock_restricted') {
        return '需申请';
      }
      if (room.joinRule == 'invite' || room.joinRule == 'private') {
        return '需邀请';
      }
      if (room.joinRule == 'public') {
        return '公开';
      }
      return '未加入';
  }
}

({String label, bool enabled}) _resolveModalAction({
  required MatrixLinkTarget target,
  required rust.DirectoryRoom? room,
  required bool loading,
  required bool submitting,
  required String? currentRoomId,
}) {
  if (target is MatrixUserLinkTarget) {
    return (label: '查看资料', enabled: true);
  }
  if (target is MatrixEventLinkTarget &&
      (target.roomIdOrAlias == currentRoomId ||
          (room != null && room.id == currentRoomId))) {
    return (label: '定位消息', enabled: true);
  }
  if (submitting) return (label: '处理中…', enabled: false);
  if (room == null) {
    return (label: loading ? '加载中…' : '无法加入', enabled: false);
  }
  final knock = room.joinRule == 'knock' || room.joinRule == 'knock_restricted';
  return switch (room.state) {
    'joined' => (
      label: target is MatrixEventLinkTarget
          ? '打开并定位'
          : room.isSpace
          ? '打开空间'
          : '进入群聊',
      enabled: true,
    ),
    'invited' => (label: '接受邀请', enabled: true),
    'knocked' => (label: '已申请', enabled: false),
    'banned' => (label: '无法加入', enabled: false),
    _ when knock => (label: '申请加入', enabled: true),
    _ when room.joinRule == 'invite' || room.joinRule == 'private' => (
      label: '需要邀请',
      enabled: false,
    ),
    _ => (label: '加入并进入', enabled: true),
  };
}

Widget _buildLeadingAvatar(
  BuildContext context, {
  required _MatrixEntityInfo info,
  required Color accentColor,
  required double size,
}) {
  if (info.avatarUrl != null && info.avatarUrl!.isNotEmpty) {
    return AppAvatar(
      url: info.avatarUrl,
      fallback: info.title,
      size: size,
      radius: 12,
      materialRadius: 12,
    );
  }
  final theme = Theme.of(context);
  final iconStyle = context.isMaterial
      ? materialTimelineAttachmentIconStyle(theme, location: false)
      : null;
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: iconStyle?.fill ?? accentColor.withValues(alpha: 0.14),
      borderRadius:
          iconStyle?.radius ?? const BorderRadius.all(Radius.circular(12)),
    ),
    alignment: Alignment.center,
    child: Icon(
      info.icon,
      size: size * 0.48,
      color: iconStyle?.foreground ?? accentColor,
    ),
  );
}

IconData _kindIcon(MatrixLinkTarget target, {required bool isSpace}) {
  return switch (target) {
    MatrixUserLinkTarget() => Icons.alternate_email_rounded,
    MatrixRoomLinkTarget() =>
      isSpace ? Icons.workspaces_rounded : Icons.tag_rounded,
    MatrixEventLinkTarget() => Icons.chat_bubble_outline_rounded,
  };
}

bool _looksLikeRawMatrixUrl(String value) {
  final lower = value.trim().toLowerCase();
  return lower.startsWith('http://matrix.to') ||
      lower.startsWith('https://matrix.to') ||
      lower.startsWith('matrix.to/') ||
      lower.startsWith('matrix:');
}
