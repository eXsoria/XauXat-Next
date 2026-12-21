#!/bin/bash
set -euo pipefail

# Xcode sets these per SDK. Keep Cargo intermediates outside the checkout.
export PATH="$HOME/.cargo/bin:$PATH"
: "${SRCROOT:?}" "${DERIVED_FILE_DIR:?}" "${TARGET_TEMP_DIR:?}" "${ARCHS:?}" "${PLATFORM_NAME:?}"
cd "$SRCROOT/.."
export CARGO_TARGET_DIR="$TARGET_TEMP_DIR/xau-rust"
mkdir -p "$DERIVED_FILE_DIR"
libraries=()
for arch in $ARCHS; do
    case "$PLATFORM_NAME/$arch" in
        iphoneos/arm64) target=aarch64-apple-ios ;;
        iphonesimulator/arm64) target=aarch64-apple-ios-sim ;;
        iphonesimulator/x86_64) target=x86_64-apple-ios ;;
        *) echo "error: Unsupported XauXat Rust target" >&2; exit 1 ;;
    esac
    cargo +1.100.1 rustc --release --frozen -p xauxat-api --features direct --lib --crate-type staticlib --target "$target"
    libraries+=("$CARGO_TARGET_DIR/$target/release/libxauxat_api.a")
done
output="$DERIVED_FILE_DIR/libxauxat_api.a"
if [[ ${#libraries[@]} == 1 ]]; then
    cp "${libraries[0]}" "$output"
else
    xcrun lipo -create "${libraries[@]}" -output "$output"
fi
