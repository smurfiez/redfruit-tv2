#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-only
#
# Build + verify the Redfruit FFI Rust core for iOS as an XCFramework.
#
# Usage:
#   bash scripts/build_ios.sh [--target sim|device|all] [--profile debug|release] [--verify-only] [--ensure]
#
# --ensure rebuilds only when a Rust source, the workspace manifest, the
# lockfile, the toolchain pin or this script is newer than the last successful
# build (M10: the Xcode phase must never silently ship a stale engine).
#
# What it guarantees:
#   * both iOS Rust targets are cross-compiled with the Xcode SDK sysroot
#     (aarch64-apple-ios-sim for the simulator, aarch64-apple-ios for devices)
#     against an iOS 16.0 deployment floor;
#   * libredfruit_ffi.a is really arm64 (`lipo -info`), never a host build;
#   * the FRB C-ABI symbol `frb_get_rust_content_hash` is exported, so the
#     Swift side can link against the crate;
#   * the static library links rustls only — no libssl/libcrypto references;
#   * app/ios/Frameworks/RedfruitFfi.xcframework contains exactly the slices
#     that were requested (one slice is a valid XCFramework).
set -euo pipefail

TARGET_KIND="all"
PROFILE="release"
VERIFY_ONLY=0
ENSURE=0

usage() {
  sed -n '3,12p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --target)
      [[ $# -ge 2 ]] || { echo "ERROR: --target needs a value" >&2; exit 1; }
      TARGET_KIND="$2"
      shift 2
      ;;
    --profile)
      [[ $# -ge 2 ]] || { echo "ERROR: --profile needs a value" >&2; exit 1; }
      PROFILE="$2"
      shift 2
      ;;
    --verify-only)
      VERIFY_ONLY=1
      shift
      ;;
    --ensure)
      ENSURE=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

case "$TARGET_KIND" in
  sim|device|all) ;;
  *) echo "ERROR: --target must be 'sim', 'device' or 'all' (got '$TARGET_KIND')" >&2; exit 1 ;;
esac

case "$PROFILE" in
  debug) PROFILE_DIR="debug" ;;
  release) PROFILE_DIR="release" ;;
  *) echo "ERROR: --profile must be 'debug' or 'release' (got '$PROFILE')" >&2; exit 1 ;;
esac

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FRAMEWORKS_DIR="$ROOT/app/ios/Frameworks"
HEADERS_DIR="$FRAMEWORKS_DIR/Headers"
XCFRAMEWORK="$FRAMEWORKS_DIR/RedfruitFfi.xcframework"
STAMP="$FRAMEWORKS_DIR/.redfruit-ffi.stamp"

# A successful build stamps the framework. `--ensure` (used by the Xcode build
# phase) rebuilds only when something that feeds the engine changed, so an edit
# under crates/** can never silently ship a stale XCFramework.
is_fresh() {
  [[ -d "$XCFRAMEWORK" && -f "$STAMP" ]] || return 1
  local newer
  newer="$(find "$ROOT/crates" \
    "$ROOT/Cargo.toml" \
    "$ROOT/Cargo.lock" \
    "$ROOT/rust-toolchain.toml" \
    "${BASH_SOURCE[0]}" \
    -newer "$STAMP" -print -quit 2>/dev/null || true)"
  [[ -z "$newer" ]]
}

if [[ "$ENSURE" -eq 1 && "$VERIFY_ONLY" -eq 0 ]]; then
  if is_fresh; then
    echo "up to date: RedfruitFfi.xcframework is newer than every Rust input"
    exit 0
  fi
  echo "==> Rust engine changed since the last iOS build; rebuilding"
fi

for tool in cargo rustup lipo nm xcodebuild xcrun; do
  command -v "$tool" >/dev/null 2>&1 || {
    echo "ERROR: required tool '$tool' is not on PATH" >&2
    exit 1
  }
done

case "$TARGET_KIND" in
  device)
    TRIPLES=("aarch64-apple-ios")
    SDKS=("iphoneos")
    ;;
  sim)
    TRIPLES=("aarch64-apple-ios-sim")
    SDKS=("iphonesimulator")
    ;;
  all)
    TRIPLES=("aarch64-apple-ios" "aarch64-apple-ios-sim")
    SDKS=("iphoneos" "iphonesimulator")
    ;;
esac

# 1. Both cross targets must be installed (artifacts-only mode does not need
#    rustup at all, only an existing build).
if [[ "$VERIFY_ONLY" -eq 0 ]]; then
  INSTALLED="$(rustup target list --installed)"
  missing=0
  for triple in "${TRIPLES[@]}"; do
    if ! grep -qx "$triple" <<<"$INSTALLED"; then
      echo "ERROR: Rust target '$triple' is not installed." >&2
      echo "       Fix: rustup target add ${TRIPLES[*]}" >&2
      missing=1
    fi
  done
  [[ "$missing" -eq 0 ]] || exit 1
fi

# 2. Per-slice artifact gates.
verify_lib() {
  local lib="$1"
  [[ -f "$lib" ]] || {
    echo "ERROR: missing static library: $lib" >&2
    exit 1
  }

  # Architecture gate: it must be a device/simulator arm64 archive, not host x86_64.
  local info
  info="$(lipo -info "$lib")"
  grep -qE "architecture: arm64($|[^0-9a-z_])" <<<"$info" || {
    echo "ERROR: $lib is not arm64: $info" >&2
    exit 1
  }

  # Symbol gate: flutter_rust_bridge's C ABI must be visible to the linker.
  # NOTE: Apple's `nm` (Xcode 27) cannot decode the DWARF that rustc 1.99's
  # LLVM 23 emits for the precompiled `std` objects, so it reports those
  # archive members on stderr while still printing every symbol it can read.
  # Keep stdout and judge only the export list.
  local symbols
  symbols="$(nm -gU "$lib" 2>/dev/null || true)"
  grep -q "frb_get_rust_content_hash" <<<"$symbols" || {
    echo "ERROR: frb_get_rust_content_hash is not exported from $lib" >&2
    exit 1
  }

  # No-OpenSSL gate: the engine links rustls, so TLS symbols must be absent.
  local undefined
  undefined="$(nm -u "$lib" 2>/dev/null || true)"
  if grep -qE "(_SSL_new|_EVP_CIPHER|_OPENSSL_init)" <<<"$undefined"; then
    echo "ERROR: $lib references OpenSSL symbols; it must link rustls only" >&2
    exit 1
  fi

  echo "    gate OK: $(basename "$lib") ($(du -h "$lib" | awk '{print $1}'))"
}

build_slice() {
  local triple="$1"
  local sdk="$2"
  local lib="$ROOT/target/$triple/$PROFILE_DIR/libredfruit_ffi.a"

  if [[ "$VERIFY_ONLY" -eq 0 ]]; then
    local sdk_path
    sdk_path="$(xcrun --sdk "$sdk" --show-sdk-path)"
    [[ -d "$sdk_path" ]] || {
      echo "ERROR: xcrun could not find the $sdk SDK (Xcode missing?)" >&2
      exit 1
    }
    echo "==> cargo build -p redfruit-ffi --profile $PROFILE --target $triple"
    local -a cargo_args=(build -p redfruit-ffi --target "$triple")
    local -a cargo_env=(SDKROOT="$sdk_path" IPHONEOS_DEPLOYMENT_TARGET=16.0)
    if [[ "$PROFILE" == "release" ]]; then
      cargo_args+=(--release)
      # The workspace release profile is tuned for the shipped Android .so.
      # * strip = "symbols" removes the C ABI from a static archive, so keep
      #   the export table (debuginfo only) for the Swift linker.
      # * lto = "thin" leaves LLVM 23 bitcode members in the archive, which
      #   Xcode 27's nm/linker readers cannot decode; a staticlib is linked by
      #   Xcode anyway, so build machine code here.
      cargo_env+=(
        CARGO_PROFILE_RELEASE_STRIP=debuginfo
        CARGO_PROFILE_RELEASE_LTO=off
      )
    fi
    env "${cargo_env[@]}" cargo "${cargo_args[@]}"
  else
    [[ -f "$lib" ]] || {
      echo "ERROR: --verify-only found no artifact at $lib" >&2
      echo "       Run: bash scripts/build_ios.sh --target $TARGET_KIND --profile $PROFILE" >&2
      exit 1
    }
  fi

  verify_lib "$lib"
}

SLICES=()
for index in "${!TRIPLES[@]}"; do
  triple="${TRIPLES[$index]}"
  echo "==> iOS slice: $triple (${SDKS[$index]})"
  build_slice "$triple" "${SDKS[$index]}"
  SLICES+=("$triple")
done

# 3. Minimal headers Swift/Flutter can import as `RedfruitFfi`.
mkdir -p "$HEADERS_DIR"
cat >"$HEADERS_DIR/redfruit_ffi.h" <<'HEADER'
#ifndef REDFRUIT_FFI_H
#define REDFRUIT_FFI_H
#include <stdint.h>
int32_t frb_get_rust_content_hash(void);
#endif
HEADER
cat >"$HEADERS_DIR/module.modulemap" <<'MODULEMAP'
module RedfruitFfi {
  header "redfruit_ffi.h"
  export *
}
MODULEMAP

# 4. Rebuild the XCFramework from exactly the slices that were requested.
rm -rf "$XCFRAMEWORK"
xcframework_args=()
for triple in "${SLICES[@]}"; do
  lib="$ROOT/target/$triple/$PROFILE_DIR/libredfruit_ffi.a"
  [[ -f "$lib" ]] || {
    echo "ERROR: slice library disappeared: $lib" >&2
    exit 1
  }
  xcframework_args+=(-library "$lib" -headers "$HEADERS_DIR")
done
echo "==> xcodebuild -create-xcframework (${#SLICES[@]} slice(s))"
xcodebuild -create-xcframework "${xcframework_args[@]}" -output "$XCFRAMEWORK" >/dev/null

[[ -d "$XCFRAMEWORK" ]] || {
  echo "ERROR: xcodebuild did not produce $XCFRAMEWORK" >&2
  exit 1
}

touch "$STAMP"

echo "PASS: app/ios/Frameworks/RedfruitFfi.xcframework ($(du -sh "$XCFRAMEWORK" | awk '{print $1}'))"
