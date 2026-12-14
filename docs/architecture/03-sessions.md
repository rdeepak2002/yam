# 03 · Session identity and agent-driven previews

Machine settings save the display name, SSH destination, initial directory and preset. The Test Connection action uses the same batch SSH authentication and checks the login shell for tmux and Python. Profiles supply defaults when opening a new tab, split or space. A running pane owns its connection independently of later changes to the profile. Ports, identity files, jump hosts and trust settings stay in OpenSSH.

### Reconnection and alerts

A ready terminal clears the previous session-ended alert by matching its exact text in the Rust workspace owner. If a new request arrived during reconnect, it stays in the queue. A delayed Codex status update uses the same check.

Use a separate `YAM_HOME` for development. A system tmux client can have an incompatible protocol with the packaged server. In testing, the 3.4 client failed to attach to a live 3.8a server. Reopening the packaged app restored the session without killing the server.

## Decision

One Ghostty terminal attaches to one private tmux server named for the pane UUID. The same client runs locally or over OpenSSH using the selected alias and the user's SSH configuration. The GUI-bound Rust service stores the pane tree. A small Python 3 standard-library adapter boots on either host so connecting to Linux does not require a Rust compiler or a preinstalled YAM agent.

```mermaid
sequenceDiagram
    participant Agent as Agent on SSH host
    participant Shim as Remote yam
    participant Core as Mac workspace
    participant Web as Mac browser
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

A preview persists the original URL and machine alias. The disposable local port is allocated on connection. Only the loopback listener is exposed. A remote request is restricted to the invoking pane's context and remote loopback preview URLs. The observer reads a private event queue over SSH. A local terminal talks directly to the Unix socket. The server saves and validates the new tree before the GUI opens the selected browser on the Mac.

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

A surviving tmux server preserves process memory through a UI restart. After host restart the adapter can only recover what each program records. Codex reports a thread ID on turn completion. Some versions report a backend ID that differs from the one accepted by resume. Prefer a single matching conversation UUID from the lock and rollout filenames open in the pane's foreground Codex process. No transcript contents are read and YAM never picks the newest thread in a directory. Claude and Pi use explicit session IDs. Custom presets accept separate launch and resume commands. Ordinary shell startup restores the folder and [per-pane history, output and compatible editor checkpoints](06-terminal-recovery.md). A terminal's generated adapter and preset live under `~/.yam-session-<uuid>` on its own machine until the pane is closed.

### Agents started in Terminal

The agent presets and interactive shells share [one command builder](../../runtime/harness.py). For new Terminal panes, YAM adds shell functions to the private Bash or Zsh startup files after the user's own configuration has loaded. It skips names already defined by aliases or functions. No global startup files or agent binaries change. Set **Settings → Agents → Resume agents started in Terminal** before opening a new terminal.

```mermaid
flowchart TD
    Shell[New YAM Bash or Zsh terminal] --> Plain{Plain interactive codex, claude or pi?}
    Plain -->|No| Normal[Run the original command]
    Plain -->|Yes| Save[Record agent, launch UUID and current directory]
    Save --> Agent[Start with YAM tools and notifications]
    Agent -->|Normal exit| Clear[Clear checkpoint and return to shell]
    Agent -->|Host restart| Restore{Saved conversation ID and folder available?}
    Restore -->|Yes| Agent
    Restore -->|No| Explain[Explain the problem in the shell]
```

The checkpoint lives in the private session directory on the work machine. Each launch gets its own UUID. Claude and Pi use it as their session ID. Codex supplies a thread ID linked to that launch. A late callback from a previous launch cannot select the next conversation. YAM starts the agent in its original directory. No prompt, shell command or arbitrary argument list is replayed. Preset-only flags stay separate.

Use `command claude` or an explicit executable path for an unmanaged launch. A command with arguments, redirection or a custom shell definition goes through the original shell behavior. Programs started that way still survive a GUI restart inside tmux. For recovery after losing the host process, use a preset with an explicit resume command.

### Separate terminal and control connections

The interactive client and pane observer each use their own SSH connection. A dropped observer used to leave a live shell with no agent controls. The attachment process now waits for child exits or a hangup using `signal-hook`. A control failure gets its own banner and retry delays of 1, 2, 4 and then 8 seconds. The live terminal keeps its shell and scrollback. A terminal outage uses the existing machine retry path. A hangup or termination reaps both clients. Only an explicit pane close stops the private tmux server.

```mermaid
stateDiagram-v2
    [*] --> Connecting
    Connecting --> Ready: Observer attached
    Ready --> Controls: Control connection lost
    Controls --> Ready: New observer attached
    Controls --> Waiting: Terminal connection lost
    Ready --> Waiting: Terminal connection lost
    Waiting --> Connecting: Retry
    Ready --> Detached: Quit YAM
    Controls --> Detached: Quit YAM
    Detached --> Connecting: Reopen YAM
```

### Evidence and limits

- The macOS CI job runs [all three recovery checks](../../scripts/check-agents.sh) with [locked npm dependencies](../../tests/agents/package-lock.json) and install hooks disabled. Each disposable login shell puts the selected CLI and Node first on its search path. A provider account, network model and personal session history are unnecessary.

- The packaged helper passed [interactive agent recovery](../../tests/agent_recovery.py) on macOS with Codex 0.177.3, Claude Code 2.0.72 and Pi 0.80.10. Each real CLI started from a bare command in Zsh with its own temporary home. A local HTTP server generated a unique response that was absent from the user prompt. After stopping both the controller and the private tmux server, the next model request had to include that response. Both turns also had to identify the active agent and raise a fresh completion alert. This exercises the harness's persisted conversation without testing a hosted model or rebooting the Mac.

- `tests/sessions.py` interrupts the control child alone and checks the UI events, a shell variable, queued notification and agent inspection. On local macOS and Linux over SSH, hangup removed both clients and left a live tmux session with zero attached clients. Reopening recovered that same shell. The subsequent cold test ends only the test server.

- `python3 tests/sessions.py` and its `--ssh` variant exercised a live shell variable across a controller restart and a custom resume command after terminating only the fixture's tmux server. Check a new deployment token before the observer starts. Otherwise an old adapter can win a race with bootstrap over SSH.
- In the December 13 Mac test, three presets in one directory recalled three distinct phrases after closing the QA app, ending their isolated tmux servers and reopening YAM. Codex 0.177.3, Claude Code 2.0.72 and Pi 0.80.10 were exercised. The Mac stayed running.
- In the real EC2 test, Codex 0.170.0 and Claude Code 2.1.346 ran in one SSH directory. The host boot ID changed from `ee7d0c02…` to `4f38cb71…`. YAM was stopped and reopened during the outage, showed a retry countdown and reconnected automatically. The two pane records matched their original IDs (`01a271c4-3448…` and `32f253c0…`) and separate follow-up questions recovered both original phrases. The existing Hermes gateway and game services were active after reboot.
- The conversation tests used the built-in presets. A conversation must be persisted by the harness before it can resume. The interactive shell tests in `tests/arguments.py` use separate stand-ins inside real tmux sessions to check the launch and resume arguments, directory, normal exits, bypasses and opt-out. Run with `--ssh` and a test host alias to repeat on Linux.
- Run `python3 tests/preview.py` in a YAM terminal. This starts a disposable loopback HTTP server and requests a sibling preview. The [recorded Mac run](../ssh-preview.png) shows a Linux x86_64 response and an interactive second request. The same script ran on macOS arm64. The fixture can also be sent inline to an SSH terminal to avoid creating files there.
- The Rust regression test switches away before issuing the remote preview request. It checks the original tab, rendering machine, SSH alias, and exact URL. Dev servers that advertise hard-coded absolute asset URLs may need their origin configured. Set `YAM_LIVE_RELOAD=1` in the preview fixture for a WebSocket-triggered [reload test](../live-reload.png). The remote page reloaded after an HTTP 101 response. Following the View metrics link, stopping the QA app and reopening it allocated a different local port and restored the exact route on the original remote server. Both forwarding ports closed and the fixture process, session and directory were removed.

### Installed Chrome over SSH

With the Chrome default, the Hermes test server received the WebSocket upgrade, live reload, two successful checks and the metrics route. After closing and reopening the Mac app the same Linux process served `/details?view=live#metrics` on a new local forwarding port. Both previous and replacement listeners closed. The remote tmux session, service and pane directory were removed and checked.
