# Project and Code Navigation

Matter is a Flutter + Rust Matrix client connected through flutter_rust_bridge (FRB).

- This file owns development rules and change requirements. Use [INITDEEP.md](INITDEEP.md) for module responsibilities, source entry points, command reference and debugging routes; read only the module indexes relevant to the task.
- Update the affected index when moving entry points or changing module responsibilities. Keep rules here and navigation in the sitemap; link to the owning section instead of duplicating either.

# Think Before Coding

**Don't assume. Don't hide confusion. Surface tradeoffs.**

Before implementing:

- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them - don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.

# Simplicity First

**Minimum behavior-preserving code that solves the problem. Nothing speculative.**

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.

Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.

# Surgical Changes

**Touch only what you must. Clean up only your own mess.**

When editing existing code:

- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even if you'd do it differently.
- If you notice unrelated dead code, mention it - don't delete it.

When your changes create orphans:

- Remove imports/variables/functions that YOUR changes made unused.
- Don't remove pre-existing dead code unless asked.

The test: Every changed line should trace directly to the user's request.

# Goal-Driven Execution

**Define success criteria. Loop until verified.**

Transform tasks into verifiable goals:

- "Add validation" → "Write tests for invalid inputs, then make them pass"
- "Fix the bug" → "Write a test that reproduces it, then make it pass"
- "Refactor X" → "Ensure tests pass before and after"

For multi-step tasks, state a brief plan:

```
1. [Step] → verify: [check]
2. [Step] → verify: [check]
3. [Step] → verify: [check]
```

Strong success criteria let you loop independently. Weak criteria ("make it work") require constant clarification.

For bug fixes, prefer this order:

1. Reproduce the bug with a failing test, log, or minimal scenario.
2. Fix the root cause.
3. Verify the failing case now passes.
4. Verify nearby existing behavior still works.

If no automated test is practical, state the manual verification steps and the specific behavior that must not regress.
Bug fixes must preserve intended behavior. Do not remove, bypass, disable, or silently ignore behavior just to make the bug disappear.

# Style Guide

- Not defined here. For now, follow the same conventions and patterns that you detect in the surrounding code.
- Keep formatting consistent.
- Format Dart code with `dart format .` and follow the lint rules in `analysis_options.yaml`.
- Format Rust code with `cargo fmt` and check it with `cargo clippy`.
- Theme and layout decisions are recorded in [docs/ui-conventions.md](docs/ui-conventions.md). Read it before changing type, shape, colour, list structure or navigation.

# Environment Guide

- The project uses Flutter SDK (>=3.50.1) and Dart SDK (>=3.14.0).
- The Rust toolchain is managed via `rustup`; build targets include mobile (Android/iOS) native libraries.
- Use the `flutter` CLI as the main entry point; do not run the Flutter project with the `dart` CLI alone.

# Version and Release Checklist

Version and toolchain changes span the whole repository. Before editing, inspect the latest release commit and search all tracked files for the old version (e.g. `git grep <old-version>`). Do not assume `pubspec.yaml` is the only version source.

For an application release:

- Update both parts of `pubspec.yaml`'s `version: x.y.z+build` value. The build number must increase.
- Sync `x.y.z` to the package version in `rust/Cargo.toml` and the `rust_lib_matter` entry in `rust/Cargo.lock`.
- Sync every `MARKETING_VERSION` build configuration in `ios/Runner.xcodeproj/project.pbxproj` and `macos/Runner.xcodeproj/project.pbxproj`.
- Do not hard-code generated/inherited versions: Android uses `flutter.versionName` / `flutter.versionCode`; the Apple app `Info.plist` files use `FLUTTER_BUILD_NAME` / `FLUTTER_BUILD_NUMBER`; Windows uses generated `FLUTTER_VERSION` macros.
- iOS and macOS use Swift Package Manager. Their `Podfile`, `Podfile.lock`, and `rust_lib_matter.podspec` files were intentionally removed; do not recreate them during a version bump. `Package.resolved` locks dependency versions and is not an application version source.
- After editing, `git grep <old-version>` should return nothing. Compare the final file set with the previous release commit and explain any difference before tagging.

For toolchain or bridge upgrades:

- When the minimum Flutter version changes, update every pinned Flutter SDK version in `.github/workflows/` in the same commit. Confirm the CI SDK satisfies the `pubspec.yaml` constraint and search the repository for the old SDK version.
- When `flutter_rust_bridge` changes, check the Dart dependency, Rust crate, CI-installed `flutter_rust_bridge_codegen` version, and generated bindings together. Keep compatible versions and regenerate bindings when required.

Before creating a release tag:

1. Run `flutter pub get`, `cd rust && cargo check --locked`, `git diff --check`, and `git diff --cached --check`.
2. Inspect both staged and unstaged changes. Commit all release and CI configuration changes before tagging.
3. Verify the tag version matches `pubspec.yaml` and the tag points to the intended release commit.
4. Prefer one atomic push for the branch and tag: `git push --atomic origin <branch> <tag>`.

Rerunning a tag-triggered workflow uses the workflow from the tagged commit, so a later fix on the branch will not repair that run. Never move or force-push a published tag without explicit user approval; when a release may already be consumed, prefer a new version and tag.

# Development Services

- Use `flutter run` to start the app with hot reload; do not use other approaches. Device-specific commands are in the [command reference](INITDEEP.md#常用命令).
- Do not start Flutter dev servers with `&` or detached processes. Start long-running development services through the tool's background-task mechanism, which auto-detaches after a timeout; do not manually detach them.

# Verification Scope

- Use `flutter analyze` for Dart static analysis, `flutter test` for unit/widget tests, and the existing formatting tools from Style Guide. Test selection and flags are in the [test index](test/INITDEEP.md#运行命令).
- For Rust, prefer code review, reasoning and lightweight syntax/type checks. When Cargo verification is necessary, check only the affected package or target, reuse the existing `rust/target` cache, limit concurrency and process priority, and never run concurrent Cargo builds/checks.
- Run Rust tests or benchmarks only when static inspection cannot settle a critical behavior; select the smallest relevant target or case. Do not default to workspace-wide, all-target or all-feature checks.
- Release validation must still satisfy the Version and Release Checklist above.

# Flutter Rust Bridge (FRB)

- `lib/src/rust/` and `rust/src/frb_generated.rs` are generated; do not edit them manually.
- After modifying Rust code under `rust/src/api/`, run `flutter_rust_bridge_codegen generate`. Check the generated signatures for drift and ensure Rust code compiles using the verification scope above.
- Keep the `ffi_*.rs` declaration expansion in `crate::api::matrix`; do not replace it with `pub use` alone. FRB 2.13 follows the definition namespace.
- Keep a single owner for account, sync and queue runtime state. Preserve client lifecycle leases, lock order and nonblocking Tokio behavior.

# Module Change Requirements

Read the related source before changing these modules; the [sitemap](INITDEEP.md#导航指南) provides their entry points.

## Message Rendering

When changing message layout or animation, verify text, image, video, sticker and event messages at multiple widths, along with stable row, menu and send-flight keys.

## Composer and Keyboard

- Preserve the shared `sendDraftText(ref, ...)` path for the input panel and full-screen Markdown editor. A live host wraps it with `ComposerSendController` optimistic/send-flight bookkeeping; after host disposal the editor uses its route's own ref and captured container.
- `messageDraftProvider` and `editingDraftProvider` must survive host disposal and receive the final editor text.
- Validate keyboard → emoji/sticker → keyboard → cancel reply/edit after relevant changes.

## Chat State and Reconciliation

When modifying message IDs, ordering, pagination or sending, preserve local/remote snapshot reconciliation and send-flight animation targeting by message ID. The current local-message constants and implementation entry points are in the [provider index](lib/providers/INITDEEP.md).
