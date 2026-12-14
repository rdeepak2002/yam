# YAM handoff

Build Yet Another (Agent) Multiplexer autonomously in ~/projects/yam. The full user brief is in ~/Documents/rdeepak2002/YAM/Yet Another (Agent) Multiplexer.md. This is the user's fully agent-built POC. They requested frequent autonomous pushes to the private rdeepak2002/yam repo without manual actions. Keep this file and README screenshots up to date as each feature lands. Never include real session data, secrets or private screens in examples.

The user has renamed the repository to `yam`. Keep the AI-generated disclosure first and the human verification checklist last in README.md. Stage files, run `python3 scripts/review.py`, then stage README.md before every commit. Never mark a human review based on AI activity. At the end audit module boundaries, clarity, test value, duplicated behavior, leaks, and slow or blocking work.

## Acceptance checklist

Preserve the entire brief across sessions. Keep unchecked items open until verified through their normal entry points. Capture behavior and evidence in the relevant architecture record or test. A model test alone only covers the model.

### Live applications and browser

- [ ] Follow [the window scenario checklist](docs/window-tests.md). The YAM split owns pane geometry. Do not let a native resize permanently change the layout. Test moving, minimizing and restoring YAM, hiding, Spaces, full screen, multiple monitors, native focus and tooltips. Exclude AutoFill helpers and use installed app icons across the picker, panes and tab strip.
- [x] Local and SSH agents can inspect their own space, tabs, focus and displayed subjects, open any installed application pane, reuse an existing live preview and show updates as they work. Do not reveal another space or transmit screen content by default.

- [ ] Automatically fit native sources on attach and resize, and restore window placement on release. Keep agent-opened windows behind YAM where possible without freezing frames or swallowing input. Verify moving YAM and switching spaces.
- [ ] Give focused apps their keyboard shortcuts by default. Offer a persistent global preference, a panel override and visible mouse controls to leave focus. Exercise click, right click, scroll, drag, modifiers, shortcuts and typing in live Blender and Chrome.

- [ ] Pick any already-running macOS app window and embed its interactive UI as a panel inside a space. Support mouse, drag, keyboard, focus, resize, hiding, switching tabs/spaces, reattachment and safe release back to the desktop. Preserve unsaved app state.
- [x] Verify specifically with **an existing Blender window**, its live viewport, input and current scene. Opening an external app or showing a static preview fails this test.
- [x] Pick **one already-open Chrome tab**, including a background tab among others. Embed that exact live tab with in-memory state, input, navigation and session intact. Verify by changing page state before attachment, interacting after attachment and releasing it without losing other tabs. Reloading its URL in another browser fails this test.
- [x] Independently provide a built-in browser pane with navigation, live web apps and local dev previews. Existing UIs should be usable directly without recreating them in mods.
- [x] Ask a local agent and an agent on SSH to "show me a preview of the web app". Each must open a sibling browser in its own space and tab, even when another space has focus. Render on this laptop. Forward the remote agent's loopback service securely, preserve URL paths, query strings, fragments, live reload and WebSockets, and release the tunnel on close. Verify the remote page actually renders.
- [x] Demonstrate a remote coding agent alongside a local browser or embedded Blender in the same tab. Each pane independently owns its host.

### Workspace and interaction

- [ ] Space titles follow the agent's work until explicitly named. Clearing a manual name restores automatic naming. Test background updates, restarts and multiple agents. No repeated tab and pane icons or stuck blue divider.

- [x] Show only detected live agents in Agents. Do not count idle shells, ordinary commands or stopped agents. Check manual agent launches and agent presets.

- [ ] Match JetBrains New UI styling **and** interaction conventions, tool windows, typography, density, keyboard navigation and focus. Compare real renderings, including narrow and Retina layouts.
- [ ] Multiple spaces with multiple tabs inside each. Create, switch, rename and close. Preserve focus and allow arbitrary nested splits in both directions, drag resizing and pane switching buttons.
- [ ] Hold Command to navigate spaces, Option to navigate tabs. Expose shortcuts and equivalent visible controls for pane switching.
- [x] A modifier on each normal new-space, new-tab and split shortcut opens a preset chooser (Codex, Claude, Pi, shell, custom command, etc.). Check both split directions.
- [x] A pane can host multiple Chrome tabs. The native + button should allow adding and changing tabs with no reconnect screen. Restore safe URL order and selection after YAM restarts. Check three-pane sizing and stacking with two separate Chrome panes.
- [x] Keep controls purposeful. The Spaces arrow collapses independently from selecting a space. Avoid duplicate titles, actions and bottom machine labels. Use a gear for per-pane settings. Follow live page titles until explicitly renamed.
- [ ] Quit YAM and close only applications, windows and specific Chrome tabs created by YAM. Preserve borrowed windows and unrelated tabs. Reopen projects and URLs from saved state. Respect unsaved changes and native prompts.
- [x] Every panel displays its machine label, including local panels.
- [ ] Auto-title sessions until a manual name is set. Preserve manual names across activity and restarts.
- [x] Notify when an agent needs a response. Show which agents need attention across all spaces and navigate directly to them.

### Terminals, remote machines and recovery

- [x] Persist individual shell history and scrollback without replaying commands. Exercise terminal Neovim sessions including files, splits, tabs, cursor, modified text and safe recovery after loss of process state.
- [ ] Restore the last WebKit page, including navigation from the original address, history and scroll where possible. Reopen Chrome by URL if the live tab is gone. Keep native panes alive while their YAM pane exists. Persist structured app launches including Blender project paths. Do not discard a pane when the app exits.

- [x] Native GPU rendering with actual Ghostty terminal surfaces. Exercise keyboard, clipboard, scrollback, resize, focus and interactive full-screen programs.
- [x] Agent-agnostic terminals handle arbitrary commands, shells and harnesses. Exercise Codex, Claude and Pi and provide configurable launch/resume commands for other harnesses.
- [x] Connect remote machines via SSH. Mix different hosts in one workspace. Reconnect after lost network/SSH.
- [ ] Show per-pane loading, connection, retry and error status with concrete recovery actions. Show which remote machine is pending when SSH is unavailable or rebooting. Make browser, window, file, review and editor loading states equally clear.
- [ ] Persist the whole layout, proportions, titles, cwd and machine per pane. Reopen after app quit, crash, update and Mac restart. Reattach surviving processes by stable ID.
- [x] Recover after the host or work machine restarts and the underlying process is gone. Verify the right conversation resumes in each local and remote pane, including simultaneous sessions from the same cwd. Exercise every supported harness and custom resume adapter.
- [x] User explicitly requested a **real reboot of the Hermes EC2 machine** plus closing and reopening YAM. Check for unrelated active work first. Record boot ID, per-agent conversation IDs and unique context, verify a new boot ID and automatic recovery of those same conversations through the GUI. Clean all remote fixtures. A tmux kill is only a preliminary test.
- [x] Do **not** restart this laptop. Simulate a cold local start by removing only test process state, then reload disk state and verify layout, cwd and session identities. Report this separately from a real machine reboot.
- [x] Agent-customizable AGENTS.md instructions injected into harnesses. The agent can create panes, tabs and spaces and interact with YAM through a documented CLI.
- [x] Follow shell cwd and explicit agent project changes. Test starting at home, creating a new project and pointing Files, Changes, editor and review at the new location on the correct host.

### Developer tools, extensions and delivery

- [x] Verify the expandable editor project tree and Open Folder, ⌘⇧F and ⌘⇧O on Mac and SSH. Check indent and unindent across lines, undo and redo, save, project tooltips and custom editor arguments. Match GitHub's Files changed view, including split and unified patch layout and whitespace control.
- [ ] Check Option tab hints with a real keyboard and the left mouse behavior in Ghostty.
- [ ] Once the whole app is done the user permits making the renamed repository public. Verify history, documentation, captures and artifacts are safe to publish first. Enable GitHub Pages and link from the repo and docs. Include the favicon and showcase feature differences.

- [x] Require an explicit decision on untested macOS versions, with a red Continue anyway button and an optional version-specific acknowledgement. Explain the risk in plain language. Check only the permissions the user selected. See [05](docs/architecture/05-permissions.md).
- [ ] Restore the correct space, tab, focus, layout, sidebar and zoom cleanly. Avoid jumpy window resizing and repeated refreshes.
- [ ] Support Safari, Firefox and Arc browser panes where possible. Verify which browsers can restore tabs, URLs and whole windows on actual installations.
- [ ] After onboarding explain optional grants, allow individual opt-outs and wait only for enabled features. Check first run, denied, revoked, already granted, relaunch, and Chrome Automation when Chrome is installed.

- [x] Verify syntax highlighting, editor color schemes and ANSI, 256-color and truecolor terminal output on dark and light backgrounds. When zoomed keep a single tab bar with Restore split.

- [x] Built-in project explorer and editor with JetBrains-level code navigation and IntelliSense. Check project search, definitions, references, completion, diagnostics, editing and saving.
- [x] GitHub-style pre-commit review. Verify patch fidelity, changed files, additions/deletions and review progress for working tree, staged and new files before commit.
- [x] Python mods for behavior and layout. Customize the whole UI, including rich themes and dynamic scenes like github.com/rdeepak2002/herdr-whisker-quest.
- [x] Keep IntelliJ as the default with dark, light and system appearance. Include a distinct VS Code UI theme. Let users author similarly powerful animated custom themes. Evaluate RustPython for the scripting runtime.
- [x] Persist Settings defaults. Choose WebKit or the user's installed Google Chrome for browser panels, including agent previews. Open and embed a real Chrome tab. Support built-in editor or a custom executable and arguments such as nvim and . on the correct machine.
- [x] Functional mobile app with access to the desktop workspace and agent interaction. Test pairing and reconnection.
- [x] Provide a packaged drag-to-Applications installer with bundled runtime dependencies. Test clean installation and document permissions.
- [x] Automatic updates without manual reinstall. Verify the upgrade path, recovery on failure and session preservation.
- [ ] Efficient native app with Rust-first dependencies where practical. Use current stable Rust and up-to-date compatible dependencies. Profile, optimize and check UI for artifacts after feature work.
- [x] Maintain per-feature decisions and GitHub-rendered Mermaid diagrams under docs/architecture.
- [ ] After completing all application work, create a GitHub Pages showcase for all features. Default to light appearance, include a manual light and dark switch, and use matching real screenshots and GIFs for each theme. Keep demo and personal data separate.
- [ ] Push frequently, update README with real screenshots and usage, keep this handoff current. Run, interact, inspect, fix and repeat. Remove every remote fixture and temporary file after testing.
- [x] README title must expand YAM to Yet Another (Agent) Multiplexer. Gallery should show the unique features, including an interactive Blender panel and a real attached Chrome tab. A single pane uses the tab row for its title and controls so "Terminal" does not appear twice above its content.

- [x] Support drag reordering of tabs in the tab strip and Spaces tree, moving spaces with their contents, and right-click tab rename and close in either view. Preserve selection, alerts, order and shortcut numbering.
- [x] Open Machines, Notifications and Shortcuts as sections of Settings, preserving Spaces. Show one file list for Changes and reuse the same review from the toolbar and keyboard.
- [x] Whisker Quest replaced Skyport with the original sprites, agent reactions and working Camp, Explore and Travel controls. Capture the final light and dark recordings with the other media.

- [x] First launch shows an animated welcome, preferences and optional copy-only Herdr migration prompt before system access checks. Users can also find the prompt in General.
- [x] The panel selector defaults to Terminal. Keyboard navigation, ordering, default type, switching a terminal to a browser without losing the terminal and separate space and panel close settings are implemented. Confirmed in an isolated profile on macOS.

### Follow-up acceptance gates

Keep the goal open while any implementation or verification work remains. Update this list with evidence as tests finish. Do not replace the user’s current test builds or overwrite drafts.

- [x] New browser tabs select the URL field, including Chrome's own New Tab pages when possible. Preserve typed addresses, existing tabs, explicit agent previews and restored pages. Verified address selection on a custom local start page in Chrome and WebKit. Default Chrome focus now keeps a test menu open through its second click. Check extension-specific New Tab behavior separately.
- [ ] Tell a concrete story on the site with premium typography, smooth transitions, keyboard access and real evidence. Lead with a persistent workspace your agents can build around you. Open on Blender. Switch to Interview Prep with a GPT tutorial beside an original attention implementation and tests. Show a separate agent building a fictional budget in Google Sheets using its own integration and displaying the sheet in YAM. Hide account details and document IDs. Show remote previews, recovery and a GitHub-style diff with agent-visible comments. Demonstrate swapping the built-in editor for Neovim, Vim keys, themes, browser settings and customizable panels. Keep the desktop and phone connected to the same project in the film.

- [x] Animated welcome, preferences (IntelliJ Light, WebKit, Google or Chrome's New Tab page, default selector, built-in or terminal editor with an nvim . example), optional [Herdr prompt](docs/migrate-herdr.md), then permissions. The optional prompt copies supported agent sessions by forking, never edits Herdr and reports limitations. Do not migrate live sessions without a separate request.
- [x] Number the choices by current order and launch with a single displayed key. Terminal first on a clean profile. Arrows, J/K, Return, More Presets, editor, browser, installed agents, app/tab attachment when enabled and Changes (Diff). Reordered Browser to the first position in a test profile only. Verify filtering and numbering again on SSH.
- [x] Show the globe in a terminal header. Switch to a browser without killing the shell. Ship Ctrl-independent ⌘[ and ⌘] navigation and group shortcut hints in Settings. Panel/tab close prompts off by default, separate whole-space confirmation on, dirty-file protection, ⇧⌘R rename and ⇧⌘W close space. Verified both navigation directions and closing the panel separately.
- [ ] Each grant optional, prominent explanation of feature loss, Settings to reconfigure. Avoid Chrome background launch and native API calls when disabled. Pause incompatible restored panes, hide disabled commands and block agent requests. Verify on local and remote agents and check inspection and injected instructions. In a separate masked profile tested no grants, WebKit available, Blender and Chrome blocked and no attachment option.
- [ ] Show only installed preset executables based on the actual local or SSH host. Add per-agent Settings for quoted launch arguments with clear risks. Default empty. Test new, already running and resumed sessions, quoted values, invalid quotes and absent executables. Do not enable approval bypass in tests. Local and SSH driver tests passed for all three adapters with argument probes, including malformed input, missing commands and resume IDs.
- [ ] Automatic file and project tree watching locally and on SSH. Reload clean edits with cursor and scroll preservation. Warn on dirty conflicts without losing work. Show the tree from a folder button in the editor. Check new editor header and gutter at narrow widths. Run syntax coloring and error underlining on the live buffer with project trust.
- [x] Add optional Vim mode to the built-in editor and support custom mappings safely. Document supported keys and limitations. Test normal/insert, navigation, edit, undo/redo and custom bindings.
- [x] GitHub-style diff comments including exact file and line, additions and deletions, persisted review state, stale lines, same-space local/SSH agent inspection and injected instructions. Keep comments local to YAM. Verified both sides, stale refusal, resolution, restart and inspect. The browser tool also opens HTTPS documents from local and SSH sessions with no tunnel.
- [ ] Browser recovery must retain the latest visited page including query and hash on quit and reopen. WebKit was tested with a live link after Google loaded. Repeat after rapid tab switching in installed browsers. Synthetic Chrome Settings test now reports open then selected. Restored query and fragment verified after quitting the QA build. Check Arc after installing it via Homebrew, without changing account or browser settings.
- [x] Put Whisker Quest in its own public repository, reusing original cat art, animations and scene ideas. Automatic latest compatible GitHub theme refresh on launch with offline fallback and integrity checks. Keep updater separate from isolated theme execution. Test filesystem and network denial, malformed updates and animations before calling this secure. Document how to author, publish and install a theme. Verified local fallback and GitHub package equality with tests/themes.py --online. Tested denied file opens and socket connections in the sandbox separately from the syntax allowlist. See [theme guide](docs/themes.md).
- [x] Show the Blender split example on the animated welcome screen. Verified the image in a fresh isolated profile. Replace the interim image during the final capture pass.
- [x] Match the two stock Herdr sounds and timing. Verified SHA-256 against installed MP3s. Focused completion stayed silent, focused request and unfocused completion both started NSSound playback. Preserve independent mute and notification preferences.
- [ ] Keep Spaces for spaces, tabs and agent activity at all times. The file tree and changed-file list belong to the editor and review panes. Verified ⌘⇧E retained Spaces and attention on screen. Check selection at narrow widths.
- [ ] Profile the release build with CPU samples and flame graphs. Compare idle, typing, resize, live panels and restore on the same workload, measure memory and responsiveness, optimize and repeat. Publish measurements, sanitized graphs and reproduction instructions.
- [ ] Mobile should feel like YAM at phone scale. Check regular phone portrait, folded phone, unfolded Duo portrait and landscape. Vary visible information with width, preserve selection and input on rotation and enforce view-only access. This Mac has Xcode 26.6 and iOS 26.5, with no paired Duo. Distinguish size previews, simulator and physical device results.
- [x] The user chose Sweet potato provisionally. Keep docs/yam.svg as the master mark and run xcrun swift scripts/icon.swift --ios after changes. Keep the website download working and accurately label signing and release status.
- [x] Vim tree navigation with keyboard focus, parent/child actions, relative row numbers, counts such as 5j and absolute jumps. Verified locally and on Hermes. Rapid ⌃N then 3G selected the exact third file-tree row after asynchronous expansion.
- [ ] Replace clickable gallery tabs with a click-to-play product film, no scroll hijacking or autoplay. Use original music, timed cuts and clean device transitions inspired by the pacing of the Apple Duo spot. Show ⌘2, ⌥2 and ⌘] in sync with actual space, tab and pane switches. Check frames, mix and browser playback. Begin with a MacBook Pro and a real Blender split, Spaces sidebar expanded and several related tabs visible. Switch projects to demonstrate browser and agent control, remote recovery, editing, review and themes. Close the laptop, bring a portrait phone into view, unfold to iPhone Duo landscape and continue the same work. Include an accessible reduced-motion sequence, mobile layout and light and dark media. Use original device geometry for motion. Avoid publishing restricted marketing art.
- [ ] Only AFTER implementation, compose fresh, polished paired light/dark screenshots and GIFs for the README, onboarding and website. Each space must have a specific project with related tab names, actual commands, preview URLs, diff, editor files and visible Blender scene. Show all distinct features with demo-only data. No private titles, real accounts, prompts, unrelated projects or file paths. Recheck every image at full size before publication.
- [ ] Keep GitHub Pages light by default until explicitly changed, with correct matching images and GIFs. Review the actual site, accessibility and mobile layout. Perform the final release and history audit before publishing YAM. Recheck the public URL, repository links and theme guide after deployment.

## Current state

- Main development is in ~/projects/yam. Run `bash scripts/build.sh`. Use an isolated YAM_HOME, a separate app identity and test documents for live checks. Keep existing user sessions and the development builds intact. Do not restart the Mac or reset TCC permissions. Only close fixtures whose ownership and current use you have verified.
- [Live windows](docs/window-tests.md) include Blender 5.0.1 and input probes. The saved drum machine reopens in the correct split. Both directions of a rapid drag worked, with the same position after the return. The active window received frame keys, and the terminal received typing. See [native app limitations](docs/architecture/02-embedding.md). Document any remaining hardware-dependent checks separately.
- [Recovery](docs/architecture/03-sessions.md) includes a verified Hermes EC2 reboot, Mac app restart during the outage, recovery of two distinct remote conversations, and isolated local process loss for three agents. SSH ports, test services, sessions and folders were removed. [Shell and Neovim recovery](docs/architecture/06-terminal-recovery.md) passed locally and via SSH. The Mac stayed on.
- Verified live agent detection, remote Codex and local Claude MCP previews and scoped inspection. A fresh local Codex preset signaled an approval request, jumped to the right pane and opened a live WebKit preview after approval. Verified turn completion for Codex, Claude and Pi and separate sound and notification controls. Chrome preserved its active route through reconnect, including a multiple-tab window, plus a second pane with different tabs. Safari and Firefox restored URLs. Arc is now installed. Verify first run separately. WebKit restored the metrics route after a forced QA exit. Chrome and WebKit passed loopback live reload over SSH.
- Fresh startup through the Herdr step left the workspace absent. The simulated denied build saved only settings, with no workspace or socket. Real authorized startup and separate revoked and relaunch state tests passed. A clean OS test still needs another machine.
- The old development profile contained local and remote reviews with identical labels. New versions label them with project and host, and reuse a single review per root within a space. Six concurrent requests produced one ID. Verified split/unified patches, expanded context, filtered whitespace and review freshness on SSH. [Project tools](docs/architecture/07-projects.md) and [Rust code intelligence](docs/architecture/09-language-tools.md) include local and remote search, native navigation, code completion and editor shortcuts.
- [Appearance](docs/architecture/08-appearance.md) preserves the running terminal and edits. Light and dark IntelliJ and VS Code styles work. Selection survived mouse release and copied to an editor. Neovim received mouse clicks and drag. All preset shortcuts and Option-3 worked. A standalone hardware modifier hold is unavailable through Computer Use.
- [Python themes](docs/themes.md) passed the digest and interactive animation tests. [iOS Simulator](docs/architecture/10-mobile.md) paired via the Mac QR payload, retained the key, sent commands, respected read-only mode and received alerts. No physical device test. Sharing is off.
- [Delivery](docs/architecture/11-delivery.md) covers clean DMG install with no Homebrew runtime, session preservation and a signed Sparkle test upgrade with corrupt-download rejection. Local ad-hoc signing only. No Developer ID or notarization. Do not publish the test installer as a trusted build. Rebuild the DMG after app changes.
- Next steps include lifecycle and shortcut tests, gallery, profiling, final release audit and GitHub Pages. Keep private until the completed app, Git history and publishable media have been checked. The temporary Soundstage sibling project and Pulse.blend are for demo captures only. Preserve any documents the user starts editing.
