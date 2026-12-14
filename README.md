# YAM — Yet Another (Agent) Multiplexer

YAM is a native macOS workspace for people running coding agents across several machines. A space contains tabs. Each tab has a resizable tree of panels.

![YAM rendering a Linux web service beside its SSH terminal](docs/ssh-preview.png)

The screenshot shows the Mac rendering an app served from a Linux machine. The remote terminal requested a new browser pane with `yam preview`. The button in that browser sent a second request over SSH.

<details>
<summary>Remote agent inspection and live reload</summary>

A Codex agent on SSH identified its sibling browser, the machine rendering the page and the machine serving it. The agent receives metadata about its own space. URL queries and fragments are omitted from inspection.

![Codex inspects a live YAM workspace](docs/agent-inspection.png)

The Linux server sent a WebSocket message that reloaded this page on the Mac.

![WebSocket live reload over SSH](docs/live-reload.png)

</details>

## Use an existing app

Attach a window from the left rail. For an existing Chrome tab, select **Chrome Tabs** and choose the page. YAM selects the original tab in its own window. The unsaved note below survived switching to a different Chrome tab, attaching this one again and clicking the page.

![An existing Google Chrome tab with an unsaved note alongside a Ghostty terminal](docs/chrome-tab.png)

For new panes and agent previews, choose **Settings → Browser**. The default is WebKit. Google Chrome uses the installed app in a dedicated window. Changing the default leaves existing panes alone. You can switch tabs inside an attached Chrome window. The pane remembers selected pages, their order and the active tab. YAM closes the specific tabs it created on pane close or quit. Manually opened Chrome tabs stay open.

![WebSocket live reload in the installed Google Chrome browser with a Linux terminal](docs/chrome-ssh.png)

Safari and Firefox can also serve as the default browser. Both reopened the navigated route after YAM restarted and returned a successful server response when clicked. Arc uses the same installed-window path when available. It was absent from the test Mac. Native window support depends on each browser’s accessibility information and handling of external URLs. Chrome has separate tab-level support.

![Installed Safari and Firefox after a restart with Ghostty showing a local test run](docs/safari-firefox.png)

## Run on macOS

```sh
bash scripts/build.sh
dist/YAM.app/Contents/MacOS/YAM
```

YAM has been tested on Apple silicon with macOS 26.5.2. On other versions that meet the macOS 15 minimum, setup names your macOS version and explains which features may behave differently. **Continue anyway** applies once unless you choose to remember this version.

Startup checks Screen Recording and Accessibility before opening a workspace. When Google Chrome is installed, it also checks Automation before starting. Chrome may start in the background for this check. The setup screen explains why each permission is needed and offers System Settings and Relaunch. [Permission details](docs/architecture/05-permissions.md)

<details>
<summary>See the simulated compatibility notice and permission setup</summary>

![Compatibility and access checks before opening a workspace](docs/startup.png)

</details>

YAM starts with a Ghostty terminal in the launch folder. Use ⌘N for a space, ⌘T for a tab, ⌘D for a right split or ⇧⌘D for a downward split. Add Option to pick a preset. Switch spaces with ⌘1–9, tabs with ⌥1–9 and panes with ⌘[ or ⌘]. Drag a divider to resize. Quit preserves running tmux sessions, the last WebKit address, the workspace layout and each pane’s launch details. Closing a terminal ends its session.

If the work machine restarted, YAM restores recent terminal output and per-pane zsh or bash history. Interactive `nvim` can also restore tabs, splits, cursor position and unsaved edits. See [recovery limits and storage](docs/architecture/06-terminal-recovery.md).

<details>
<summary>Neovim after losing the editor process and tmux server</summary>

![Two unsaved Neovim buffers after a cold start](docs/nvim-recovered.png)

</details>

The Mac QA build reconnected to Codex and Claude after a real reboot of the SSH machine. Both recovered their separate conversations. Local cold-start tests also covered Pi. See [test evidence and limitations](docs/architecture/03-sessions.md).

The sidebar lists tabs under Spaces. Click the disclosure arrow to collapse the list, or the space name to switch. Each pane header identifies its machine. Agents appears when YAM detects a recognized agent process. A plain terminal does not count as an agent. SSH panes show their host, connection state and a retry action during outages.

Use the window button on the left rail to select an existing window or Chrome tab. Screen Recording allows the live view. Accessibility allows resizing and interaction. Chrome tab selection also requires Automation permission for Google Chrome. The gear button opens Settings. Focused app panes receive shortcuts by default. The gear in an app pane overrides that choice. Click a different pane to return to YAM shortcuts.

The app window feature is experimental. YAM owns the split size when auto-fit is enabled. Use the divider grip to resize or double-click it to reset. Some applications require native focus and may change the macOS menu bar. Use Show Original Window for a separate dialog. YAM releases borrowed windows and requests a normal close for windows it created. Apps may ask you to save. See [window behavior and limitations](docs/architecture/02-embedding.md) and the [scenario checklist](docs/window-tests.md).

From a YAM terminal try these commands, substituting your SSH alias.

```sh
yam split shell --ssh my-machine
yam tab codex
yam cwd "$PWD"
yam notify "Ready to review"
yam inspect
yam app Blender
yam app Blender --file "/absolute/path/to/scene.blend"
yam app Chrome --url https://example.org
yam preview http://127.0.0.1:3000/
```

The Codex and Claude presets also start a per-pane MCP server. Try asking “Show me a preview of the web app running at http://127.0.0.1:3000.” The harness may ask for approval. Repeating the same preview request reuses the matching pane in that tab.

Use `yam cwd "$PWD"` in a project to point Files and Changes there. The `panel` tool opens a file, review, shell or agent in your own workspace on the same machine. For example, request kind `editor`, file `src/main.rs` and placement `right`. The [injected instructions](runtime/AGENTS.md) give both MCP and shell examples. SSH requests return the target pane ID or an error.

An agent can inspect the panes and tabs in its own space from the Mac or over SSH. Use `yam title "Task"` to update an automatic space name. A manual name stays fixed until cleared. A named app request reuses a corresponding pane in that tab when possible. Local launches also accept a project file or a web URL. Recovery can reopen a saved document. Unsaved work depends on the application's own recovery.

The workspace defaults to `~/.yam`. Set `YAM_HOME` to a dedicated folder to isolate runs. Add `AGENTS.md` there to customize the [agent instructions](runtime/AGENTS.md) and `terminal.conf` to customize Ghostty. See [session and browser details](docs/architecture/03-sessions.md) for recovery behavior and current limits.

## Development

Use an Apple Silicon Mac on macOS 15+ with Xcode, rustup, tmux and Python 3.9+. The toolchain file selects Rust 1.100.1. GhosttyKit builds from the pinned Ghostty 1.4.0 and Zig 0.17.0 archives with SHA-256 checks. The first build downloads Xcode's Metal toolchain if needed.

```sh
bash scripts/ghostty.sh
cargo build --locked
cargo test --locked
cargo clippy --all-targets --locked -- -D warnings
xcrun swiftc -swift-version 6 mac/ChromeGroup.swift tests/ChromeGroupTests.swift -o .build/chrome-tests && .build/chrome-tests
python3 tests/mcp.py
python3 tests/sessions.py
python3 tests/recovery.py
python3 tests/project.py
```

For remote verification, run `python3 tests/sessions.py --ssh your-ssh-alias` on a trusted disposable account with tmux and Python 3.9+. The test uses a unique session and checks cleanup. It restarts the workspace owner and kills the test tmux server to exercise the resume command.

See [architecture decisions](docs/architecture/README.md) and the [acceptance checklist](AGENTS.md).
