use super::*;
use crate::api::matrix::{runtime::*, ACTIVE_USER, CLIENTS};
use matrix_sdk::{
    ruma::{event_id, room_id, user_id},
    test_utils::mocks::MatrixMockServer,
};
use matrix_sdk_test::{event_factory::EventFactory, JoinedRoomBuilder};
use std::sync::{Arc, Mutex};

#[tokio::test]
async fn desktop_notification_reaches_stream_before_unread_cache_updates() {
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    let user_id = client.user_id().unwrap().to_string();
    let identity = ClientIdentity {
        user_id: user_id.clone(),
        instance_id: u64::MAX - 7,
    };
    let previous_active = ACTIVE_USER.write().await.replace(user_id.clone());
    let previous_entry = CLIENTS.write().await.insert(
        user_id.clone(),
        ClientEntry {
            client: client.clone(),
            data_dir: String::new(),
            search_index_dir: Default::default(),
            instance_id: identity.instance_id,
            room_key_task: tokio::spawn(std::future::pending()),
        },
    );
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
    install(&client, identity).await;
    let mut received = EVENTS.subscribe();
    let room_id = room_id!("!desktop-notification:localhost");
    let factory = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@bob:localhost"));
    server.mock_room_state_encryption().plain().mount().await;
    server
        .sync_room(
            &client,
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
    let result = tokio::time::timeout(std::time::Duration::from_millis(500), received.recv()).await;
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
    let extra = received.try_recv();
    *ACTIVE_USER.write().await = previous_active;
    let mut clients = CLIENTS.write().await;
    clients.remove(&user_id).unwrap().room_key_task.abort();
    if let Some(entry) = previous_entry {
        clients.insert(user_id, entry);
    }
    drop(clients);
    assert_eq!(
        *counts.lock().unwrap(),
        [0, 0],
        "SDK must emit notify events while cached count is still zero"
    );
    let event = result
        .expect("notify event must not be discarded by a lagging unread cache")
        .unwrap();
    assert_eq!(event.event_id, "$desktop-notification:localhost");
    assert!(matches!(
        extra,
        Err(tokio::sync::broadcast::error::TryRecvError::Empty)
    ));
}
