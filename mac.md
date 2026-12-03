# macOS toolchain map

Where Flutter, the Android SDK, the NDK, and the Rust Android cross-compiler
actually live on this Mac. Verified against a working release build; paths are
absolute so they survive a `PATH` reset.

Host: Apple Silicon (arm64), macOS 26.6.2.

## Quick map

| Thing | Version | Path |
| --- | --- | --- |
| Flutter SDK | 3.50.0 (stable) | `/opt/homebrew/share/flutter` |
| Dart SDK | 3.14.0 | `.../flutter/bin/cache/dart-sdk` |
| Flutter launcher | — | `/opt/homebrew/bin/flutter` → `Caskroom/flutter/3.50.0/flutter/bin/flutter` |
| Pub cache | — | `/Users/smurf/.pub-cache` |
| Android SDK | 36.0.0 | `/Users/smurf/Library/Android/sdk` |
| Android NDK (primary) | 28.2.13676358 | `~/Library/Android/sdk/ndk/28.2.13676358` |
| Android NDK (fallback) | 21.4.7075529 | `~/Library/Android/sdk/ndk/21.4.7075529` |
| Rustup | 1.29.2 | `/opt/homebrew/bin/rustup` → `Cellar/rustup/1.29.2/bin/rustup` |
| Cargo / rustc | 1.99.1 | `/Users/smurf/.cargo/bin/` |
| Rustup home | — | `/Users/smurf/.rustup` |
| Gradle (wrapper dists) | 9.5.0-all | `/Users/smurf/.gradle/wrapper/dists/` |
| Java | OpenJDK 25.0.5 (Homebrew) | `/opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home` |
| Xcode | 27.0 (27A266a) | `/Applications/Xcode.app/Contents/Developer` |

## Flutter

Installed as a Homebrew **cask**, so the real SDK is the Caskroom directory and
`/opt/homebrew/share/flutter` is the stable symlink to it:

```
/opt/homebrew/bin/flutter        -> ../Caskroom/flutter/3.50.0/flutter/bin/flutter
/opt/homebrew/Caskroom/flutter/3.50.0/flutter -> /opt/homebrew/share/flutter
```

`app/android/local.properties` pins the SDK path Gradle uses:

```properties
flutter.sdk=/opt/homebrew/share/flutter
sdk.dir=/Users/smurf/Library/Android/sdk
```

Upgrading via `brew upgrade flutter` moves the version inside `Caskroom/`; the
`share/flutter` symlink and `local.properties` keep working. Only update
`local.properties` if you switch to a git checkout or FVM.

Codegen binary (for the FFI bridge) is a cargo install, not a Flutter plugin:

- `/Users/smurf/.cargo/bin/flutter_rust_bridge_codegen` (driven by `scripts/codegen.sh`)

## Android SDK

SDK root: `/Users/smurf/Library/Android/sdk`

| Component | Present |
| --- | --- |
| `platforms/` | `android-31`, `33`, `34`, `35`, `36`, `37.0` |
| `build-tools/` | `34.0.0`, `35.0.0`, `36.0.0` |
| `platform-tools/adb` | yes (also `/opt/homebrew/bin/adb`) |
| `cmdline-tools/latest` | yes (`sdkmanager`) |
| `emulator`, `system-images` | yes |
| `cmake` | yes |

The project compiles against `compileSdk = 36`, `targetSdk = 35`,
`minSdk = 24` — all covered by the installed platforms.

## Android NDK

Two NDKs are installed. Gradle and the build script both prefer the newer one.

```
~/Library/Android/sdk/ndk/28.2.13676358      # ndkVersion in app/android/app/build.gradle.kts
~/Library/Android/sdk/ndk/21.4.7075529       # fallback only
```

Important: both NDKs ship **only** `toolchains/llvm/prebuilt/darwin-x86_64`.
There is no `darwin-aarch64`. The clang wrappers are x86_64 Mach-O binaries, so
they execute through **Rosetta 2** (installed and running on this host). This is
normal for these NDK releases and not a problem — `armv7a-linux-androideabi24-clang
--version` reports:

```
Target: armv7a-unknown-linux-android24
```

The API-24 wrappers the project uses, under
`~/Library/Android/sdk/ndk/<ver>/toolchains/llvm/prebuilt/darwin-x86_64/bin`:

- `armv7a-linux-androideabi24-clang` → `armeabi-v7a`, Rust triple `armv7-linux-androideabi`
- `aarch64-linux-android24-clang` → `arm64-v8a`, Rust triple `aarch64-linux-android`
- `llvm-ar` sits next to them in the same `bin/`

## Rust for Android

`rust-toolchain.toml` pins the compiler and the 32-bit Android target:

```toml
[toolchain]
channel = "1.99.1"
targets = ["armv7-linux-androideabi"]
```

Rustup home: `/Users/smurf/.rustup`

```
installed toolchains:
  stable-aarch64-apple-darwin      (default)
  1.99.1-aarch64-apple-darwin      (active — overridden by rust-toolchain.toml)
installed targets:
  aarch64-apple-darwin
  armv7-linux-androideabi
```

64-bit Android is **not** installed. Enable it before any `arm64-v8a` build:

```bash
rustup target add aarch64-linux-android
```

There is **no `cargo-ndk`** installed and the project does not need it. The
linker is wired manually by `scripts/build_android.sh`, which exports per-target
env vars and calls cargo directly:

```bash
CC_armv7_linux_androideabi=<ndk>/.../darwin-x86_64/bin/armv7a-linux-androideabi24-clang \
AR_armv7_linux_androideabi=<ndk>/.../bin/llvm-ar \
CARGO_TARGET_ARMV7_LINUX_ANDROIDEABI_LINKER=<same clang> \
cargo build -p redfruit-ffi --release --target armv7-linux-androideabi
```

Output: `target/armv7-linux-androideabi/release/libredfruit_ffi.so`

`~/.cargo/config.toml` only sets network retry/timeout options — no Android
targets, no linker overrides, so nothing there fights the script.

## Java and Gradle

- `JAVA_HOME=/opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home`
- `openjdk@17` and `openjdk@21` are also installed under `/opt/homebrew/opt/` if AGP ever needs a pinned JDK
- The project ignores the Homebrew `gradle` (8.14.6) and uses its own wrapper:
  `app/android/gradle/wrapper/gradle-wrapper.properties` → `gradle-9.5.0-all`, already unpacked in `~/.gradle/wrapper/dists/`
- AGP `9.3.1`, Kotlin `2.4.20` (from `app/android/settings.gradle.kts`)

## How a build wires up

`bash scripts/build_android.sh --flavor exo --abi armeabi-v7a` does, in order:

1. Find the NDK — `$ANDROID_NDK_HOME` first, else `~/Library/Android/sdk/ndk/28.2.13676358`, then `.../21.4.7075529`, then `~/Android/Sdk/...`
2. Pick the first `toolchains/llvm/prebuilt/*` dir and require `armv7a-linux-androideabi24-clang`
3. `rm -rf app/android/app/src/main/jniLibs`
4. Cross-compile `redfruit-ffi` per ABI and copy the `.so` to `app/android/app/src/main/jniLibs/<abi>/libredfruit_ffi.so`
5. `file` the copied `.so` and abort unless it really is `ELF 32-bit LSB shared object, ARM, EABI5`
6. `flutter build apk --release --target-platform=android-arm,android-arm64`

`jniLibs/` is gitignored and is regenerated on every build — never hand-edit it
or add prebuilt `.so` files there.

## Environment variables

Deliberately empty; every path above is discovered by the tools themselves.

```
ANDROID_HOME=      ANDROID_SDK_ROOT=      ANDROID_NDK_HOME=
JAVA_HOME=/opt/homebrew/opt/openjdk@25/libexec/openjdk.jdk/Contents/Home
```

`ANDROID_NDK_HOME` is only needed if you install the NDK somewhere unusual.

## Verify the setup

```bash
flutter --version                 # 3.50.0 / Dart 3.14.0
flutter doctor -v                 # Android toolchain, SDK 36.0.0
rustup show                       # 1.99.1 active, armv7-linux-androideabi present
cargo --version && rustc -vV
~/Library/Android/sdk/ndk/28.2.13676358/toolchains/llvm/prebuilt/darwin-x86_64/bin/armv7a-linux-androideabi24-clang --version
bash scripts/build_android.sh --flavor exo --abi armeabi-v7a
adb devices
```

## Gotchas

- **`flutter doctor` warns "Android license status unknown."** Builds still work; the warning is only for the license check. Silence it with `flutter doctor --android-licenses` (needs `cmdline-tools/latest`, which is installed).
- **Rosetta is required.** The NDK prebuilt is `darwin-x86_64` only; without Rosetta 2 the cross-compiler cannot run.
- **`arm64-v8a` needs `rustup target add aarch64-linux-android`** — the 64-bit target is not part of the pinned toolchain file.
- **Two rustups on `PATH`.** `/opt/homebrew/bin/rustup` (Homebrew, 1.29.2) wins over `/Users/smurf/.cargo/bin/rustup`. Both operate on the same `RUSTUP_HOME=/Users/smurf/.rustup`, so it is harmless.
- **Two gradles.** Use `./gradlew` inside `app/android`; the Homebrew `gradle` 8.14.6 is a different version from the wrapper's 9.5.0.
- **Connected test hardware.** `flutter doctor` lists `XGIMI TV` at `192.168.68.54:5555` (Android 9 / API 28) — the projector target for 32-bit builds.
