# YAM

Yet Another (Agent) Multiplexer is a native macOS workspace for people running coding agents across several machines. A space contains tabs. Each tab can mix local and SSH terminals, a browser, an editor, a review, and application windows in a resizable split tree.

![YAM rendering a Linux web service beside its SSH terminal](docs/ssh-preview.png)

The screenshot shows the Mac rendering an app served from a Linux machine. The remote terminal requested a new browser pane with `yam preview`. The button in that browser sent a second request over SSH.

## Run on macOS

```sh
bash scripts/build.sh
dist/YAM.app/Contents/MacOS/YAM
```

YAM starts with a Ghostty terminal in the launch folder. Use ⌘N for a space, ⌘T for a tab, ⌘D for a right split or ⇧⌘D for a downward split. Add Option to pick a preset. Switch spaces with ⌘1–9, tabs with ⌥1–9 and panes with ⌘[ or ⌘]. Drag a divider to resize. Quit preserves running tmux sessions. Closing a terminal ends its session.

From a YAM terminal try these commands, substituting your SSH alias.

```sh
yam split shell --ssh my-machine
yam tab codex
yam cwd "$PWD"
yam notify "Ready to review"
yam preview http://127.0.0.1:3000/
```

The workspace defaults to `~/.yam`. Set `YAM_HOME` to a dedicated folder to isolate runs. Add `AGENTS.md` there to customize the [agent instructions](runtime/AGENTS.md) and `terminal.conf` to customize Ghostty. See [session and browser details](docs/architecture/03-sessions.md) for recovery behavior and current limits.

## Development

Use an Apple Silicon Mac on macOS 15+ with Xcode, rustup, tmux and Python 3.9+. The toolchain file selects Rust 1.100.1. GhosttyKit builds from the pinned Ghostty 1.4.0 and Zig 0.17.0 archives with SHA-256 checks. The first build downloads Xcode's Metal toolchain if needed.

```sh
bash scripts/ghostty.sh
cargo build --locked
cargo test --locked
cargo clippy --all-targets --locked -- -D warnings
python3 tests/sessions.py
```

For remote verification, run `python3 tests/sessions.py --ssh your-ssh-alias` on a trusted disposable account with tmux and Python 3.9+. The test uses a unique session and checks cleanup. It restarts the workspace owner and kills the test tmux server to exercise the resume command.

See [architecture decisions](docs/architecture/README.md) and the [acceptance checklist](AGENTS.md).
