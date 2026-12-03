//! Search results implementation.

use super::*;

pub(super) fn insert_latest_search_result(
    results: &mut HashMap<(String, String), (MessageSearchResult, u64, String)>,
    result: MessageSearchResult,
    source_timestamp: u64,
    source_event_id: String,
) {
    let key = (result.room_id.clone(), result.event_id.clone());
    match results.entry(key) {
        std::collections::hash_map::Entry::Vacant(entry) => {
            entry.insert((result, source_timestamp, source_event_id));
        }
        std::collections::hash_map::Entry::Occupied(mut entry) => {
            let current = entry.get();
            let is_newer = source_timestamp > current.1
                || (source_timestamp == current.1
                    && (result.is_edited && !current.0.is_edited
                        || (result.is_edited == current.0.is_edited
                            && source_event_id > current.2)));
            if is_newer {
                entry.insert((result, source_timestamp, source_event_id));
            }
        }
    }
}

pub(super) async fn search_result_from_event(
    context: &search_hydration::HydrationContext<'_>,
    event: matrix_sdk::deserialized_responses::TimelineEvent,
    original_timestamp: Option<matrix_sdk::ruma::MilliSecondsSinceUnixEpoch>,
) -> Option<(MessageSearchResult, u64, String)> {
    let client = context.client;
    let room = context.room;
    if event.kind.is_utd() {
        return None;
    }
    let raw_event = event.raw().clone();
    let event = event.raw().deserialize().ok()?;
    let matrix_sdk::ruma::events::AnySyncTimelineEvent::MessageLike(
        matrix_sdk::ruma::events::AnySyncMessageLikeEvent::RoomMessage(message),
    ) = event
    else {
        return None;
    };
    let original = message.as_original()?;
    let source_timestamp = u64::from(original.origin_server_ts.0);
    let source_event_id = original.event_id.to_string();
    let sender_id = original.sender.to_string();
    if context
        .filters
        .sender_id
        .as_ref()
        .is_some_and(|sender| sender != &sender_id)
    {
        return None;
    }
    let sender_is_ignored = match context.ignored {
        Some(ignored_user_ids) => ignored_user_ids.contains(&sender_id),
        None => effective_is_user_ignored(client, &original.sender).await,
    };
    if sender_is_ignored {
        return None;
    }

    let edited_content = match &original.content.relates_to {
        Some(matrix_sdk::ruma::events::room::message::Relation::Replacement(replacement)) => {
            Some(replacement.new_content.clone().into())
        }
        _ => None,
    };
    let content = edited_content.as_ref().unwrap_or(&original.content);
    let body = search_body(content)?;
    if !message_matches_search_terms(&body, context.terms)
        || !context.filters.matches_content(&original.content)
    {
        return None;
    }

    let mut target_event_id = original.event_id.clone();
    let mut timestamp = original.origin_server_ts;
    let mut is_edited = false;
    if let Some(matrix_sdk::ruma::events::room::message::Relation::Replacement(replacement)) =
        &original.content.relates_to
    {
        is_edited = true;
        target_event_id = replacement.event_id.clone();
        if let Some(original_timestamp) = original_timestamp {
            timestamp = original_timestamp;
        } else {
            let target = room
                .load_or_fetch_event(&target_event_id, None)
                .await
                .ok()
                .and_then(|event| event.raw().deserialize().ok());
            if let Some(target) = target {
                timestamp = target.origin_server_ts();
            } else if context.filters.start_timestamp_ms.is_some()
                || context.filters.end_timestamp_ms.is_some()
            {
                return None;
            }
        }
    }

    if !context.filters.matches_timestamp(u64::from(timestamp.0)) {
        return None;
    }

    let sender_name = if client
        .user_id()
        .is_some_and(|user_id| user_id.as_str() == sender_id)
    {
        "我".to_string()
    } else {
        context.sender_names.get(room, &original.sender).await
    };

    let mut raw = if matches!(
        content.msgtype,
        matrix_sdk::ruma::events::room::message::MessageType::Image(_)
            | matrix_sdk::ruma::events::room::message::MessageType::Video(_)
    ) {
        serde_json::from_str(raw_event.json().get()).unwrap_or(serde_json::Value::Null)
    } else {
        serde_json::Value::Null
    };
    if is_edited {
        if let Some(content) = raw.pointer("/content/m.new_content").cloned() {
            raw["content"] = content;
        }
    }
    let mut result = MessageSearchResult {
        room_id: room.room_id().to_string(),
        room_name: room_display_name(room),
        room_avatar_url: room.avatar_url().map(|url| url.to_string()),
        event_id: target_event_id.to_string(),
        sender_id,
        sender_name,
        body,
        timestamp: u64::from(timestamp.0).to_string(),
        is_dm: context.is_dm,
        is_edited,
        media: None,
        thumbnail_source_json: None,
        thumbnail_size: None,
        links: search_filters::web_links(&content.msgtype),
    };
    (
        result.media,
        result.thumbnail_source_json,
        result.thumbnail_size,
    ) = search_media::media(
        content,
        &raw,
        &result,
        client.user_id().is_some_and(|user| user == original.sender),
    );
    Some((result, source_timestamp, source_event_id))
}

pub(super) fn search_body(
    content: &matrix_sdk::ruma::events::room::message::RoomMessageEventContent,
) -> Option<String> {
    use matrix_sdk::ruma::events::room::message::MessageType;
    let (label, filename, caption) = match &content.msgtype {
        MessageType::Image(media) => ("图片", media.filename(), media.caption()),
        MessageType::Video(media) => ("视频", media.filename(), media.caption()),
        MessageType::Audio(media) => ("音频", media.filename(), media.caption()),
        MessageType::File(media) => ("文件", media.filename(), media.caption()),
        MessageType::Notice(text) => return Some(strip_reply_fallback(&text.body)),
        _ => return room_message_preview(content),
    };
    Some(match caption {
        Some(caption) => format!("[{label}] {filename} {caption}"),
        None => format!("[{label}] {filename}"),
    })
}

pub(super) async fn cancel_message_search(room_id: Option<String>) {
    if let Some(client) = get_client().await {
        let _ = begin_message_search(&client, room_id.as_deref()).await;
    }
}

pub(super) fn paginate_message_search_results(
    results: Vec<MessageSearchResult>,
    offset: usize,
    limit: usize,
) -> (Vec<MessageSearchResult>, bool) {
    let page_end = offset.saturating_add(limit);
    let has_more = results.len() > page_end;
    let page = results.into_iter().skip(offset).take(limit).collect();
    (page, has_more)
}
