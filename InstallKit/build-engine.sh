#!/bin/bash
# Builds InstallKit/RamKit.xcframework from InstallKit/engine. Needs a Mac with
# Xcode and Rust (https://rustup.rs). Run it once before opening the project,
# and again after changing the engine.
#
#   InstallKit/build-engine.sh              iPhone and simulator
#   InstallKit/build-engine.sh device       iPhone only (faster)
set -euo pipefail
cd "$(dirname "$0")/engine"

export IPHONEOS_DEPLOYMENT_TARGET=17.0
targets=(aarch64-apple-ios)
[ "${1:-all}" = device ] || targets+=(aarch64-apple-ios-sim x86_64-apple-ios)
rustup target add "${targets[@]}"
for target in "${targets[@]}"; do
  cargo build --release --locked --target "$target"
done

out=../RamKit.xcframework
rm -rf "$out"
arguments=(-library target/aarch64-apple-ios/release/libramkit.a -headers include)
if [ "${#targets[@]}" -gt 1 ]; then
  mkdir -p target/simulator
  lipo -create -output target/simulator/libramkit.a \
    target/aarch64-apple-ios-sim/release/libramkit.a target/x86_64-apple-ios/release/libramkit.a
  arguments+=(-library target/simulator/libramkit.a -headers include)
fi
xcodebuild -create-xcframework "${arguments[@]}" -output "$out"
ls -lhR "$out" | grep '\.a$'
