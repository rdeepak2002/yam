# YAM release review

December 15, 2026 · macOS and iOS

**Recommendation** · Keep the public download labeled as a preview. The local builds have useful regression coverage. Distribution, live window capture on some Macs and physical-device accessibility still need work. This is an automated engineering review. The human review checklist in README remains independent.

## Preview 0.1.9

The Agents list used to allocate 105 points to two cards. In Whisker Quest two 60-point rows and their gap require 122. The same two rows in Light use 98. Automatic sizing now fits up to four complete rows. A manual height is stored with the workspace and temporarily constrained in short windows.

- The geometry tests in `scripts/check.sh` cover available heights from 0 to 1,200 points, mixed rows and invalid preferences.
- `python3 tests/agent_sidebar.py dist/YAM.app` drives a disposable Mac window using AppKit mouse events and Accessibility. It checks the actual card boundaries, an interrupted drag, both limits, double-click, accessible adjustment, collapsing Agents, hiding Spaces, window resizing, a sixth card reached by scrolling, and restoring a layout in a second process. It uses inert processes to trigger agent detection. The separate agent recovery suite uses the real CLIs.
- Both the development-signed app and the public build passed the sidebar regression. The signed build also passed all nine panel choices, editor and review actions, ten desktop soak rounds, machine selection, panel permissions and focus.
- Both two-window Blender scenarios passed. The second test needed a retry because the test app missed foreground activation before the test began. The original Blender processes were unchanged.
- Downloaded build 10 from the live website and compared the installer and mounted contents to the public build. Rechecked Claude startup with an unrelated temporary socket present. The site deployment and release workflows passed.

## Preview 0.1.8

Mac build 9 includes mobile terminal formatting for earlier clients. Mobile build 21 applies the same rules when paired with an older Mac. The available iOS 26.5 SDK produces a compatibility window on the unfolded Duo, so build 21 was signed as **YAM Preview** and installed alongside **YAM Mobile** build 19. The preview was updated to build 22 for contrast fixes. USB inspection confirmed both bundle IDs, both builds and both SDKs. The installations have separate app data and pairing. Hardware UI behavior still needs an on-device check.

- Captured actual terminals with isolated profiles. Verified that the formatted text kept all words and numbers in Claude Code 2.0.72 at six widths, Codex 0.177.4 and Pi. Unexpected layouts retain the original text. No agent history files are opened.
- Checked local builds, signed Mac installation, standalone preview installer, panel selector, editor, comment threads, automated workspace soak, focus, agent recovery, permission branches and Store metadata. The editor test now waits for the loaded document to own keyboard focus and the resolved card to disappear before opening history. The first simulator run timed out opening an alert. A clean rerun passed. The build 21 simulator test also passed both legacy and native text paths, alert detail, machine selection, input, reconnect and reset.
- Private Mac runners reported an account billing or spending limit failure before executing tests. The Xcode 27 job for b67f273 timed out waiting to acquire a runner. A green hosted run and a full-screen build for the Duo remain outstanding.

The release triggered the Pages deployment. The published HTML, JavaScript, fourteen gallery images, disk image and checksum matched local files. The downloaded app passed the Claude IPC socket test.

## Preview 0.1.7

The installed build and public disk image were both build 8. The public version is an ad hoc preview without a Sparkle feed. The release event deployed the new links. We downloaded the DMG through the public page, compared the image with the tested copy and launched the packaged CLI against Claude Code 2.0.72 with a socket present. The prior build exposed that socket to Claude’s settings watcher. The new launch kept settings in the private pane folder.

| Check | Evidence | Boundary |
| --- | --- | --- |
| Mac | Nine selector choices, custom order, restricted access, two same-title processes, ten split and tab rounds, keyboard focus, editor and review workflows | The window test uses independent probe apps. It does not certify every third-party app. |
| Agents | Real Claude, Pi and Codex binaries in dedicated panels and interactive shells. Recovery tests require the previous assistant reply. | Model traffic uses loopback. Live provider behavior and account permissions can differ. |
| Mobile | The iPad simulator passed input, alerts, reconnect, machine selection and reset. A TLS peer received 39 panel requests across all seven kinds and three layouts. | This checks transport separately from real SSH and physical display behavior. |
| Release | The website workflow ran successfully. The previous private run acquired no runners and executed no tests. | Local tests cannot certify a hosted build or a signed Store archive. |

Build 20 passed the local LAN-only configuration check with SDK 26.5. USB inspection found mobile 19 built with SDK 27.1 on the Duo. Keep the [full-display compatibility check](https://developer.apple.com/iphone-duo/prepare/) distinct from [Apple’s submission minimums](https://developer.apple.com/news/upcoming-requirements/). Use the [review checklist](mobile-review.md) for signed archive validation, physical-device coverage and reviewer access.

## Findings by priority

| Priority | Area | Finding and outcome |
| --- | --- | --- |
| High | Mac distribution | The public build uses an ad hoc signature. Gatekeeper can block downloaded copies. Keep automatic updates disabled until Developer ID signing, notarization and a verified signed update feed are in place. The development signature on the owner's copy is for internal use. |
| High | Native screenshots | Closing a sibling briefly removed the surviving native view. A screenshot in progress could fail, while a newly hidden tab could still return its last image. The session service now checks the active tab and AppKit checks again before sending the image. A pending request may wait for the same native attachment within its original time budget. Verify both resize orders and hidden tabs with the [two-window test](window-tests.md). |
| High | Mobile distribution | Personal provisioning is time limited. The App Store configuration and offline demo cover only part of review. Use the [submission checklist](mobile-review.md) for the remaining real-device and distribution checks. No submission or review approval is implied. |
| High | Window performance | On this Mac, the independent continuous capture observer timed out before its first sample. The snapshot observer did see changes, but was slow. In an active YAM window a Blender 5.3 viewport received native foreground focus and matched its panel at 525 × 692 points. A background workspace did not take focus. Check mixed displays, fullscreen, sheets, Mission Control and a physical trackpad before promising native performance everywhere. |
| High | Mobile control | Opening a panel requires input and full sharing. Only Local and hosts on currently shared panels are eligible. Mac and mobile both reject unknown destinations, hidden profiles and unsupported tools. A browser stays local. Old clients can omit the host. The Mac rechecks permissions when it receives a request. Keep real remote tests opt-in. |
| Medium | Chrome drag | A quick mouse-up reached Chrome before its native drag started, losing later drops. YAM now waits up to about 96 ms before forwarding that release when the pointer lands over a terminal. Seven consecutive drops from an isolated Chrome profile yielded seven matching SHA-256 digests. The fallback accepts fresh Chromium image bytes and ignores file paths. |
| Medium | Mac split selection | The previous agent lookup could probe a different directory and fail even when the host worked. The picker and lookup now use the selected panel's host and folder. Retargeting a live terminal fails. A split can use another machine without disturbing the parent. |
| Medium | Mobile rendering | Rebuilding attributed text on keyboard height changes and scanning each suffix of an indented line caused unnecessary main-thread work. Cached expressions, run-boundary matching and reuse of the existing text on height-only changes remove those costs. |
| Medium | Mobile preview | A fixed polling delay limited a split preview to roughly 1.7 requests a second. The scheduler now prioritizes changing images while keeping terminal updates, one in-flight request and a slower low-power interval. Check bandwidth, thermal behavior and frame presentation on physical devices and slower networks. |
| Medium | Browser tests | A hosted Mac produced no WebKit frame even with the app in front. Desktop fixtures now disable unrelated permissions, check focus and report which stage failed. YAM lays out the web view first and can encode on the CPU if the standard Core Image encoder fails. Tests still require actual JPEG bytes, interaction and a changed image. |

## What the measurements cover

- A controlled two-Blender test started a capture 150 ms before closing the neighboring panel. It failed on both baseline runs. The patched trial passed four consecutive runs. For 0.1.5 the signed build passed three runs in each order, with one capture request per check. The expanded test also verifies that a capture from an inactive native tab is refused. Separate checks confirm a background WebKit page in the requesting agent’s space still works. One remote test timed out waiting for foreground focus while the update harness was also running. Its isolated rerun passed. Keep focus-sensitive tests sequential.

- Mac previews 0.1.4 and 0.1.5 passed signature and checksum verification, an installation in a path with spaces, bundled session recovery, ten consecutive split and tab cycles, host selection, focus changes and WebKit control and capture. The published disk images and checksums matched the local artifacts. The updater harness accepted a valid update and refused a corrupted one. The release now removes build paths from debug maps and Rust diagnostics. The installer test checks both executables for the builder’s home directory.
- Mobile build 20 compiled for iOS 26.5, including the App Store configuration. The iPad Simulator exercised the picker, alerts, keyboard, reconnect and reset. Build 19 remains on the Duo. A 27.1 or newer device SDK is needed for full-screen support. The [Xcode requirements](https://developer.apple.com/xcode/system-requirements/) rule out the installed macOS 26.5.2 for that toolchain.
- Private GitHub Actions jobs for the latest changes stopped before runner allocation. GitHub reported an account billing or spending-limit issue. The local checks do not establish hosted CI success.

- The synthetic app changed a color marker 24 times. The independent screenshot observer measured median 1,152 ms and p95 1,443 ms until it saw the change. Thirty returns to the app tab had median 2,239 ms and p95 2,897 ms. These figures include a second screen capture and polling overhead. They cannot measure direct Blender input latency. File descriptors stayed at nine and attached resident memory moved from 121.5 to 121.8 MiB.
- An optimized Foundation benchmark ran three repetitions of trimming an indented line. With 16,384 leading spaces and three trailing spaces, mean time fell from 3.846 s to 2.34 ms. The test checks identical text. It excludes UIKit layout time.
- The TLS loopback test delivered twelve changing 104 KiB preview replies alongside a terminal in 1.19 s. This is a transport measurement with synthetic images. It excludes capture, network distance, decoding and display.
- The Mac mixed-host test ran a remote Linux command in /tmp, selected the local Mac for a second panel, verified separate output and checked remote session cleanup. The WebKit checks also ran from the remote adapter. The iPad Simulator UI test verified the actual request fields received by its synthetic Mac host. It did not control the remote Linux machine.

## Sustained use

| Test | Result | Limits |
| --- | --- | --- |
| Desktop, 2 hours | 180 rounds and 3,240 successful CLI calls. Every round split a new terminal, checked input and refocused the original. The test also opened and closed 45 editor tabs and 36 browser tabs. The same base terminal remained responsive through the final round. | This was an isolated development build. The final 0.1.5 development-signed and public binaries each passed a separate ten-round check with input isolation. |
| Mobile, 1 hour | 360 connection cycles and 2,880 preview requests, including 360 unchanged responses. The test host received 360 panel opens and 360 submissions. The client rejected an unshared host in every round and cleared the session state when suspended. | This used the mobile transport and session code with synthetic 104 KiB payloads over loopback. Test physical Wi-Fi, device rendering and battery separately. |

For the desktop run the median of the per-round CLI medians was 16.07 ms. The slowest successful call took 590.67 ms. There were also 384 unsuccessful readiness polls while terminal clients attached. All recovered within the polling window. These measurements include launching the CLI and exclude failed polls. They do not measure typing or viewport latency.

The desktop app's resident memory peaked at 151.3 MiB among the round samples. The median over the final hour was 80.4 MiB. At shutdown of the test panels it was 71.8 MiB. These are process snapshots, excluding child processes. A duplicate test launch correctly left the original workspace locked but showed a technical lock error. Directing users to the existing window would improve recovery.

The [test instructions](../README.md) include commands for repeating both runs. The released website at revision `9e35691` passed Pages deployment. Its HTML, 22 linked resources and byte-range responses for both films were verified against the local copies.

## Regression coverage and follow-up

| Subsystem | Automated evidence | Next verification |
| --- | --- | --- |
| Workspace and session service | Rust tests, Bash and Zsh recovery, saved editor state, terminal isolation, Codex, Claude Code and Pi conversation recovery using local model fixtures | Test power loss and a remote restart against a dedicated host. Never reboot a user's server for routine tests. |
| App panels | Two new Blender instances in one space, PID and window selection, independent immediate captures, resize, borrowed windows, relaunch, quit cancellation and close during launch | Record real input-to-presentation latency on multiple Mac models and investigate stalled ScreenCaptureKit streams. |
| Editors, review and tools | UTF-16 navigation, diagnostics, conflict protection, comment resolution, MCP capability checks and SSH browser control | Continue measuring large repositories and live rename operations. |
| Mobile | Pairing, rejection of wrong keys, revocation, reconnect, idle frames, long alerts, completion badges, transcript wrapping and hot-plugged destinations | Test the camera, folding, VoiceOver, large text, notification delivery and background transitions on hardware. |
| Themes and website | Signed Whisker Quest 8, isolated theme processes, combat checks, both film exports, theme switching, public byte ranges and rewind | Repeat public media checks whenever the site or screenshots change. |

The largest modules combine responsibilities. Separate command validation from layout mutations in the Rust workspace as new actions land. In the Mac app keep focus, capture lifetime and input ownership independently testable. In iOS keep the transport and refresh policy separate from the view hierarchy. Prefer targeted extractions backed by tests over a wholesale rewrite of the session and window code.
