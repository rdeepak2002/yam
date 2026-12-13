# 03 · Session identity and agent-driven previews

## Decision

One Ghostty terminal attaches to one private tmux server named for the pane UUID. The same client runs locally or over OpenSSH using the selected alias and the user's SSH configuration. The GUI-bound Rust service stores the pane tree. A small Python 3 standard-library adapter boots on either host so connecting to Linux does not require a Rust compiler or a preinstalled YAM agent.

```mermaid
sequenceDiagram
    participant Agent as Agent on SSH host
    participant Shim as Remote yam
    participant Core as Mac workspace
    participant Web as Mac WebKit
    participant App as Remote dev server
    Agent->>App: Start on 127.0.0.1
    Agent->>Shim: yam preview URL
    Shim->>Core: Pane-scoped event over SSH
    Core->>Core: Find invoking tab and split beside agent
    Core->>Web: Original URL and SSH alias
    Web->>App: Local loopback port via ssh -L
    App-->>Web: HTML and follow-up requests
    Web->>Web: Close forwarding process on pane close
```

A preview persists the original URL and machine alias. The disposable local port is allocated on connection. Only the loopback listener is exposed. A remote request is restricted to the invoking pane's context and remote loopback preview URLs. The observer reads a private event queue over SSH. A local terminal talks directly to the Unix socket. The server saves and validates the new tree before the GUI creates the WebKit view.

## Recovery

```mermaid
flowchart LR
    Open["Open terminal"] --> Exists{"tmux server alive?"}
    Exists -->|yes| Attach["Reattach to the same shell or agent"]
    Exists -->|no| Identity{"Stored conversation ID?"}
    Identity -->|yes| Resume["Use harness resume command"]
    Identity -->|no| Start["Launch configured preset"]
    Attach -->|SSH failure| Retry["Backoff and reconnect"]
    Retry --> Open
```

A surviving tmux server preserves process memory through a UI restart. After host restart the adapter can only recover what each program records. Codex records conversation IDs through lifecycle events, Claude and Pi use an explicit session ID, and a custom preset accepts separate launch and resume commands. Ordinary shell startup restores the folder and [per-pane history, output and compatible editor checkpoints](06-terminal-recovery.md). A terminal's generated adapter and preset live under `~/.yam-session-<uuid>` on its own machine until the pane is closed.

### Evidence and limits

- `python3 tests/sessions.py` and its `--ssh` variant exercised a live shell variable across a controller restart and a custom resume command after terminating only the fixture's tmux server. Harness-specific recovery remains under test.
- Run `python3 tests/preview.py` in a YAM terminal. This starts a disposable loopback HTTP server and requests a sibling preview. The [recorded Mac run](../ssh-preview.png) shows a Linux x86_64 response and an interactive second request. The same script ran on macOS arm64. The fixture can also be sent inline to an SSH terminal to avoid creating files there.
- The Rust regression test switches away before issuing the remote preview request. It checks the original tab, rendering machine, SSH alias, and exact URL. Dev servers that advertise hard-coded absolute asset URLs may need their origin configured. Live reload and WebSocket behavior require their own exercise.
