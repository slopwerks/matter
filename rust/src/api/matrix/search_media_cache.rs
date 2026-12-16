use matrix_sdk::{
    deserialized_responses::TimelineEvent,
    ruma::events::{room::message::Relation, AnySyncMessageLikeEvent, AnySyncTimelineEvent},
};

use super::*;

pub(super) async fn search(
    context: &search_hydration::HydrationContext<'_>,
    target: usize,
    metrics: &mut search_metrics::SearchMetrics,
) -> Result<Vec<search_hydration::HydratedResult>, String> {
    let started = search_metrics::start();
    let (cache, _handles) = context.room.event_cache().await.map_err(|error| {
        api_err(
            "search",
            format!("Failed to open media event cache: {error}"),
        )
    })?;
    let mut events = HashMap::new();
    let mut before = None;
    loop {
        if !message_search_is_current(context.search_key, context.generation).await {
            return Err(message_search_cancelled());
        }
        let chunk = {
            let state = context
                .client
                .event_cache_store()
                .lock()
                .await
                .map_err(|error| {
                    api_err(
                        "search",
                        format!("Failed to lock media event cache: {error}"),
                    )
                })?;
            let store = state.as_clean().ok_or_else(|| {
                api_err(
                    "search",
                    "Media event cache changed in another process".to_owned(),
                )
            })?;
            let id = LinkedChunkId::Room(context.room.room_id());
            match before {
                Some(identifier) => store.load_previous_chunk(id, identifier).await,
                None => store.load_last_chunk(id).await.map(|(chunk, _)| chunk),
            }
            .map_err(|error| api_err("search", format!("Failed to read media cache: {error}")))?
        };
        let Some(chunk) = chunk else { break };
        before = Some(chunk.identifier);
        if let ChunkContent::Items(items) = chunk.content {
            metrics.count("cache_scan_events", items.len());
            for event in items {
                if let Some(id) = event.event_id().map(ToOwned::to_owned) {
                    events.entry(id).or_insert(event);
                }
            }
        }
    }
    for event in cache.events().await.map_err(|error| {
        api_err(
            "search",
            format!("Failed to read loaded media events: {error}"),
        )
    })? {
        if let Some(id) = event.event_id().map(ToOwned::to_owned) {
            events.insert(id, event);
        }
    }
    metrics.phase("media_cache_read", started);
    let filtering = search_metrics::start();
    let mut originals = HashMap::new();
    let mut edits: HashMap<_, Vec<(TimelineEvent, matrix_sdk::ruma::MilliSecondsSinceUnixEpoch)>> =
        HashMap::new();
    for (index, event) in events.into_values().enumerate() {
        if index % 128 == 0
            && !message_search_is_current(context.search_key, context.generation).await
        {
            return Err(message_search_cancelled());
        }
        if event.kind.is_utd() {
            continue;
        }
        let Ok(AnySyncTimelineEvent::MessageLike(AnySyncMessageLikeEvent::RoomMessage(message))) =
            event.raw().deserialize()
        else {
            continue;
        };
        let Some(original) = message.as_original() else {
            continue;
        };
        let Some(timestamp) = event.timestamp() else {
            continue;
        };
        if let Some(Relation::Replacement(replacement)) = &original.content.relates_to {
            edits
                .entry(replacement.event_id.clone())
                .or_default()
                .push((event, timestamp));
        } else {
            originals.insert(original.event_id.clone(), (event, timestamp));
        }
    }
    let mut candidates = Vec::new();
    for (id, (original, timestamp)) in originals {
        if !message_search_is_current(context.search_key, context.generation).await {
            return Err(message_search_cancelled());
        }
        let latest_edit = edits.remove(&id).and_then(|edits| {
            edits
                .into_iter()
                .filter(|(edit, _)| {
                    matrix_sdk_base::check_validity_of_replacement_events(
                        original.raw(),
                        original.encryption_info().map(|info| &**info),
                        edit.raw(),
                        edit.encryption_info().map(|info| &**info),
                    )
                    .is_ok()
                })
                .max_by(|(left, left_timestamp), (right, right_timestamp)| {
                    left_timestamp
                        .cmp(right_timestamp)
                        .then_with(|| left.event_id().cmp(&right.event_id()))
                })
        });
        let selected = latest_edit
            .as_ref()
            .map(|(event, _)| event)
            .unwrap_or(&original);
        let Ok(AnySyncTimelineEvent::MessageLike(AnySyncMessageLikeEvent::RoomMessage(message))) =
            selected.raw().deserialize()
        else {
            continue;
        };
        let Some(message) = message.as_original() else {
            continue;
        };
        let content = match &message.content.relates_to {
            Some(Relation::Replacement(replacement)) => replacement.new_content.clone().into(),
            _ => message.content.clone(),
        };
        if !context.filters.matches_content(&content)
            || !context.filters.matches_timestamp(u64::from(timestamp.0))
            || context
                .filters
                .sender_id
                .as_ref()
                .is_some_and(|sender| sender != message.sender.as_str())
            || context
                .ignored
                .is_some_and(|ignored| ignored.contains(message.sender.as_str()))
            || !search_results::search_body(&content)
                .is_some_and(|body| message_matches_search_terms(&body, context.terms))
        {
            continue;
        }
        candidates.push((timestamp, id, selected.clone()));
    }
    candidates.sort_by(|left, right| right.0.cmp(&left.0).then_with(|| right.1.cmp(&left.1)));
    metrics.phase("media_cache_filter", filtering);
    metrics.count("media_candidates", candidates.len());
    let mut results = Vec::new();
    let converting = search_metrics::start();
    for (timestamp, _, event) in candidates {
        if !message_search_is_current(context.search_key, context.generation).await {
            return Err(message_search_cancelled());
        }
        if let Some(result) = search_result_from_event(context, event, Some(timestamp)).await {
            results.push(result);
            if results.len() >= target {
                break;
            }
        }
    }
    metrics.phase("media_metadata", converting);
    Ok(results)
}
