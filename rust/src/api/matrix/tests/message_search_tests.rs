use std::collections::{HashMap, HashSet};

use super::{
    backfill_message_search_with_client, insert_latest_search_result, message_matches_search_terms,
    message_search_index_query, message_search_room_key, message_search_terms,
    ordered_event_cache_chunk_ids, paginate_message_search_results, MessageSearchResult,
    MEDIA_SEARCH_HISTORY_COMPLETE, SEARCH_HISTORY_COMPLETE,
};
use matrix_sdk::{
    ruma::{event_id, room_id, user_id},
    search_index::SearchIndexStoreKind,
    test_utils::mocks::{MatrixMockServer, RoomMessagesResponseTemplate},
};
use matrix_sdk_base::linked_chunk::{ChunkIdentifier, ChunkMetadata};
use matrix_sdk_search::index::builder::RoomIndexBuilder;
use matrix_sdk_test::{event_factory::EventFactory, JoinedRoomBuilder};
use tantivy::{
    collector::TopDocs,
    doc,
    query::QueryParser,
    schema::{Schema, STRING, TEXT},
    Index,
};

async fn search_messages_with_client(
    client: &matrix_sdk::Client,
    query: String,
    room_id: Option<String>,
    offset: u32,
    limit: u32,
    ignored: Option<Vec<String>>,
) -> Result<super::MessageSearchPage, String> {
    super::search_execution::search_messages_with_client(
        client,
        query,
        room_id,
        (offset, limit),
        ignored,
        None,
    )
    .await
}

fn search_count(body: &str, query: &str) -> usize {
    let mut schema = Schema::builder();
    let body_field = schema.add_text_field("body", TEXT);
    let body_ngram_field = schema.add_text_field("body_ngram", STRING);
    let schema = schema.build();
    let index = Index::create_in_ram(schema);
    let mut writer = index.writer(15_000_000).unwrap();
    let mut document = doc!(body_field => body);
    let normalized = body.to_lowercase();
    for term in normalized.split(|character: char| !character.is_alphanumeric()) {
        let characters = term.chars().collect::<Vec<_>>();
        for size in 1..=characters.len().min(3) {
            for gram in characters.windows(size) {
                document.add_text(body_ngram_field, gram.iter().collect::<String>());
            }
        }
    }
    writer.add_document(document).unwrap();
    writer.commit().unwrap();
    let reader = index.reader().unwrap();
    let parser = QueryParser::for_index(&index, vec![body_field]);
    let terms = message_search_terms(query);
    let query = parser
        .parse_query(&message_search_index_query(&terms))
        .unwrap();
    reader
        .searcher()
        .search(&query, &TopDocs::with_limit(10).order_by_score())
        .unwrap()
        .len()
}

#[test]
fn substring_query_matches_unsegmented_cjk_terms() {
    assert_eq!(search_count("今晚八点开会", "八点开会"), 1);
    assert_eq!(search_count("検索機能を確認する", "機能"), 1);
    assert_eq!(search_count("메시지 검색 기능", "검색"), 1);
}

#[test]
fn query_is_literal_case_insensitive_and_requires_every_term() {
    assert_eq!(
        search_count("ReleasePlanning starts today", "PLANNING TOD"),
        1
    );
    assert_eq!(search_count("明天在北京见", "明天 北京"), 1);
    assert_eq!(search_count("明天再说", "明天 北京"), 0);
    assert!(message_matches_search_terms(
        "混合 Matrix 消息",
        &message_search_terms("matrix 消息")
    ));
}

#[test]
fn edited_search_result_replaces_the_original_target() {
    let result = |body: &str, is_edited: bool| MessageSearchResult {
        room_id: "!room:example.org".to_owned(),
        room_name: "Room".to_owned(),
        room_avatar_url: None,
        event_id: "$original".to_owned(),
        sender_id: "@alice:example.org".to_owned(),
        sender_name: "Alice".to_owned(),
        body: body.to_owned(),
        timestamp: "10".to_owned(),
        is_dm: false,
        is_edited,
        media: None,
        thumbnail_source_json: None,
        thumbnail_size: None,
        links: Vec::new(),
    };
    let mut results = HashMap::new();

    insert_latest_search_result(
        &mut results,
        result("原始内容", false),
        10,
        "$original".to_owned(),
    );
    insert_latest_search_result(
        &mut results,
        result("最新内容", true),
        30,
        "$edit-2".to_owned(),
    );
    insert_latest_search_result(
        &mut results,
        result("过时内容", true),
        20,
        "$edit-1".to_owned(),
    );

    assert_eq!(results.len(), 1);
    assert_eq!(results.into_values().next().unwrap().0.body, "最新内容");
}

#[test]
fn message_search_pages_skip_results_without_reloading_the_first_page() {
    let result = |event_id: &str| MessageSearchResult {
        room_id: "!room:example.org".to_owned(),
        room_name: "Room".to_owned(),
        room_avatar_url: None,
        event_id: event_id.to_owned(),
        sender_id: "@alice:example.org".to_owned(),
        sender_name: "Alice".to_owned(),
        body: "消息".to_owned(),
        timestamp: "10".to_owned(),
        is_dm: false,
        is_edited: false,
        media: None,
        thumbnail_source_json: None,
        thumbnail_size: None,
        links: Vec::new(),
    };
    let results = vec![result("$first"), result("$second"), result("$third")];

    let (page, has_more) = paginate_message_search_results(results, 1, 1);

    assert_eq!(page.len(), 1);
    assert_eq!(page[0].event_id, "$second");
    assert!(has_more);
}

#[test]
fn cached_message_chunks_are_indexed_oldest_first() {
    let id = ChunkIdentifier::new;
    let chunks = vec![
        ChunkMetadata {
            num_items: 5,
            previous: Some(id(1)),
            identifier: id(2),
            next: None,
        },
        ChunkMetadata {
            num_items: 5,
            previous: None,
            identifier: id(0),
            next: Some(id(1)),
        },
        ChunkMetadata {
            num_items: 5,
            previous: Some(id(0)),
            identifier: id(1),
            next: Some(id(2)),
        },
    ];

    assert_eq!(
        ordered_event_cache_chunk_ids(chunks).unwrap(),
        [id(0), id(1), id(2)]
    );
}

#[test]
fn search_filters_validate_sender_and_half_open_dates() {
    use super::MessageSearchFilters;
    for filters in [
        MessageSearchFilters {
            sender_id: Some("alice".to_owned()),
            ..Default::default()
        },
        MessageSearchFilters {
            start_timestamp_ms: Some(-1),
            ..Default::default()
        },
        MessageSearchFilters {
            start_timestamp_ms: Some(100),
            end_timestamp_ms: Some(100),
            ..Default::default()
        },
    ] {
        assert!(filters.validate().is_err());
    }
    let filters = MessageSearchFilters {
        sender_id: Some("@alice:example.org:8448".to_owned()),
        start_timestamp_ms: Some(100),
        end_timestamp_ms: Some(200),
        ..Default::default()
    };
    assert!(filters.validate().is_ok());
    assert!(!filters.matches_timestamp(99));
    assert!(filters.matches_timestamp(100));
    assert!(filters.matches_timestamp(199));
    assert!(!filters.matches_timestamp(200));
}

#[test]
fn media_filters_use_matrix_msgtypes_including_encrypted_attachments() {
    use super::{MessageSearchFilters, MessageSearchKind};
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    for (msgtype, expected) in [
        ("m.image", MessageSearchKind::Image),
        ("m.video", MessageSearchKind::Video),
        ("m.audio", MessageSearchKind::Audio),
        ("m.file", MessageSearchKind::File),
    ] {
        let content: RoomMessageEventContent = serde_json::from_value(serde_json::json!({
            "msgtype": msgtype, "body": "document.png", "file": {
                "url": "mxc://example.org/media", "v": "v2",
                "key": { "kty": "oct", "key_ops": ["encrypt", "decrypt"], "alg": "A256CTR", "k": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "ext": true },
                "iv": "AAAAAAAAAAAAAAAAAAAAAA", "hashes": {"sha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}
            }
        })).unwrap();
        for kind in [
            MessageSearchKind::Image,
            MessageSearchKind::Video,
            MessageSearchKind::Audio,
            MessageSearchKind::File,
            MessageSearchKind::Link,
        ] {
            assert_eq!(
                MessageSearchFilters {
                    kind: Some(kind),
                    ..Default::default()
                }
                .matches_content(&content),
                kind == expected
            );
        }
    }
}

#[test]
fn search_media_preserves_encrypted_sources_and_preview_metadata() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    let encrypted = serde_json::json!({
        "url": "mxc://example.org/media", "v": "v2",
        "key": { "kty": "oct", "key_ops": ["decrypt", "encrypt"], "alg": "A256CTR", "k": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA", "ext": true },
        "iv": "AAAAAAAAAAAAAAAAAAAAAA", "hashes": {"sha256": "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}
    });
    let result = MessageSearchResult {
        room_id: "!room:example.org".to_owned(),
        room_name: "Room".to_owned(),
        room_avatar_url: None,
        event_id: "$original".to_owned(),
        sender_id: "@alice:example.org".to_owned(),
        sender_name: "Alice".to_owned(),
        body: "caption".to_owned(),
        timestamp: "1000".to_owned(),
        is_dm: false,
        is_edited: true,
        media: None,
        thumbnail_source_json: None,
        thumbnail_size: None,
        links: Vec::new(),
    };
    for (msgtype, kind) in [
        ("m.image", super::MessageType::Image),
        ("m.video", super::MessageType::Video),
        ("m.audio", super::MessageType::File),
        ("m.file", super::MessageType::File),
    ] {
        let event = serde_json::json!({"content": {
            "msgtype": msgtype, "body": "caption", "filename": "original.bin",
            "file": encrypted,
            "m.spoiler": {"reason": "spoiler"},
            "info": {
                "size": 12345, "mimetype": "application/octet-stream",
                "w": 640, "h": 360, "duration": 3000,
                "thumbnail_file": encrypted,
                "thumbnail_info": {"size": 1024},
                "xyz.amorgan.blurhash": "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
            }
        }});
        let content: RoomMessageEventContent =
            serde_json::from_value(event["content"].clone()).unwrap();
        let (media, thumbnail, size) = super::search_media::media(&content, &event, &result, true);
        let media = media.unwrap();
        assert_eq!(
            std::mem::discriminant(&media.msg_type),
            std::mem::discriminant(&kind)
        );
        assert_eq!(media.id, "$original");
        assert_eq!(media.timestamp, "1000");
        assert!(media.is_me && media.is_edited);
        assert_eq!(media.filename.as_deref(), Some("original.bin"));
        assert_eq!(media.caption.as_deref(), Some("caption"));
        assert_eq!(media.file_size, Some(12345));
        assert!(media.image_url.is_none());
        let source: serde_json::Value =
            serde_json::from_str(media.media_source_json.as_ref().unwrap()).unwrap();
        assert_eq!(source["file"], encrypted);
        let metadata = media.image_metadata.unwrap();
        assert!(metadata.spoiler);
        assert_eq!(metadata.spoiler_reason.as_deref(), Some("spoiler"));
        if matches!(kind, super::MessageType::Image | super::MessageType::Video) {
            assert_eq!(media.image_width, Some(640));
            assert_eq!(media.image_height, Some(360));
            assert_eq!(size, Some(1024));
            let thumbnail: serde_json::Value =
                serde_json::from_str(thumbnail.as_ref().unwrap()).unwrap();
            assert_eq!(thumbnail["file"], encrypted);
        }
        if msgtype == "m.video" || msgtype == "m.audio" {
            assert_eq!(media.duration_ms, Some(3000));
        }
    }
}

#[test]
fn link_filter_finds_html_links_but_not_reply_quotes_or_unsafe_schemes() {
    use super::{MessageSearchFilters, MessageSearchKind};
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    let filters = MessageSearchFilters {
        kind: Some(MessageSearchKind::Link),
        ..Default::default()
    };
    assert!(
        filters.matches_content(&RoomMessageEventContent::text_plain(
            "链接：https://example.org/path，请查收"
        ))
    );
    assert!(
        filters.matches_content(&RoomMessageEventContent::text_plain(
            "see https://example.org/path"
        ))
    );
    assert!(filters.matches_content(&RoomMessageEventContent::text_html(
        "click here",
        "<a href='https://example.org'>click here</a>"
    )));
    assert!(
        !filters.matches_content(&RoomMessageEventContent::text_html(
            "click here",
            "<a href='javascript:alert(1)'>click here</a>"
        ))
    );
    assert!(!filters.matches_content(&RoomMessageEventContent::text_html(
        "> <@alice:example.org> https://example.org\n\nno link in reply",
        "<mx-reply><blockquote><a href='https://example.org'>quoted</a></blockquote></mx-reply>no link in reply"
    )));
}

#[tokio::test(flavor = "multi_thread")]
async fn filter_only_index_search_applies_sender_and_half_open_original_dates() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@filter-only-index:localhost").to_owned(),
            "FILTER_ONLY_INDEX".into(),
        )
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!filter-only-index:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .add_timeline_event(
                    events
                        .text_msg("before")
                        .event_id(event_id!("$before"))
                        .server_ts(999),
                )
                .add_timeline_event(
                    events
                        .text_msg("start")
                        .event_id(event_id!("$start"))
                        .server_ts(1_000),
                )
                .add_timeline_event(
                    events
                        .text_msg("inside")
                        .event_id(event_id!("$inside"))
                        .server_ts(1_999),
                )
                .add_timeline_event(
                    events
                        .text_msg("end")
                        .event_id(event_id!("$end"))
                        .server_ts(2_000),
                )
                .add_timeline_event(
                    events
                        .text_msg("other sender")
                        .sender(user_id!("@bob:localhost"))
                        .event_id(event_id!("$other-sender"))
                        .server_ts(1_500),
                ),
        )
        .await;
    let filters = super::MessageSearchFilters {
        sender_id: Some("@alice:localhost".to_owned()),
        start_timestamp_ms: Some(1_000),
        end_timestamp_ms: Some(2_000),
        kind: None,
    };
    for room in [Some(room_id.to_string()), None] {
        for (offset, expected, has_more) in [(0, "$inside", true), (1, "$start", false)] {
            let page = super::search_execution::search_messages_with_client(
                &client,
                String::new(),
                room.clone(),
                (offset, 1),
                Some(Vec::new()),
                Some(filters.clone()),
            )
            .await
            .unwrap();
            assert!(page.terms.is_empty());
            assert_eq!(page.results.len(), 1);
            assert_eq!(page.results[0].event_id, expected);
            assert_eq!(page.has_more, has_more);
        }
    }
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn filter_only_search_paginates_after_sender_date_and_attachment_filters() {
    use super::{MessageSearchFilters, MessageSearchKind};
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@filter-search:localhost").to_owned(),
            "FILTER_SEARCH".into(),
        )
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!filtered-media:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    let file: RoomMessageEventContent = serde_json::from_value(serde_json::json!({
        "msgtype": "m.file", "body": "report.pdf", "url": "mxc://localhost/report"
    }))
    .unwrap();
    let mut builder = JoinedRoomBuilder::new(room_id);
    for index in 0..80 {
        let id = matrix_sdk::ruma::OwnedEventId::try_from(format!("$filtered-{index}")).unwrap();
        let content = if index % 2 == 0 {
            file.clone()
        } else {
            RoomMessageEventContent::text_plain("report.pdf")
        };
        builder = builder.add_timeline_event(
            events
                .event(content)
                .event_id(&id)
                .server_ts((index + 1) * 1000),
        );
    }
    builder = builder.add_timeline_event(
        events
            .event(file)
            .sender(user_id!("@bob:localhost"))
            .event_id(event_id!("$bob-file"))
            .server_ts(60_000),
    );
    server.sync_room(&client, builder).await;
    let filters = MessageSearchFilters {
        sender_id: Some("@alice:localhost".to_owned()),
        start_timestamp_ms: Some(3_000),
        end_timestamp_ms: Some(20_000),
        kind: Some(MessageSearchKind::File),
    };
    let mut ids = Vec::new();
    for (offset, count, more) in [(0, 4, true), (4, 4, true), (8, 1, false)] {
        let page = super::search_execution::search_messages_with_client(
            &client,
            String::new(),
            Some(room_id.to_string()),
            (offset, 4),
            Some(Vec::new()),
            Some(filters.clone()),
        )
        .await
        .unwrap();
        assert_eq!(page.results.len(), count);
        assert_eq!(page.has_more, more);
        ids.extend(page.results.into_iter().map(|result| result.event_id));
    }
    assert_eq!(
        ids,
        (1..=9)
            .rev()
            .map(|index| format!("$filtered-{}", index * 2))
            .collect::<Vec<_>>()
    );
    let global = super::search_execution::search_messages_with_client(
        &client,
        "report".to_owned(),
        None,
        (0, 4),
        Some(Vec::new()),
        Some(filters.clone()),
    )
    .await
    .unwrap();
    assert_eq!(global.results.len(), 4);
    assert_eq!(global.results[0].event_id, "$filtered-18");
    let ignored = super::search_execution::search_messages_with_client(
        &client,
        "report".to_owned(),
        None,
        (0, 4),
        Some(vec!["@alice:localhost".to_owned()]),
        Some(filters),
    )
    .await
    .unwrap();
    assert!(ignored.results.is_empty());
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn all_media_categories_search_cached_events_without_index_hydration() {
    use super::{MessageSearchFilters, MessageSearchKind};
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContent;
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@direct-media:localhost").to_owned(),
            "DIRECT_MEDIA".into(),
        )
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!media-direct:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    let mut builder = JoinedRoomBuilder::new(room_id);
    for index in 0..500u64 {
        builder = builder.add_timeline_event(
            events
                .text_msg("ordinary text")
                .event_id(
                    &matrix_sdk::ruma::OwnedEventId::try_from(format!("$text-{index}")).unwrap(),
                )
                .server_ts(index + 10_000),
        );
    }
    for (index, kind) in ["m.image", "m.video", "m.audio", "m.file", "m.text"]
        .into_iter()
        .enumerate()
    {
        let content: RoomMessageEventContent = serde_json::from_value(serde_json::json!({
            "msgtype": kind, "body": "https://example.org/needle", "url": "mxc://localhost/media"
        }))
        .unwrap();
        builder = builder.add_timeline_event(
            events
                .event(content)
                .event_id(
                    &matrix_sdk::ruma::OwnedEventId::try_from(format!("$media-{index}")).unwrap(),
                )
                .server_ts(index as u64 + 1000),
        );
    }
    let room = server.sync_room(&client, builder).await;
    for (index, kind) in [
        MessageSearchKind::Image,
        MessageSearchKind::Video,
        MessageSearchKind::Audio,
        MessageSearchKind::File,
        MessageSearchKind::Link,
    ]
    .into_iter()
    .enumerate()
    {
        let filters = MessageSearchFilters {
            kind: Some(kind),
            ..Default::default()
        };
        let terms = vec!["needle".to_owned()];
        let names = super::search_hydration::SenderNames::new();
        let ignored = HashSet::new();
        let (key, generation) = super::begin_message_search(&client, Some(room_id.as_str())).await;
        let context = super::search_hydration::HydrationContext {
            client: &client,
            room: &room,
            terms: &terms,
            filters: &filters,
            ignored: Some(&ignored),
            is_dm: false,
            sender_names: &names,
            search_key: &key,
            generation,
        };
        let mut metrics = super::search_metrics::SearchMetrics::new("test_media_cache", true);
        let results = super::search_media_cache::search(&context, 2, &mut metrics)
            .await
            .unwrap();
        assert_eq!(results.len(), 1);
        assert_eq!(results[0].0.event_id, format!("$media-{index}"));
        if index < 4 {
            assert!(results[0].0.media.is_some());
        }
    }
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn original_time_migration_replays_cache_despite_legacy_completion_marker() {
    use super::test_support::{AccountTestState, ACCOUNT_TEST_LOCK};
    let _lock = ACCOUNT_TEST_LOCK.lock().await;
    let _state = AccountTestState::capture().await;
    let directory = tempfile::tempdir().unwrap();
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@time-migration:localhost").to_owned(),
            "TIME_MIGRATION".into(),
        )
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!time-migration:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .set_timeline_limited()
                .set_timeline_prev_batch("migration-cursor")
                .add_timeline_event(
                    events
                        .text_msg("migration needle")
                        .event_id(event_id!("$migration-original"))
                        .server_ts(1_123),
                ),
        )
        .await;
    let room = client.get_room(room_id).unwrap();
    let account = client.user_id().unwrap().to_string();
    super::CLIENTS.write().await.insert(
        account,
        super::ClientEntry {
            client: client.clone(),
            data_dir: String::new(),
            search_index_dir: directory.path().to_owned(),
            instance_id: u64::MAX,
            room_key_task: tokio::spawn(std::future::pending()),
        },
    );
    let marker = super::search_cached_backfill::persisted_search_backfill_marker(&client, &room)
        .await
        .unwrap();
    assert_eq!(
        marker.parent().unwrap().file_name().unwrap(),
        ".cache-backfilled-v2"
    );
    let legacy = directory
        .path()
        .join(".cache-backfilled-v1")
        .join(marker.file_name().unwrap());
    tokio::fs::create_dir_all(legacy.parent().unwrap())
        .await
        .unwrap();
    tokio::fs::write(&legacy, b"complete").await.unwrap();
    assert!(
        !super::search_cached_backfill::cached_search_backfill_complete(&client, &room)
            .await
            .unwrap()
    );
    let query = "needle AND original_timestamp_ms:[1123 TO 1124}";
    for _ in 0..2 {
        let (complete, count) =
            super::search_cached_backfill::backfill_cached_search_index_page(&client, &room)
                .await
                .unwrap();
        assert!(complete);
        assert_eq!(count, 1);
        assert_eq!(room.search(query, 10, None).await.unwrap().len(), 1);
        assert!(legacy.exists());
        assert!(marker.exists());
        tokio::fs::remove_file(&marker).await.unwrap();
    }
    server
        .mock_room_messages()
        .match_from("migration-cursor")
        .ok(RoomMessagesResponseTemplate::default().events(vec![events
            .text_msg("older needle")
            .event_id(event_id!("$migration-older"))
            .server_ts(1_000)]))
        .mock_once()
        .mount()
        .await;
    let progress = super::search_history::load_older_search_history(&client, &room)
        .await
        .unwrap();
    assert_eq!(progress, (true, 1));
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn indexed_edits_keep_original_milliseconds_across_replays_and_redactions() {
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation;
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!indexed-original-time:localhost");
    let original_id = event_id!("$indexed-original");
    let edit_id = event_id!("$indexed-edit");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .text_msg("needle original")
                    .event_id(original_id)
                    .server_ts(1_123),
            ),
        )
        .await;
    let room = client.get_room(room_id).unwrap();
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .text_msg("* needle edited")
                    .edit(
                        original_id,
                        RoomMessageEventContentWithoutRelation::text_plain("needle edited"),
                    )
                    .event_id(edit_id)
                    .server_ts(10_000),
            ),
        )
        .await;
    let query = "needle AND original_timestamp_ms:[1123 TO 1124}";
    assert_eq!(room.search(query, 10, None).await.unwrap()[0].1, edit_id);
    assert!(room
        .search("needle AND original_timestamp_ms:[1124 TO *]", 10, None)
        .await
        .unwrap()
        .is_empty());
    let (cache, _handles) = room.event_cache().await.unwrap();
    let rules = room.clone_info().room_version_rules_or_default().redaction;
    for id in [original_id, edit_id, original_id] {
        let mut cached = cache.find_event(id).await.unwrap().unwrap();
        cached.timestamp = None;
        client
            .search_index()
            .lock()
            .await
            .handle_timeline_event(cached, &cache, room_id, &rules)
            .await
            .unwrap();
        assert_eq!(room.search(query, 10, None).await.unwrap()[0].1, edit_id);
    }
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .text_msg("* needle older")
                    .edit(
                        original_id,
                        RoomMessageEventContentWithoutRelation::text_plain("needle older"),
                    )
                    .event_id(event_id!("$indexed-older-edit"))
                    .server_ts(9_000),
            ),
        )
        .await;
    assert_eq!(room.search(query, 10, None).await.unwrap()[0].1, edit_id);
    let directory = tempfile::tempdir().unwrap();
    let disk_store = SearchIndexStoreKind::UnencryptedDirectory(directory.path().to_owned());
    {
        let disk_index =
            matrix_sdk::search_index::SearchIndex::new(Default::default(), disk_store.clone());
        disk_index
            .lock()
            .await
            .handle_timeline_event(
                cache.find_event(edit_id).await.unwrap().unwrap(),
                &cache,
                room_id,
                &rules,
            )
            .await
            .unwrap();
    }
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .text_msg("* needle spoof")
                    .edit(
                        original_id,
                        RoomMessageEventContentWithoutRelation::text_plain("needle spoof"),
                    )
                    .sender(user_id!("@bob:localhost"))
                    .event_id(event_id!("$indexed-spoof"))
                    .server_ts(20_000),
            ),
        )
        .await;
    assert_eq!(room.search(query, 10, None).await.unwrap()[0].1, edit_id);
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .redaction(edit_id)
                    .event_id(event_id!("$indexed-redaction"))
                    .server_ts(30_000),
            ),
        )
        .await;
    assert_eq!(
        room.search(query, 10, None).await.unwrap()[0].1,
        event_id!("$indexed-older-edit")
    );
    assert!(room.search("edited", 10, None).await.unwrap().is_empty());
    let reopened = matrix_sdk::search_index::SearchIndex::new(Default::default(), disk_store);
    reopened
        .lock()
        .await
        .handle_timeline_event(
            cache
                .find_event(event_id!("$indexed-redaction"))
                .await
                .unwrap()
                .unwrap(),
            &cache,
            room_id,
            &rules,
        )
        .await
        .unwrap();
    let disk_index = RoomIndexBuilder::new_on_disk(directory.path().to_owned(), room_id)
        .unencrypted()
        .build()
        .unwrap();
    assert_eq!(
        disk_index.search(query, 10, None).unwrap()[0].1,
        event_id!("$indexed-older-edit")
    );
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .redaction(event_id!("$indexed-older-edit"))
                    .event_id(event_id!("$indexed-older-redaction"))
                    .server_ts(40_000),
            ),
        )
        .await;
    assert_eq!(
        room.search(query, 10, None).await.unwrap()[0].1,
        original_id
    );
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id).add_timeline_event(
                events
                    .redaction(original_id)
                    .event_id(event_id!("$indexed-original-redaction"))
                    .server_ts(50_000),
            ),
        )
        .await;
    assert!(room.search(query, 10, None).await.unwrap().is_empty());
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn search_pages_order_original_times_before_recent_edits_and_break_ties_by_original_id() {
    use matrix_sdk::ruma::{
        events::room::message::RoomMessageEventContentWithoutRelation, OwnedEventId,
    };
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!original-time-pages:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    let mut builder = JoinedRoomBuilder::new(room_id);
    for index in 0..40 {
        let id = OwnedEventId::try_from(format!("$old-{index:02}")).unwrap();
        let edit_id = OwnedEventId::try_from(format!("$edit-{index:02}")).unwrap();
        builder = builder
            .add_timeline_event(events.text_msg("needle old").event_id(&id).server_ts(1_100))
            .add_timeline_event(
                events
                    .text_msg("* needle edited")
                    .edit(
                        &id,
                        RoomMessageEventContentWithoutRelation::text_plain("needle edited"),
                    )
                    .event_id(&edit_id)
                    .server_ts(20_000 + index),
            );
    }
    for (id, timestamp) in [
        (event_id!("$newer-a"), 1_101),
        (event_id!("$newer-z"), 1_101),
        (event_id!("$newest"), 1_102),
    ] {
        builder = builder.add_timeline_event(
            events
                .text_msg("needle new")
                .event_id(id)
                .server_ts(timestamp),
        );
    }
    server.sync_room(&client, builder).await;
    let room = client.get_room(room_id).unwrap();
    let ids = room
        .search("needle", 3, None)
        .await
        .unwrap()
        .into_iter()
        .map(|(_, id)| id.to_string())
        .collect::<Vec<_>>();
    assert_eq!(ids, ["$newest", "$newer-z", "$newer-a"]);
    let filtered = super::search_execution::search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        (0, 10),
        Some(Vec::new()),
        Some(super::MessageSearchFilters {
            start_timestamp_ms: Some(1_101),
            end_timestamp_ms: Some(1_102),
            ..Default::default()
        }),
    )
    .await
    .unwrap();
    assert_eq!(
        filtered
            .results
            .iter()
            .map(|result| result.event_id.as_str())
            .collect::<Vec<_>>(),
        ["$newer-z", "$newer-a"]
    );
    for (offset, expected) in [
        (0, "$newest"),
        (1, "$newer-z"),
        (2, "$newer-a"),
        (3, "$old-39"),
    ] {
        let page = search_messages_with_client(
            &client,
            "needle".to_owned(),
            Some(room_id.to_string()),
            offset,
            1,
            Some(Vec::new()),
        )
        .await
        .unwrap();
        assert_eq!(page.results[0].event_id, expected);
    }
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn filtered_edits_keep_original_time_and_use_the_new_content_type() {
    use super::{MessageSearchFilters, MessageSearchKind};
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!filtered-edits:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server.sync_room(&client, JoinedRoomBuilder::new(room_id)
        .add_timeline_event(events.text_msg("old body").event_id(event_id!("$original-filtered")).server_ts(1_000))
        .add_timeline_event(events.text_msg("* https://example.org/new").edit(event_id!("$original-filtered"), matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation::text_plain("https://example.org/new")).event_id(event_id!("$edit-filtered")).server_ts(10_000))
        .add_timeline_event(events.text_msg("* spoof").edit(event_id!("$original-filtered"), matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation::text_plain("https://example.org/spoof")).sender(user_id!("@bob:localhost")).event_id(event_id!("$spoof-filtered")).server_ts(11_000))
        .add_timeline_event(events.text_msg("https://example.org/removed").event_id(event_id!("$removed-filtered")).server_ts(1_500))
        .add_timeline_event(events.text_msg("* plain").edit(event_id!("$removed-filtered"), matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation::text_plain("no links now")).event_id(event_id!("$removed-edit-filtered")).server_ts(12_000))
    ).await;
    let filters = MessageSearchFilters {
        start_timestamp_ms: Some(1_000),
        end_timestamp_ms: Some(2_000),
        kind: Some(MessageSearchKind::Link),
        ..Default::default()
    };
    let page = super::search_execution::search_messages_with_client(
        &client,
        String::new(),
        Some(room_id.to_string()),
        (0, 30),
        Some(Vec::new()),
        Some(filters),
    )
    .await
    .unwrap();
    assert_eq!(page.results.len(), 1);
    assert_eq!(page.results[0].event_id, "$original-filtered");
    assert_eq!(page.results[0].timestamp, "1000");
    assert_eq!(page.results[0].body, "https://example.org/new");
    assert_eq!(page.results[0].links, vec!["https://example.org/new"]);
    let text_page = super::search_execution::search_messages_with_client(
        &client,
        "new".to_owned(),
        Some(room_id.to_string()),
        (0, 30),
        Some(Vec::new()),
        Some(MessageSearchFilters {
            start_timestamp_ms: Some(1_000),
            end_timestamp_ms: Some(2_000),
            ..Default::default()
        }),
    )
    .await
    .unwrap();
    assert_eq!(text_page.results.len(), 1);
    assert_eq!(text_page.results[0].event_id, "$original-filtered");
    assert_eq!(text_page.results[0].timestamp, "1000");
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn media_cache_excludes_redacted_messages_and_replacements() {
    use super::{MessageSearchFilters, MessageSearchKind};
    use matrix_sdk::ruma::events::room::message::RoomMessageEventContentWithoutRelation;
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!media-redactions:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .add_timeline_event(
                    events
                        .text_msg("https://example.org/original")
                        .event_id(event_id!("$media-original"))
                        .server_ts(1000),
                )
                .add_timeline_event(
                    events
                        .text_msg("* edit")
                        .edit(
                            event_id!("$media-original"),
                            RoomMessageEventContentWithoutRelation::text_plain(
                                "https://example.org/edited",
                            ),
                        )
                        .event_id(event_id!("$media-edit"))
                        .server_ts(2000),
                )
                .add_timeline_event(
                    events
                        .text_msg("https://example.org/deleted")
                        .event_id(event_id!("$media-deleted"))
                        .server_ts(3000),
                )
                .add_timeline_event(
                    events
                        .redaction(event_id!("$media-edit"))
                        .event_id(event_id!("$redact-media-edit"))
                        .server_ts(4000),
                )
                .add_timeline_event(
                    events
                        .redaction(event_id!("$media-deleted"))
                        .event_id(event_id!("$redact-media-original"))
                        .server_ts(5000),
                ),
        )
        .await;
    let page = super::search_execution::search_messages_with_client(
        &client,
        String::new(),
        Some(room_id.to_string()),
        (0, 30),
        Some(Vec::new()),
        Some(MessageSearchFilters {
            kind: Some(MessageSearchKind::Link),
            ..Default::default()
        }),
    )
    .await
    .unwrap();
    assert_eq!(page.results.len(), 1);
    assert_eq!(page.results[0].event_id, "$media-original");
    assert_eq!(page.results[0].body, "https://example.org/original");
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn bounded_hydration_preserves_ignored_filters_and_page_order() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!parallel-search:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    let ids = [
        event_id!("$parallel-0"),
        event_id!("$parallel-1"),
        event_id!("$parallel-2"),
        event_id!("$parallel-3"),
    ];
    let mut builder = JoinedRoomBuilder::new(room_id);
    for (index, id) in ids.iter().enumerate() {
        builder = builder.add_timeline_event(
            events
                .text_msg("needle body")
                .event_id(id)
                .server_ts((index as u64 + 1) * 1000),
        );
    }
    server.sync_room(&client, builder).await;
    let ignored = search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        0,
        2,
        Some(vec!["@alice:localhost".to_owned()]),
    )
    .await
    .unwrap();
    assert!(ignored.results.is_empty());
    let first = search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        0,
        2,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    let second = search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        2,
        2,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert!(first.has_more);
    assert!(!second.has_more);
    assert_eq!(
        first
            .results
            .iter()
            .map(|result| result.event_id.as_str())
            .collect::<Vec<_>>(),
        ["$parallel-3", "$parallel-2"]
    );
    assert_eq!(
        second
            .results
            .iter()
            .map(|result| result.event_id.as_str())
            .collect::<Vec<_>>(),
        ["$parallel-1", "$parallel-0"]
    );
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn bounded_hydration_stops_before_fetching_a_superseded_query() {
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    let room_id = room_id!("!cancel-parallel:localhost");
    let room = server
        .sync_room(&client, JoinedRoomBuilder::new(room_id))
        .await;
    let (key, generation) = super::begin_message_search(&client, Some(room_id.as_str())).await;
    let _ = super::begin_message_search(&client, Some(room_id.as_str())).await;
    let names = super::search_hydration::SenderNames::new();
    let candidates = super::search_hydration::HydrationContext {
        client: &client,
        room: &room,
        terms: &["needle".to_owned()],
        filters: &super::MessageSearchFilters::default(),
        ignored: Some(&HashSet::new()),
        is_dm: false,
        sender_names: &names,
        search_key: &key,
        generation,
    }
    .hydrate(vec![event_id!("$must-not-fetch").to_owned()])
    .await;
    assert_eq!(candidates.len(), 1);
    assert!(!candidates[0].attempted);
    assert!(candidates[0].result.is_none());
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn loaded_search_window_can_refresh_more_than_one_hundred_hits() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!large-search-window:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    let mut builder = JoinedRoomBuilder::new(room_id);
    for index in 0..140u64 {
        let id =
            matrix_sdk::ruma::EventId::parse(format!("$large-window-{index}:localhost")).unwrap();
        builder = builder.add_timeline_event(
            events
                .text_msg("needle body")
                .event_id(&id)
                .server_ts((index + 1) * 1000),
        );
    }
    server.sync_room(&client, builder).await;
    let prefix = search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        0,
        125,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert_eq!(prefix.results.len(), 125);
    assert!(prefix.has_more);
    let tail = search_messages_with_client(
        &client,
        "needle".to_owned(),
        Some(room_id.to_string()),
        125,
        30,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert_eq!(tail.results.len(), 15);
    assert!(!tail.has_more);
    let ids: HashSet<_> = prefix
        .results
        .iter()
        .chain(tail.results.iter())
        .map(|result| result.event_id.as_str())
        .collect();
    assert_eq!(ids.len(), 140);
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn global_search_fetches_remote_history_after_its_cache_is_indexed() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!global-search-history:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .set_timeline_limited()
                .set_timeline_prev_batch("global-older")
                .add_timeline_event(
                    events
                        .text_msg("history match")
                        .event_id(event_id!("$global-new:localhost"))
                        .server_ts(2000),
                ),
        )
        .await;
    server
        .mock_room_messages()
        .match_from("global-older")
        .ok(RoomMessagesResponseTemplate::default().events(vec![events
            .text_msg("history match")
            .event_id(event_id!("$global-old:localhost"))
            .server_ts(1000)]))
        .mock_once()
        .mount()
        .await;
    // An in-memory client has no cache-backfill marker to migrate. Even
    // then, global search must not confuse cache completion with history.
    let before =
        search_messages_with_client(&client, "history".to_owned(), None, 0, 30, Some(Vec::new()))
            .await
            .unwrap();
    assert!(!before.history_complete);
    let progress = backfill_message_search_with_client(&client, None)
        .await
        .unwrap();
    assert_eq!(progress.loaded_events, 1);
    let after =
        search_messages_with_client(&client, "history".to_owned(), None, 0, 30, Some(Vec::new()))
            .await
            .unwrap();
    assert!(after
        .results
        .iter()
        .any(|result| result.event_id == "$global-old:localhost"));
    assert!(after.history_complete);
    let room = client.get_room(room_id).unwrap();
    SEARCH_HISTORY_COMPLETE
        .lock()
        .await
        .remove(&message_search_room_key(&client, &room).unwrap());
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn media_backfill_searches_video_without_waiting_for_text_index_migration() {
    use super::{MessageSearchFilters, MessageSearchKind};
    let server = MatrixMockServer::new().await;
    let client = server.client_builder().build().await;
    client.event_cache().subscribe().unwrap();
    let room_id = room_id!("!video-history:localhost");
    let events = EventFactory::new()
        .room(room_id)
        .sender(user_id!("@alice:localhost"));
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .set_timeline_limited()
                .set_timeline_prev_batch("video-older")
                .add_timeline_event(
                    events
                        .text_msg("plain text")
                        .event_id(event_id!("$video-new"))
                        .server_ts(3000),
                ),
        )
        .await;
    let video: matrix_sdk::ruma::events::room::message::RoomMessageEventContent =
        serde_json::from_value(serde_json::json!({
            "msgtype": "m.video", "body": "clip.mp4", "url": "mxc://localhost/video"
        }))
        .unwrap();
    server
        .mock_room_messages()
        .match_from("video-older")
        .ok(RoomMessagesResponseTemplate::default().events(vec![events
            .event(video)
            .event_id(event_id!("$video-old"))
            .server_ts(1000)]))
        .mock_once()
        .mount()
        .await;
    let progress = super::search_history::backfill_media_search_with_client(
        &client,
        Some(room_id.to_string()),
    )
    .await
    .unwrap();
    assert_eq!(progress.loaded_events, 1);
    assert!(progress.reached_start);
    let page = super::search_execution::search_messages_with_client(
        &client,
        String::new(),
        Some(room_id.to_string()),
        (0, 60),
        Some(Vec::new()),
        Some(MessageSearchFilters {
            kind: Some(MessageSearchKind::Video),
            ..Default::default()
        }),
    )
    .await
    .unwrap();
    assert_eq!(page.results.len(), 1);
    assert_eq!(page.results[0].event_id, "$video-old");
    assert!(page.history_complete);
    let room = client.get_room(room_id).unwrap();
    let key = message_search_room_key(&client, &room).unwrap();
    assert!(!SEARCH_HISTORY_COMPLETE.lock().await.contains(&key));
    assert!(MEDIA_SEARCH_HISTORY_COMPLETE.lock().await.contains(&key));
    MEDIA_SEARCH_HISTORY_COMPLETE.lock().await.remove(&key);
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn global_media_backfill_advances_rooms_without_waiting_for_the_first_to_finish() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@global-media-search:localhost").to_owned(),
            "GLOBAL_MEDIA_SEARCH".into(),
        )
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    for (id, token) in [
        (room_id!("!global-media-a:localhost"), "media-a"),
        (room_id!("!global-media-b:localhost"), "media-b"),
    ] {
        let events = EventFactory::new()
            .room(id)
            .sender(user_id!("@alice:localhost"));
        server
            .sync_room(
                &client,
                JoinedRoomBuilder::new(id)
                    .set_timeline_limited()
                    .set_timeline_prev_batch(token)
                    .add_timeline_event(events.text_msg("recent")),
            )
            .await;
        server
            .mock_room_messages()
            .match_from(token)
            .ok(RoomMessagesResponseTemplate::default()
                .events(vec![events.text_msg("older")])
                .end_token(format!("{token}-next")))
            .mock_once()
            .mount()
            .await;
    }
    for _ in 0..2 {
        let progress = super::search_history::backfill_media_search_with_client(&client, None)
            .await
            .unwrap();
        assert_eq!(progress.loaded_events, 1);
        assert!(!progress.reached_start);
    }
    let scope = super::search_history::message_search_scope_key(&client, None).unwrap();
    super::SEARCH_CACHE_BACKFILL_PROGRESS
        .lock()
        .await
        .remove(&scope);
    server.verify_and_reset().await;
}

#[tokio::test(flavor = "multi_thread")]
async fn global_media_backfill_skips_rooms_already_at_the_start() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .logged_in_with_token(
            "1234".to_owned(),
            user_id!("@global-media-empty:localhost").to_owned(),
            "GLOBAL_MEDIA_EMPTY".into(),
        )
        .build()
        .await;
    client.event_cache().subscribe().unwrap();
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id!("!global-media-empty:localhost"))
                .set_timeline_limited()
                .set_timeline_prev_batch("empty-skip-older"),
        )
        .await;
    server
        .mock_room_messages()
        .ok(RoomMessagesResponseTemplate::default())
        .mock_once()
        .mount()
        .await;

    let progress = super::search_history::backfill_media_search_with_client(&client, None)
        .await
        .unwrap();
    assert_eq!(progress.loaded_events, 0);
    assert!(progress.reached_start);
}

#[tokio::test(flavor = "multi_thread")]
async fn room_search_returns_cached_results_before_progressively_loading_history() {
    let server = MatrixMockServer::new().await;
    let client = server
        .client_builder()
        .on_builder(|builder| builder.search_index_store(SearchIndexStoreKind::InMemory))
        .build()
        .await;
    client.event_cache().subscribe().unwrap();

    let room_id = room_id!("!search:localhost");
    let sender = user_id!("@alice:localhost");
    let events = EventFactory::new().room(room_id).sender(sender);
    server
        .sync_room(
            &client,
            JoinedRoomBuilder::new(room_id)
                .set_timeline_limited()
                .set_timeline_prev_batch("older")
                .add_state_event(events.room_encryption())
                .add_timeline_event(
                    events
                        .text_msg("歇逼")
                        .event_id(event_id!("$cached:localhost"))
                        .server_ts(5_000),
                ),
        )
        .await;

    server
        .mock_room_messages()
        .match_from("older")
        .ok(RoomMessagesResponseTemplate::default()
            .events(vec![
                events
                    .text_msg("歇逼")
                    .event_id(event_id!("$older1:localhost"))
                    .server_ts(4_000),
                events
                    .text_msg("歇逼")
                    .event_id(event_id!("$older2:localhost"))
                    .server_ts(3_000),
            ])
            .end_token("older-2"))
        .mock_once()
        .mount()
        .await;
    server
        .mock_room_messages()
        .match_from("older-2")
        .ok(RoomMessagesResponseTemplate::default().events(vec![
            events
                .text_msg("歇逼")
                .event_id(event_id!("$older3:localhost"))
                .server_ts(2_000),
            events
                .text_msg("歇逼")
                .event_id(event_id!("$older4:localhost"))
                .server_ts(1_000),
        ]))
        .mock_once()
        .mount()
        .await;

    let cached_page = search_messages_with_client(
        &client,
        "歇逼".to_owned(),
        Some(room_id.to_string()),
        0,
        30,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert_eq!(cached_page.results.len(), 1);
    assert_eq!(cached_page.results[0].event_id, "$cached:localhost");
    assert!(!cached_page.history_complete);

    let first_backfill = backfill_message_search_with_client(&client, Some(room_id.to_string()))
        .await
        .unwrap();
    assert_eq!(first_backfill.loaded_events, 2);
    assert!(!first_backfill.reached_start);
    let partial_page = search_messages_with_client(
        &client,
        "歇逼".to_owned(),
        Some(room_id.to_string()),
        0,
        30,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert_eq!(partial_page.results.len(), 3);
    assert!(!partial_page.history_complete);

    let final_backfill = backfill_message_search_with_client(&client, Some(room_id.to_string()))
        .await
        .unwrap();
    assert_eq!(final_backfill.loaded_events, 2);
    assert!(final_backfill.reached_start);
    let complete_page = search_messages_with_client(
        &client,
        "歇逼".to_owned(),
        Some(room_id.to_string()),
        0,
        30,
        Some(Vec::new()),
    )
    .await
    .unwrap();
    assert!(complete_page.history_complete);
    let ordered_event_ids = complete_page
        .results
        .into_iter()
        .map(|result| result.event_id)
        .collect::<Vec<_>>();
    let event_ids = ordered_event_ids.iter().cloned().collect::<HashSet<_>>();

    assert_eq!(event_ids.len(), 5);
    assert!(event_ids.contains("$cached:localhost"));
    assert!(event_ids.contains("$older1:localhost"));
    assert!(event_ids.contains("$older2:localhost"));
    assert!(event_ids.contains("$older3:localhost"));
    assert!(event_ids.contains("$older4:localhost"));
    assert_eq!(
        ordered_event_ids,
        [
            "$cached:localhost",
            "$older1:localhost",
            "$older2:localhost",
            "$older3:localhost",
            "$older4:localhost",
        ]
    );
    server.verify_and_reset().await;
}
