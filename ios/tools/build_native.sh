#!/bin/bash
# Builds LocaShift's Rust library (idevice FFI + WireGuard loopback) for iPhone
# and copies the library and headers where Xcode expects them.
# Run from the repository root, after idevice has been cloned into ./idevice.
set -euo pipefail
ROOT="$(pwd)"
OUT="$ROOT/ios/LocaShift/idevice"

rustup target add aarch64-apple-ios
# Share build output with idevice's own folder so already-built crates are reused.
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT/idevice/target}"

cd "$ROOT/ios/native"
BINDGEN_EXTRA_CLANG_ARGS="--sysroot=$(xcrun --sdk iphoneos --show-sdk-path)" \
IPHONEOS_DEPLOYMENT_TARGET=17.4 \
  cargo build --release --target aarch64-apple-ios

cp "$ROOT/idevice/ffi/idevice.h" "$OUT/idevice.h"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/liblocashift_native.a" "$OUT/"
ls -la "$OUT"
