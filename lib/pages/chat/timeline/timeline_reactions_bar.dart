import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../providers/auth_provider.dart';
import '../../../providers/chat_provider.dart';
import '../../../providers/chat_visual_settings_provider.dart';
import '../../../src/rust/api/matrix.dart';
import '../../../theme/material_theme.dart';
import '../../../theme/neu_colors.dart';
import '../../../widgets/app_avatar.dart';
import '../../../widgets/neu_decoration.dart';
import '../../../widgets/sheets.dart';

const int _maxInlineReactionAvatars = 3;
const double _reactionAvatarSize = 16.0;
const double _reactionAvatarRing = 1.5;
const double _reactionAvatarStep = 11.0;

String _fallbackDisplayName(String userId) {
  final trimmed = userId.trim();
  if (trimmed.startsWith('@')) {
    final colon = trimmed.indexOf(':');
    if (colon > 1) return trimmed.substring(1, colon);
    if (trimmed.length > 1) return trimmed.substring(1);
  }
  return trimmed.isEmpty ? '?' : trimmed;
}

({String displayName, String? avatarUrl}) _resolveReactionSender(
  String userId,
  Map<String, Contact> membersById,
  String? currentUserId,
) {
  final member = membersById[userId];
  if (member != null) {
    final name = member.name.trim();
    return (
      displayName: name.isNotEmpty ? name : _fallbackDisplayName(userId),
      avatarUrl: member.avatarUrl,
    );
  }
  if (currentUserId != null && userId == currentUserId) {
    return (displayName: '我', avatarUrl: null);
  }
  return (displayName: _fallbackDisplayName(userId), avatarUrl: null);
}

String _reactionTooltip(
  Reaction reaction,
  Map<String, Contact> membersById,
  String? currentUserId,
) {
  if (reaction.senders.isEmpty) return reaction.key;
  const maxTooltipNames = 8;
  final names = reaction.senders
      .take(maxTooltipNames)
      .map(
        (id) =>
            _resolveReactionSender(id, membersById, currentUserId).displayName,
      )
      .toList();
  final summary = names.join('、');
  final extra = reaction.senders.length - names.length;
  final suffix = extra > 0 ? ' 等 ${reaction.senders.length} 人' : '';
  return '${reaction.key} $summary$suffix · 长按查看详情';
}

/// Shared by the inline chips, quick menu and full picker. Never apply a
/// response after unmount or to another active account's message cache.
Future<void> toggleTimelineReaction(
  BuildContext context,
  WidgetRef ref, {
  required String roomId,
  required String eventId,
  required String emoji,
}) async {
  try {
    final userId = ref.read(activeUserIdProvider) ?? '';
    final updated = await toggleReaction(
      accountUserId: userId,
      roomId: roomId,
      eventId: eventId,
      key: emoji,
    );
    if (!context.mounted || !ref.context.mounted) return;
    if (ref.read(activeUserIdProvider) != userId) return;
    updateMessageCache(
      ref,
      roomId,
      mergeMessageSnapshotAdditions(ref.read(messageCacheProvider(roomId)), [
        updated,
      ]),
    );
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('回应失败: $error'),
          duration: const Duration(seconds: 2),
        ),
      );
    }
  }
}

/// Opens a sheet listing every user who reacted to [message].
void showTimelineReactionsSheet(
  BuildContext context, {
  required ChatMessage message,
  required Map<String, Contact> membersById,
  String? currentUserId,
  String? initialEmoji,
}) {
  if (message.reactions.isEmpty) return;
  showNeuSheet<void>(
    context: context,
    child: _ReactionSendersSheet(
      message: message,
      membersById: membersById,
      currentUserId: currentUserId,
      initialEmoji: initialEmoji,
    ),
  );
}

/// The aggregated emoji row keeps server order and sender counts; message and
/// emoji keys remain stable while the same reaction's senders change.
class TimelineReactionsBar extends ConsumerWidget {
  const TimelineReactionsBar({
    super.key,
    required this.message,
    required this.isMe,
    required this.onToggle,
    this.membersById = const {},
    this.inBubble = false,
  });

  final ChatMessage message;
  final bool isMe;
  final ValueChanged<String> onToggle;
  final Map<String, Contact> membersById;
  final bool inBubble;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(activeUserIdProvider);
    return Wrap(
      spacing: 4,
      runSpacing: 4,
      alignment: isMe && !inBubble ? WrapAlignment.end : WrapAlignment.start,
      children: message.reactions
          .map(
            (reaction) => _ReactionChip(
              key: ValueKey('${message.id}:${reaction.key}'),
              reaction: reaction,
              reacted: reaction.senders.contains(userId),
              isMe: isMe,
              inBubble: inBubble,
              membersById: membersById,
              currentUserId: userId,
              onTap: () => onToggle(reaction.key),
              onLongPress: () => showTimelineReactionsSheet(
                context,
                message: message,
                membersById: membersById,
                currentUserId: userId,
                initialEmoji: reaction.key,
              ),
            ),
          )
          .toList(),
    );
  }
}

class _ReactionChip extends StatelessWidget {
  const _ReactionChip({
    super.key,
    required this.reaction,
    required this.reacted,
    required this.isMe,
    required this.inBubble,
    required this.membersById,
    required this.currentUserId,
    required this.onTap,
    required this.onLongPress,
  });

  final Reaction reaction;
  final bool reacted;
  final bool isMe;
  final bool inBubble;
  final Map<String, Contact> membersById;
  final String? currentUserId;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final showAvatars =
        reaction.senders.isNotEmpty &&
        reaction.senders.length <= _maxInlineReactionAvatars;
    final palette = _chipPalette(context);

    final trailing = showAvatars
        ? _ReactionAvatarStack(
            senders: reaction.senders,
            membersById: membersById,
            currentUserId: currentUserId,
            ringColor: palette.ringColor,
            fallbackColors: palette.avatarFallback,
          )
        : Text(
            '${reaction.senders.length}',
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w600,
              color: palette.foreground,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          );

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Text(reaction.key, style: const TextStyle(fontSize: 13, height: 1.15)),
        SizedBox(width: showAvatars ? 4 : 3),
        trailing,
      ],
    );

    final Widget pill;
    if (context.isMaterial) {
      pill = Material(
        color: palette.background,
        shape: StadiumBorder(
          side: palette.border == null
              ? BorderSide.none
              : BorderSide(color: palette.border!, width: 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          onLongPress: onLongPress,
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: showAvatars ? 6 : 8,
              vertical: 3,
            ),
            child: content,
          ),
        ),
      );
    } else {
      final colors = context.neu;
      final useNeuDepth = !inBubble || !isMe;
      pill = GestureDetector(
        onTap: onTap,
        onLongPress: onLongPress,
        child: Container(
          padding: EdgeInsets.symmetric(
            horizontal: showAvatars ? 6 : 8,
            vertical: 3,
          ),
          decoration: useNeuDepth
              ? NeuDecoration(
                  colors: colors,
                  superellipseEnabled: ChatVisualSettingsScope.of(context)
                      .superellipseBorderEnabled,
                  depth: NeuDepth.pressed,
                  radius: NeuRadius.nav,
                  intensity: .6,
                  borderColor: palette.border,
                )
              : BoxDecoration(
                  color: palette.background,
                  borderRadius: BorderRadius.circular(NeuRadius.nav),
                  border: palette.border == null
                      ? null
                      : Border.all(color: palette.border!, width: 1),
                ),
          child: content,
        ),
      );
    }

    return Tooltip(
      message: _reactionTooltip(reaction, membersById, currentUserId),
      waitDuration: const Duration(milliseconds: 350),
      child: pill,
    );
  }

  ({
    Color background,
    Color ringColor,
    Color foreground,
    Color? border,
    ({Color fill, Color foreground})? avatarFallback,
  })
  _chipPalette(BuildContext context) {
    if (context.isMaterial) {
      final scheme = Theme.of(context).colorScheme;
      if (inBubble && isMe) {
        final bg = reacted
            ? scheme.primary
            : scheme.onPrimaryContainer.withValues(alpha: 0.12);
        return (
          background: bg,
          ringColor: reacted
              ? scheme.primary
              : Color.alphaBlend(
                  scheme.onPrimaryContainer.withValues(alpha: 0.12),
                  scheme.primaryContainer,
                ),
          foreground: reacted ? scheme.onPrimary : scheme.onPrimaryContainer,
          border: null,
          avatarFallback: reacted
              ? (
                  fill: scheme.primaryContainer,
                  foreground: scheme.onPrimaryContainer,
                )
              : null,
        );
      }
      if (inBubble) {
        final bg = reacted
            ? scheme.secondaryContainer
            : scheme.onSurface.withValues(alpha: 0.08);
        return (
          background: bg,
          ringColor: reacted
              ? scheme.secondaryContainer
              : Color.alphaBlend(
                  scheme.onSurface.withValues(alpha: 0.08),
                  scheme.surfaceContainerHigh,
                ),
          foreground: reacted
              ? scheme.onSecondaryContainer
              : scheme.onSurfaceVariant,
          border: reacted ? scheme.primary.withValues(alpha: 0.35) : null,
          avatarFallback: reacted
              ? (fill: scheme.primary, foreground: scheme.onPrimary)
              : null,
        );
      }
      final bg = reacted
          ? scheme.secondaryContainer
          : scheme.surfaceContainerHigh;
      return (
        background: bg,
        ringColor: bg,
        foreground: reacted
            ? scheme.onSecondaryContainer
            : scheme.onSurfaceVariant,
        border: reacted ? null : scheme.outlineVariant.withValues(alpha: 0.5),
        avatarFallback: reacted
            ? (fill: scheme.primary, foreground: scheme.onPrimary)
            : null,
      );
    }

    final colors = context.neu;
    if (inBubble && isMe) {
      final bg = Colors.white.withValues(alpha: reacted ? 0.32 : 0.16);
      return (
        background: bg,
        ringColor: Color.alphaBlend(bg, colors.accent),
        foreground: colors.onAccent,
        border: reacted ? Colors.white.withValues(alpha: 0.65) : null,
        avatarFallback: null,
      );
    }
    return (
      background: colors.card,
      ringColor: colors.card,
      foreground: reacted ? colors.accent : colors.textTertiary,
      border: reacted ? colors.accent : null,
      avatarFallback: null,
    );
  }
}

class _ReactionAvatarStack extends StatelessWidget {
  const _ReactionAvatarStack({
    required this.senders,
    required this.membersById,
    required this.currentUserId,
    required this.ringColor,
    this.fallbackColors,
  });

  final List<String> senders;
  final Map<String, Contact> membersById;
  final String? currentUserId;
  final Color ringColor;
  final ({Color fill, Color foreground})? fallbackColors;

  @override
  Widget build(BuildContext context) {
    final visible = senders.take(_maxInlineReactionAvatars).toList();
    final outerSize = _reactionAvatarSize + _reactionAvatarRing * 2;
    final totalWidth =
        outerSize + math.max(0, visible.length - 1) * _reactionAvatarStep;

    return SizedBox(
      width: totalWidth,
      height: outerSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var index = visible.length - 1; index >= 0; index--)
            Positioned(
              left: index * _reactionAvatarStep,
              top: 0,
              child: _ReactionMiniAvatar(
                userId: visible[index],
                membersById: membersById,
                currentUserId: currentUserId,
                ringColor: ringColor,
                fallbackColors: fallbackColors,
              ),
            ),
        ],
      ),
    );
  }
}

class _ReactionMiniAvatar extends StatelessWidget {
  const _ReactionMiniAvatar({
    required this.userId,
    required this.membersById,
    required this.currentUserId,
    required this.ringColor,
    this.fallbackColors,
  });

  final String userId;
  final Map<String, Contact> membersById;
  final String? currentUserId;
  final Color ringColor;
  final ({Color fill, Color foreground})? fallbackColors;

  @override
  Widget build(BuildContext context) {
    final resolved = _resolveReactionSender(userId, membersById, currentUserId);
    return Container(
      padding: const EdgeInsets.all(_reactionAvatarRing),
      decoration: BoxDecoration(color: ringColor, shape: BoxShape.circle),
      child: AppAvatar(
        fallback: resolved.displayName,
        url: resolved.avatarUrl,
        size: _reactionAvatarSize,
        radius: _reactionAvatarSize / 2,
        materialRadius: _reactionAvatarSize / 2,
        fallbackColors: fallbackColors,
      ),
    );
  }
}

class _ReactionSendersSheet extends StatefulWidget {
  const _ReactionSendersSheet({
    required this.message,
    required this.membersById,
    required this.currentUserId,
    this.initialEmoji,
  });

  final ChatMessage message;
  final Map<String, Contact> membersById;
  final String? currentUserId;
  final String? initialEmoji;

  @override
  State<_ReactionSendersSheet> createState() => _ReactionSendersSheetState();
}

class _ReactionSendersSheetState extends State<_ReactionSendersSheet> {
  String? _selectedEmoji;

  @override
  void initState() {
    super.initState();
    final initial = widget.initialEmoji;
    if (initial != null &&
        widget.message.reactions.any((reaction) => reaction.key == initial)) {
      _selectedEmoji = initial;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.neu;
    final textTheme = Theme.of(context).textTheme;
    final material = context.isMaterial;
    final scheme = Theme.of(context).colorScheme;

    final totalEntries = widget.message.reactions.fold<int>(
      0,
      (sum, reaction) => sum + reaction.senders.length,
    );
    final entries = <({String emoji, String userId})>[
      for (final reaction in widget.message.reactions)
        if (_selectedEmoji == null || reaction.key == _selectedEmoji)
          for (final sender in reaction.senders)
            (emoji: reaction.key, userId: sender),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
          child: Row(
            children: [
              Expanded(
                child: Text('回应 $totalEntries', style: textTheme.titleMedium),
              ),
              if (material)
                IconButton(
                  tooltip: '关闭',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                )
              else
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(),
                  child: Icon(
                    Icons.close_rounded,
                    color: colors.textTertiary,
                    size: 22,
                  ),
                ),
            ],
          ),
        ),
        if (widget.message.reactions.length > 1)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: [
                _SheetFilterPill(
                  label: '全部 $totalEntries',
                  selected: _selectedEmoji == null,
                  onTap: () => setState(() => _selectedEmoji = null),
                ),
                for (final reaction in widget.message.reactions) ...[
                  const SizedBox(width: 6),
                  _SheetFilterPill(
                    label: '${reaction.key} ${reaction.senders.length}',
                    selected: _selectedEmoji == reaction.key,
                    onTap: () => setState(() => _selectedEmoji = reaction.key),
                  ),
                ],
              ],
            ),
          ),
        if (entries.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 32),
            child: Center(child: Text('暂无回应', style: textTheme.bodyMedium)),
          )
        else
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            padding: const EdgeInsets.only(bottom: 8),
            itemCount: entries.length,
            separatorBuilder: (context, _) => material
                ? const Divider(
                    height: 1,
                    indent: 16 + materialListAvatarSize + 8,
                  )
                : const SizedBox.shrink(),
            itemBuilder: (context, index) {
              final entry = entries[index];
              final resolved = _resolveReactionSender(
                entry.userId,
                widget.membersById,
                widget.currentUserId,
              );
              final isSelf =
                  widget.currentUserId != null &&
                  entry.userId == widget.currentUserId;
              final titleText = isSelf && resolved.displayName != '我'
                  ? '${resolved.displayName} (我)'
                  : resolved.displayName;
              final avatar = AppAvatar(
                fallback: resolved.displayName,
                size: material ? materialListAvatarSize : 40,
                radius: NeuRadius.content,
                url: resolved.avatarUrl,
              );
              final emojiBadge = Text(
                entry.emoji,
                style: const TextStyle(fontSize: 20),
              );
              if (material) {
                return ListTile(
                  leading: avatar,
                  title: Text(
                    titleText,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: entry.userId == titleText
                      ? null
                      : Text(
                          entry.userId,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                  trailing: emojiBadge,
                );
              }
              return Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    avatar,
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            titleText,
                            style: textTheme.bodyLarge?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          if (entry.userId != titleText)
                            Text(
                              entry.userId,
                              style: textTheme.bodySmall?.copyWith(
                                color: colors.textTertiary,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    emojiBadge,
                  ],
                ),
              );
            },
          ),
      ],
    );
  }
}

class _SheetFilterPill extends StatelessWidget {
  const _SheetFilterPill({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    if (context.isMaterial) {
      return FilterChip(
        label: Text(label),
        selected: selected,
        onSelected: (_) => onTap(),
        visualDensity: VisualDensity.compact,
        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      );
    }
    final colors = context.neu;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: NeuDecoration(
          colors: colors,
          superellipseEnabled: ChatVisualSettingsScope.of(context)
              .superellipseBorderEnabled,
          depth: NeuDepth.pressed,
          radius: NeuRadius.nav,
          intensity: .6,
          borderColor: selected ? colors.accent : null,
        ),
        child: Text(
          label,
          style: Theme.of(context).textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w600,
            color: selected ? colors.accent : colors.textSecondary,
          ),
        ),
      ),
    );
  }
}
