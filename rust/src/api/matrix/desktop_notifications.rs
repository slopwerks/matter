//! Local notification events (desktop and Android foreground-sync) use the
//! SDK's evaluated push actions, not unread badges. The names keep the
//! "desktop" prefix to avoid churn in generated bindings; Android reuses this
//! pipeline for its opt-in local-notification channel.

use flutter_rust_bridge::frb;
use matrix_sdk::{
    notification_settings::{IsEncrypted, IsOneToOne, RoomNotificationMode},
    ruma::{
        events::sticker::OriginalSyncStickerEvent,
        push::{Action, PredefinedOverrideRuleId, RuleKind},
    },
    Client, Room,
};
use once_cell::sync::Lazy;
use serde_json::Value;
use std::time::{SystemTime, UNIX_EPOCH};

use super::{
    active_generation_for_client, effective_is_user_ignored, notification_settings_for,
    room_message_preview, sync_generation_is_active, ClientIdentity,
};

#[frb]
#[derive(Clone, Debug)]
pub struct DesktopNotification {
    pub user_id: String,
    pub room_id: String,
    pub event_id: String,
    pub room_name: String,
    pub sender_name: String,
    pub body: String,
}

static EVENTS: Lazy<tokio::sync::broadcast::Sender<DesktopNotification>> =
    Lazy::new(|| tokio::sync::broadcast::channel(128).0);

#[frb]
pub fn watch_desktop_notifications(sink: crate::frb_generated::StreamSink<DesktopNotification>) {
    let mut events = EVENTS.subscribe();
    std::thread::spawn(move || loop {
        match events.blocking_recv() {
            Ok(event) => {
                if sink.add(event).is_err() {
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    });
}

pub(super) async fn install(client: &Client, identity: ClientIdentity) {
    // Rule evaluation and previews are platform-independent; Android joins the
    // desktop pipeline for local notifications delivered by a foreground-sync
    // service. Installing here only emits events — whether anything displays
    // them is decided Dart-side per account and per lifecycle state.
    if !cfg!(any(target_os = "linux", target_os = "android")) {
        return;
    }
    let started = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64;
    client
        .register_notification_handler({
            let identity = identity.clone();
            move |notification, room: Room, client: Client| {
                let identity = identity.clone();
                async move {
                    // The push rules already decide whether the room wants a
                    // notification; unread counters lag behind them.
                    if !notification.actions.iter().any(Action::should_notify) {
                        return;
                    }
                    let Ok(event) = serde_json::to_value(notification.event) else {
                        return;
                    };
                    // Stickers have one owner even when a custom push rule matches.
                    if event["type"] == "m.sticker" {
                        return;
                    }
                    deliver(&client, room, &identity, event, started).await;
                }
            }
        })
        .await;
    // The default push rules only match m.room.message, so an unencrypted
    // sticker never reaches the notification handler above. Deliver it from
    // the timeline instead, with room notification modes checked below.
    client.add_event_handler(
        move |event: OriginalSyncStickerEvent, room: Room, client: Client| {
            let identity = identity.clone();
            async move {
                let event = serde_json::json!({
                    "type": "m.sticker",
                    "sender": event.sender.as_str(),
                    "event_id": event.event_id.as_str(),
                    "origin_server_ts": u64::from(event.origin_server_ts.0),
                    "content": event.content,
                });
                deliver(&client, room, &identity, event, started).await;
            }
        },
    );
}

async fn deliver(
    client: &Client,
    room: Room,
    identity: &ClientIdentity,
    event: Value,
    started: u64,
) {
    let Some(generation) = active_generation_for_client(identity).await else {
        return;
    };
    let sender = event["sender"].as_str().unwrap_or_default();
    let event_id = event["event_id"].as_str().unwrap_or_default();
    if event_id.is_empty()
        || sender == identity.user_id
        || event["origin_server_ts"].as_u64().unwrap_or_default() < started.saturating_sub(10_000)
        || event["content"]["m.relates_to"]["rel_type"] == "m.replace"
    {
        return;
    }
    let Ok(sender_id) = matrix_sdk::ruma::UserId::parse(sender) else {
        return;
    };
    if effective_is_user_ignored(client, &sender_id).await {
        return;
    }
    let encrypted = room
        .latest_encryption_state()
        .await
        .map(|state| state.is_encrypted())
        .unwrap_or(true);
    if event["type"] == "m.sticker" {
        let settings =
            notification_settings_for(client, &identity.user_id, Some(identity.instance_id)).await;
        if settings
            .is_push_rule_enabled(RuleKind::Override, PredefinedOverrideRuleId::Master)
            .await
            == Ok(true)
        {
            return;
        }
        let mode = match settings
            .get_user_defined_room_notification_mode(room.room_id())
            .await
        {
            Some(mode) => mode,
            None => {
                settings
                    .get_default_room_notification_mode(
                        IsEncrypted::from(encrypted),
                        IsOneToOne::from(room.active_members_count() == 2),
                    )
                    .await
            }
        };
        if mode != RoomNotificationMode::AllMessages {
            return;
        }
    }
    let body = if encrypted {
        "收到一条加密消息".to_owned()
    } else {
        preview(&event)
    };
    let sender_name = room
        .get_member_no_sync(&sender_id)
        .await
        .ok()
        .flatten()
        .map(|member| member.name().to_owned())
        .unwrap_or_else(|| sender.to_owned());
    let room_name = room
        .display_name()
        .await
        .map(|name| name.to_string())
        .unwrap_or_else(|_| room.room_id().to_string());
    if sync_generation_is_active(generation, &identity.user_id).await {
        let _ = EVENTS.send(DesktopNotification {
            user_id: identity.user_id.clone(),
            room_id: room.room_id().to_string(),
            event_id: event_id.to_owned(),
            room_name,
            sender_name,
            body,
        });
    }
}

#[cfg(all(test, target_os = "linux"))]
#[path = "tests/desktop_notification_tests.rs"]
mod tests;

fn preview(event: &Value) -> String {
    if event["type"] == "m.sticker" {
        let label = event["content"]["body"].as_str().unwrap_or_default().trim();
        let body = if label.is_empty() {
            "[贴纸]".to_owned()
        } else {
            format!("[贴纸] {label}")
        };
        return body.chars().take(240).collect();
    }
    let body = serde_json::from_value(event["content"].clone())
        .ok()
        .and_then(|content| room_message_preview(&content))
        .unwrap_or_else(|| "收到一条新消息".to_owned());
    body.chars().take(240).collect()
}
