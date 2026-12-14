#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/fetch.sh
mkdir -p .build/distribution
cd .build/distribution
export MACOSX_DEPLOYMENT_TARGET=15.0
sparkle=2.11.0
python=3.14.11
build=20261211
fetch "licenses-$build.tar.zst" "https://github.com/astral-sh/python-build-standalone/releases/download/$build/cpython-$python%2B$build-aarch64-apple-darwin-pgo%2Blto-full.tar.zst" c88fd7744ea4bed98844996d84e43656545c247fe708ee040fdc57e93acff07e
fetch "Sparkle-$sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle/Sparkle-$sparkle.tar.xz" 34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
fetch "python-$build.tar.gz" "https://github.com/astral-sh/python-build-standalone/releases/download/$build/cpython-$python%2B$build-aarch64-apple-darwin-install_only_stripped.tar.gz" fc033ff8bcac2d58601590d86883d681631f3482132c143672e7fc3179954c47

if [[ ! -f "sparkle-$sparkle/bin/sign_update" ]]; then
    mkdir -p "sparkle-$sparkle"
    tar -xJf "Sparkle-$sparkle.tar.xz" -C "sparkle-$sparkle"
fi
if [[ ! -f "runtime-$build/bin/python3" ]]; then
    mkdir -p "runtime-$build"
    tar -xzf "python-$build.tar.gz" -C "runtime-$build" --strip-components=1
fi
ln -sfn "sparkle-$sparkle" sparkle
ln -sfn "runtime-$build" runtime
if [[ ! -d "licenses-$build" ]]; then
    mkdir -p "licenses-$build"
    zstd -dc "licenses-$build.tar.zst" | tar -xf - -C "licenses-$build" --strip-components=1 python/licenses
fi
ln -sfn "licenses-$build/licenses" licenses
runtime/bin/python3 -IB -c 'import json, sqlite3, ssl, sys; print(sys.version)'
