# Matter SDK patch

Source: crates.io `matrix-sdk` 0.19.1. `Cargo.toml` is the published, normalized
manifest. Unmodified sources are retained so Cargo builds the same SDK on every
platform without editing the registry or requiring a build-time patch tool.

Only `src/search_index/mod.rs` is patched:

- Index message versions with the original message's validated timestamp, not
  the timestamp of the edit or redaction triggering indexing.
- Select valid replacements by timestamp and event ID, matching Matter's media
  search ordering rather than relying on cache insertion order.
- Resolve redacted indexed edits through the stored original-event key and
  restore the remaining version with the original timestamp.

Both automatic event-cache indexing and Matter's explicit history backfill use
this conversion. Keep the application regression coverage in
`rust/src/api/matrix/tests/message_search_tests.rs` when upgrading or removing
this patch. `matrix-sdk-search` is patched separately for index storage.
