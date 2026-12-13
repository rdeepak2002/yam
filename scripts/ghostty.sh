#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
cd .build
ghostty=ghostty-1.4.0
zig=zig-aarch64-macos-0.17.0
if [[ -f $ghostty/macos/GhosttyKit.xcframework/macos-arm64/libghostty-internal.a ]]; then
    exit 0
fi
if ! xcrun metal --version >/dev/null 2>&1; then
    xcodebuild -downloadComponent MetalToolchain
fi

fetch() {
    local archive=$1 url=$2 digest=$3
    if [[ ! -f $archive ]]; then
        curl --fail --location --retry 3 "$url" -o "$archive.part"
        mv "$archive.part" "$archive"
    fi
    echo "$digest  $archive" | shasum -a 256 --check
}

if [[ $(uname -sm) != 'Darwin arm64' ]]; then
    echo "The native YAM build currently targets Apple Silicon Macs." >&2
    exit 1
fi

fetch zig.tar.xz "https://ziglang.org/download/0.17.0/$zig.tar.xz" b607e9b9234790a008116ae5bdb71c6243b84b9fb42a53a9e70fde41c06c536a
fetch ghostty.tar.gz "https://release.files.ghostty.org/1.4.0/$ghostty.tar.gz" cb188ac6c3a8278d5fd7bfef15d8c017104c87f638b5560eb38024a71ae0f005
[[ -x $zig/zig ]] || tar -xf zig.tar.xz
[[ -d $ghostty ]] || tar -xzf ghostty.tar.gz
cd "$ghostty"
"../$zig/zig" build -Doptimize=ReleaseFast -Demit-xcframework=true \
    -Dxcframework-target=native -Demit-macos-app=false -Demit-docs=false -j4
