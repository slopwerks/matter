# matter

## Code sitemap

Start at [the code sitemap](INITDEEP.md) for module responsibilities, source entry points, common task routes, platform integrations and test navigation.

## Push notifications

Push settings distinguish browser Web Push/VAPID from Android FCM. Matter provides no default gateway or Firebase project. Android users can import their own `google-services.json` in settings without rebuilding the APK; builders may also prefill public client configuration. See [push setup and testing](docs/fcm-push.md), including the current Rust WASM limitation for the complete Web client.

## UI conventions

Matter draws the same widgets in a new-skeuomorphic skin and a Material one. Type scale, surface levels, list structure, row semantics and navigation rules are recorded in [UI conventions](docs/ui-conventions.md).

## Building

First generate the bindings between Rust and Flutter. This will need to be rerun on any change in Rust code or environment.

```bash
flutter_rust_bridge_codegen generate
```

A `flutter build` for a platform supported by your Flutter toolchain should generally work afterwards. The bridge component as a build product should be automatically configured for Android, iOS, Linux, macOS, and Windows. Web is untested.

### Linux media playback

Video and audio playback use media_kit. Linux builds need the libmpv and libepoxy development packages in addition to Flutter's GTK dependencies. On Debian/Ubuntu:

```bash
sudo apt install libmpv-dev libepoxy-dev
```

On Fedora:

```bash
sudo dnf install mpv-devel libepoxy-devel
```

The installed application also needs the corresponding shared libraries at runtime; Linux distribution packages must declare them as dependencies or bundle them.

Audio attachment waveforms are extracted on demand from verified local files. Android and iOS use their system audio decoders. Desktop extraction uses `ffmpeg` and `ffprobe` from `PATH`; without them, audio remains playable with a neutral seek line rather than a fabricated waveform. Extraction runs in bounded buffers and is cancelled before its temporary file is removed.

On native platforms, ordinary HTTP audio is downloaded to an account-scoped spool and served to the player over a random loopback URL, so playable data can arrive before the download finishes even when the origin does not support Range requests. Completed audio files are reused across track changes and app restarts in a 256 MiB LRU cache; active playback and waveform extraction pin their files. Switching accounts or signing out invalidates the old account's files and removes them once its readers exit. Encrypted audio is only published after complete download, decryption and integrity verification. Waveform extraction waits for a complete local file and never delays switching to the next track. Web retains its existing Blob preparation path.

### Linux specific notes

`tool/prep_appimage.sh` (requires `python3` and `patchelf`) can construct a mostly standard-compliant AppDir from a finished `flutter build linux --release` run, which you can then run `appimagetool` against.

However, dependency handling is still fragile. All `.so` files generated within the bundle and their non-system dependencies are bundled, excluding GTK dependencies and core system/driver libraries from [the AppImage excludelist](https://github.com/AppImageCommunity/pkg2appimage/blob/master/excludelist) (`libc.so.6`, `ld-linux`, `libstdc++.so.6`, graphics/audio system libraries, etc.), which must be provided by the host system. Therefore, it is recommended to run the Flutter build against an older version of glibc to maximize compatibility.

### macOS/iOS specific notes

If you are building on a macOS 27 host:
- <del>Flutter 3.47.0 or higher is required due to [this Flutter issue](https://github.com/flutter/flutter/issues/188461).</del> No longer an extra requirement since the project's own Flutter dependency is now higher.
- Rust 1.98.0 or higher might be required due to [this Rust issue](https://github.com/rust-lang/rust/issues/157750). The primary indicator is if you run into Rust errors on `*_derive` libraries, and a second build reports errors involving `LINKEDIT` misalignments.

#### macOS

Provisioning is not required in the current setup since [the data protection keychain](https://developer.apple.com/documentation/security/ksecusedataprotectionkeychain) is not used.

While the app's main executable is universal by default for release builds (unless you have `--enable-macos-arm64-only` in your Flutter config), the Rust component is only built for the current arch. For a proper universal build, you will need to cross-compile and `lipo` the builds manually.

#### iOS

When building for iOS, you most likely need to set up your own provisioning for any form of deployment beyond a simulator. A free Developer ID would suffice for deploying to your physical device, but requires rebuilding once a week.

### Windows specific notes

`flutter_rust_bridge_codegen` uses `cargo-expand` underlyingly, which currently has issues when a stable version of Cargo folds the invocation into argfiles. This affects Windows in particular due to a much smaller `ARG_MAX` compared with *nix.

[A PR has been made](https://github.com/dtolnay/cargo-expand/pull/266), but for a temporary workaround, either use a Nightly Rust toolchain, or set the `RUSTC_BOOTSTRAP` environment variable. In PowerShell:

```powershell
$env:RUSTC_BOOTSTRAP=1
flutter_rust_bridge_codegen.exe generate
```
