#!/bin/bash
# Headless checks shared by developers and GitHub Actions.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build

cargo fmt --all -- --check
cargo build --locked
cargo test --locked
cargo clippy --all-targets --locked -- -D warnings

swift_test() {
    local name=$1
    shift
    echo "Testing $name"
    xcrun swiftc -swift-version 6 "$@" "tests/${name}Tests.swift" -o ".build/$name-tests"
    ".build/$name-tests"
}
for module in BrowserUserAgent ChromeGroup WindowProjection WindowSnapshot WindowCapture Access Patch AgentActivity AgentListSizing CodeNavigation TerminalImages TerminalLink; do
    swift_test "$module" "mac/$module.swift"
done
swift_test Vim mac/Vim.swift mac/EditorKeys.swift
swift_test MobileTerminalText shared/MobileTerminalText.swift
swift_test TerminalTranscript ios/TerminalTranscript.swift shared/MobileTerminalText.swift
mobile=(shared/Palette.swift shared/MobileLink.swift mac/MobileServer.swift ios/MobileSession.swift ios/DemoWorkspace.swift)
swift_test MobileLink "${mobile[@]}"
swift_test MobileStore -D YAM_APP_STORE "${mobile[@]}"
xcrun swiftc -swift-version 6 "${mobile[@]}" tests/MobileSoak.swift -o .build/MobileSoak
.build/MobileSoak "${YAM_MOBILE_ROUNDS:-1}"
bash scripts/quest.sh > .build/quest.js
xcrun swiftc -swift-version 6 mac/QuestStage.swift tests/QuestStageTests.swift -o .build/QuestStage-tests
.build/QuestStage-tests .build/quest.js "$(bash scripts/theme.sh)"

# The test project runs outside this checkout. Keep rust-analyzer on this toolchain.
export RUSTUP_TOOLCHAIN
RUSTUP_TOOLCHAIN=$(rustup show active-toolchain | awk '{print $1}')
for shell in /bin/bash /bin/zsh; do
    echo "Testing recovery under $shell"
    SHELL="$shell" python3 tests/recovery.py
done
for suite in site_release arguments mcp sessions project language embedded_vim; do
    echo "Testing $suite"
    python3 "tests/$suite.py"
done
python3 tests/themes.py
