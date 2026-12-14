#!/bin/bash
# Print only the verified path so both the build and tests can consume it.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
source scripts/fetch.sh
theme_revision=3f013c9036531c88a88994e3236e378820e8b3c7
theme=".build/whisker-quest-$theme_revision.yam"
fetch "$theme" "https://raw.githubusercontent.com/rdeepak2002/yam-whisker-quest/$theme_revision/theme.yam" \
    aa9be5e35f07099c9cee1801232b10ce871e347ded792e3f1d88f0c7ee022571 >&2
echo "$theme"
