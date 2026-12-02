#!/bin/bash
set -euo pipefail
IOS_DIR="$(cd "$(dirname "$0")" && pwd)"
BUILD_KIND="${1:-simulator}"
if [ "$BUILD_KIND" = device ]; then
  RUST_TARGET=aarch64-apple-ios
  SDK=iphoneos
elif [ "$BUILD_KIND" = simulator ]; then
  SDK=iphonesimulator
  if [ "$(uname -m)" = arm64 ]; then RUST_TARGET=aarch64-apple-ios-sim; else RUST_TARGET=x86_64-apple-ios; fi
else
  echo 'Usage: build-native.sh simulator|device'
  exit 1
fi
rustup target add "$RUST_TARGET"
export SDKROOT="$(xcrun --sdk "$SDK" --show-sdk-path)"
export IPHONEOS_DEPLOYMENT_TARGET=17.0
cargo build --manifest-path "$IOS_DIR/native/Cargo.toml" --release --target "$RUST_TARGET"
rm -rf "$IOS_DIR/Native.xcframework"
xcodebuild -create-xcframework -library "$IOS_DIR/native/target/$RUST_TARGET/release/libmoviebox_ios.a" -headers "$IOS_DIR/native/include" -output "$IOS_DIR/Native.xcframework"
