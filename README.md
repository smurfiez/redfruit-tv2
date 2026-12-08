# Redfruit TV2

An Apple-TV-style Flutter client for Android TV / projector boxes running
**Android 7.0 (API 24) on 32-bit ARM (`armeabi-v7a`)**, backed by a Rust engine
that speaks the upstream short-drama protocol. The same app also carries a
phone shell (iOS / narrow Android screens) with a LAN phone remote for the TV.

> **Unofficial client.** This is an educational, personal-study project. It is
> not affiliated with, endorsed by, or sponsored by Hongguo or any related
> entity. Read [`NOTICE.md`](NOTICE.md) for the full disclaimer and the
> GPL-3.0-only attribution to the upstream `N3urda/hongguoTV` Kotlin project
> (commit `101dc55`).

---

## Architecture

```
┌─────────────────────────────────────────────────────────────────────────┐
│  app/  (Flutter, Riverpod + go_router + Drift)                          │
│                                                                         │
│  lib/features/home · discover · search · ranking · detail · player      │
│  lib/features/account · library · settings · mobile                     │
│            │                                                            │
│  lib/core/bridge.dart        typed seam over the Rust engine            │
│  lib/core/player/            PlayerController: exo | mpv | AVPlayer     │
│  lib/data/                   Drift (favorites, history, search, kv)     │
│  lib/design/                 Apple tokens, Liquid Glass, focus cards    │
│            │  flutter_rust_bridge 2.13 (typed, no JSON at the seam)     │
└────────────┼────────────────────────────────────────────────────────────┘
             │
┌────────────▼────────────────────────────────────────────────────────────┐
│  crates/ffi     40 typed FRB functions + loopback HTTP surfaces         │
│                 (/stream/{token} 3 MiB bounded proxy, /img allowlist,   │
│                  /phone LAN remote (form, results, play, cover)         │
├─────────────────────────────────────────────────────────────────────────┤
│  crates/engine  device identity, V5/V3 signing, resolver ladder,        │
│                 catalog, timeline/danmaku, account transport, storage   │
├─────────────────────────────────────────────────────────────────────────┤
│  crates/cli     offline diagnostics: resolve / catalog / account        │
└─────────────────────────────────────────────────────────────────────────┘
```

Key map:

| Path | Purpose |
| --- | --- |
| `crates/engine` | Protocol + crypto (`aes_v3`, `sm3`, `field13`, signatures), resolver, catalog, social, storage |
| `crates/ffi` | `flutter_rust_bridge` surface, loopback HTTP servers, FFI DTOs |
| `crates/cli` | `redfruit-cli` (binary `hongguo-cli`) for manual smoke checks without a TV |
| `app/lib` | Flutter UI (TV + phone shells), Drift local store, player abstraction |
| `app/android` | `MainActivity` + `ExoPlayerPlugin` (Media3 1.8, TextureRegistry surface + platform channels) |
| `app/ios` | Xcode phone project + Swift `AVPlayerPlugin` / `IosUtilsPlugin` |
| `scripts/codegen.sh` | Regenerate Dart bindings from the Rust API |
| `scripts/build_android.sh` | Cross-compile + build + verify a release APK |
| `scripts/build_ios.sh` | Cross-compile + verify the iOS Rust XCFramework (the Xcode phase calls it with `--ensure`) |

---

## Requirements

- Rust stable (see `rust-toolchain.toml`) with `armv7-linux-androideabi`
  installed: `rustup target add armv7-linux-androideabi`
- Flutter 3.x (Dart SDK ^3.14)
- Android SDK with build-tools, plus NDK `28.2.13676358` (fallback
  `21.4.7075529`)
- Linux/macOS host (NDK prebuilt toolchain is auto-detected)
- Optional, for the iOS phone shell: Xcode with an iOS 16+ SDK; the Xcode build
  phase calls `scripts/build_ios.sh` for the Rust XCFramework

---

## Local development

```bash
# Rust: unit + offline integration tests (all signing vectors, NIST CENC,
# resolver/proxy/catalog/account wiremock suites)
cargo test --workspace

# Rust lints
cargo clippy --workspace --all-targets -- -D warnings

# Flutter: localization, static analysis, offline widget tests
cd app
flutter gen-l10n
flutter analyze
flutter test
```

### Regenerate the FFI bindings

After changing anything in `crates/ffi/src/api.rs`:

```bash
bash scripts/codegen.sh
```

This rewrites `app/lib/bridge/{api,dto,frb_generated*}.dart` and then runs
`flutter analyze`, so a broken boundary fails here instead of at runtime.

---

## Android 7 (API 24) 32-bit builds

```bash
# Primary deliverable: lean Media3 ExoPlayer APK (no libmpv, smallest install)
bash scripts/build_android.sh --flavor exo --abi armeabi-v7a

# Optional fallback: libmpv/FFmpeg software decoding for weak SoCs
bash scripts/build_android.sh --flavor mpv --abi armeabi-v7a

# 64-bit build (needs: rustup target add aarch64-linux-android)
bash scripts/build_android.sh --flavor exo --abi arm64-v8a

# Both ABIs
bash scripts/build_android.sh --flavor exo --abi all
```

`build_android.sh` is not a thin wrapper; it enforces every gate:

1. the Rust core is compiled with the NDK's `*-linux-androideabi24-clang`
   wrapper (never a newer API level, never the host toolchain);
2. `libredfruit_ffi.so` is verified as `ELF 32-bit LSB ... ARM, EABI5`;
3. the shared object is verified to link **no** `libssl.so`/`libcrypto.so`
   (the engine ships `rustls`);
4. the Flutter APK is built with `--split-per-abi` and
   `--dart-define=PLAYER_BACKEND=<flavor>`;
5. the packaged APK must contain `libflutter.so`, `libredfruit_ffi.so` and
   `libsqlite3.so` for the ABI;
6. the `exo` flavor must contain **no** `libmpv.so`; the `mpv` flavor must
   contain it;
7. `aapt2 dump badging` must report `sdkVersion:'24'`.

Outputs:

```
app/build/app/outputs/flutter-apk/app-armeabi-v7a-exo-release.apk
app/build/app/outputs/flutter-apk/app-armeabi-v7a-mpv-release.apk
```

`app/android/app/src/main/jniLibs/` is generated by the script and gitignored.

---

## Release signing

Never commit a keystore. Create `app/android/keystore.properties` (gitignored):

```properties
storeFile=/absolute/path/to/redfruit-release.jks
storePassword=********
keyAlias=redfruit
keyPassword=********
```

`app/android/app/build.gradle.kts` reads that file when present and falls back
to the debug signing config otherwise. Keep `*.jks` / `*.keystore` out of git.

---

## CLI smoke test (no TV required)

```bash
cargo run -p redfruit-cli -- resolve <EPISODE_ID> --json
cargo run -p redfruit-cli -- home --page 1 --json
cargo run -p redfruit-cli -- help        # full command list
```

Commands are top-level (`home`, `search`, `detail`, `ranking`, `account qr`,
...), not nested under `catalog`. Handy for confirming that upstream signing
still works after an app-side change.

---

## Phone companion (LAN remote + phone shell)

- **Form factor**: `app/lib/features/mobile` is the phone shell (five
  state-preserving tabs + a floating glass tab bar). It is selected on iOS and
  narrow portrait Android screens; force either shell with
  `--dart-define=FORCE_FORM_FACTOR=tv|mobile`.
- **LAN remote**: on the TV, open Search and scan the QR with a phone on the
  same Wi-Fi. The page served by the engine
  (`crates/engine/src/local_srv/phone_input.rs`) lets the phone search, scroll
  results, pick a series and start playback on the TV without driving the TV
  search UI. Posters come through the same loopback `/cover` proxy.
- **Players**: Android uses Media3 ExoPlayer (`exo` flavor) or libmpv (`mpv`
  flavor); iOS always uses the native AVPlayer backend (Picture-in-Picture,
  Lock Screen / Control Center, Now Playing).

---

## Known upstream volatility

The upstream service rotates endpoints, query parameters and signing
constants without notice. When it does, the symptom is a resolver error such as
`10001`, `10002` or `110001`, or an HTTP 429. The resolver intentionally stops
immediately on those codes instead of hammering the API. Fixes belong in
`crates/engine/src/playback/resolver.rs` (ladder + signing) and
`crates/engine/src/identity.rs` (device identity), with a new offline fixture in
`crates/engine/tests/`. The app layer never needs to change.

---

## Manual physical-device acceptance checklist

Everything below is executed **by hand** on real hardware; the automated gates
above only cover the offline surface.

1. **Sideload & launcher presence (Android 7 API 24 32-bit, and XGIMI Android 9
   `armeabi-v7a`)**
   - `adb install -r app/build/app/outputs/flutter-apk/app-armeabi-v7a-exo-release.apk`
   - `Redfruit TV` (`com.redfruit.tv2`) appears in the Android TV launcher with
     its 320×180 banner next to the existing apps.
2. **Cold start, graphics & TLS on Android 7**
   - Launches with no Impeller/Vulkan black screen.
   - Cover posters load through the Rust `/img` proxy despite the old system CA
     store.
   - D-pad navigation across the floating glass pill bar (`Home`, `Discover`,
     `Rankings`, `Search`, `Library`) is smooth, with focus restored on
     `DOWN`/`BACK`.
3. **Home live-preview carousel**
   - The first video frame renders automatically; the synopsis hides while
     playing and returns on `OK` pause.
   - `RIGHT` switches dramas; watch position survives an app restart.
4. **Search + LAN phone remote**
   - Open Search → scan the QR with a phone on the same Wi-Fi → submit a Chinese
     query from the phone browser → the results render on the phone → pick a
     series → it plays on the TV without the TV opening its own search screen.
5. **Full-length episode playback & rotation**
   - Detail → Episode 50+ (proves V5 mobile signing beyond the short web
     preview episodes) → video and audio play.
   - `LEFT`/`RIGHT` seek ±10 s; `UP`/`DOWN` switch episodes (holding switches
     once only); quality switch; rotation `0° → 90° → 270° → 0°` preserves
     position; persistent progress hairline; danmaku overlay; auto-next.
6. **QR account & separate local/cloud library**
   - Sign in by scanning with the Hongguo mobile app → cloud favorites, cloud
     history resume and online/upcoming reservations load.
   - Sign out → local favorites and local watch history remain untouched.
7. **Apple themes, glass fidelity & bilingual UI**
   - All five themes (`Midnight`, `Daylight`, `Warm Paper`, `Forest`,
     `Deep Sea`), all three glass tiers (`Liquid Glass`, `Frosted Lite`,
     `High Contrast`) and `中文` ↔ `English` switch live.
8. **Fallback `mpv` flavor (optional)**
   - Sideload `app-armeabi-v7a-mpv-release.apk` (`com.redfruit.tv2.mpv`) on a
     low-end Android 7 box without hardware HEVC decoding and confirm FFmpeg
     software fallback plays smoothly.
9. **Phone shell (optional)**
   - Run on an iPhone / narrow Android phone (automatic, or
     `--dart-define=FORCE_FORM_FACTOR=mobile`) → five tabs with the floating
     glass tab bar; on iOS playback goes through AVPlayer with Picture-in-
     Picture and Lock Screen / Control Center controls.

---

## License

GPL-3.0-only. See [`NOTICE.md`](NOTICE.md) for attribution and the unofficial
client disclaimer.
