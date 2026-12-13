# YAM handoff

Build Yet Another (Agent) Multiplexer autonomously in ~/projects/yam-vibe-coded-poc. The full user brief is in ~/Documents/rdeepak2002/YAM/Yet Another (Agent) Multiplexer.md. This is the user's fully agent-built POC. They requested frequent autonomous pushes to the private rdeepak2002/yam-vibe-coded-poc repo without manual actions. Keep this file and README screenshots up to date as each feature lands. Never include real session data, secrets or private screens in examples.

## Acceptance checklist

Preserve the entire brief across sessions. Keep unchecked items open until verified through their normal entry points. Capture behavior and evidence in the relevant architecture record or test. A model test alone only covers the model.

### Live applications and browser

- [ ] Pick any already-running macOS app window and embed its interactive UI as a panel inside a space. Support mouse, drag, keyboard, focus, resize, hiding, switching tabs/spaces, reattachment and safe release back to the desktop. Preserve unsaved app state.
- [ ] Verify specifically with **an existing Blender window**, its live viewport, input and current scene. Opening an external app or showing a static preview fails this test.
- [ ] Pick **one already-open Chrome tab**, including a background tab among others. Embed that exact live tab with in-memory state, input, navigation and session intact. Verify by changing page state before attachment, interacting after attachment and releasing it without losing other tabs. Reloading its URL in another browser fails this test.
- [ ] Independently provide a built-in browser pane with navigation, live web apps and local dev previews. Existing UIs should be usable directly without recreating them in mods.
- [ ] Ask a local agent and an agent on SSH to "show me a preview of the web app". Each must open a sibling browser in its own space and tab, even when another space has focus. Render on this laptop. Forward the remote agent's loopback service securely, preserve URL paths, query strings, fragments, live reload and WebSockets, and release the tunnel on close. Verify the remote page actually renders.
- [ ] Demonstrate a remote coding agent alongside a local browser or embedded Blender in the same tab. Each pane independently owns its host.

### Workspace and interaction

- [ ] Match JetBrains New UI styling **and** interaction conventions, tool windows, typography, density, keyboard navigation and focus. Compare real renderings, including narrow and Retina layouts.
- [ ] Multiple spaces with multiple tabs inside each. Create, switch, rename and close. Preserve focus and allow arbitrary nested splits in both directions, drag resizing and pane switching buttons.
- [ ] Hold Command to navigate spaces, Option to navigate tabs. Expose shortcuts and equivalent visible controls for pane switching.
- [ ] A modifier on each normal new-space, new-tab and split shortcut opens a preset chooser (Codex, Claude, Pi, shell, custom command, etc.). Check both split directions.
- [ ] Every panel displays its machine label, including local panels.
- [ ] Auto-title sessions until a manual name is set. Preserve manual names across activity and restarts.
- [ ] Notify when an agent needs a response. Show which agents need attention across all spaces and navigate directly to them.

### Terminals, remote machines and recovery

- [ ] Native GPU rendering with actual Ghostty terminal surfaces. Exercise keyboard, clipboard, scrollback, resize, focus and interactive full-screen programs.
- [ ] Agent-agnostic terminals handle arbitrary commands, shells and harnesses. Exercise Codex, Claude and Pi and provide configurable launch/resume commands for other harnesses.
- [ ] Connect remote machines via SSH. Mix different hosts in one workspace. Reconnect after lost network/SSH.
- [ ] Persist the whole layout, proportions, titles, cwd and machine per pane. Reopen after app quit, crash, update and Mac restart. Reattach surviving processes by stable ID.
- [ ] Recover after the host or work machine restarts and the underlying process is gone. Verify the right conversation resumes in each local and remote pane, including simultaneous sessions from the same cwd. Exercise every supported harness and custom resume adapter.
- [ ] Agent-customizable AGENTS.md instructions injected into harnesses. The agent can create panes, tabs and spaces and interact with YAM through a documented CLI.
- [ ] Follow shell cwd and explicit agent project changes. Test starting at home, creating a new project and pointing Files, Changes, editor and review at the new location on the correct host.

### Developer tools, extensions and delivery

- [ ] Built-in project explorer and editor with JetBrains-level code navigation and IntelliSense. Check project search, definitions, references, completion, diagnostics, editing and saving.
- [ ] GitHub-style pre-commit review. Verify patch fidelity, changed files, additions/deletions and review progress for working tree, staged and new files before commit.
- [ ] Python mods for behavior and layout. Customize the whole UI, including rich themes and dynamic scenes like github.com/rdeepak2002/herdr-whisker-quest.
- [ ] Functional mobile app with access to the desktop workspace and agent interaction. Test pairing and reconnection.
- [ ] Automatic updates without manual reinstall. Verify the upgrade path, recovery on failure and session preservation.
- [ ] Efficient native app with Rust-first dependencies where practical. Use current stable Rust and up-to-date compatible dependencies. Profile, optimize and check UI for artifacts after feature work.
- [ ] Maintain per-feature decisions and GitHub-rendered Mermaid diagrams under docs/architecture.
- [ ] Push frequently, update README with real screenshots and usage, keep this handoff current. Run, interact, inspect, fix and repeat. Remove every remote fixture and temporary file after testing.

## Current state

Xcode 26.6 with Metal compiler, project Rust 1.100.1, tmux 3.4, Codex, Claude and Pi. The authorized SSH target hermes-test has tmux, python3, git, Codex and Claude in a login shell. Use isolated fixtures. Leave existing user sessions and services alone. Ghostty 1.4.0 compiled from source.

Six Rust tests and strict Clippy passed. Both local and hermes-test PTY integration runs passed for agent notification, retaining a live shell variable after controller restart, custom resume after tmux server loss, and verified cleanup. This covers the command adapter. Individual agent conversation IDs still need verification.

Build with `bash scripts/build.sh`. Run `YAM_HOME=/tmp/your-unique-directory YAM_PRINT_WINDOW=1 dist/YAM.app/Contents/MacOS/YAM` for isolated desktop checks. CLI lives in Contents/Helpers to avoid a macOS case-insensitive binary collision. Tested native keyboard input, Option-1, Ghostty rendering and local and remote preview requests. In the Hermes run the matching sibling pane fetched the route, preserved query/fragment, and its button returned HTTP 200 over the tunnel. Verified remote PID, tmux, test directory and forwarding listener disappeared on close. Screenshot in docs/ssh-preview.png. Verify switching keyboard focus after remount, WebSockets, natural-language harness path, and the remaining checklist. Next priority is interactive existing application windows and selected Chrome tabs.
