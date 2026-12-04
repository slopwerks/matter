# Matter SDK patch

Source: crates.io `matrix-sdk` 0.19.1. `Cargo.toml` is the published, normalized
manifest. Unmodified sources are retained so Cargo builds the same SDK on every
platform without editing the registry or requiring a build-time patch tool.
Upstream source commit: `b18166c68bb958a21f0bca8b2d8320cb53583362`.
Both vendored SDK crates are Apache-2.0; the upstream license is retained at
[`../LICENSE-APACHE-2.0`](../LICENSE-APACHE-2.0), independently of Matter's license.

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

## Updating and verifying

Keep the exact `matrix-sdk` and `matrix-sdk-search` requirements and both
`[patch.crates-io]` paths in `rust/Cargo.toml` aligned with the vendored versions.
`Cargo.lock` intentionally has no registry source/checksum for these path crates.
Verify their resolution with
`cargo tree --manifest-path rust/Cargo.toml --locked -i matrix-sdk` and the
equivalent command for `matrix-sdk-search`.

Preserve the published normalized `Cargo.toml`; `Cargo.toml.orig` references the
upstream workspace and is provenance, not a stand-alone build manifest. Retain
all `include_str!` inputs, especially `src/docs/encryption.md`, the module
READMEs and `.cargo/mermaid.html`. The root `/docs/` ignore rule must not hide
vendored documentation. CI's bridge cache includes these compile-time inputs.

Validate a clean checkout after `flutter pub get` and
`flutter_rust_bridge_codegen generate`; `rust/src/frb_generated.rs` is deliberately
generated rather than tracked. Run the targeted application message-search and
search-index tests plus
`cargo clippy --manifest-path rust/Cargo.toml --locked --lib -- -D warnings`.
Build from the application manifest to apply both patches;
the vendored search crate also has its own lockfile for stand-alone tests.
