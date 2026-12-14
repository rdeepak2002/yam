# YAM handoff

Build Yet Another (Agent) Multiplexer autonomously in ~/projects/yam. The full user brief is in ~/Documents/rdeepak2002/YAM/Yet Another (Agent) Multiplexer.md. This is the user's fully agent-built POC. They requested frequent autonomous pushes to the private rdeepak2002/yam repo without manual actions. Keep this file and README screenshots up to date as each feature lands. Never include real session data, secrets or private screens in examples.

The user has renamed the repository to `yam`. Keep the AI-generated disclosure first and the human verification checklist last in README.md. Stage files, run `python3 scripts/review.py`, then stage README.md before every commit. Never mark a human review based on AI activity. At the end audit module boundaries, clarity, test value, duplicated behavior, leaks, and slow or blocking work.

## Acceptance checklist

Preserve the entire brief across sessions. Keep unchecked items open until verified through their normal entry points. Capture behavior and evidence in the relevant architecture record or test. A model test alone only covers the model.

### Live applications and browser

- [ ] Follow [the window scenario checklist](docs/window-tests.md). The YAM split owns pane geometry. Do not let a native resize permanently change the layout. Test moving, minimizing and restoring YAM, hiding, Spaces, full screen, multiple monitors, native focus and tooltips. Exclude AutoFill helpers and use installed app icons across the picker, panes and tab strip.
- [ ] Local and SSH agents can inspect their own space, tabs, focus and displayed subjects, open any installed application pane, reuse an existing live preview and show updates as they work. Do not reveal another space or transmit screen content by default.

- [ ] Automatically fit native sources on attach and resize, and restore window placement on release. Keep agent-opened windows behind YAM where possible without freezing frames or swallowing input. Verify moving YAM and switching spaces.
- [ ] Give focused apps their keyboard shortcuts by default. Offer a persistent global preference, a panel override and visible mouse controls to leave focus. Exercise click, right click, scroll, drag, modifiers, shortcuts and typing in live Blender and Chrome.

- [ ] Pick any already-running macOS app window and embed its interactive UI as a panel inside a space. Support mouse, drag, keyboard, focus, resize, hiding, switching tabs/spaces, reattachment and safe release back to the desktop. Preserve unsaved app state.
- [ ] Verify specifically with **an existing Blender window**, its live viewport, input and current scene. Opening an external app or showing a static preview fails this test.
- [x] Pick **one already-open Chrome tab**, including a background tab among others. Embed that exact live tab with in-memory state, input, navigation and session intact. Verify by changing page state before attachment, interacting after attachment and releasing it without losing other tabs. Reloading its URL in another browser fails this test.
- [x] Independently provide a built-in browser pane with navigation, live web apps and local dev previews. Existing UIs should be usable directly without recreating them in mods.
- [x] Ask a local agent and an agent on SSH to "show me a preview of the web app". Each must open a sibling browser in its own space and tab, even when another space has focus. Render on this laptop. Forward the remote agent's loopback service securely, preserve URL paths, query strings, fragments, live reload and WebSockets, and release the tunnel on close. Verify the remote page actually renders.
- [x] Demonstrate a remote coding agent alongside a local browser or embedded Blender in the same tab. Each pane independently owns its host.

### Workspace and interaction

- [ ] Space titles follow the agent's work until explicitly named. Clearing a manual name restores automatic naming. Test background updates, restarts and multiple agents. No repeated tab and pane icons or stuck blue divider.

- [ ] Show only detected live agents in Agents. Do not count idle shells, ordinary commands or stopped agents. Check manual agent launches and agent presets.

- [ ] Match JetBrains New UI styling **and** interaction conventions, tool windows, typography, density, keyboard navigation and focus. Compare real renderings, including narrow and Retina layouts.
- [ ] Multiple spaces with multiple tabs inside each. Create, switch, rename and close. Preserve focus and allow arbitrary nested splits in both directions, drag resizing and pane switching buttons.
- [ ] Hold Command to navigate spaces, Option to navigate tabs. Expose shortcuts and equivalent visible controls for pane switching.
- [x] A modifier on each normal new-space, new-tab and split shortcut opens a preset chooser (Codex, Claude, Pi, shell, custom command, etc.). Check both split directions.
- [x] A pane can host multiple Chrome tabs. The native + button should allow adding and changing tabs with no reconnect screen. Restore safe URL order and selection after YAM restarts. Check three-pane sizing and stacking with two separate Chrome panes.
- [ ] Keep controls purposeful. The Spaces arrow collapses independently from selecting a space. Avoid duplicate titles, actions and bottom machine labels. Use a gear for per-pane settings. Follow live page titles until explicitly renamed.
- [ ] Quit YAM and close only applications, windows and specific Chrome tabs created by YAM. Preserve borrowed windows and unrelated tabs. Reopen projects and URLs from saved state. Respect unsaved changes and native prompts.
- [ ] Every panel displays its machine label, including local panels.
- [ ] Auto-title sessions until a manual name is set. Preserve manual names across activity and restarts.
- [ ] Notify when an agent needs a response. Show which agents need attention across all spaces and navigate directly to them.

### Terminals, remote machines and recovery

- [x] Persist individual shell history and scrollback without replaying commands. Exercise terminal Neovim sessions including files, splits, tabs, cursor, modified text and safe recovery after loss of process state.
- [ ] Restore the last WebKit page, including navigation from the original address, history and scroll where possible. Reopen Chrome by URL if the live tab is gone. Keep native panes alive while their YAM pane exists. Persist structured app launches including Blender project paths. Do not discard a pane when the app exits.

- [ ] Native GPU rendering with actual Ghostty terminal surfaces. Exercise keyboard, clipboard, scrollback, resize, focus and interactive full-screen programs.
- [ ] Agent-agnostic terminals handle arbitrary commands, shells and harnesses. Exercise Codex, Claude and Pi and provide configurable launch/resume commands for other harnesses.
- [ ] Connect remote machines via SSH. Mix different hosts in one workspace. Reconnect after lost network/SSH.
- [ ] Show per-pane loading, connection, retry and error status with concrete recovery actions. Show which remote machine is pending when SSH is unavailable or rebooting. Make browser, window, file, review and editor loading states equally clear.
- [ ] Persist the whole layout, proportions, titles, cwd and machine per pane. Reopen after app quit, crash, update and Mac restart. Reattach surviving processes by stable ID.
- [ ] Recover after the host or work machine restarts and the underlying process is gone. Verify the right conversation resumes in each local and remote pane, including simultaneous sessions from the same cwd. Exercise every supported harness and custom resume adapter.
- [x] User explicitly requested a **real reboot of the Hermes EC2 machine** plus closing and reopening YAM. Check for unrelated active work first. Record boot ID, per-agent conversation IDs and unique context, verify a new boot ID and automatic recovery of those same conversations through the GUI. Clean all remote fixtures. A tmux kill is only a preliminary test.
- [ ] Do **not** restart this laptop. Simulate a cold local start by removing only test process state, then reload disk state and verify layout, cwd and session identities. Report this separately from a real machine reboot.
- [ ] Agent-customizable AGENTS.md instructions injected into harnesses. The agent can create panes, tabs and spaces and interact with YAM through a documented CLI.
- [ ] Follow shell cwd and explicit agent project changes. Test starting at home, creating a new project and pointing Files, Changes, editor and review at the new location on the correct host.

### Developer tools, extensions and delivery

- [x] Verify the expandable editor project tree and Open Folder, ⌘⇧F and ⌘⇧O on Mac and SSH. Check indent and unindent across lines, undo and redo, save, project tooltips and custom editor arguments. Match GitHub's Files changed view, including split and unified patch layout and whitespace control.
- [ ] Check Option tab hints with a real keyboard and the left mouse behavior in Ghostty. Verify separate notifications and sound toggles, action and completion alerts, and navigation to the requesting session.
- [ ] Once the whole app is done the user permits making the renamed repository public. Verify history, documentation, captures and artifacts are safe to publish first. Enable GitHub Pages and link from the repo and docs. Include the favicon and showcase feature differences.

- [x] Require an explicit decision on untested macOS versions, with a red Continue anyway button and an optional version-specific acknowledgement. Explain the risk in plain language. Keep access requirements mandatory. See [05](docs/architecture/05-permissions.md).
- [ ] Restore the correct space, tab, focus, layout, sidebar and zoom cleanly. Avoid jumpy window resizing and repeated refreshes.
- [ ] Support Safari, Firefox and Arc browser panes where possible. Verify which browsers can restore tabs, URLs and whole windows on actual installations.
- [ ] Startup must explain and request every necessary macOS permission and keep the workspace offline until confirmed. Check first run, denied, revoked, already granted, relaunch, and Chrome Automation when Chrome is installed.

- [ ] Verify syntax highlighting, editor color schemes and ANSI, 256-color and truecolor terminal output on dark and light backgrounds. When zoomed keep a single tab bar with Restore split.

- [x] Built-in project explorer and editor with JetBrains-level code navigation and IntelliSense. Check project search, definitions, references, completion, diagnostics, editing and saving.
- [x] GitHub-style pre-commit review. Verify patch fidelity, changed files, additions/deletions and review progress for working tree, staged and new files before commit.
- [x] Python mods for behavior and layout. Customize the whole UI, including rich themes and dynamic scenes like github.com/rdeepak2002/herdr-whisker-quest.
- [x] Keep IntelliJ as the default with dark, light and system appearance. Include a distinct VS Code UI theme. Let users author similarly powerful animated custom themes. Evaluate RustPython for the scripting runtime.
- [ ] Persist Settings defaults. Choose WebKit or the user's installed Google Chrome for browser panels, including agent previews. Open and embed a real Chrome tab. Support built-in editor or a custom executable and arguments such as nvim and . on the correct machine.
- [x] Functional mobile app with access to the desktop workspace and agent interaction. Test pairing and reconnection.
- [x] Provide a packaged drag-to-Applications installer with bundled runtime dependencies. Test clean installation and document permissions.
- [ ] Automatic updates without manual reinstall. Verify the upgrade path, recovery on failure and session preservation.
- [ ] Efficient native app with Rust-first dependencies where practical. Use current stable Rust and up-to-date compatible dependencies. Profile, optimize and check UI for artifacts after feature work.
- [ ] Maintain per-feature decisions and GitHub-rendered Mermaid diagrams under docs/architecture.
- [ ] After completing all application work, create a GitHub Pages showcase for all features. Default to system appearance, include a manual light and dark switch, and use matching real screenshots and GIFs for each theme. Keep demo and personal data separate.
- [ ] Push frequently, update README with real screenshots and usage, keep this handoff current. Run, interact, inspect, fix and repeat. Remove every remote fixture and temporary file after testing.
- [ ] README title must expand YAM to Yet Another (Agent) Multiplexer. Gallery should show the unique features, including an interactive Blender panel and a real attached Chrome tab. A single pane uses the tab row for its title and controls so "Terminal" does not appear twice above its content.

## Current state

The bundled 69 MB Mac release passed a clean DMG install, PTY reattachment, cold resume and strict signature verification. The Sparkle probe rejected a corrupt update and installed and relaunched a valid one. See [11](docs/architecture/11-delivery.md). Local ad-hoc signing only. No Developer ID identity or notarization. A production feed needs the publisher's Keychain authorization. Do not publish the initial test installer as a trusted build. Rebuild the final local DMG after subsequent changes. iOS release build with the new app icon also passed.

Tested iOS 26.5 Simulator on loopback with a real QR decoded by Vision. Keychain restore, terminal input, alerts, view-only mode, revocation and retry worked. See [10](docs/architecture/10-mobile.md) and the light and dark phone captures. No physical device test. The simulator is shut down and sharing is off.

Verified animated Python scenes and theme change detection. Used the native Express train action in Skyport, checked restored style, switched between light and dark and recorded both six-second GIFs in docs/gallery. See docs/themes.md. Theme runs in a separate CPython process. Art and example code are original. Temporary generated Soundstage sibling project supports the remaining demo captures. Remove only this demo after the gallery is done.

Verified the built-in editor with real Rust analysis, cross-file references and definitions, hover, completion, syntax problems on unsaved code and keyboard navigation. Verified cursor, selection and Undo across tabs and selection after app restart. See [09](docs/architecture/09-language-tools.md). The Hermes project and test tmux directory are removed. A missing remote analyzer displayed the expected hint. The old app had both remote and local review tabs with the same name. New builds name the project and host and suppress actual duplicates. Preserve the older running development profile and all user work.

Verified selection survives release at a prompt, copied to an editor with ⌘C and ⌘V, then undid the paste. Neovim with mouse enabled received an ordinary click on line 9 and a drag into line 10 in Visual mode. Option-3 navigated correctly. Computer Use cannot hold a standalone modifier. All four preset shortcuts opened their own sheet and escaped cleanly. Local and SSH sessions passed.

IntelliJ System, light and dark and separate VS Code light and dark applied without changing the live shell PID or losing edits. Multi-line indent, unindent, undo and redo passed on the Mac. See [08](docs/architecture/08-appearance.md). Confirmed tmux cancels left-drag selection on mouse-up. Check Ghostty native selection after fixing it.

Verified split/unified Git rendering, expanded context, filter and collapse, whitespace suppression and staged review tracking on Hermes. The parser test, local and remote project tests passed. See [07](docs/architecture/07-projects.md). Capture both themes in the final gallery.

Repeated review requests are serialized in Rust. Verified on an old duplicate pair after a QA restart and six simultaneous SSH project requests. The selected review ID survived. Keep named tabs and split layouts during migration.

The temporary old-name symlink has been removed. Verified the saved Hermes machine, connection test, title bar controls, configured WebKit start page, ⌘⇧O, ⌘⇧F, line 19 jump and remote ⌘S on the actual host. Remote ⌘Z, ⇧⌘Z, Tab and ⇧Tab changed the dirty state as expected. The edit survived app relaunch. Opening Changes twice on that project reused one named tab. Google Drive’s hidden helper was reproduced. The follow-up build showed a source replacement button, defaulted to Chrome Tabs and listed zero hidden Google Drive windows. Verified banner navigation, sound playback, mute and disable settings. Next verify multi-line edits, diff styling and other checklist items.

Private repo renamed to rdeepak2002/yam. New Files, Changes, code editor, command-line editor defaults, project search, tab hints and notification settings are being tested. The user interacted with both dev builds, so avoid closing their work. Verified Files followed a project change from home locally and on SSH. The built-in editor restored an unsaved draft, ⌘S saved it and the Rust fixture still passed. Checked Neovim directory and file launches, a viewed patch surviving restart and a modified patch refusing a stale check. Remote ⌘⇧O located src/mixer.rs, opened its contents with syntax colors and highlighted it in the expanded source tree. See [07](docs/architecture/07-projects.md). Remote save UI, undo retest and the rest of the acceptance checklist remain.

Local and SSH session tests passed again with the panel tool, cwd update, duplicate editor suppression, targeted request acknowledgements and cleanup. The SSH agent can now open an editor or review directly without a second inspection. Verify the new native views on both hosts.

The Files and Git service passes `tests/project.py` locally and via `--ssh hermes-test`. See [07](docs/architecture/07-projects.md). Wire up native editor, review, navigation and settings next. Test those through the UI before checking off requirements.

The compatibility warning now names the untested macOS version. Verified in the simulated setup UI that accepting it hides the warning and leaves the workspace offline with missing permissions. Replaced docs/startup.png. Safari and Firefox windows disappeared when their respective panes closed.

Browser defaults now include Safari, Firefox and Arc. Safari and Firefox passed interactive navigation and URL restore with both installed browsers in the same workspace. Arc was absent. See [02](docs/architecture/02-embedding.md) and docs/safari-firefox.png. Check extra tabs, Firefox resize handling and Safari SSH reconnect. Next build Files, Changes, editor and review, plus editor settings, themes, delivery and mobile. Keep final site work until application and media are ready.

The existing Chrome tab test passed with unsaved state and two-way interaction. See [02](docs/architecture/02-embedding.md). Browser defaults now include installed Chrome. Verified the dedicated SSH preview, live reload and navigation across restart. Remote process, port, session and folder cleaned. Calculator closed and restored in its original pane and then closed on pane removal. Chrome mixed and cold two-tab restores passed with session identity and tab order checks. The 1596 × 810 test frame was stable across relaunch with a terminal, two independent Chrome windows and three tabs. Run the group tests and check [window results](docs/window-tests.md). Remaining lifecycle checks include dialogs, manually opened documents and other browsers. Removed the duplicated bottom status row, separated the space arrow from selection, verified collapse and expansion, switched app menus to a gear and corrected fixed pane names. Ten Rust tests, Clippy and two MCP tests pass.

December 13 verification in [03](docs/architecture/03-sessions.md) covered cold local Codex, Claude and Pi and a real Hermes EC2 reboot with both Codex and Claude running. Unique phrases recalled after reopening the Mac QA app. Foreground groups correctly identified five agents and excluded the plain terminal. Local Claude and remote Codex opened interactive previews via the new MCP tools with one-time approval. Verified WebSocket reload, navigation over SSH and restoration with a new tunnel and the original URL. Cleaned both remote project folders, agents, preview servers, directories and forwarding ports. A separate local Codex attempt stalled and was interrupted. Check it again with a fresh preset. Next work includes settings, the editor, review, themes, mobile, releases and window scenarios.

Local zsh and Hermes bash recovered colored scrollback and history without replaying commands. Both Neovim tests passed, with and without local init. The native QA app restored two unsaved buffers in a fresh editor after terminating the test editor and tmux. The background shell reattached while the browser tab stayed active. See [limits](docs/architecture/06-terminal-recovery.md). No laptop restart.

WebKit restored /details?view=live#metrics after navigating away from /status?view=live#host, terminating the QA process and relaunching. The page itself confirmed the restored location. Verify SSH navigation, browser history and other persistence cases separately. Permission testing covered a real authorized launch and a simulated denial with all three explanations. The denied test profile stayed empty, without even a control socket. AccessTests covers partial, revoked and relaunch states. Real macOS prompts and change of grants still need a clean test machine. Do not reset a user’s grants.

The expanded local and Hermes PTY tests verified scoped inspection, agent app requests, shell persistence, custom recovery and cleanup. Calculator relaunched under the same pane ID after killing only the test Calculator process. Its fixed-size view was centered at 230 × 408 pt and accepted the sequence 89 + 1 = 90. Verify window order with tests/WindowOrder.swift, including immediately after mouse-up. Keep the user's interactive YAM-Dev profile separate from YAM_DEVELOPMENT=qa.

The AppKit host supports ScreenCaptureKit window panes and a Chrome tab chooser. With an isolated YAM-Dev profile, a native input probe verified down, drag, up, right click and wheel coordinates. In Blender 5.0.1 a tool click, transform, Command-Z undo and frame selection changed scene state. The new divider changed 0.36 to 0.2988 and Blender resized to 710 pt. Further verify native focus, hardware cursor grabs, per-pane overrides, duplicate Chrome tabs and the lifecycle matrix. Use Settings for auto-fit and shortcut defaults. The Agents list now uses observed processes. Verify each harness. Local and SSH session tests passed again after adding connection events. Finish with a maintainability pass, eliminate duplication and recheck all workflows.

Xcode 26.6 with Metal compiler, project Rust 1.100.1, tmux 3.4, Codex, Claude and Pi. The authorized SSH target hermes-test has tmux, python3, git, Codex and Claude in a login shell. Use isolated fixtures. Leave existing user sessions and services alone. Ghostty 1.4.0 compiled from source.

Build with `bash scripts/build.sh`. Run `YAM_HOME=/tmp/your-unique-directory YAM_PRINT_WINDOW=1 dist/YAM.app/Contents/MacOS/YAM` for isolated desktop checks. CLI lives in Contents/Helpers to avoid a macOS case-insensitive binary collision. Tested native keyboard input, Option-1, Ghostty rendering and local and remote preview requests. In the Hermes run the matching sibling pane fetched the route, preserved query/fragment, and its button returned HTTP 200 over the tunnel. Verified remote PID, tmux, test directory and forwarding listener disappeared on close. Screenshot in docs/ssh-preview.png. Verify keyboard focus after remount and the remaining checklist.
