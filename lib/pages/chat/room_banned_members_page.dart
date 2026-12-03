import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/material_theme.dart';
import '../../theme/neu_colors.dart';
import '../../widgets/app_avatar.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/glass.dart';
import '../../widgets/neu_field.dart';
import '../../widgets/neu_surface.dart';
import '../../widgets/sheets.dart';
import 'action_failure_message.dart';
import 'material_room_member_rows.dart';
import 'room_moderation_helpers.dart';

/// Displays banned room members, allows unbanning, and optionally banning a
/// user directly by Matrix ID.
class RoomBannedMembersPage extends ConsumerStatefulWidget {
  const RoomBannedMembersPage({
    super.key,
    required this.roomId,
    required this.roomName,
  });

  final String roomId;
  final String roomName;

  @override
  ConsumerState<RoomBannedMembersPage> createState() =>
      _RoomBannedMembersPageState();
}

class _RoomBannedMembersPageState extends ConsumerState<RoomBannedMembersPage> {
  String? _openedUserId;
  final Set<String> _pendingUserIds = {};

  bool _accountActive() =>
      mounted && ref.read(activeUserIdProvider) == _openedUserId;

  @override
  void initState() {
    super.initState();
    _openedUserId = ref.read(activeUserIdProvider);
  }

  Future<void> _unbanMember(rust.BannedMember member) async {
    if (!_accountActive() || _pendingUserIds.contains(member.userId)) return;
    final confirmed = await showNeuConfirm(
      context,
      title: '解除封禁',
      message:
          '确定要解除对 ${member.displayName} (${member.userId}) 的封禁吗？解除后对方可重新受邀或申请加入。',
      confirmLabel: '解除封禁',
    );
    if (!confirmed || !_accountActive()) return;
    setState(() => _pendingUserIds.add(member.userId));
    try {
      await rust.unbanRoomMember(
        accountUserId: _openedUserId ?? '',
        roomId: widget.roomId,
        userId: member.userId,
      );
      if (!mounted || !_accountActive()) return;
      ref.invalidate(roomBannedMembersProvider(widget.roomId));
      ref.invalidate(roomMembersProvider(widget.roomId));
      neuToast(context, '已解除封禁 ${member.userId}');
    } catch (error) {
      if (!mounted || !_accountActive()) return;
      neuToast(context, actionFailureMessage(error));
    } finally {
      if (mounted) setState(() => _pendingUserIds.remove(member.userId));
    }
  }

  Future<void> _showBanByIdDialog() async {
    if (!_accountActive()) return;
    var userIdInput = '';
    var reasonInput = '';
    var submitting = false;
    String? dialogError;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AppDialogSurface(
          title: '按用户 ID 封禁',
          message: '封禁后该用户将被移出且无法再次加入「${widget.roomName}」。',
          children: [
            const SizedBox(height: 14),
            if (dialogContext.isMaterial) ...[
              TextField(
                autofocus: true,
                decoration: const InputDecoration(
                  labelText: 'Matrix ID',
                  hintText: '@user:server.example',
                ),
                onChanged: (v) => userIdInput = v,
              ),
              const SizedBox(height: 12),
              TextField(
                maxLines: 2,
                minLines: 1,
                decoration: const InputDecoration(labelText: '封禁原因（可选）'),
                onChanged: (v) => reasonInput = v,
              ),
            ] else ...[
              NeuTextField(
                hint: '@user:server.example',
                autofocus: true,
                onChanged: (v) => userIdInput = v,
              ),
              const SizedBox(height: 12),
              NeuTextField(
                hint: '封禁原因（可选）',
                maxLines: 2,
                onChanged: (v) => reasonInput = v,
              ),
            ],
            if (dialogError != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  dialogError!,
                  style: Theme.of(dialogContext).textTheme.bodySmall
                      ?.copyWith(color: dialogContext.neu.error),
                ),
              ),
            const SizedBox(height: 18),
            Row(
              children: [
                Expanded(
                  child: NeuButton(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    onPressed: submitting
                        ? null
                        : () => Navigator.of(dialogContext).pop(),
                    child: const Center(child: Text('取消')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: NeuButton(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    onPressed: submitting
                        ? null
                        : () async {
                            final trimmedId = userIdInput.trim();
                            if (trimmedId.isEmpty) {
                              setDialogState(() => dialogError = '请输入用户 ID');
                              return;
                            }
                            setDialogState(() {
                              submitting = true;
                              dialogError = null;
                            });
                            try {
                              await rust.banRoomMember(
                                accountUserId: _openedUserId ?? '',
                                roomId: widget.roomId,
                                userId: trimmedId,
                                reason: reasonInput.trim().isEmpty
                                    ? null
                                    : reasonInput.trim(),
                              );
                              if (dialogContext.mounted &&
                                  ModalRoute.of(dialogContext)?.isCurrent ==
                                      true) {
                                Navigator.of(dialogContext).pop();
                              }
                              if (!mounted || !_accountActive()) return;
                              ref.invalidate(
                                roomBannedMembersProvider(widget.roomId),
                              );
                              ref.invalidate(
                                roomMembersProvider(widget.roomId),
                              );
                              neuToast(context, '已封禁 $trimmedId');
                            } catch (error) {
                              if (!mounted || !_accountActive()) {
                                if (dialogContext.mounted &&
                                    ModalRoute.of(dialogContext)?.isCurrent ==
                                        true) {
                                  Navigator.of(dialogContext).pop();
                                }
                                return;
                              }
                              if (dialogContext.mounted) {
                                setDialogState(() {
                                  submitting = false;
                                  dialogError = actionFailureMessage(error);
                                });
                              } else {
                                neuToast(context, actionFailureMessage(error));
                              }
                            }
                          },
                    child: Center(
                      child: Text(
                        submitting ? '处理中…' : '封禁',
                        style: TextStyle(color: dialogContext.neu.error),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _memberRow(
    rust.BannedMember member,
    rust.RoomPowerLevelsInfo? powerLevels,
  ) {
    final canUnban = canUnbanTarget(powerLevels, member.userId);
    final pending = _pendingUserIds.contains(member.userId);
    if (context.isMaterial) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: MaterialMemberIdentity(
          name: member.displayName,
          userId: member.userId,
          avatarUrl: member.avatarUrl,
          reason: member.reason == null ? null : '封禁原因：${member.reason}',
          trailing: canUnban
              ? OutlinedButton(
                  onPressed: pending ? null : () => _unbanMember(member),
                  child: Text(pending ? '处理中…' : '解封'),
                )
              : null,
        ),
      );
    }
    return ListTile(
      leading: AppAvatar(
        fallback: member.displayName,
        size: 40,
        radius: NeuRadius.content,
        url: member.avatarUrl,
      ),
      title: Text(
        member.displayName,
        style: Theme.of(context).textTheme.bodyLarge
            ?.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Text(
        member.reason == null
            ? member.userId
            : '${member.userId}\n封禁原因：${member.reason}',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      isThreeLine: member.reason != null,
      trailing: canUnban
          ? NeuButton(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              onPressed: pending ? null : () => _unbanMember(member),
              child: Text(pending ? '处理中…' : '解封'),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_accountActive()) {
      return Scaffold(
        backgroundColor: context.neu.base,
        appBar: context.isMaterial
            ? buildFloatingAppBar(title: const Text('封禁名单'))
            : null,
        body: const Center(child: Text('账号已切换')),
      );
    }
    final bannedAsync = ref.watch(roomBannedMembersProvider(widget.roomId));
    final powerLevels = ref
        .watch(roomPowerLevelsProvider(widget.roomId))
        .asData
        ?.value;
    final canBan = powerLevels?.canBan == true;
    final colors = context.neu;
    final viewPaddingTop = MediaQuery.viewPaddingOf(context).top;
    final contentInset = context.isMaterial
        ? ((MediaQuery.sizeOf(context).width - 720) / 2).clamp(
            0.0,
            double.infinity,
          )
        : 0.0;

    return Scaffold(
      backgroundColor: colors.base,
      extendBodyBehindAppBar: context.isMaterial,
      appBar: context.isMaterial
          ? buildFloatingAppBar(
              title: const Text('封禁名单'),
              actions: [
                if (canBan)
                  IconButton(
                    icon: const Icon(Icons.gavel_rounded),
                    tooltip: '按用户 ID 封禁',
                    onPressed: _showBanByIdDialog,
                  ),
              ],
            )
          : null,
      body: Stack(
        children: [
          Positioned.fill(
            left: contentInset,
            right: contentInset,
            child: bannedAsync.when(
              loading: () => Center(
                child: CircularProgressIndicator(
                  color: colors.accent,
                  strokeWidth: 2,
                ),
              ),
              error: (error, _) => Center(
                child: NeuButton(
                  icon: const Icon(Icons.refresh_rounded),
                  onPressed: () =>
                      ref.invalidate(roomBannedMembersProvider(widget.roomId)),
                  child: Text('加载失败: ${actionFailureMessage(error)}'),
                ),
              ),
              data: (banned) {
                if (banned.isEmpty) {
                  return Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '暂无被封禁成员',
                            style: Theme.of(context).textTheme.bodyMedium,
                          ),
                          if (canBan) ...[
                            const SizedBox(height: 16),
                            NeuButton(
                              icon: const Icon(Icons.gavel_rounded, size: 18),
                              onPressed: _showBanByIdDialog,
                              child: const Text('按用户 ID 封禁'),
                            ),
                          ],
                        ],
                      ),
                    ),
                  );
                }
                final indent = context.isMaterial
                    ? 16 + materialListAvatarSize + materialListContentGap
                    : 72.0;
                return ListView.separated(
                  padding: EdgeInsets.only(
                    top: viewPaddingTop + kToolbarHeight + 8,
                    bottom: 32,
                  ),
                  itemCount: banned.length,
                  separatorBuilder: (_, _) => Divider(
                    height: 1,
                    indent: indent,
                    endIndent: 16,
                    color: context.isMaterial
                        ? Theme.of(context).dividerTheme.color
                        : colors.hairline,
                  ),
                  itemBuilder: (_, index) =>
                      _memberRow(banned[index], powerLevels),
                );
              },
            ),
          ),
          if (!context.isMaterial)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              height: viewPaddingTop + kToolbarHeight,
              child: const TopFadeBlur(useShader: true),
            ),
          if (!context.isMaterial)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: SafeArea(
                bottom: false,
                child: SizedBox(
                  height: kToolbarHeight,
                  child: Padding(
                    padding: const EdgeInsets.only(
                      left: NeuSpacing.sm,
                      right: NeuSpacing.md,
                    ),
                    child: Row(
                      children: [
                        NeuIconButton(
                          icon: Icons.arrow_back_ios_new_rounded,
                          size: 40,
                          tooltip: '返回',
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                        const SizedBox(width: NeuSpacing.sm),
                        Expanded(
                          child: Text(
                            '封禁名单',
                            style: Theme.of(context).textTheme.titleLarge,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (canBan)
                          NeuIconButton(
                            icon: Icons.gavel_rounded,
                            size: 40,
                            tooltip: '按用户 ID 封禁',
                            onPressed: _showBanByIdDialog,
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
