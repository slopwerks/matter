import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../providers/interaction_mode_provider.dart';
import '../../../providers/text_selection_target.dart';
import '../../../src/rust/api/matrix.dart' hide redactMessage;
import '../../../theme/neu_colors.dart';
import '../../../theme/tokens/app_typography.dart';
import '../../../widgets/menu_text_selection_area.dart';

import '../../../features/markdown/markdown_composer.dart';
import '../../../features/matrix_html/matrix_html_parser.dart';
import '../../../features/matrix_html/matrix_html_renderer.dart';
import '../../../features/matrix_html/matrix_link_preview.dart';
import '../../../features/matrix_html/matrix_link_router.dart';
import '../matrix_link_widgets.dart';
import '../message_text.dart';
import '../link_preview.dart';
import 'timeline_bubble_frame.dart';
import 'timeline_reply_preview.dart';
import 'timeline_text_metadata_layout.dart';

/// The HTML a text message should render with: the sender's formatted body,
/// or HTML rebuilt from the markdown source when the sender's HTML lost its
/// table structure. Null for plain-text messages.
String? effectiveFormattedHtml(ChatMessage message) =>
    recoverDegradedTableHtml(
      body: message.content,
      formattedBody: message.formattedBody,
    ) ??
    message.formattedBody;

class TimelineTextBubble extends ConsumerWidget {
  const TimelineTextBubble({
    super.key,
    required this.message,
    this.roomId,
    this.membersById = const {},
    required this.isMe,
    required this.isFirst,
    required this.isLast,
    required this.formattedBody,
    required this.mentionDisplayNames,
    required this.onMentionTap,
    required this.messageIndex,
    required this.metadata,
    this.reactions,
    this.onMessageJumpRequested,
  });
  final ChatMessage message;
  final String? roomId;
  final Map<String, Contact> membersById;
  final bool isMe;
  final bool isFirst;
  final bool isLast;
  final String? formattedBody;
  final Map<String, String> mentionDisplayNames;
  final MessageMentionTapHandler onMentionTap;
  final Map<String, ChatMessage> messageIndex;
  final Widget metadata;
  final Widget? reactions;
  final ValueChanged<String>? onMessageJumpRequested;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A long press on touch opens the message menu; text becomes selectable
    // only after the menu asked for it.
    final selecting = ref.watch(textSelectionTargetProvider) == message.id;
    final selectable =
        selecting ||
        ref
            .watch(interactionModeProvider)
            .usesKeyboardMouse(Theme.of(context).platform);
    final formattedBody = this.formattedBody;
    final colors = context.neu;
    final textTheme = Theme.of(context).textTheme;
    final typography = AppTypography.maybeOf(context);
    final maxBubbleWidth = TimelineBubbleFrame.maxWidth(context);
    final bodyBase = typography?.chatBody ?? textTheme.bodyLarge!;
    final textStyle = bodyBase.copyWith(
      color: isMe ? outgoingBubbleForeground(context) : colors.text,
      height: context.isMaterial ? 1.625 : 1.35,
    );
    final standaloneMatrixLink = extractStandaloneMatrixLink(
      content: message.content,
      formattedBody: formattedBody,
    );
    final previewTextSource = formattedBody == null || formattedBody.isEmpty
        ? message.content
        : matrixHtmlTextExcludingCode(formattedBody);
    final urlMatches = detectMessageUrls(previewTextSource);
    List<Uri> previewUris = [];
    if (standaloneMatrixLink == null) {
      for (final match in urlMatches) {
        if (parseMatrixLink(match.uri) == null) {
          previewUris.add(match.uri);
        }
      }
    }
    const linkRouter = MatrixLinkRouter();
    final hasReply = message.inReplyTo != null;
    final hasFormattedBody = formattedBody?.isNotEmpty == true;
    final readerHtml = hasFormattedBody ? formattedBody : null;
    final replyContent = hasReply ? _getReplyContent(message.inReplyTo!) : null;
    final replyPreviewWidth = replyContent == null
        ? 0.0
        : _replyPreviewWidth(context, replyContent, isMe, maxBubbleWidth - 28);
    final inlineAccent = isMe
        ? outgoingBubbleForeground(context)
        : colors.accent;
    InlineSpan matrixLinkSpanBuilder(
      MatrixLinkTarget target,
      String displayText,
      TextStyle spanStyle,
    ) => buildMatrixInlineLinkSpan(
      target: target,
      displayText: displayText,
      style: spanStyle,
      accentColor: inlineAccent,
      currentRoomId: roomId,
      membersById: membersById,
      messageIndex: messageIndex,
      mentionDisplayNames: mentionDisplayNames,
      onMessageJumpRequested: onMessageJumpRequested,
      onMentionTap: onMentionTap,
    );
    final senderHeader = !isMe && isFirst
        ? Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text(
              message.senderName,
              style: textTheme.bodySmall?.copyWith(
                color: colors.accent,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        : null;
    final linkPreview = previewUris.isNotEmpty
        ? Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Column(
              spacing: 7,
              children: previewUris
                  .map(
                    (previewUri) => LinkPreviewCard(
                      key: ValueKey('link-preview:${message.id}:$previewUri'),
                      uri: previewUri,
                      isMe: isMe,
                      width: maxBubbleWidth - 28,
                      onOpen: linkRouter.open,
                    ),
                  )
                  .toList(),
            ),
          )
        : null;
    final matrixLinkCard = standaloneMatrixLink == null
        ? null
        : MatrixLinkCard(
            key: ValueKey('matrix-link-card:${message.id}'),
            target: standaloneMatrixLink.target,
            label: standaloneMatrixLink.label,
            isMe: isMe,
            width: math.min(maxBubbleWidth - 28, 340.0),
            currentRoomId: roomId,
            membersById: membersById,
            messageIndex: messageIndex,
            mentionDisplayNames: mentionDisplayNames,
            onMessageJumpRequested: onMessageJumpRequested,
            onMentionTap: onMentionTap,
          );
    final hasReactions = reactions != null;
    final Widget content;
    if (hasReactions) {
      final Widget bodyText;
      if (matrixLinkCard != null) {
        bodyText = matrixLinkCard;
      } else if (readerHtml != null) {
        bodyText = MatrixHtmlMessage(
          key: ValueKey('formatted-body:${message.id}'),
          html: readerHtml,
          style: textStyle,
          accentColor: inlineAccent,
          matrixLinkSpanBuilder: matrixLinkSpanBuilder,
          mentionDisplayNames: mentionDisplayNames,
          onMentionTap: onMentionTap,
          minWidth: replyPreviewWidth,
          selectable: selectable,
          selectOnOpen: selecting,
        );
      } else {
        Widget plainText = MessageText(
          message.content,
          style: textStyle,
          mentionColor: inlineAccent,
          linkColor: inlineAccent,
          onUrlTap: linkRouter.open,
          matrixLinkSpanBuilder: matrixLinkSpanBuilder,
          mentionDisplayNames: mentionDisplayNames,
          mentionedUserIds: message.mentionedUserIds,
          onMentionTap: onMentionTap,
        );
        if (selecting) {
          plainText = MenuTextSelectionArea(child: plainText);
        } else if (selectable) {
          plainText = SelectionArea(child: plainText);
        }
        bodyText = plainText;
      }
      final bodyColumn = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ?senderHeader,
          if (replyContent != null)
            TimelineReplyPreview(
              replyToId: message.inReplyTo!,
              replyContent: replyContent,
              isMe: isMe,
              onMessageJumpRequested: onMessageJumpRequested,
            ),
          bodyText,
          ?linkPreview,
        ],
      );
      content = _BubbleBodyWithReactionFooter(
        minWidth: replyPreviewWidth,
        textScale: MediaQuery.textScalerOf(context).scale(1.0),
        body: bodyColumn,
        reactions: SelectionContainer.disabled(child: reactions!),
        metadata: SelectionContainer.disabled(child: metadata),
      );
    } else {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ?senderHeader,
          if (replyContent != null)
            TimelineReplyPreview(
              replyToId: message.inReplyTo!,
              replyContent: replyContent,
              isMe: isMe,
              onMessageJumpRequested: onMessageJumpRequested,
            ),
          if (matrixLinkCard != null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisSize: MainAxisSize.min,
              children: [
                matrixLinkCard,
                const SizedBox(height: 5),
                SelectionContainer.disabled(child: metadata),
              ],
            )
          else if (readerHtml != null)
            MatrixHtmlMessage(
              key: ValueKey('formatted-body:${message.id}'),
              html: readerHtml,
              style: textStyle,
              accentColor: inlineAccent,
              matrixLinkSpanBuilder: matrixLinkSpanBuilder,
              mentionDisplayNames: mentionDisplayNames,
              onMentionTap: onMentionTap,
              trailingMetadata: metadata,
              minWidth: replyPreviewWidth,
              selectable: selectable,
              selectOnOpen: selecting,
            )
          else
            TimelineAdaptiveTextMetadata(
              key: ValueKey('adaptive-text-metadata:${message.id}'),
              text: message.content,
              textStyle: textStyle,
              metadata: metadata,
              maxWidth: maxBubbleWidth - 28,
              minWidth: replyPreviewWidth,
              linkColor: inlineAccent,
              onUrlTap: linkRouter.open,
              matrixLinkSpanBuilder: matrixLinkSpanBuilder,
              mentionDisplayNames: mentionDisplayNames,
              mentionedUserIds: message.mentionedUserIds,
              onMentionTap: onMentionTap,
              selectable: selecting,
            ),
          ?linkPreview,
        ],
      );
    }
    return TimelineBubbleFrame(
      bubbleKey: ValueKey('text-bubble:${message.id}'),
      isMe: isMe,
      isFirst: isFirst,
      isLast: isLast,
      // The outline marks the bubble whose text accepts a drag right now.
      child: selecting
          // A touch anywhere else drops the selection mode again.
          ? TapRegion(
              // Flutter's selection handles and toolbar live in the overlay.
              groupId: SelectableRegion,
              onTapOutside: (_) =>
                  ref.read(textSelectionTargetProvider.notifier).clear(),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border.all(color: colors.accent, width: 1.5),
                  borderRadius: BorderRadius.circular(NeuRadius.tag),
                ),
                child: content,
              ),
            )
          : content,
    );
  }

  double _replyPreviewWidth(
    BuildContext context,
    String replyContent,
    bool isMe,
    double maxWidth,
  ) {
    const horizontalPadding = 16.0;
    final textMaxWidth = math.max(0.0, maxWidth - horizontalPadding);
    final painter = TextPainter(
      text: TextSpan(
        text: replyContent,
        style: replyPreviewTextStyle(context, isMe),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 2,
      ellipsis: '...',
    )..layout(maxWidth: textMaxWidth);
    final lines = painter.computeLineMetrics();
    final widestLine = lines.fold<double>(
      0,
      (width, line) => math.max(width, line.width),
    );
    return math.min(maxWidth, widestLine + horizontalPadding);
  }

  String _getReplyContent(String replyToId) {
    final found = messageIndex[replyToId];
    if (found != null) {
      return '${found.senderName}: ${found.content}';
    }
    return '...';
  }
}

class _BubbleBodyWithReactionFooter extends MultiChildRenderObjectWidget {
  _BubbleBodyWithReactionFooter({
    required Widget body,
    required Widget reactions,
    required Widget metadata,
    required this.minWidth,
    required this.textScale,
  }) : super(children: [body, reactions, metadata]);

  final double minWidth;
  final double textScale;

  @override
  RenderObject createRenderObject(BuildContext context) {
    return _RenderBubbleBodyWithReactionFooter(
      minWidth: minWidth,
      textScale: textScale,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBubbleBodyWithReactionFooter renderObject,
  ) {
    renderObject
      ..minWidth = minWidth
      ..textScale = textScale;
  }
}

class _BubbleFooterParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderBubbleBodyWithReactionFooter extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _BubbleFooterParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _BubbleFooterParentData> {
  static const _bodyFooterGap = 6.0;
  static const _inlineGap = 8.0;
  static const _stackedGap = 4.0;

  _RenderBubbleBodyWithReactionFooter({
    required this._minWidth,
    required this._textScale,
  });

  double _minWidth;
  double _textScale;

  set minWidth(double value) {
    if (_minWidth == value) return;
    _minWidth = value;
    markNeedsLayout();
  }

  set textScale(double value) {
    if (_textScale == value) return;
    _textScale = value;
    markNeedsLayout();
  }

  RenderBox get _body => firstChild!;
  RenderBox get _reactions => childAfter(_body)!;
  RenderBox get _metadata => childAfter(_reactions)!;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _BubbleFooterParentData) {
      child.parentData = _BubbleFooterParentData();
    }
  }

  @override
  void performLayout() {
    final maxW = constraints.maxWidth;
    final childMax = BoxConstraints(maxWidth: maxW);
    _body.layout(childMax, parentUsesSize: true);
    _reactions.layout(childMax, parentUsesSize: true);
    _metadata.layout(constraints.loosen(), parentUsesSize: true);

    final singleRowMaxHeight = math.max(30.0, 22.0 * _textScale + 10.0);
    final inlineFooterWidth =
        _reactions.size.width + _inlineGap + _metadata.size.width;
    final inline =
        _reactions.size.height <= singleRowMaxHeight &&
        (!maxW.isFinite || inlineFooterWidth <= maxW + 0.001);
    final footerWidth = inline
        ? inlineFooterWidth
        : math.max(_reactions.size.width, _metadata.size.width);
    final width = constraints.constrainWidth(
      math.max(_minWidth, math.max(_body.size.width, footerWidth)),
    );
    final footerTop = _body.size.height + _bodyFooterGap;

    final bodyData = _body.parentData! as _BubbleFooterParentData;
    bodyData.offset = Offset.zero;
    final reactionsData = _reactions.parentData! as _BubbleFooterParentData;
    final metadataData = _metadata.parentData! as _BubbleFooterParentData;

    final double height;
    if (inline) {
      final rowHeight = math.max(_reactions.size.height, _metadata.size.height);
      height = footerTop + rowHeight;
      reactionsData.offset = Offset(
        0,
        footerTop + (rowHeight - _reactions.size.height) / 2,
      );
      metadataData.offset = Offset(
        math.max(0, width - _metadata.size.width),
        footerTop + (rowHeight - _metadata.size.height) / 2,
      );
    } else {
      height =
          footerTop +
          _reactions.size.height +
          _stackedGap +
          _metadata.size.height;
      reactionsData.offset = Offset(0, footerTop);
      metadataData.offset = Offset(
        math.max(0, width - _metadata.size.width),
        footerTop + _reactions.size.height + _stackedGap,
      );
    }

    size = constraints.constrain(Size(width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    defaultPaint(context, offset);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    return defaultHitTestChildren(result, position: position);
  }
}
