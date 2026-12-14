#!/bin/bash
# Print only the verified path so both the build and tests can consume it.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/fetch.sh
theme_revision=c6661dc10a3e3ed9ecc5c8e6bf11dbe4ea1bfa19
theme=".build/whisker-quest-$theme_revision.yam"
fetch "$theme" "https://raw.githubusercontent.com/rdeepak2002/yam-whisker-quest/$theme_revision/theme.yam" \
    4c103b3f7a12ace0c1d7b3217ac0b45d32b6712509d116fcf9c020e6f6539e4a >&2
echo "$theme"
