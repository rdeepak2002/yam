# 01 · Native host, workspace and control

The folder menu beside the tab strip follows the active panel unless a user pins a folder. A space owns a map of machine names to pinned directories. The Rust owner resolves a new tab or split using an explicit path first, then that machine's pin, then the originating pane's directory on the same host. Choosing a type preserves a selector's own folder. The command `yam space-cwd ~/project` sets a pin and `yam space-cwd` clears it. Neither sends shell input or changes a running process.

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

### Space names

Each space remembers the latest nonempty work title from a terminal, including a background agent. A manual name wins until the user clears it. Store the last work title separately so that a shell prompt, tab reorder or relaunch cannot replace it. A space with no reported work falls back to Workspace.

### Reordering from either view

The top strip and Spaces tree share the same ordering. During a drag, SwiftUI measures sibling frames in the enclosing scroll view, shows an insertion line and scrolls at the edges. Only the drop changes the persisted order. The command refers to stable IDs, so a concurrent open cannot shift the intended destination. A missing destination or a tab in a different space fails validation. Focus and alerts are separate from order.

```mermaid
sequenceDiagram
    participant User
    participant Views as Tab strip or Spaces tree
    participant Core as Rust workspace
    User->>Views: Drag a tab or space
    Views->>Views: Preview insertion among siblings
    Views->>Core: Drop with source ID, target ID and side
    Core->>Core: Validate same parent and save once
    Core-->>Views: Refresh both views and shortcut numbers
```

## State changes

The CLI and GUI use the same parser and mutation path. One writer validates a candidate snapshot, writes a temporary sibling, syncs it and atomically replaces the file before publishing. Invalid state must surface an error without replacing the user's file. Only explicit close terminates a pane session. UI teardown detaches.

Run `cargo test --locked` for tree restoration, focus, title precedence and invalid-state cases. Verify active processes independently by detaching and reconnecting to a running session.

### A new panel and switching tools

```mermaid
flowchart LR
    New[New space, tab or split] --> Choice{Panel setting}
    Choice -->|Selector| Empty[Persist host and folder]
    Choice -->|Preset| Destination[Open chosen type]
    Empty -->|Keys or click| Destination
    Destination --> Terminal
    Terminal -->|Browser, editor or diff| Switch[Atomic layout edit]
    Switch --> DestinationTool[New tool in same split]
    Switch --> Kept[Terminal in adjacent tab]
```

A selector is a saved leaf without a process. Choosing an item targets the leaf ID even if another agent changed focus. Rust opens the chosen type in place and keeps the split ratios. Repeated Changes requests select the existing review. Switching to Browser, Editor or Changes moves the existing terminal ID, so cleanup cannot kill its tmux server. If a matching project tool is already open, focus it without removing the terminal. First launch and closing the final space use the same panel defaults. Existing saved work takes precedence over new defaults. An explicit agent or CLI request keeps its own type.

On macOS the first-run test opened a terminal with Return, navigated a selector with arrows and J/K and moved Browser to the first row in Settings. The new order survived app restart. Switching a live terminal loaded Google. Navigating WebKit to a local service, following a link and relaunching restored the full address with its query and fragment and preserved the original terminal ID.
