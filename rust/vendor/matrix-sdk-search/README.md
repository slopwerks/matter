# `matrix-sdk-search`

This crate implements a searchable index for messages in a Matrix client.
It retains the upstream Apache-2.0 license in
[`../LICENSE-APACHE-2.0`](../LICENSE-APACHE-2.0); Matter's root license does not
relicense this vendored source.

## Matter index format

The `original-time-v1` directory separates the current schema from legacy room
indexes without deleting their data or encryption keys. Matter replays cached
events with a new `.cache-backfilled-v2` marker, preserving the shared remote
history cursor. Room IDs remain hashed within the versioned directory.

`original_timestamp_ms` is an indexed/fast unsigned integer in milliseconds.
Missing timestamps are absent, not zero. Results sort by original timestamp and
original event ID descending; the latter is stored and fast-readable so a
redacted edit can be mapped to its original and restored. The companion
`matrix-sdk` patch supplies original-message times for every indexing path.

## Usage

The recommended way to use this crate is to include `matrix-sdk` as a dependency
in your `Cargo.toml` file with the `experimental-search` feature flag turned on.

## Stand-alone usage

Constructing a `matrix_sdk_search::index::RoomIndex` is done with the
`matrix_sdk_search::index::builder::RoomIndexBuilder`.

```rust
use std::path::PathBuf;
use matrix_sdk_search::{
    error::IndexError,
    index::{
        RoomIndex,
        builder::RoomIndexBuilder,
    },
};
use ruma::RoomId;

fn create_index(path: PathBuf, room_id: &RoomId) -> Result<RoomIndex, IndexError> {
    RoomIndexBuilder::new_on_disk(path, room_id).unencrypted().build()
}
```

The search crate accepts index operations through
`matrix_sdk_search::index::RoomIndex::execute()` which takes a
`matrix_sdk_search::index::RoomIndexOperation`.

```rust
use matrix_sdk_search::index::{
    IndexableEvent, RoomIndex, RoomIndexOperation,
    builder::RoomIndexBuilder
};

async fn add_event(index: &mut RoomIndex, event: IndexableEvent) {
    index.execute(RoomIndexOperation::Add(event));
}
```

Some method(s) for creating these operations will need to be implemented. There
is an example of handling `ruma::events::AnySyncTimelineEvents` in
`matrix-sdk::search_index`.
