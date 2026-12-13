# YAM

Yet Another (Agent) Multiplexer is a native macOS workspace for people running coding agents across several machines. A space contains tabs. Each tab can mix local and SSH terminals, a browser, an editor, a review, and application windows in a resizable split tree.

The Rust workspace service persists the split tree and accepts commands from the desktop host and a local Unix socket. Each terminal owns a separate tmux session, locally or through OpenSSH. The first terminal integration tests exercise live reattachment and cold recovery on macOS and Ubuntu.

## Development

Use an Apple Silicon Mac with Xcode, rustup, tmux and Python 3.9+. The toolchain file selects Rust 1.100.1. GhosttyKit builds from the pinned Ghostty 1.4.0 and Zig 0.17.0 archives with SHA-256 checks.

```sh
bash scripts/ghostty.sh
cargo build --locked
cargo test --locked
cargo clippy --all-targets --locked -- -D warnings
python3 tests/sessions.py
```

For remote verification, run `python3 tests/sessions.py --ssh your-ssh-alias` on a trusted disposable account with tmux and Python 3.9+. The test uses a unique session and checks cleanup. It restarts the workspace owner and kills the test tmux server to exercise the resume command.

See [architecture decisions](docs/architecture/README.md) and the [acceptance checklist](AGENTS.md).
