# 05 · macOS startup permissions

Name the untested macOS version in the warning itself. Explain the possible effects on embedded windows, typing and session recovery. After acceptance, replace the warning with a neutral acknowledgement while the user finishes setup.

Run a minimal native setup view before starting the workspace service. Request permissions using macOS APIs, explain what the app needs and how to change a denial. A permission check is the authority for opening a workspace. Opening a system prompt alone is insufficient.

```mermaid
flowchart TD
    Launch --> Setup{First launch?}
    Setup -->|yes| Welcome --> Preferences --> Herdr[Optional Herdr prompt]
    Herdr --> OS
    Setup -->|no| OS{Tested macOS version?}
    OS -->|yes| Check[Check recording and input permissions]
    OS -->|no| Consent{Continue on this version?}
    Consent -->|yes or already remembered| Check
    Consent -->|no| Stay[Stay in setup or quit]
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

The compiled target and Info.plist require Apple silicon and macOS 15 or newer. Our current live test machine runs macOS 26.5.2 on arm64. A build that can launch on another macOS version shows a compatibility notice and red **Continue anyway** button. The optional checkbox remembers the version only on acceptance. An update to another untested version presents the notice again. This decision never grants macOS permissions. Add versions to `SystemCheck.verified` only after exercising the app on real hardware.

ScreenCaptureKit captures a selected window without audio. Accessibility supports sizing and input. The tab chooser and Chrome previews require Apple Events. When Google Chrome is installed, check this at launch too. If the target is unavailable, request a background start with no startup window. The [Apple Events permission check](https://developer.apple.com/videos/play/wwdc2019/701/?time=2240) runs off the main thread. A missing permission keeps the workspace closed. A user action on each Allow button starts the system prompt, so people can read the explanations first. The setup view links to the relevant System Settings pane.

[ScreenCaptureKit setup](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) may require a new process after approval. Relaunch automatically when every check turns positive following a missing recording grant. Provide a Relaunch button if the process still sees the old status. YAM never modifies the macOS privacy database. This gate covers YAM's own startup requirements. A shell command or web page may independently need access to a protected resource.

Run the state checks with `xcrun swiftc -swift-version 6 mac/Access.swift tests/AccessTests.swift -o .build/access-test` and `.build/access-test`. Build `YAM_DEVELOPMENT=denied bash scripts/build.sh` to exercise the blocked UI. This separate test build simulates macOS 26.6.0, masks all grants and suppresses prompts. Use `-acknowledgedMacOSVersion preview` on its executable to exercise the initial warning again without changing saved preferences. Start it with a fresh YAM_HOME, verify the setup explanations and confirm only settings are saved. On December 13 the test workspace remained unopened after clicking Continue and relaunching. The exact-version acknowledgement suppressed the red button. All three permission rows still blocked startup.
