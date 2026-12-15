#!/bin/bash
# Only the four immutable, hash-verified source files below become executable
# app resources. A .yam file (including an update) can supply pixels, never JS.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/fetch.sh
rev=216da90f07e32e1be23ff99667d97b60796a3f83
base="https://raw.githubusercontent.com/rdeepak2002/herdr-whisker-quest/$rev/mods/wq-pane"
dir=.build/quest-$rev
mkdir -p "$dir"
pin() { fetch "$dir/$1.js" "$base/$1.js" "$2" >&2; }
pin layers 3b135d45e67e23c6f1394a8104f6bbec3bf3a7ce366cb4020409ec2995a03af1
pin lib 0708eacd024d713936bf4c3bda4569ae30f585a14848554b86ff046560923db5
pin stage 3e9eec49c1a4e39a1b6306aa87882ea070863295492fc0709014519ceedd46fd
pin plan 2d29f5990196a208dd831b8b26542541a284e889769d5d9653118f0fe47c358a
# Flatten the pure ES modules for an isolated JavaScriptCore context.
sed -e '/^import /d' -e 's/^export //' "$dir"/{layers,lib,stage,plan}.js
cat runtime/quest.js
