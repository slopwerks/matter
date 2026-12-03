import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../providers/auth_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/neu_colors.dart';
import '../../widgets/neu_field.dart';
import '../../widgets/neu_surface.dart';
import '../../widgets/sheets.dart';
import 'action_failure_message.dart';

/// Shared role pill for room member lists (Material and Neu).
class MemberRoleBadge extends StatelessWidget {
  const MemberRoleBadge({
    super.key,
    required this.label,
    this.elevated = false,
  });

  final String label;
  final bool elevated;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (context.isMaterial) {
      final scheme = theme.colorScheme;
      return DecoratedBox(
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: elevated
              ? scheme.primaryContainer
              : scheme.surfaceContainerHigh,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          child: Text(
            label,
            style: theme.textTheme.labelSmall?.copyWith(
              color: elevated
                  ? scheme.onPrimaryContainer
                  : scheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    final colors = context.neu;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: elevated ? colors.accentSoft : colors.surface,
        borderRadius: BorderRadius.circular(NeuRadius.tag),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        child: Text(
          label,
          style: theme.textTheme.labelSmall?.copyWith(
            color: elevated ? colors.accent : colors.textSecondary,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

int _fallbackPowerLevelForRole(rust.MemberRole? role) => switch (role) {
  rust.MemberRole.creator || rust.MemberRole.administrator => 100,
  rust.MemberRole.moderator => 50,
  rust.MemberRole.member || null => 0,
};

bool isPrivilegedCreator(rust.RoomPowerLevelsInfo info, String userId) {
  if (!info.creatorIds.contains(userId)) return false;
  // In Matrix v12+ (Hydra), privileged creators are never placed in `users`.
  return !info.userLevels.any((entry) => entry.userId == userId);
}

({int level, bool isCreator, bool isPrivileged}) resolveMemberPowerLevel(
  String userId,
  rust.RoomPowerLevelsInfo? info, {
  rust.MemberRole? fallbackRole,
}) {
  if (info == null) {
    final level = _fallbackPowerLevelForRole(fallbackRole);
    return (
      level: level,
      isCreator: fallbackRole == rust.MemberRole.creator,
      isPrivileged: false,
    );
  }
  final isCreator = info.creatorIds.contains(userId);
  final explicit = info.userLevels
      .where((entry) => entry.userId == userId)
      .firstOrNull;
  if (isCreator && explicit == null) {
    return (level: 100, isCreator: true, isPrivileged: true);
  }
  return (
    level: explicit?.powerLevel.toInt() ?? info.usersDefault.toInt(),
    isCreator: isCreator,
    isPrivileged: false,
  );
}

String memberPowerLevelLabel({
  required int level,
  required bool isCreator,
  int usersDefault = 0,
  bool showDefaultMemberLabel = false,
}) {
  if (isCreator) return '创建者';
  if (level >= 100) return '管理员';
  if (level >= 50) return '版主';
  if (level == usersDefault) {
    return showDefaultMemberLabel ? '普通成员' : '';
  }
  return 'PL $level';
}

bool _actorStrictlyHigherThanTarget(
  rust.RoomPowerLevelsInfo info,
  String targetUserId,
) {
  final target = resolveMemberPowerLevel(targetUserId, info);
  if (target.isPrivileged) return false;
  final myIsPrivileged = isPrivilegedCreator(info, info.myUserId);
  if (myIsPrivileged) return true;
  return info.myPowerLevel.toInt() > target.level;
}

bool canKickTarget(rust.RoomPowerLevelsInfo? info, String targetUserId) {
  if (info == null || !info.canKick || targetUserId == info.myUserId) {
    return false;
  }
  return _actorStrictlyHigherThanTarget(info, targetUserId);
}

bool canBanTarget(rust.RoomPowerLevelsInfo? info, String targetUserId) {
  if (info == null || !info.canBan || targetUserId == info.myUserId) {
    return false;
  }
  return _actorStrictlyHigherThanTarget(info, targetUserId);
}

bool canUnbanTarget(rust.RoomPowerLevelsInfo? info, String targetUserId) {
  if (info == null || !info.canUnban || targetUserId == info.myUserId) {
    return false;
  }
  return _actorStrictlyHigherThanTarget(info, targetUserId);
}

bool canChangeTargetPowerLevel(
  rust.RoomPowerLevelsInfo? info,
  String targetUserId,
) {
  if (info == null || !info.canChangePowerLevels) return false;
  if (isPrivilegedCreator(info, targetUserId)) return false;
  if (targetUserId == info.myUserId) return true;
  final explicit = info.userLevels
      .where((entry) => entry.userId == targetUserId)
      .firstOrNull;
  if (explicit == null) return true;
  if (isPrivilegedCreator(info, info.myUserId)) return true;
  return info.myPowerLevel.toInt() > explicit.powerLevel.toInt();
}

int maxAssignablePowerLevel(rust.RoomPowerLevelsInfo info) {
  if (isPrivilegedCreator(info, info.myUserId)) return 100;
  return info.myPowerLevel.toInt();
}

/// Result returned from [showModerationReasonDialog].
class ModerationReasonResult {
  const ModerationReasonResult({required this.reason, this.leaveRoom = false});

  final String reason;
  final bool leaveRoom;
}

/// Prompts the user for an optional or required reason (and optional leave
/// toggle for room reporting). Returns null if dismissed or cancelled.
Future<ModerationReasonResult?> showModerationReasonDialog(
  BuildContext context, {
  required String title,
  required String message,
  required String confirmLabel,
  String hint = '原因（可选）',
  bool danger = false,
  bool requireReason = false,
  bool offerLeaveRoom = false,
}) async {
  var reasonText = '';
  var leaveRoom = false;
  String? validationError;
  return showDialog<ModerationReasonResult>(
    context: context,
    builder: (dialogContext) => StatefulBuilder(
      builder: (dialogContext, setDialogState) => AppDialogSurface(
        title: title,
        message: message,
        children: [
          const SizedBox(height: 14),
          if (dialogContext.isMaterial)
            TextField(
              autofocus: true,
              maxLines: 3,
              minLines: 1,
              decoration: InputDecoration(
                labelText: hint,
                errorText: validationError,
              ),
              onChanged: (value) {
                reasonText = value;
                if (validationError != null) {
                  setDialogState(() => validationError = null);
                }
              },
            )
          else ...[
            NeuTextField(
              hint: hint,
              autofocus: true,
              maxLines: 3,
              onChanged: (value) {
                reasonText = value;
                if (validationError != null) {
                  setDialogState(() => validationError = null);
                }
              },
            ),
            if (validationError != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  validationError!,
                  style: Theme.of(dialogContext).textTheme.bodySmall
                      ?.copyWith(color: dialogContext.neu.error),
                ),
              ),
          ],
          if (offerLeaveRoom) ...[
            const SizedBox(height: 8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('举报后同时退出房间'),
              value: leaveRoom,
              onChanged: (value) =>
                  setDialogState(() => leaveRoom = value ?? false),
            ),
          ],
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: NeuButton(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Center(child: Text('取消')),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: NeuButton(
                  accent: !danger,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  onPressed: () {
                    final trimmed = reasonText.trim();
                    if (requireReason && trimmed.isEmpty) {
                      setDialogState(() => validationError = '请填写举报原因');
                      return;
                    }
                    Navigator.of(dialogContext).pop(
                      ModerationReasonResult(
                        reason: trimmed,
                        leaveRoom: leaveRoom,
                      ),
                    );
                  },
                  child: Center(
                    child: Text(
                      confirmLabel,
                      style: danger
                          ? TextStyle(color: dialogContext.neu.error)
                          : null,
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

/// Runs the room-report dialog and server call from any room UI entry point.
Future<void> promptAndReportRoom(
  BuildContext context,
  WidgetRef ref, {
  required String roomId,
  required String roomName,
  required String accountUserId,
  VoidCallback? onRoomLeft,
}) async {
  if (accountUserId.isEmpty) return;
  final result = await showModerationReasonDialog(
    context,
    title: '举报房间',
    message: '将「$roomName」向你的服务器管理员举报为不当房间。',
    confirmLabel: '提交举报',
    hint: '举报原因（必填）',
    danger: true,
    requireReason: true,
    offerLeaveRoom: onRoomLeft != null,
  );
  if (result == null || !context.mounted) return;
  if (ref.read(activeUserIdProvider) != accountUserId) return;
  try {
    await rust.reportRoom(
      accountUserId: accountUserId,
      roomId: roomId,
      reason: result.reason,
    );
    if (!context.mounted || ref.read(activeUserIdProvider) != accountUserId) {
      return;
    }
    if (result.leaveRoom) {
      try {
        await rust.leaveRoom(accountUserId: accountUserId, roomId: roomId);
        if (!context.mounted ||
            ref.read(activeUserIdProvider) != accountUserId) {
          return;
        }
        neuToast(context, '已提交举报并退出房间');
        onRoomLeft?.call();
      } catch (leaveError) {
        if (!context.mounted ||
            ref.read(activeUserIdProvider) != accountUserId) {
          return;
        }
        neuToast(context, '已提交举报，但退出房间失败: ${actionFailureMessage(leaveError)}');
      }
      return;
    }
    neuToast(context, '已提交房间举报');
  } catch (error) {
    if (!context.mounted || ref.read(activeUserIdProvider) != accountUserId) {
      return;
    }
    neuToast(context, actionFailureMessage(error));
  }
}
