# 05 · macOS startup permissions

Run a minimal native setup view before starting the workspace service. Request permissions using macOS APIs, explain what the app needs and how to change a denial. A permission check is the authority for opening a workspace. Opening a system prompt alone is insufficient.

```mermaid
flowchart TD
    Launch --> Check[Check recording and input permissions]
    Check --> Chrome{Google Chrome installed?}
    Chrome -->|yes| Automation[Check Chrome Automation]
    Chrome -->|no| Ready
    Automation --> Ready{All checks passed?}
    Ready -->|no| Explain[Explain missing permissions and request access]
    Explain --> Check
    Ready -->|yes| Fresh{Recording allowed at process launch?}
    Fresh -->|yes| Start[Open workspace and restore panes]
    Fresh -->|no| Launch
```

ScreenCaptureKit captures a selected window without audio. Accessibility supports sizing and input. The tab chooser and Chrome previews require Apple Events. When Google Chrome is installed, check this at launch too. If the target is unavailable, request a background start with no startup window. The [Apple Events permission check](https://developer.apple.com/videos/play/wwdc2019/701/?time=2240) runs off the main thread. A missing permission keeps the workspace closed. Each prompt runs at most once automatically. The setup view links to the relevant System Settings pane.

[ScreenCaptureKit setup](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) may require a new process after approval. Relaunch automatically when every check turns positive following a missing recording grant. Provide a Relaunch button if the process still sees the old status. YAM never modifies the macOS privacy database. This gate covers YAM's own startup requirements. A shell command or web page may independently need access to a protected resource.

Run the state checks with `xcrun swiftc -swift-version 6 mac/Access.swift tests/AccessTests.swift -o .build/access-test` and `.build/access-test`. Build `YAM_DEVELOPMENT=denied bash scripts/build.sh` to exercise the blocked UI. This separate test build masks all grants and suppresses prompts. Start it with a fresh YAM_HOME, verify the setup explanations and confirm the directory remains empty.
