# YAM handoff

Build Yet Another (Agent) Multiplexer autonomously in ~/projects/yam-vibe-coded-poc. The full user brief is in ~/Documents/rdeepak2002/YAM/Yet Another (Agent) Multiplexer.md. This is the user's fully agent-built POC. They requested frequent autonomous pushes to the private rdeepak2002/yam-vibe-coded-poc repo without manual actions. Keep this file and README screenshots up to date as each feature lands. Never include real session data, secrets or private screens in examples.

## Acceptance checklist

- [ ] Rust workspace model, durable atomic state, layout tests, stable identities and restore.
- [ ] JetBrains-style native macOS UI, spaces, tabs, recursive adjustable splits, keyboard navigation, modifier presets, pane controls and machine labels.
- [ ] GPU Ghostty terminals, arbitrary shells and agent presets, per-pane SSH, remote disconnect/restart recovery, local app crash and machine reboot recovery, explicit session identity per harness.
- [ ] Auto titles with manual overrides, attention list and notifications, customizable agent instructions and CLI control including cwd following.
- [ ] Embedded browser and interactive native window panels including Chrome and Blender. Exercise focus, resizing and lifecycle.
- [ ] Project files, editing, navigation and intelligent completion, GitHub-style code review before committing. Respect the selected pane's machine and cwd.
- [ ] Python mods and rich user-defined themes with a working example inspired by the user's Whisker Quest.
- [ ] Mobile companion and automatic updates, with end-to-end checks.
- [ ] Run the app repeatedly, inspect real screenshots, test clean startup and restoration, profile, tune and polish. Verify every item against the original brief.

## Current state

The private repo started empty on main. The development Mac has Xcode 26.6, Rust 1.92, tmux 3.4, Codex, Claude and Pi. The authorized SSH target hermes-test has tmux, python3 and git. Use unique disposable fixtures and remove all remote test state. Leave existing user sessions and services alone. Current work starts with the pinned GhosttyKit build, Rust model and native host. No application features verified yet.
