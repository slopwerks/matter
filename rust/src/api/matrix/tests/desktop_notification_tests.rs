use super::*;
use crate::api::matrix::{
    runtime::*,
    test_support::{AccountTestState, ACCOUNT_TEST_LOCK},
    ACTIVE_USER, CLIENTS,
};
use matrix_sdk::{
    ruma::{event_id, events::room::ImageInfo, mxc_uri, room_id, user_id, RoomId},
    test_utils::mocks::MatrixMockServer,
};
use matrix_sdk_test::{event_factory::EventFactory, JoinedRoomBuilder};
use std::sync::{Arc, Mutex};
use std::time::Duration;

async fn install_test_client(client: &Client) {
    let user_id = client.user_id().unwrap().to_string();
    let identity = ClientIdentity {
        user_id: user_id.clone(),
        instance_id: u64::MAX - 7,
    };
    *ACTIVE_USER.write().await = Some(user_id.clone());
    CLIENTS.write().await.insert(
        user_id,
        ClientEntry {
            client: client.clone(),
            data_dir: String::new(),
            search_index_dir: Default::default(),
            instance_id: identity.instance_id,
            room_key_task: tokio::spawn(std::future::pending()),
        },
    );
    install(client, identity).await;
}

async fn join_room(server: &MatrixMockServer, client: &Client, room_id: &RoomId) {
    let factory = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@bob:localhost"));
    server.mock_room_state_encryption().plain().mount().await;
    server
        .sync_room(
            client,
            JoinedRoomBuilder::new(room_id)
                .add_state_event(
                    factory
                        .member(client.user_id().unwrap())
                        .into_raw_sync_state(),
                )
                .add_state_event(
                    factory
                        .member(user_id!("@bob:localhost"))
                        .into_raw_sync_state(),
                ),
        )
        .await;
}

async fn set_rules(
    server: &MatrixMockServer,
    client: &Client,
    room_id: &RoomId,
    mode: Option<&str>,
    custom_sticker: bool,
) {
    let mut rules = serde_json::to_value(matrix_sdk::ruma::push::Ruleset::server_default(
        client.user_id().unwrap(),
    ))
    .unwrap();
    rules
        .as_object_mut()
        .unwrap()
        .entry("room")
        .or_insert_with(|| serde_json::json!([]));
    if let Some(mode) = mode {
        if mode == "master" {
            let master = rules["override"]
                .as_array_mut()
                .unwrap()
                .iter_mut()
                .find(|rule| rule["rule_id"] == ".m.rule.master")
                .unwrap();
            master["enabled"] = serde_json::json!(true);
        } else if mode == "mute" {
            rules["override"].as_array_mut().unwrap().insert(
                0,
                serde_json::json!({
                    "rule_id": room_id, "default": false, "enabled": true,
                    "conditions": [{"kind":"event_match","key":"room_id","pattern":room_id}],
                    "actions": [],
                }),
            );
        } else {
            rules["room"]
                .as_array_mut()
                .unwrap()
                .push(serde_json::json!({
                    "rule_id":room_id, "default":false, "enabled":true,
                    "actions":if mode == "all" { vec!["notify"] } else { vec![] },
                }));
        }
    }
    if custom_sticker {
        rules["override"].as_array_mut().unwrap().insert(
            0,
            serde_json::json!({
                "rule_id":"stickers", "default":false, "enabled":true,
                "conditions":[{"kind":"event_match","key":"type","pattern":"m.sticker"}],
                "actions":["notify"],
            }),
        );
    }
    server
        .mock_sync()
        .ok_and_run(client, |sync| {
            sync.add_custom_global_account_data(serde_json::json!({
                "type":"m.push_rules","content":{"global":rules},
            }));
        })
        .await;
}

async fn send_sticker(server: &MatrixMockServer, client: &Client, room_id: &RoomId) {
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64;
    server
        .sync_room(
            client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                EventFactory::new()
                    .room(room_id)
                    .sender(user_id!("@bob:localhost"))
                    .sticker(
                        "waving",
                        ImageInfo::new(),
                        mxc_uri!("mxc://localhost/sticker").to_owned(),
                    )
                    .event_id(event_id!("$desktop-sticker:localhost"))
                    .server_ts(now),
            ),
        )
        .await;
}

#[tokio::test]
async fn notification_click_resolves_reaction_event_fetched_from_the_room() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    install_test_client(&client).await;
    let room_id = room_id!("!reaction-notification:localhost");
    join_room(&server, &client, room_id).await;
    server
        .mock_room_event()
        .room(room_id)
        .match_event_id()
        .ok(EventFactory::new()
            .room(room_id)
            .sender(user_id!("@bob:localhost"))
            .reaction(event_id!("$message:localhost"), "👍")
            .event_id(event_id!("$reaction:localhost"))
            .into())
        .mount()
        .await;
    let message_id = crate::api::matrix::notifications::get_notification_message_id(
        client.user_id().unwrap().to_string(),
        room_id.to_string(),
        "$reaction:localhost".to_owned(),
    )
    .await
    .unwrap();
    assert_eq!(message_id.as_deref(), Some("$message:localhost"));
}

#[tokio::test]
async fn notification_event_fetch_failure_preserves_the_original_message_target() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    install_test_client(&client).await;
    let room_id = room_id!("!notification-unavailable:localhost");
    join_room(&server, &client, room_id).await;
    server
        .mock_room_event()
        .room(room_id)
        .ok_with_template(
            wiremock::ResponseTemplate::new(404)
                .set_body_json(serde_json::json!({"errcode": "M_NOT_FOUND", "error": "gone"})),
        )
        .mount()
        .await;
    let target = crate::api::matrix::notifications::get_notification_message_id(
        client.user_id().unwrap().to_string(),
        room_id.to_string(),
        "$message:localhost".to_owned(),
    )
    .await
    .unwrap();
    assert_eq!(target.as_deref(), Some("$message:localhost"));
}

#[tokio::test]
async fn desktop_notification_reaches_stream_before_unread_cache_updates() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    let counts = Arc::new(Mutex::new(Vec::new()));
    let captured = counts.clone();
    client
        .register_notification_handler(move |_, room: Room, _| {
            captured
                .lock()
                .unwrap()
                .push(room.num_unread_notifications());
            async {}
        })
        .await;
    install_test_client(&client).await;
    let mut received = EVENTS.subscribe();
    let room_id = room_id!("!desktop-notification:localhost");
    let factory = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@bob:localhost"));
    join_room(&server, &client, room_id).await;
    let now = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap()
        .as_millis() as u64;
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                factory
                    .text_msg("notification regression")
                    .event_id(event_id!("$desktop-notification:localhost"))
                    .server_ts(now),
            ),
        )
        .await;
    let event = tokio::time::timeout(Duration::from_millis(500), received.recv())
        .await
        .expect("notify event must not be discarded by a lagging unread cache")
        .unwrap();
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .add_timeline_event(
                    factory
                        .text_msg("old notification")
                        .event_id(event_id!("$desktop-old:localhost"))
                        .server_ts(now.saturating_sub(60_000)),
                )
                .add_timeline_event(
                    factory
                        .text_msg("own message")
                        .sender(client.user_id().unwrap())
                        .event_id(event_id!("$desktop-own:localhost"))
                        .server_ts(now),
                ),
        )
        .await;
    assert_eq!(
        *counts.lock().unwrap(),
        [0, 0],
        "SDK must emit notify events while cached count is still zero"
    );
    assert_eq!(event.event_id, "$desktop-notification:localhost");
    assert!(matches!(
        received.try_recv(),
        Err(tokio::sync::broadcast::error::TryRecvError::Empty)
    ));
}

#[tokio::test]
async fn sticker_notification_reaches_stream_without_a_push_rule() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    install_test_client(&client).await;
    let room_id = room_id!("!desktop-sticker:localhost");
    join_room(&server, &client, room_id).await;
    let mut received = EVENTS.subscribe();
    send_sticker(&server, &client, room_id).await;
    let event = tokio::time::timeout(Duration::from_millis(500), received.recv())
        .await
        .expect("sticker must notify even though no push rule matches m.sticker")
        .unwrap();
    assert_eq!(event.event_id, "$desktop-sticker:localhost");
    assert_eq!(event.body, "[贴纸] waving");
    assert!(
        matches!(
            received.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ),
        "the sticker must be delivered exactly once"
    );
}

#[tokio::test]
async fn sticker_notification_respects_room_modes_before_reaching_dart() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    for mode in ["mute", "mentions"] {
        let _state = AccountTestState::capture().await;
        let server = MatrixMockServer::new().await;
        let client = server.client_builder().build().await;
        install_test_client(&client).await;
        let room_id = room_id!("!desktop-sticker-mode:localhost");
        join_room(&server, &client, room_id).await;
        // A matching sticker rule must not override the room's restrictive mode.
        set_rules(&server, &client, room_id, Some(mode), true).await;
        let settings = client.notification_settings().await;
        assert_eq!(
            settings
                .get_user_defined_room_notification_mode(room_id)
                .await,
            Some(if mode == "mute" {
                RoomNotificationMode::Mute
            } else {
                RoomNotificationMode::MentionsAndKeywordsOnly
            })
        );
        let mut received = EVENTS.subscribe();
        send_sticker(&server, &client, room_id).await;
        assert!(
            matches!(
                received.try_recv(),
                Err(tokio::sync::broadcast::error::TryRecvError::Empty)
            ),
            "{mode} stickers must be filtered in Rust even without a Dart room cache"
        );
    }
}

#[tokio::test]
async fn sticker_notification_respects_global_mute() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    install_test_client(&client).await;
    let room_id = room_id!("!desktop-sticker-master:localhost");
    join_room(&server, &client, room_id).await;
    set_rules(&server, &client, room_id, Some("master"), false).await;
    let settings = client.notification_settings().await;
    assert!(settings
        .is_push_rule_enabled(RuleKind::Override, PredefinedOverrideRuleId::Master)
        .await
        .unwrap());
    assert_eq!(
        settings
            .get_default_room_notification_mode(IsEncrypted::No, IsOneToOne::Yes)
            .await,
        RoomNotificationMode::AllMessages,
        "room defaults alone do not include the global mute switch",
    );
    let mut received = EVENTS.subscribe();
    send_sticker(&server, &client, room_id).await;
    assert!(
        matches!(
            received.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ),
        "global mute must suppress the sticker fallback even in an AllMessages room",
    );
}

#[tokio::test]
async fn sticker_notification_is_not_duplicated_by_custom_push_rules() {
    let _guard = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    install_test_client(&client).await;
    let room_id = room_id!("!desktop-sticker-custom:localhost");
    join_room(&server, &client, room_id).await;
    set_rules(&server, &client, room_id, Some("all"), true).await;
    let sdk_notifications = Arc::new(Mutex::new(0));
    let captured = sdk_notifications.clone();
    client
        .register_notification_handler(move |_, _, _| {
            *captured.lock().unwrap() += 1;
            async {}
        })
        .await;
    let mut received = EVENTS.subscribe();
    send_sticker(&server, &client, room_id).await;
    let event = tokio::time::timeout(Duration::from_millis(500), received.recv())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        *sdk_notifications.lock().unwrap(),
        1,
        "the custom rule must exercise both SDK handlers"
    );
    assert_eq!(event.event_id, "$desktop-sticker:localhost");
    assert!(
        matches!(
            received.try_recv(),
            Err(tokio::sync::broadcast::error::TryRecvError::Empty)
        ),
        "a custom push rule must not cause duplicate sticker notifications"
    );
}
