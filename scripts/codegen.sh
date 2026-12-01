#!/usr/bin/env bash
# Regenerate the Dart bindings from the typed Rust FFI surface, then analyze the
# app so a broken boundary fails here instead of at runtime.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter_rust_bridge_codegen generate \
  --rust-input crate::api \
  --rust-root crates/ffi \
  --dart-output app/lib/bridge \
  --type-64bit-int

cd app && flutter analyze
