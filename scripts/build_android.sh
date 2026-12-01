#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Build + verify a Redfruit TV2 APK for Android 7.0 (API 24) 32-bit devices.
#
# Usage:
#   bash scripts/build_android.sh [--flavor exo|mpv] [--abi armeabi-v7a|arm64-v8a|all] [--ndk /path/to/ndk]
#
# What it guarantees:
#   * the Rust core is cross-compiled against the NDK's API-24 clang wrapper
#     (never the host toolchain, never an API level above 24);
#   * libredfruit_ffi.so is ELF32 ARM (armeabi-v7a) or ELF64 ARM64;
#   * the engine links rustls, so no libssl.so / libcrypto.so sneaks in;
#   * the lean `exo` APK ships no libmpv.so, the `mpv` APK always does;
#   * the packaged manifest really declares minSdk 24.
set -euo pipefail

FLAVOR="exo"
ABI="armeabi-v7a"
NDK="${ANDROID_NDK_HOME:-}"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --flavor) FLAVOR="$2"; shift 2 ;;
    --abi)    ABI="$2"; shift 2 ;;
    --ndk)    NDK="$2"; shift 2 ;;
    *) echo "Unknown arg: $1" >&2; exit 1 ;;
  esac
done

if [[ "$FLAVOR" != "exo" && "$FLAVOR" != "mpv" ]]; then
  echo "ERROR: --flavor must be 'exo' or 'mpv'" >&2
  exit 1
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

# 1. Locate the NDK (prefer 28.2.13676358, fall back to 21.4.7075529).
if [[ -z "$NDK" ]]; then
  for cand in \
    "$HOME/Library/Android/sdk/ndk/28.2.13676358" \
    "$HOME/Library/Android/sdk/ndk/21.4.7075529" \
    "$HOME/Android/Sdk/ndk/28.2.13676358" \
    "$HOME/Android/Sdk/ndk/21.4.7075529"; do
    if [[ -d "$cand" ]]; then NDK="$cand"; break; fi
  done
fi
[[ -d "$NDK" ]] || { echo "ERROR: Android NDK not found. Set ANDROID_NDK_HOME." >&2; exit 1; }

PREBUILT_DIR="$(find "$NDK/toolchains/llvm/prebuilt" -maxdepth 1 -mindepth 1 -type d | head -n 1)"
BIN="$PREBUILT_DIR/bin"
[[ -x "$BIN/armv7a-linux-androideabi24-clang" ]] || {
  echo "ERROR: Missing armv7a-linux-androideabi24-clang in $BIN" >&2
  exit 1
}

JNILIBS="$ROOT/app/android/app/src/main/jniLibs"
rm -rf "$JNILIBS"

build_rust_abi() {
  local abi="$1"
  local triple=""
  local clang=""
  local expected_elf=""

  case "$abi" in
    armeabi-v7a)
      triple="armv7-linux-androideabi"
      clang="$BIN/armv7a-linux-androideabi24-clang"
      expected_elf="ELF 32-bit LSB shared object, ARM, EABI5"
      ;;
    arm64-v8a)
      triple="aarch64-linux-android"
      clang="$BIN/aarch64-linux-android24-clang"
      expected_elf="ELF 64-bit LSB shared object, ARM aarch64"
      ;;
    *) echo "Unsupported ABI: $abi" >&2; exit 1 ;;
  esac

  if ! rustup target list --installed | grep -qx "$triple"; then
    echo "ERROR: Rust target '$triple' is not installed." >&2
    echo "       Run: rustup target add $triple" >&2
    exit 1
  fi

  echo "==> Building redfruit-ffi for $abi ($triple, Android API 24)..."
  env \
    "CC_${triple//-/_}=$clang" \
    "AR_${triple//-/_}=$BIN/llvm-ar" \
    "CARGO_TARGET_$(echo "$triple" | tr '[:lower:]-' '[:upper:]_')_LINKER=$clang" \
    cargo build -p redfruit-ffi --release --target "$triple"

  local so_src="$ROOT/target/$triple/release/libredfruit_ffi.so"
  local so_dst="$JNILIBS/$abi/libredfruit_ffi.so"
  [[ -f "$so_src" ]] || { echo "ERROR: Missing build output: $so_src" >&2; exit 1; }
  mkdir -p "$JNILIBS/$abi"
  cp "$so_src" "$so_dst"

  # Verify the ELF architecture really matches the requested ABI.
  local file_out
  file_out="$(file "$so_dst")"
  echo "    ELF check: $file_out"
  if [[ "$file_out" != *"$expected_elf"* ]]; then
    echo "ERROR: Expected '$expected_elf', got: $file_out" >&2
    exit 1
  fi

  # Verify ZERO OpenSSL / native-tls dependency (the engine ships rustls).
  if "$BIN/llvm-readelf" -d "$so_dst" | grep -E "libssl\.so|libcrypto\.so"; then
    echo "ERROR: libredfruit_ffi.so unexpectedly links OpenSSL (must use rustls!)" >&2
    exit 1
  fi
}

FLUTTER_PLATFORMS=""
case "$ABI" in
  armeabi-v7a)
    build_rust_abi "armeabi-v7a"
    FLUTTER_PLATFORMS="android-arm"
    ;;
  arm64-v8a)
    build_rust_abi "arm64-v8a"
    FLUTTER_PLATFORMS="android-arm64"
    ;;
  all)
    build_rust_abi "armeabi-v7a"
    build_rust_abi "arm64-v8a"
    FLUTTER_PLATFORMS="android-arm,android-arm64"
    ;;
  *) echo "ERROR: --abi must be armeabi-v7a, arm64-v8a, or all" >&2; exit 1 ;;
esac

echo "==> Building Flutter APK (flavor=$FLAVOR, platforms=$FLUTTER_PLATFORMS)..."
cd "$ROOT/app"
flutter build apk --release \
  --flavor "$FLAVOR" \
  --dart-define="PLAYER_BACKEND=$FLAVOR" \
  --target-platform="$FLUTTER_PLATFORMS" \
  --split-per-abi

verify_apk() {
  local abi="$1"
  local out_dir="$ROOT/app/build/app/outputs/flutter-apk"
  # Flutter has shipped both `app-<flavor>-<abi>` and `app-<abi>-<flavor>`.
  local apk=""
  local candidate
  for candidate in \
    "$out_dir/app-${FLAVOR}-${abi}-release.apk" \
    "$out_dir/app-${abi}-${FLAVOR}-release.apk"; do
    if [[ -f "$candidate" ]]; then apk="$candidate"; break; fi
  done
  [[ -n "$apk" ]] || {
    echo "ERROR: Expected APK missing under $out_dir (flavor=$FLAVOR abi=$abi)" >&2
    ls "$out_dir" >&2 || true
    exit 1
  }

  echo "==> Verifying APK: $apk"
  local listing
  listing="$(unzip -l "$apk")"

  for req in \
    "lib/${abi}/libflutter.so" \
    "lib/${abi}/libredfruit_ffi.so" \
    "lib/${abi}/libsqlite3.so"; do
    if ! grep -q "$req" <<< "$listing"; then
      echo "ERROR: Missing required native lib in APK: $req" >&2
      exit 1
    fi
  done

  if [[ "$FLAVOR" == "exo" ]]; then
    if grep -q "libmpv.so" <<< "$listing"; then
      echo "ERROR: Lean 'exo' flavor APK must NOT package libmpv.so!" >&2
      exit 1
    fi
  else
    if ! grep -q "lib/${abi}/libmpv.so" <<< "$listing"; then
      echo "ERROR: Fallback 'mpv' flavor APK is missing lib/${abi}/libmpv.so!" >&2
      exit 1
    fi
  fi

  # Verify minSdk == 24 using aapt2 when the SDK provides it.
  local aapt2
  aapt2="$(find "$HOME/Library/Android/sdk/build-tools" "$HOME/Android/Sdk/build-tools" \
    -name aapt2 2>/dev/null | sort -V | tail -n 1 || true)"
  if [[ -n "$aapt2" && -x "$aapt2" ]]; then
    local badging
    badging="$("$aapt2" dump badging "$apk")"
    echo "$badging" | grep -E "package:|minSdkVersion:|sdkVersion:|targetSdkVersion:|native-code:" || true
    # build-tools <= 33 prints `sdkVersion:'24'`, newer tools print
    # `minSdkVersion:'24'`; both must prove the Android 7 floor.
    if ! grep -qE "(min)?[Ss]dkVersion:'24'" <<< "$badging"; then
      echo "ERROR: APK minSdk is NOT 24!" >&2
      exit 1
    fi
  else
    echo "    WARN: aapt2 not found; skipped the manifest minSdk check."
  fi

  echo "PASS: $apk ($(du -h "$apk" | awk '{print $1}'))"
}

if [[ "$ABI" == "all" ]]; then
  verify_apk "armeabi-v7a"
  verify_apk "arm64-v8a"
else
  verify_apk "$ABI"
fi
