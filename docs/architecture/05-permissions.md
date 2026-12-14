# 05 · macOS startup permissions

Name the untested macOS version in the warning itself. Explain the possible effects on embedded windows, typing and session recovery. After acceptance, replace the warning with a neutral acknowledgement while the user finishes setup.

Run a minimal native setup view before starting the workspace service. Request permissions using macOS APIs, explain what the app needs and how to change a denial. The first page lets the user turn off each feature before making an OS request. Require only enabled permissions before starting. Settings → Permissions lets the user review these choices next launch.

```mermaid
flowchart TD
    Launch --> Setup{First launch?}
    Setup -->|yes| Welcome --> Preferences --> Herdr[Optional Herdr prompt]
    Herdr --> Choices[Choose access and review limitations]
    Choices --> OS
    Setup -->|no| OS{Tested macOS version?}
    OS -->|yes| Check{Screen and input both enabled?}
    OS -->|no| Consent{Continue on this version?}
    Consent -->|yes or already remembered| Check
    Consent -->|no| Stay[Stay in setup or quit]
    Check -->|no| Limited[Start without native panels]
    Check -->|yes| Capture[Check screen and input]
    Capture --> Chrome{Chrome installed and enabled?}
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

ScreenCaptureKit captures a selected window without audio. Accessibility supports sizing and input. The tab chooser and Chrome previews require Apple Events. Check Chrome only when it is installed and all three features are enabled. If the target is unavailable, request a background start with no startup window. The [Apple Events permission check](https://developer.apple.com/videos/play/wwdc2019/701/?time=2240) runs off the main thread. A missing selected permission keeps the workspace closed until granted or disabled. A user action on each Allow button starts the system prompt, so people can read the explanations first. The setup view links to the relevant System Settings pane.

[ScreenCaptureKit setup](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos) may require a new process after approval. Relaunch automatically when every check turns positive following a missing recording grant. Provide a Relaunch button if the process still sees the old status. YAM never modifies the macOS privacy database. This gate covers YAM's own startup requirements. A shell command or web page may independently need access to a protected resource.

Run the state checks with `xcrun swiftc -swift-version 6 mac/Access.swift tests/AccessTests.swift -o .build/access-test` and `.build/access-test`. Build `YAM_DEVELOPMENT=denied bash scripts/build.sh` to exercise the blocked UI. This separate test build simulates macOS 26.6.0, masks all grants and suppresses prompts. Use `-acknowledgedMacOSVersion preview` on its executable to exercise the initial warning again without changing saved preferences. Start it with a fresh YAM_HOME, verify the setup explanations and confirm only settings are saved. On December 13 the test workspace remained unopened after clicking Continue and relaunching. The exact-version acknowledgement suppressed the red button. With all three switches enabled, the three missing grants still blocked startup. Turning off screen access let the workspace start. The selector omitted native windows and a WebKit preview remained available.

Rust includes the effective panel capabilities in `yam inspect` and rejects disabled app requests. The Mac checks saved sources and leases before restoring a panel. A disabled window stays in the layout and points to permission settings. Local and SSH session tests submit an app request with Accessibility disabled, then verify an unchanged layout and the WebKit fallback. These controls govern YAM integrations. Independent shell processes retain their own OS rights.

### Local state and diagnostics

Window capture frames stay in the live display pipeline. The [window recovery record](02-embedding.md#returning-a-borrowed-window-after-a-crash) stores rectangles and process identifiers. The editor and preview helpers discard raw process diagnostics. Project errors still reach the editor over its reply channel, and the preview pane shows its connection and retry status. Terminal color setup reports a generic fallback if the palette cannot be saved.

Treat a YAM profile as private. Workspace files, browser addresses, terminal history and commands can contain project information. Review these before sharing a bug report. A command running in a terminal controls its own output.

## A grant appears enabled but the panel stays locked

Compare the app revealed by **Show in Finder** with the copy you granted access to. A rebuilt ad hoc app can have a different signing requirement even if its name and icon match the previous one. YAM checks the running process. It cannot grant itself permission. Relaunch that copy after changing permissions. If an entry still refers to an old build, remove only that YAM entry in the relevant Privacy & Security category and add the intended copy. Other apps' permissions are independent.

For repeated local builds, set `YAM_LOCAL_IDENTITY` to the SHA-1 fingerprint of your Apple Development signing certificate when running `bash scripts/build.sh release`. Keep one installation path. This preserves a certificate-based designated requirement for the app. Public distribution has [different signing requirements](11-delivery.md#signing-a-release).
