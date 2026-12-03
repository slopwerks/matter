import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show PlatformInt64, PlatformInt64Util;
import 'package:material_ui/material_ui.dart';

import '../../providers/auth_provider.dart';
import '../../providers/chat_provider.dart';
import '../../src/rust/api/matrix.dart' as rust;
import '../../theme/neu_colors.dart';
import '../../widgets/floating_app_bar.dart';
import '../../widgets/glass.dart';
import '../../widgets/material_detail_card.dart';
import '../../widgets/neu_action.dart';
import '../../widgets/neu_field.dart';
import '../../widgets/neu_surface.dart';
import '../../widgets/sheets.dart';
import 'action_failure_message.dart';
import 'room_moderation_helpers.dart';

/// Room power-level threshold editor (and read-only viewer for non-admins).
class RoomPermissionsPage extends ConsumerStatefulWidget {
  const RoomPermissionsPage({
    super.key,
    required this.roomId,
    required this.roomName,
  });

  final String roomId;
  final String roomName;

  @override
  ConsumerState<RoomPermissionsPage> createState() =>
      _RoomPermissionsPageState();
}

class _RoomPermissionsPageState extends ConsumerState<RoomPermissionsPage> {
  String? _openedUserId;
  bool _saving = false;
  int? _eventsDefault;
  int? _invite;
  int? _kick;
  int? _ban;
  int? _redact;
  int? _roomName;
  int? _roomAvatar;
  int? _roomTopic;
  int? _notificationsRoom;
  int? _usersDefault;
  int? _stateDefault;
  String? _initializedFromFingerprint;

  bool _accountActive() =>
      mounted && ref.read(activeUserIdProvider) == _openedUserId;

  @override
  void initState() {
    super.initState();
    _openedUserId = ref.read(activeUserIdProvider);
  }

  void _syncDraft(rust.RoomPowerLevelsInfo info) {
    final fingerprint = [
      info.usersDefault,
      info.eventsDefault,
      info.stateDefault,
      info.invite,
      info.kick,
      info.ban,
      info.redact,
      info.roomName,
      info.roomAvatar,
      info.roomTopic,
      info.notificationsRoom,
    ].join(':');
    if (_initializedFromFingerprint == fingerprint) return;
    _initializedFromFingerprint = fingerprint;
    _usersDefault = info.usersDefault.toInt();
    _eventsDefault = info.eventsDefault.toInt();
    _stateDefault = info.stateDefault.toInt();
    _invite = info.invite.toInt();
    _kick = info.kick.toInt();
    _ban = info.ban.toInt();
    _redact = info.redact.toInt();
    _roomName = info.roomName.toInt();
    _roomAvatar = info.roomAvatar.toInt();
    _roomTopic = info.roomTopic.toInt();
    _notificationsRoom = info.notificationsRoom.toInt();
  }

  bool _hasChanges(rust.RoomPowerLevelsInfo info) {
    return _usersDefault != info.usersDefault.toInt() ||
        _eventsDefault != info.eventsDefault.toInt() ||
        _stateDefault != info.stateDefault.toInt() ||
        _invite != info.invite.toInt() ||
        _kick != info.kick.toInt() ||
        _ban != info.ban.toInt() ||
        _redact != info.redact.toInt() ||
        _roomName != info.roomName.toInt() ||
        _roomAvatar != info.roomAvatar.toInt() ||
        _roomTopic != info.roomTopic.toInt() ||
        _notificationsRoom != info.notificationsRoom.toInt();
  }

  Future<void> _save(rust.RoomPowerLevelsInfo info) async {
    if (!_accountActive() || _saving || !info.canChangePowerLevels) return;
    if (!_hasChanges(info)) {
      neuToast(context, '没有需要保存的修改');
      return;
    }
    setState(() => _saving = true);
    try {
      PlatformInt64? diff(int? next, PlatformInt64 current) =>
          next != null && next != current.toInt()
          ? PlatformInt64Util.from(next)
          : null;
      await rust.updateRoomPowerLevels(
        accountUserId: _openedUserId ?? '',
        roomId: widget.roomId,
        update: rust.RoomPowerLevelUpdate(
          usersDefault: diff(_usersDefault, info.usersDefault),
          eventsDefault: diff(_eventsDefault, info.eventsDefault),
          stateDefault: diff(_stateDefault, info.stateDefault),
          invite: diff(_invite, info.invite),
          kick: diff(_kick, info.kick),
          ban: diff(_ban, info.ban),
          redact: diff(_redact, info.redact),
          roomName: diff(_roomName, info.roomName),
          roomAvatar: diff(_roomAvatar, info.roomAvatar),
          roomTopic: diff(_roomTopic, info.roomTopic),
          notificationsRoom: diff(_notificationsRoom, info.notificationsRoom),
        ),
      );
      if (!mounted || !_accountActive()) return;
      ref.invalidate(roomPowerLevelsProvider(widget.roomId));
      ref.invalidate(roomMembersProvider(widget.roomId));
      _initializedFromFingerprint = null;
      neuToast(context, '房间权限已更新');
    } catch (error) {
      if (!mounted || !_accountActive()) return;
      neuToast(context, actionFailureMessage(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickThreshold({
    required String title,
    required int current,
    required int maxLevel,
    required ValueChanged<int> onSelected,
  }) async {
    final presets = <({String label, int value})>[
      (label: '所有人 (0)', value: 0),
      (label: '版主 (50)', value: 50),
      (label: '管理员 (100)', value: 100),
    ].where((preset) => preset.value <= maxLevel).toList();
    var customText = '$current';
    String? customError;
    final picked = await showDialog<int>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, setDialogState) => AppDialogSurface(
          title: title,
          children: [
            for (final preset in presets)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(preset.label),
                trailing: current == preset.value
                    ? Icon(Icons.check_rounded, color: dialogContext.neu.accent)
                    : null,
                onTap: () => Navigator.of(dialogContext).pop(preset.value),
              ),
            const SizedBox(height: 8),
            if (dialogContext.isMaterial)
              TextField(
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: '自定义权限数值 (≤ $maxLevel)',
                  hintText: '$current',
                  errorText: customError,
                ),
                onChanged: (value) {
                  customText = value;
                  if (customError != null) {
                    setDialogState(() => customError = null);
                  }
                },
              )
            else ...[
              NeuTextField(
                hint: '自定义数值 (≤ $maxLevel)',
                onChanged: (value) {
                  customText = value;
                  if (customError != null) {
                    setDialogState(() => customError = null);
                  }
                },
              ),
              if (customError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    customError!,
                    style: Theme.of(dialogContext).textTheme.bodySmall
                        ?.copyWith(color: dialogContext.neu.error),
                  ),
                ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: NeuButton(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    child: const Center(child: Text('取消')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: NeuButton(
                    accent: true,
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    onPressed: () {
                      final parsed = int.tryParse(customText.trim());
                      if (parsed == null) {
                        setDialogState(() => customError = '请输入有效整数');
                        return;
                      }
                      if (parsed > maxLevel) {
                        setDialogState(
                          () => customError = '不能高于当前账号权限 ($maxLevel)',
                        );
                        return;
                      }
                      Navigator.of(dialogContext).pop(parsed);
                    },
                    child: const Center(child: Text('确定')),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    if (picked != null && mounted) {
      setState(() => onSelected(picked));
    }
  }

  String _thresholdLabel(int value) => switch (value) {
    0 => '所有人 (0)',
    50 => '版主 (50)',
    100 => '管理员 (100)',
    _ => '等级 $value',
  };

  Widget _thresholdTile({
    required IconData icon,
    required String title,
    String? subtitle,
    required int value,
    required bool editable,
    required int maxLevel,
    required ValueChanged<int> onChanged,
  }) {
    final label = _thresholdLabel(value);
    if (context.isMaterial) {
      return ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(icon, color: context.neu.accent),
        title: Text(title),
        subtitle: subtitle == null ? null : Text(subtitle),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: context.neu.textSecondary),
            ),
            if (editable) ...[
              const SizedBox(width: 4),
              const Icon(Icons.unfold_more_rounded, size: 18),
            ],
          ],
        ),
        onTap: editable
            ? () => unawaited(
                _pickThreshold(
                  title: title,
                  current: value,
                  maxLevel: maxLevel,
                  onSelected: onChanged,
                ),
              )
            : null,
      );
    }
    return NeuAction(
      label: title,
      onTap: editable
          ? () => unawaited(
              _pickThreshold(
                title: title,
                current: value,
                maxLevel: maxLevel,
                onSelected: onChanged,
              ),
            )
          : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Icon(icon, size: 20, color: context.neu.accent),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: Theme.of(context).textTheme.bodyLarge),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      style: Theme.of(context).textTheme.bodySmall,
                    ),
                ],
              ),
            ),
            Text(
              label,
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: context.neu.textSecondary),
            ),
            if (editable)
              Icon(
                Icons.unfold_more_rounded,
                size: 18,
                color: context.neu.textTertiary,
              ),
          ],
        ),
      ),
    );
  }

  Widget _section({required String title, required List<Widget> children}) {
    if (context.isMaterial) {
      return MaterialDetailCard(
        title: title,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      );
    }
    return NeuSurface(
      color: context.neu.card,
      radius: NeuRadius.surface,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleSmall),
          ...children,
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_accountActive()) {
      return Scaffold(
        backgroundColor: context.neu.base,
        appBar: context.isMaterial
            ? buildFloatingAppBar(title: const Text('权限设置'))
            : null,
        body: const Center(child: Text('账号已切换')),
      );
    }
    final infoAsync = ref.watch(roomPowerLevelsProvider(widget.roomId));
    final info = infoAsync.value;
    if (info != null) {
      _syncDraft(info);
    }
    final colors = context.neu;
    final viewPaddingTop = MediaQuery.viewPaddingOf(context).top;
    final contentInset = context.isMaterial
        ? ((MediaQuery.sizeOf(context).width - 720) / 2).clamp(
            0.0,
            double.infinity,
          )
        : 0.0;
    final canSave =
        info != null &&
        info.canChangePowerLevels &&
        !_saving &&
        _hasChanges(info);

    return Scaffold(
      backgroundColor: colors.base,
      extendBodyBehindAppBar: context.isMaterial,
      appBar: context.isMaterial
          ? buildFloatingAppBar(
              title: const Text('权限设置'),
              actions: [
                if (_saving)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: SizedBox.square(
                      dimension: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                else if (info?.canChangePowerLevels == true)
                  IconButton(
                    icon: const Icon(Icons.save_outlined),
                    tooltip: '保存权限设置',
                    onPressed: canSave ? () => _save(info) : null,
                  ),
              ],
            )
          : null,
      body: Stack(
        children: [
          Positioned.fill(
            left: contentInset,
            right: contentInset,
            child: infoAsync.when(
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
                      ref.invalidate(roomPowerLevelsProvider(widget.roomId)),
                  child: Text('加载失败: ${actionFailureMessage(error)}'),
                ),
              ),
              data: (loaded) {
                if (loaded == null) {
                  return const Center(child: Text('暂无权限信息'));
                }
                final editable = loaded.canChangePowerLevels && !_saving;
                final maxLevel = maxAssignablePowerLevel(loaded);
                final eventsDefault =
                    _eventsDefault ?? loaded.eventsDefault.toInt();
                final muteAllEnabled = eventsDefault >= 50;
                return ListView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    viewPaddingTop + kToolbarHeight + 8,
                    16,
                    32,
                  ),
                  children: [
                    if (!loaded.canChangePowerLevels)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text(
                          '当前账号无权修改此房间的权限设置（仅管理员或创建者可编辑）',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    _section(
                      title: '发言与通知',
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          activeThumbColor: colors.accent,
                          title: const Text('全员禁言（仅版主及以上可发言）'),
                          subtitle: Text(
                            muteAllEnabled
                                ? '当前最低发言等级为 $eventsDefault'
                                : '当前允许普通成员发言 ($eventsDefault)',
                          ),
                          value: muteAllEnabled,
                          onChanged: editable && maxLevel >= 50
                              ? (value) => setState(
                                  () => _eventsDefault = value ? 50 : 0,
                                )
                              : null,
                        ),
                        _thresholdTile(
                          icon: Icons.chat_bubble_outline_rounded,
                          title: '发送消息最低等级',
                          value: eventsDefault,
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _eventsDefault = v,
                        ),
                        _thresholdTile(
                          icon: Icons.notifications_active_outlined,
                          title: '发送 @room 提醒',
                          value:
                              _notificationsRoom ??
                              loaded.notificationsRoom.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _notificationsRoom = v,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _section(
                      title: '成员治理权限',
                      children: [
                        _thresholdTile(
                          icon: Icons.person_add_outlined,
                          title: '邀请成员',
                          value: _invite ?? loaded.invite.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _invite = v,
                        ),
                        _thresholdTile(
                          icon: Icons.person_remove_outlined,
                          title: '移出成员',
                          value: _kick ?? loaded.kick.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _kick = v,
                        ),
                        _thresholdTile(
                          icon: Icons.gavel_rounded,
                          title: '封禁与解封成员',
                          value: _ban ?? loaded.ban.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _ban = v,
                        ),
                        _thresholdTile(
                          icon: Icons.delete_sweep_outlined,
                          title: '删除他人消息',
                          value: _redact ?? loaded.redact.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _redact = v,
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    _section(
                      title: '房间资料与默认等级',
                      children: [
                        _thresholdTile(
                          icon: Icons.drive_file_rename_outline_rounded,
                          title: '修改房间名称',
                          value: _roomName ?? loaded.roomName.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _roomName = v,
                        ),
                        _thresholdTile(
                          icon: Icons.image_outlined,
                          title: '修改房间头像',
                          value: _roomAvatar ?? loaded.roomAvatar.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _roomAvatar = v,
                        ),
                        _thresholdTile(
                          icon: Icons.subject_rounded,
                          title: '修改房间主题',
                          value: _roomTopic ?? loaded.roomTopic.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _roomTopic = v,
                        ),
                        _thresholdTile(
                          icon: Icons.tune_rounded,
                          title: '其他状态事件默认门槛',
                          value: _stateDefault ?? loaded.stateDefault.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _stateDefault = v,
                        ),
                        _thresholdTile(
                          icon: Icons.badge_outlined,
                          title: '新成员默认等级',
                          value: _usersDefault ?? loaded.usersDefault.toInt(),
                          editable: editable,
                          maxLevel: maxLevel,
                          onChanged: (v) => _usersDefault = v,
                        ),
                      ],
                    ),
                  ],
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
                            '权限设置',
                            style: Theme.of(context).textTheme.titleLarge,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (_saving)
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                color: colors.accent,
                                strokeWidth: 2,
                              ),
                            ),
                          )
                        else if (info?.canChangePowerLevels == true)
                          NeuIconButton(
                            icon: Icons.save_outlined,
                            size: 40,
                            tooltip: '保存权限设置',
                            onPressed: canSave ? () => _save(info) : null,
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
