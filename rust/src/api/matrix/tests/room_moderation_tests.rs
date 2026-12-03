use super::room_moderation::{
    apply_member_power_level_change, apply_room_power_level_update, build_power_levels_info,
    parse_banned_member_event, parse_power_levels_content,
};
use super::RoomPowerLevelUpdate;
use matrix_sdk::ruma::{
    events::room::{
        member::RoomMemberEvent,
        power_levels::{RoomPowerLevels, RoomPowerLevelsEventContent, RoomPowerLevelsSource},
    },
    events::StateEventType,
    int,
    room_version_rules::AuthorizationRules,
    serde::Raw,
    user_id,
};

fn v10_power_levels() -> RoomPowerLevels {
    let creator = user_id!("@creator:example.org").to_owned();
    let admin = user_id!("@admin:example.org").to_owned();
    let mod_user = user_id!("@mod:example.org").to_owned();
    let mut content = RoomPowerLevelsEventContent::new(&AuthorizationRules::V10);
    content
        .events
        .insert(StateEventType::RoomPowerLevels.into(), int!(100));
    content.users.insert(creator.clone(), int!(100));
    content.users.insert(admin, int!(100));
    content.users.insert(mod_user, int!(50));
    RoomPowerLevels::new(
        RoomPowerLevelsSource::Original(content),
        &AuthorizationRules::V10,
        [creator],
    )
}

fn v12_power_levels() -> RoomPowerLevels {
    let creator = user_id!("@creator:example.org").to_owned();
    let admin = user_id!("@admin:example.org").to_owned();
    let mut content = RoomPowerLevelsEventContent::new(&AuthorizationRules::V12);
    content
        .events
        .insert(StateEventType::RoomPowerLevels.into(), int!(100));
    content.users.insert(admin, int!(100));
    RoomPowerLevels::new(
        RoomPowerLevelsSource::Original(content),
        &AuthorizationRules::V12,
        [creator],
    )
}

#[test]
fn parses_banned_member_event_with_reason_and_ignores_other_memberships() {
    let ban_raw: Raw<RoomMemberEvent> = serde_json::from_value(serde_json::json!({
        "type": "m.room.member",
        "room_id": "!room:example.org",
        "state_key": "@spammer:example.org",
        "sender": "@admin:example.org",
        "event_id": "$ban1:example.org",
        "origin_server_ts": 1000,
        "content": {
            "membership": "ban",
            "displayname": "Spammer",
            "reason": "  广告刷屏  "
        }
    }))
    .unwrap();
    let parsed = parse_banned_member_event(&ban_raw).unwrap().unwrap();
    assert_eq!(parsed.user_id, "@spammer:example.org");
    assert_eq!(parsed.display_name, "Spammer");
    assert_eq!(parsed.reason.as_deref(), Some("广告刷屏"));

    let join_raw: Raw<RoomMemberEvent> = serde_json::from_value(serde_json::json!({
        "type": "m.room.member",
        "room_id": "!room:example.org",
        "state_key": "@alice:example.org",
        "sender": "@alice:example.org",
        "event_id": "$join1:example.org",
        "origin_server_ts": 1001,
        "content": {
            "membership": "join",
            "displayname": "Alice"
        }
    }))
    .unwrap();
    assert!(parse_banned_member_event(&join_raw).unwrap().is_none());
}

#[test]
fn parses_bare_and_wrapped_power_levels_content() {
    let bare = r#"{"ban":50,"kick":50,"users":{"@alice:example.org":100}}"#;
    let parsed_bare = parse_power_levels_content(bare).unwrap();
    assert_eq!(parsed_bare.ban, int!(50));
    assert_eq!(
        parsed_bare.users.get(user_id!("@alice:example.org")),
        Some(&int!(100))
    );

    let wrapped = r#"{"type":"m.room.power_levels","state_key":"","content":{"ban":60,"kick":40}}"#;
    let parsed_wrapped = parse_power_levels_content(wrapped).unwrap();
    assert_eq!(parsed_wrapped.ban, int!(60));
    assert_eq!(parsed_wrapped.kick, int!(40));
}

#[test]
fn member_power_level_changes_enforce_hierarchy_and_default_cleanup() {
    let mut pls = v10_power_levels();
    let creator = user_id!("@creator:example.org");
    let admin = user_id!("@admin:example.org");
    let mod_user = user_id!("@mod:example.org");
    let alice = user_id!("@alice:example.org");

    // Admin can promote Alice to moderator (50)
    apply_member_power_level_change(&mut pls, admin, alice, int!(50)).unwrap();
    assert_eq!(pls.users.get(alice), Some(&int!(50)));

    // Admin can demote Alice back to default (0) which removes explicit map entry
    apply_member_power_level_change(&mut pls, admin, alice, int!(0)).unwrap();
    assert!(!pls.users.contains_key(alice));

    // Equal-level admin cannot change creator (100 >= 100)
    assert!(apply_member_power_level_change(&mut pls, admin, creator, int!(0)).is_err());

    // Moderator (50) cannot change power levels at all (requires 100)
    assert!(apply_member_power_level_change(&mut pls, mod_user, alice, int!(10)).is_err());

    // Creator cannot set a level higher than their own (101 > 100 in v10)
    assert!(apply_member_power_level_change(&mut pls, creator, alice, int!(101)).is_err());

    // User can demote self
    apply_member_power_level_change(&mut pls, admin, admin, int!(50)).unwrap();
    assert_eq!(pls.users.get(admin), Some(&int!(50)));
}

#[test]
fn v12_privileged_creator_is_immutable_and_has_infinite_authority() {
    let mut pls = v12_power_levels();
    let creator = user_id!("@creator:example.org");
    let admin = user_id!("@admin:example.org");
    let alice = user_id!("@alice:example.org");

    // Admin (100) cannot modify privileged creator
    assert!(apply_member_power_level_change(&mut pls, admin, creator, int!(0)).is_err());

    // Privileged creator can promote someone to 150
    apply_member_power_level_change(&mut pls, creator, alice, int!(150)).unwrap();
    assert_eq!(pls.users.get(alice), Some(&int!(150)));

    let info = build_power_levels_info(&pls, creator, &[creator.to_owned()]);
    assert!(info.my_is_creator);
    assert_eq!(info.my_power_level, i64::MAX);
    assert!(info.can_change_power_levels);
    assert!(info.can_ban);
    assert!(info.can_unban);
}

#[test]
fn room_power_level_threshold_updates_validate_permissions_and_apply() {
    let mut pls = v10_power_levels();
    let admin = user_id!("@admin:example.org");
    let mod_user = user_id!("@mod:example.org");

    let update = RoomPowerLevelUpdate {
        events_default: Some(50),
        invite: Some(50),
        kick: Some(50),
        ban: Some(75),
        redact: Some(50),
        room_name: Some(100),
        notifications_room: Some(80),
        ..Default::default()
    };

    // Moderator lacks RoomPowerLevels state permission
    assert!(apply_room_power_level_update(&mut pls, mod_user, &update).is_err());

    // Admin applies valid thresholds
    apply_room_power_level_update(&mut pls, admin, &update).unwrap();
    assert_eq!(pls.events_default, int!(50));
    assert_eq!(pls.invite, int!(50));
    assert_eq!(pls.ban, int!(75));
    assert_eq!(pls.for_state(StateEventType::RoomName), int!(100));
    assert_eq!(pls.notifications.room, int!(80));

    // Cannot set threshold above acting user's own power level
    let too_high = RoomPowerLevelUpdate {
        ban: Some(150),
        ..Default::default()
    };
    assert!(apply_room_power_level_update(&mut pls, admin, &too_high).is_err());
}
