#!/usr/bin/env bash
# Regenerate the Dart bindings from the Rust FFI surface, then analyze the app.
set -euo pipefail
cd "$(dirname "$0")/.."

flutter_rust_bridge_codegen generate \
  --rust-input crate::api \
  --rust-root crates/ffi \
  --dart-output app/lib/bridge

cd app && flutter analyze
