# YAM

Yet Another (Agent) Multiplexer is a native macOS workspace for people running coding agents across several machines. A space contains tabs. Each tab can mix local and SSH terminals, a browser, an editor, a review, and application windows in a resizable split tree.

Development has started on Apple Silicon. The planned stack is a Rust core, native AppKit views, Ghostty's Metal renderer and persistent tmux sessions. See [AGENTS.md](AGENTS.md) for the current implementation and verification checklist.
