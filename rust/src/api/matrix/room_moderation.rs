//! Room moderation, power levels, and content/room reporting implementation.

use super::*;
use matrix_sdk::ruma::{
    api::client::{membership::get_member_events, state::get_state_event_for_key},
    events::{
        room::{
            member::{MembershipState, RoomMemberEvent},
            power_levels::{
                RoomPowerLevels, RoomPowerLevelsEventContent, RoomPowerLevelsSource, UserPowerLevel,
            },
        },
        StateEventType,
    },
    Int, OwnedUserId, UserId,
};

fn normalize_reason(reason: Option<String>) -> Option<String> {
    reason
        .map(|value| value.trim().to_string())
        .filter(|value| !value.is_empty())
}

pub(super) fn parse_banned_member_event(
    raw: &matrix_sdk::ruma::serde::Raw<RoomMemberEvent>,
) -> Result<Option<BannedMember>, String> {
    let event: RoomMemberEvent = raw
        .deserialize()
        .map_err(|error| api_err("rooms", format!("无法解析封禁成员数据: {error}")))?;
    let RoomMemberEvent::Original(event) = event else {
        return Ok(None);
    };
    if event.content.membership != MembershipState::Ban {
        return Ok(None);
    }
    let user_id = event.state_key.to_string();
    let display_name = event
        .content
        .displayname
        .filter(|name| !name.trim().is_empty())
        .unwrap_or_else(|| user_id.clone());
    Ok(Some(BannedMember {
        user_id,
        display_name,
        avatar_url: event.content.avatar_url.map(|url| url.to_string()),
        reason: normalize_reason(event.content.reason),
    }))
}

pub(super) fn parse_power_levels_content(raw: &str) -> Result<RoomPowerLevelsEventContent, String> {
    // `RoomPowerLevelsEventContent` defaults every field on deserialization, so
    // a full state event wrapper `{ "type": ..., "content": { ... } }` would
    // silently decode as all-defaults if deserialized directly as content.
    // Unwrap `content` first whenever the server returned a state-event envelope.
    let value: serde_json::Value = serde_json::from_str(raw)
        .map_err(|_| api_err("rooms", "无法解析房间权限配置，请重试。".to_string()))?;
    if let Some(content) = value.get("content").filter(|v| v.is_object()) {
        if value.get("type").is_some() || value.get("state_key").is_some() {
            return serde_json::from_value::<RoomPowerLevelsEventContent>(content.clone())
                .map_err(|_| api_err("rooms", "无法解析房间权限配置，请重试。".to_string()));
        }
    }
    serde_json::from_value::<RoomPowerLevelsEventContent>(value)
        .map_err(|_| api_err("rooms", "无法解析房间权限配置，请重试。".to_string()))
}

fn is_not_found_http_error(error: &matrix_sdk::HttpError) -> bool {
    let text = format!("{error}");
    text.contains("M_NOT_FOUND") || text.contains("404")
}

async fn fetch_authoritative_power_levels(
    client: &Client,
    room: &Room,
) -> Result<RoomPowerLevels, String> {
    let request = get_state_event_for_key::v3::Request::new(
        room.room_id().to_owned(),
        StateEventType::RoomPowerLevels,
        String::new(),
    );
    let creators = room.creators().unwrap_or_default();
    let rules = room.clone_info().room_version_rules_or_default();
    let source = match client.send(request).await {
        Ok(response) => {
            let content = parse_power_levels_content(response.event_or_content.get())?;
            RoomPowerLevelsSource::Original(content)
        }
        Err(error) if is_not_found_http_error(&error) => RoomPowerLevelsSource::None,
        Err(error) => {
            return Err(api_err(
                "rooms",
                format!("无法获取房间权限配置，请重试: {error}"),
            ));
        }
    };
    Ok(RoomPowerLevels::new(source, &rules.authorization, creators))
}

pub(super) fn build_power_levels_info(
    power_levels: &RoomPowerLevels,
    me: &UserId,
    creators: &[OwnedUserId],
) -> RoomPowerLevelsInfo {
    let my_pl = power_levels.for_user(me);
    let (my_power_level, my_is_creator) = match my_pl {
        UserPowerLevel::Infinite => (i64::MAX, true),
        UserPowerLevel::Int(level) => (i64::from(level), creators.iter().any(|c| c == me)),
        _ => (0, creators.iter().any(|c| c == me)),
    };
    let mut creator_ids: Vec<String> = creators.iter().map(ToString::to_string).collect();
    creator_ids.sort();
    creator_ids.dedup();

    let mut user_levels: Vec<MemberPowerLevel> = power_levels
        .users
        .iter()
        .map(|(user_id, level)| MemberPowerLevel {
            user_id: user_id.to_string(),
            power_level: i64::from(*level),
        })
        .collect();
    user_levels.sort_by(|a, b| a.user_id.cmp(&b.user_id));

    RoomPowerLevelsInfo {
        my_user_id: me.to_string(),
        my_power_level,
        my_is_creator,
        creator_ids,
        user_levels,
        users_default: i64::from(power_levels.users_default),
        events_default: i64::from(power_levels.events_default),
        state_default: i64::from(power_levels.state_default),
        invite: i64::from(power_levels.invite),
        kick: i64::from(power_levels.kick),
        ban: i64::from(power_levels.ban),
        redact: i64::from(power_levels.redact),
        room_name: i64::from(power_levels.for_state(StateEventType::RoomName)),
        room_avatar: i64::from(power_levels.for_state(StateEventType::RoomAvatar)),
        room_topic: i64::from(power_levels.for_state(StateEventType::RoomTopic)),
        notifications_room: i64::from(power_levels.notifications.room),
        can_invite: power_levels.user_can_invite(me),
        can_kick: power_levels.user_can_kick(me),
        can_ban: power_levels.user_can_ban(me),
        can_unban: power_levels.user_can_unban(me),
        can_redact_other: power_levels.user_can_redact_event_of_other(me),
        can_change_power_levels: power_levels
            .user_can_send_state(me, StateEventType::RoomPowerLevels),
    }
}

pub(super) fn apply_member_power_level_change(
    power_levels: &mut RoomPowerLevels,
    acting_user_id: &UserId,
    target_user_id: &UserId,
    new_level: Int,
) -> Result<(), String> {
    if !power_levels.user_can_change_user_power_level(acting_user_id, target_user_id) {
        return Err(api_err("rooms", "没有权限修改该成员的权限等级".to_string()));
    }
    let acting_pl = power_levels.for_user(acting_user_id);
    if UserPowerLevel::from(new_level) > acting_pl {
        return Err(api_err(
            "rooms",
            "不能设置高于自己权限等级的权限值".to_string(),
        ));
    }
    if new_level == power_levels.users_default {
        power_levels.users.remove(target_user_id);
    } else {
        power_levels
            .users
            .insert(target_user_id.to_owned(), new_level);
    }
    Ok(())
}

pub(super) fn apply_room_power_level_update(
    power_levels: &mut RoomPowerLevels,
    acting_user_id: &UserId,
    update: &RoomPowerLevelUpdate,
) -> Result<(), String> {
    if !power_levels.user_can_send_state(acting_user_id, StateEventType::RoomPowerLevels) {
        return Err(api_err("rooms", "没有权限修改房间权限设置".to_string()));
    }
    let parse_int = |value: i64| -> Result<Int, String> {
        Int::try_from(value).map_err(|_| api_err("rooms", format!("权限等级超出有效范围: {value}")))
    };
    let acting_pl = power_levels.for_user(acting_user_id);
    let check_cap = |level: Int| -> Result<(), String> {
        if UserPowerLevel::from(level) > acting_pl {
            return Err(api_err(
                "rooms",
                "权限门槛不能高于当前用户自身的权限等级".to_string(),
            ));
        }
        Ok(())
    };

    if let Some(v) = update.users_default {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.users_default = level;
    }
    if let Some(v) = update.events_default {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.events_default = level;
    }
    if let Some(v) = update.state_default {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.state_default = level;
    }
    if let Some(v) = update.invite {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.invite = level;
    }
    if let Some(v) = update.kick {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.kick = level;
    }
    if let Some(v) = update.ban {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.ban = level;
    }
    if let Some(v) = update.redact {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.redact = level;
    }
    if let Some(v) = update.room_name {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels
            .events
            .insert(StateEventType::RoomName.into(), level);
    }
    if let Some(v) = update.room_avatar {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels
            .events
            .insert(StateEventType::RoomAvatar.into(), level);
    }
    if let Some(v) = update.room_topic {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels
            .events
            .insert(StateEventType::RoomTopic.into(), level);
    }
    if let Some(v) = update.notifications_room {
        let level = parse_int(v)?;
        check_cap(level)?;
        power_levels.notifications.room = level;
    }
    Ok(())
}

pub(super) async fn get_room_banned_members(room_id: String) -> Result<Vec<BannedMember>, String> {
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    let room = joined_non_space_room(&client, &room_id)?;
    let mut request = get_member_events::v3::Request::new(room.room_id().to_owned());
    request.membership = Some(MembershipState::Ban);
    let response = run_bounded(async move {
        client
            .send(request)
            .await
            .map_err(|error| api_err("rooms", format!("无法加载封禁成员列表: {error}")))
    })
    .await?;
    let mut banned = Vec::with_capacity(response.chunk.len());
    for raw in &response.chunk {
        if let Some(member) = parse_banned_member_event(raw)? {
            banned.push(member);
        }
    }
    banned.sort_by(|a, b| {
        a.display_name
            .to_lowercase()
            .cmp(&b.display_name.to_lowercase())
            .then_with(|| a.user_id.cmp(&b.user_id))
    });
    Ok(banned)
}

pub(super) async fn kick_room_member(
    account_user_id: String,
    room_id: String,
    user_id: String,
    reason: Option<String>,
) -> Result<(), String> {
    let generation = SYNC_GENERATION.load(Ordering::SeqCst);
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let me = client
        .user_id()
        .ok_or_else(|| api_err("account", "No active user".to_string()))?
        .to_owned();
    let room = joined_non_space_room(&client, &room_id)?;
    let target_user_id = UserId::parse(user_id.trim())
        .map_err(|error| api_err("rooms", format!("无效的用户 ID: {error}")))?;
    if target_user_id == me {
        return Err(api_err("rooms", "不能移出自己，请使用退出房间".to_string()));
    }
    let reason = normalize_reason(reason);
    run_bounded(async move {
        room.kick_user(&target_user_id, reason.as_deref())
            .await
            .map_err(|error| api_err("rooms", format!("移出成员失败: {error}")))?;
        Ok(())
    })
    .await?;
    notify_sync_event_for_generation(generation, SyncEvent::RoomMembersChanged { room_id });
    notify_sync_event_for_generation(generation, SyncEvent::SyncCompleted);
    Ok(())
}

pub(super) async fn ban_room_member(
    account_user_id: String,
    room_id: String,
    user_id: String,
    reason: Option<String>,
) -> Result<(), String> {
    let generation = SYNC_GENERATION.load(Ordering::SeqCst);
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let me = client
        .user_id()
        .ok_or_else(|| api_err("account", "No active user".to_string()))?
        .to_owned();
    let room = joined_non_space_room(&client, &room_id)?;
    let target_user_id = UserId::parse(user_id.trim())
        .map_err(|error| api_err("rooms", format!("无效的用户 ID: {error}")))?;
    if target_user_id == me {
        return Err(api_err("rooms", "不能封禁自己".to_string()));
    }
    let reason = normalize_reason(reason);
    run_bounded(async move {
        room.ban_user(&target_user_id, reason.as_deref())
            .await
            .map_err(|error| api_err("rooms", format!("封禁成员失败: {error}")))?;
        Ok(())
    })
    .await?;
    notify_sync_event_for_generation(generation, SyncEvent::RoomMembersChanged { room_id });
    notify_sync_event_for_generation(generation, SyncEvent::SyncCompleted);
    Ok(())
}

pub(super) async fn unban_room_member(
    account_user_id: String,
    room_id: String,
    user_id: String,
    reason: Option<String>,
) -> Result<(), String> {
    let generation = SYNC_GENERATION.load(Ordering::SeqCst);
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let room = joined_non_space_room(&client, &room_id)?;
    let target_user_id = UserId::parse(user_id.trim())
        .map_err(|error| api_err("rooms", format!("无效的用户 ID: {error}")))?;
    let reason = normalize_reason(reason);
    run_bounded(async move {
        room.unban_user(&target_user_id, reason.as_deref())
            .await
            .map_err(|error| api_err("rooms", format!("解除封禁失败: {error}")))?;
        Ok(())
    })
    .await?;
    notify_sync_event_for_generation(generation, SyncEvent::RoomMembersChanged { room_id });
    notify_sync_event_for_generation(generation, SyncEvent::SyncCompleted);
    Ok(())
}

pub(super) async fn get_room_power_levels(room_id: String) -> Result<RoomPowerLevelsInfo, String> {
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    let me = client
        .user_id()
        .ok_or_else(|| api_err("account", "No active user".to_string()))?
        .to_owned();
    let room = joined_non_space_room(&client, &room_id)?;
    let creators = room.creators().unwrap_or_default();
    run_bounded(async move {
        let power_levels = match fetch_authoritative_power_levels(&client, &room).await {
            Ok(levels) => levels,
            Err(server_err) => match room.power_levels().await {
                Ok(cached) => cached,
                Err(_) => return Err(server_err),
            },
        };
        Ok(build_power_levels_info(&power_levels, &me, &creators))
    })
    .await
}

pub(super) async fn set_member_power_level(
    account_user_id: String,
    room_id: String,
    user_id: String,
    power_level: i64,
) -> Result<(), String> {
    let generation = SYNC_GENERATION.load(Ordering::SeqCst);
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let me = client
        .user_id()
        .ok_or_else(|| api_err("account", "No active user".to_string()))?
        .to_owned();
    let room = joined_non_space_room(&client, &room_id)?;
    let target_user_id = UserId::parse(user_id.trim())
        .map_err(|error| api_err("rooms", format!("无效的用户 ID: {error}")))?;
    let level = Int::try_from(power_level)
        .map_err(|_| api_err("rooms", format!("权限等级超出有效范围: {power_level}")))?;

    let expected_instance_id = CLIENTS
        .read()
        .await
        .get(&account_user_id)
        .map(|e| e.instance_id);
    let lifecycle_protection = client.lifecycle_protection();
    let room_id_for_event = room_id.clone();

    run_bounded_mutation(
        format!("power_levels:{room_id}"),
        lifecycle_protection,
        async move {
            let mutation_client = room.client();
            if !mutation_client.matrix_auth().logged_in() {
                return Err(api_err("rooms", "当前账号已登出，请重新登录。".to_string()));
            }
            let is_current_client = CLIENTS
                .read()
                .await
                .get(&account_user_id)
                .map(|e| e.instance_id)
                == expected_instance_id;
            if !is_current_client {
                return Err(api_err("rooms", "当前账号已切换，请重试。".to_string()));
            }
            let mut power_levels =
                fetch_authoritative_power_levels(&mutation_client, &room).await?;
            apply_member_power_level_change(&mut power_levels, &me, &target_user_id, level)?;
            let content = RoomPowerLevelsEventContent::try_from(power_levels)
                .map_err(|error| api_err("rooms", format!("无效的权限配置: {error}")))?;
            room.send_state_event(content)
                .await
                .map_err(|error| api_err("rooms", format!("更新成员权限失败: {error}")))?;
            notify_sync_event_for_generation(
                generation,
                SyncEvent::RoomMembersChanged {
                    room_id: room_id_for_event,
                },
            );
            notify_sync_event_for_generation(generation, SyncEvent::SyncCompleted);
            Ok(())
        },
    )
    .await
}

pub(super) async fn update_room_power_levels(
    account_user_id: String,
    room_id: String,
    update: RoomPowerLevelUpdate,
) -> Result<(), String> {
    let generation = SYNC_GENERATION.load(Ordering::SeqCst);
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let me = client
        .user_id()
        .ok_or_else(|| api_err("account", "No active user".to_string()))?
        .to_owned();
    let room = joined_non_space_room(&client, &room_id)?;

    let expected_instance_id = CLIENTS
        .read()
        .await
        .get(&account_user_id)
        .map(|e| e.instance_id);
    let lifecycle_protection = client.lifecycle_protection();
    let room_id_for_event = room_id.clone();

    run_bounded_mutation(
        format!("power_levels:{room_id}"),
        lifecycle_protection,
        async move {
            let mutation_client = room.client();
            if !mutation_client.matrix_auth().logged_in() {
                return Err(api_err("rooms", "当前账号已登出，请重新登录。".to_string()));
            }
            let is_current_client = CLIENTS
                .read()
                .await
                .get(&account_user_id)
                .map(|e| e.instance_id)
                == expected_instance_id;
            if !is_current_client {
                return Err(api_err("rooms", "当前账号已切换，请重试。".to_string()));
            }
            let mut power_levels =
                fetch_authoritative_power_levels(&mutation_client, &room).await?;
            apply_room_power_level_update(&mut power_levels, &me, &update)?;
            let content = RoomPowerLevelsEventContent::try_from(power_levels)
                .map_err(|error| api_err("rooms", format!("无效的权限配置: {error}")))?;
            room.send_state_event(content)
                .await
                .map_err(|error| api_err("rooms", format!("更新房间权限失败: {error}")))?;
            notify_sync_event_for_generation(
                generation,
                SyncEvent::RoomMembersChanged {
                    room_id: room_id_for_event,
                },
            );
            notify_sync_event_for_generation(generation, SyncEvent::SyncCompleted);
            Ok(())
        },
    )
    .await
}

pub(super) async fn report_message(
    account_user_id: String,
    room_id: String,
    event_id: String,
    reason: Option<String>,
) -> Result<(), String> {
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let room = joined_non_space_room(&client, &room_id)?;
    let parsed_event_id = matrix_sdk::ruma::EventId::parse(event_id.trim())
        .map_err(|error| api_err("rooms", format!("无效的事件 ID: {error}")))?;
    let reason = normalize_reason(reason);
    run_bounded(async move {
        room.report_content(parsed_event_id, reason)
            .await
            .map_err(|error| api_err("rooms", format!("举报消息失败: {error}")))?;
        Ok(())
    })
    .await
}

pub(super) async fn report_room(
    account_user_id: String,
    room_id: String,
    reason: String,
) -> Result<(), String> {
    let client = get_client()
        .await
        .ok_or_else(|| api_err("rooms", "No client created.".to_string()))?;
    ensure_account_matches(&client, &account_user_id)?;
    let room = get_room_by_id(&client, &room_id)?;
    let reason = reason.trim().to_string();
    if reason.is_empty() {
        return Err(api_err("rooms", "请填写举报原因".to_string()));
    }
    run_bounded(async move {
        room.report_room(reason)
            .await
            .map_err(|error| api_err("rooms", format!("举报房间失败: {error}")))?;
        Ok(())
    })
    .await
}
