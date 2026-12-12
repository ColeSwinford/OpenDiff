#!/usr/bin/env sh
set -eu

DEVICE_ONLY=0
if [ "${OPENDIFF_DEVICE_ONLY:-0}" = "1" ]; then
    DEVICE_ONLY=1
fi

for arg in "$@"; do
    case "$arg" in
        --device-only)
            DEVICE_ONLY=1
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            echo "Usage: $0 [--device-only]" >&2
            exit 2
            ;;
    esac
done

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"

cd "$ROOT_DIR"

TARGET_DIR="${CARGO_TARGET_DIR:-$ROOT_DIR/target}"
IOS_TARGET="aarch64-apple-ios"
SIM_TARGET="aarch64-apple-ios-sim"

FRAMEWORK_DIR="$ROOT_DIR/ios/OpenDiffKit/Frameworks"
XCFRAMEWORK_OUT="$FRAMEWORK_DIR/OpenDiffFFI.xcframework"
SWIFT_SOURCES_DIR="$ROOT_DIR/ios/OpenDiffKit/Sources/OpenDiffKit"

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/opendiff-xcframework.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT INT TERM

STAGING_DIR="$WORK_DIR/staging"
HEADERS_DIR="$WORK_DIR/headers"
mkdir -p "$STAGING_DIR" "$HEADERS_DIR" "$FRAMEWORK_DIR" "$SWIFT_SOURCES_DIR"

echo "Building opendiff-ffi (release) for $IOS_TARGET..."
cargo build -p opendiff-ffi --release --target "$IOS_TARGET"

IOS_LIB="$TARGET_DIR/$IOS_TARGET/release/libopendiff_ffi.a"
SIM_LIB="$TARGET_DIR/$SIM_TARGET/release/libopendiff_ffi.a"
HOST_LIB="$TARGET_DIR/release/libopendiff_ffi.a"

if [ "$DEVICE_ONLY" -eq 0 ]; then
    echo "Building opendiff-ffi (release) for $SIM_TARGET..."
    cargo build -p opendiff-ffi --release --target "$SIM_TARGET"

    echo "Building opendiff-ffi (release) for macOS host (for SwiftPM tests)..."
    cargo build -p opendiff-ffi --release
fi

echo "Generating Swift bindings via uniffi-bindgen..."
cargo run -p opendiff-ffi --bin uniffi-bindgen -- generate \
    --library "$IOS_LIB" \
    --language swift \
    --out-dir "$STAGING_DIR"

cp "$STAGING_DIR/opendiff_ffiFFI.h" "$HEADERS_DIR/opendiff_ffiFFI.h"
cp "$STAGING_DIR/opendiff_ffiFFI.modulemap" "$HEADERS_DIR/module.modulemap"
cp "$STAGING_DIR/opendiff_ffi.swift" "$SWIFT_SOURCES_DIR/opendiff_ffi.swift"

rm -rf "$XCFRAMEWORK_OUT"

echo "Packaging OpenDiffFFI.xcframework..."
if [ "$DEVICE_ONLY" -eq 1 ]; then
    xcodebuild -create-xcframework \
        -library "$IOS_LIB" -headers "$HEADERS_DIR" \
        -output "$XCFRAMEWORK_OUT"
else
    xcodebuild -create-xcframework \
        -library "$IOS_LIB" -headers "$HEADERS_DIR" \
        -library "$SIM_LIB" -headers "$HEADERS_DIR" \
        -library "$HOST_LIB" -headers "$HEADERS_DIR" \
        -output "$XCFRAMEWORK_OUT"
fi

echo "Successfully built $XCFRAMEWORK_OUT and updated $SWIFT_SOURCES_DIR/opendiff_ffi.swift"
