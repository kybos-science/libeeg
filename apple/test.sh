#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
build() {
    sdk=$1
    zig build -Dtarget="$2" -Dcpu=baseline -Doptimize=ReleaseFast --prefix "$out/$sdk"
    xcrun --sdk "$sdk" swiftc -swift-version 6 -warnings-as-errors -target "$3" \
      -sdk "$(xcrun --sdk "$sdk" --show-sdk-path)" -I apple \
      apple/AthenaBluetooth.swift apple/Smoke.swift "$out/$sdk/lib/libeeg.a" -o "$out/check-$sdk"
}
arch=$(uname -m)
case "$arch" in
    arm64) cpu=aarch64 ;;
    x86_64) cpu=x86_64 ;;
    *) echo "Unsupported macOS architecture: $arch" >&2; exit 1 ;;
esac
build macosx "$cpu-macos.12.0" "$arch-apple-macosx12.0"
"$out/check-macosx"
build iphoneos aarch64-ios.15.0 arm64-apple-ios15.0
build iphonesimulator aarch64-ios.15.0-simulator arm64-apple-ios15.0-simulator
echo "iOS device and simulator arm64 links passed"
