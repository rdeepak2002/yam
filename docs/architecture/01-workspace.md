# 01 · Native host, workspace and control

**Decision** — Use a Rust executable as the single owner of workspace state. AppKit handles native inputs and hosts GPU-backed views. Each Ghostty surface draws into an NSView through Metal. WebKit belongs to the browser pane.

```mermaid
flowchart LR
    CLI["yam CLI"] -->|Unix socket| Core["Rust workspace owner"]
    App["AppKit host"] -->|JSON commands on stdin| Core
    Core -->|state events on stdout| App
    Core -->|atomic replace| Disk[("workspace.json")]
    App --> Layout["Space / tab / split tree"]
    Layout --> View["Ghostty surface"]
    Layout --> Web["WebKit view"]
    Layout --> Native["Native app panel"]
    View -->|attach by pane ID| Session["Local or SSH session"]
```

## Why here

A tab stores a recursive binary tree. Each split carries an orientation and a fraction, so a window resize can keep the proportions and closing one child can promote its sibling. Stable UUIDs identify leaves independently of their position. A leaf owns its host, folder, preset, title and override. Choosing the host at space level would prevent mixing a remote shell and local Blender.

AppKit can embed Metal layers and WebKit and talk directly to macOS window APIs. It costs a platform-specific UI. A browser shell for the whole product would also need a native helper for these integrations and would move terminal input through a browser bridge.

## State changes

The CLI and GUI use the same parser and mutation path. One writer validates a candidate snapshot, writes a temporary sibling, syncs it and atomically replaces the file before publishing. Invalid state must surface an error without replacing the user's file. Only explicit close terminates a pane session. UI teardown detaches.

Run `cargo test --locked` for tree restoration, focus, title precedence and invalid-state cases. Verify active processes independently by detaching and reconnecting to a running session.
