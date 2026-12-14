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
multiplexer=3.8a
event=2.1.13-stable
utf=2.12.0
fetch "libevent-$event.tar.gz" "https://github.com/libevent/libevent/releases/download/release-$event/libevent-$event.tar.gz" f7e9383b8c0baa81b687e5b5eecc01beefaf1b19b64151d95ed61647fe7a315c
fetch "utf8proc-$utf.tar.gz" "https://github.com/JuliaStrings/utf8proc/archive/refs/tags/v$utf.tar.gz" f564011d38b2888d583d510b08e69ffa15aa117155db1b9b49ef1dfe1fa25111
fetch "licenses-$build.tar.zst" "https://github.com/astral-sh/python-build-standalone/releases/download/$build/cpython-$python%2B$build-aarch64-apple-darwin-pgo%2Blto-full.tar.zst" c88fd7744ea4bed98844996d84e43656545c247fe708ee040fdc57e93acff07e
fetch "Sparkle-$sparkle.tar.xz" "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle/Sparkle-$sparkle.tar.xz" 34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
fetch "python-$build.tar.gz" "https://github.com/astral-sh/python-build-standalone/releases/download/$build/cpython-$python%2B$build-aarch64-apple-darwin-install_only_stripped.tar.gz" fc033ff8bcac2d58601590d86883d681631f3482132c143672e7fc3179954c47
fetch "tmux-$multiplexer.tar.gz" "https://github.com/tmux/tmux/releases/download/$multiplexer/tmux-$multiplexer.tar.gz" fabf29af2d69e2760f3d07aed912f281907290a25ec4459e31e4b8cff154d0c9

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
# Homebrew may ship only dynamic libraries. Build the two static archives
# from pinned sources so the installed tmux never depends on a brew prefix.
if [[ ! -f libevent-$event/.libs/libevent_core.a || ! -f libevent-$event/include/event2/event-config.h ]]; then
    tar -xzf "libevent-$event.tar.gz"
    (
        cd "libevent-$event"
        ./configure --disable-shared --disable-openssl --disable-samples --disable-libevent-regress
        # Building just the core archive skips the generated headers in 'all'.
        make include/event2/event-config.h
        make -j4 libevent_core.la
    )
fi
if [[ ! -f utf8proc-$utf/libutf8proc.a ]]; then
    tar -xzf "utf8proc-$utf.tar.gz"
    make -C "utf8proc-$utf" libutf8proc.a
fi
ln -sfn "libevent-$event" event
ln -sfn "utf8proc-$utf" utf
if [[ ! -x "tmux-$multiplexer/tmux" || ../../scripts/release-deps.sh -nt "tmux-$multiplexer/tmux" ]]; then
    tar -xzf "tmux-$multiplexer.tar.gz"
    (
        cd "tmux-$multiplexer"
        if [[ -f Makefile ]]; then make clean; fi
        export LIBEVENT_CFLAGS="-I../event/include" LIBEVENT_LIBS="../event/.libs/libevent_core.a"
        export LIBUTF8PROC_CFLAGS="-I../utf" LIBUTF8PROC_LIBS="../utf/libutf8proc.a"
        export PKG_CONFIG_LIBDIR=/nonexistent
        # Darwin tmux warns about calloc not always zeroing memory. Use
        # a single system allocator and explicitly clear after the overflow
        # and allocation checks. Keep Clang from folding this back to calloc.
        grep -q 'ptr = calloc(nmemb, size);' xmalloc.c
        sed -i '' 's/ptr = calloc(nmemb, size);/ptr = malloc(nmemb * size);/
          /fatal("xcalloc: allocating/a\
            memset(ptr, 0, nmemb * size);
        ' xmalloc.c
        CFLAGS="-O2 -fno-builtin-malloc" ./configure --enable-utf8proc --disable-jemalloc
        make -j4
    )
fi
ln -sfn "tmux-$multiplexer" mux
if otool -L mux/tmux | grep -E '/opt/|/usr/local/'; then
    echo "Refusing to ship a tmux that requires Homebrew." >&2
    exit 1
fi
mux/tmux -V
runtime/bin/python3 -IB -c 'import json, sqlite3, ssl, sys; print(sys.version)'
