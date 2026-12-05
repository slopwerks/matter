//! Search operation regressions for the vendor fast path, through public APIs.

use matrix_sdk::ruma::{event_id, room_id, user_id};
use matrix_sdk_search::index::{builder::RoomIndexBuilder, IndexableEvent, RoomIndexOperation};

fn original() -> IndexableEvent {
    IndexableEvent::new(
        event_id!("$original").to_owned(),
        event_id!("$original").to_owned(),
        user_id!("@alice:localhost").to_owned(),
        None,
        "alpha original".to_owned(),
    )
}

fn edited() -> IndexableEvent {
    IndexableEvent::new(
        event_id!("$edit").to_owned(),
        event_id!("$original").to_owned(),
        user_id!("@alice:localhost").to_owned(),
        None,
        "beta replacement".to_owned(),
    )
}

#[test]
fn message_search_index_duplicate_batches_remain_immediately_visible() {
    let mut index = RoomIndexBuilder::new_in_memory(room_id!("!duplicate:localhost")).build();
    index.bulk_execute(Vec::new()).unwrap();
    index.execute(RoomIndexOperation::Noop).unwrap();
    index
        .bulk_execute(vec![
            RoomIndexOperation::Add(original()),
            RoomIndexOperation::Add(original()),
        ])
        .unwrap();
    assert_eq!(index.search("alpha", 100, None).unwrap().len(), 1);
    for _ in 0..4 {
        index
            .bulk_execute(vec![
                RoomIndexOperation::Noop,
                RoomIndexOperation::Add(original()),
            ])
            .unwrap();
        assert_eq!(index.search("alpha", 100, None).unwrap().len(), 1);
    }
}

#[test]
fn message_search_index_fast_path_preserves_edit_remove_readd_order() {
    let mut index = RoomIndexBuilder::new_in_memory(room_id!("!mutations:localhost")).build();
    index
        .bulk_execute(vec![
            RoomIndexOperation::Add(original()),
            RoomIndexOperation::Edit(event_id!("$original").to_owned(), edited()),
        ])
        .unwrap();
    assert!(index.search("alpha", 100, None).unwrap().is_empty());
    assert_eq!(index.search("beta", 100, None).unwrap().len(), 1);
    index
        .bulk_execute(vec![
            RoomIndexOperation::Add(edited()),
            RoomIndexOperation::Noop,
        ])
        .unwrap();
    assert_eq!(index.search("beta", 100, None).unwrap().len(), 1);
    index
        .bulk_execute(vec![
            RoomIndexOperation::Remove(event_id!("$original").to_owned()),
            RoomIndexOperation::Add(original()),
        ])
        .unwrap();
    assert!(index.search("beta", 100, None).unwrap().is_empty());
    assert_eq!(index.search("alpha", 100, None).unwrap().len(), 1);
    index
        .execute(RoomIndexOperation::Remove(
            event_id!("$original").to_owned(),
        ))
        .unwrap();
    assert!(index.search("alpha", 100, None).unwrap().is_empty());
}

#[test]
fn original_time_index_isolated_from_legacy_and_preserves_encrypted_key_on_reopen() {
    use matrix_sdk::ruma::MilliSecondsSinceUnixEpoch;
    use sha2::{Digest, Sha256};
    let directory = tempfile::tempdir().unwrap();
    let room_id = room_id!("!original-time-migration:localhost");
    let digest = Sha256::digest(room_id.as_str().as_bytes())
        .iter()
        .map(|byte| format!("{byte:02x}"))
        .collect::<String>();
    let legacy = directory.path().join(&digest);
    std::fs::create_dir_all(&legacy).unwrap();
    std::fs::write(legacy.join("seshat-index.key"), b"legacy key").unwrap();
    std::fs::write(legacy.join("meta.json"), b"legacy encrypted schema").unwrap();
    let marker_dir = directory.path().join(".cache-backfilled-v1");
    std::fs::create_dir_all(&marker_dir).unwrap();
    std::fs::write(marker_dir.join(digest), b"complete").unwrap();
    let builder = RoomIndexBuilder::new_on_disk(directory.path().to_owned(), room_id)
        .encrypted("test password");
    {
        let mut index = builder.build().unwrap();
        assert!(index.search("*", 10, None).unwrap().is_empty());
        index
            .execute(RoomIndexOperation::Add(IndexableEvent::new(
                event_id!("$precise").to_owned(),
                event_id!("$precise").to_owned(),
                user_id!("@alice:localhost").to_owned(),
                Some(MilliSecondsSinceUnixEpoch(1_123u32.into())),
                "needle".to_owned(),
            )))
            .unwrap();
    }
    let key_path = std::fs::read_dir(directory.path().join("original-time-v1"))
        .unwrap()
        .next()
        .unwrap()
        .unwrap()
        .path()
        .join("seshat-index.key");
    let key = std::fs::read(&key_path).unwrap();
    let index = builder.build().unwrap();
    assert_eq!(
        index
            .search("needle AND original_timestamp_ms:[1123 TO 1124}", 10, None)
            .unwrap()
            .len(),
        1
    );
    assert!(index
        .search("needle AND original_timestamp_ms:[0 TO 1123}", 10, None)
        .unwrap()
        .is_empty());
    assert_eq!(std::fs::read(key_path).unwrap(), key);
    assert_eq!(
        std::fs::read(legacy.join("seshat-index.key")).unwrap(),
        b"legacy key"
    );
    assert_eq!(
        std::fs::read(legacy.join("meta.json")).unwrap(),
        b"legacy encrypted schema"
    );
    assert!(marker_dir.exists());
}

#[test]
fn original_time_index_distinguishes_missing_time_from_epoch_and_accepts_empty_ranges() {
    use matrix_sdk::ruma::MilliSecondsSinceUnixEpoch;
    let mut index =
        RoomIndexBuilder::new_in_memory(room_id!("!missing-original-time:localhost")).build();
    index
        .bulk_execute(vec![
            RoomIndexOperation::Add(original()),
            RoomIndexOperation::Add(IndexableEvent::new(
                event_id!("$epoch").to_owned(),
                event_id!("$epoch").to_owned(),
                user_id!("@alice:localhost").to_owned(),
                Some(MilliSecondsSinceUnixEpoch(0u32.into())),
                "epoch body".to_owned(),
            )),
        ])
        .unwrap();
    let matches = index
        .search("original_timestamp_ms:[0 TO *]", 10, None)
        .unwrap();
    assert_eq!(matches.len(), 1);
    assert_eq!(matches[0].1, event_id!("$epoch"));
    assert!(index
        .search("original_timestamp_ms:[0 TO 0}", 10, None)
        .unwrap()
        .is_empty());
}
