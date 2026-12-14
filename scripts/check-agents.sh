#!/bin/bash
# Integration-only dependencies. Keep the checkout, bundled runtime and
# developer's global agent installations out of the temporary npm prefix.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
fixture=$(mktemp -d "$PWD/.build/agent-clis.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
cp tests/agents/package{,-lock}.json "$fixture/"
npm ci --prefix "$fixture" --ignore-scripts --no-audit --no-fund
export PATH="$fixture/node_modules/.bin:$PATH"
for agent in codex claude pi; do
    test -x "$fixture/node_modules/.bin/$agent"
    echo "Testing conversation recovery with $agent"
    python3 tests/agent_recovery.py "$agent"
done
