# 02 · Live application windows and Chrome tabs

**Proposed decision** — Use an interactive capture of the selected native window. Keep its owning process and state alive. Treat a selected Chrome tab as a specific object identified by its tab ID. Keep built-in browsing as a separate pane type.

```mermaid
flowchart TD
    Picker["Attach existing UI"] --> App["Running app and window ID"]
    Picker --> Tab["Chrome window and tab ID"]
    Tab --> Isolate["Present the original tab in a dedicated window"]
    Isolate --> App
    App -->|live frames| Surface["YAM pane"]
    Surface -->|"mapped pointer, scroll and keys"| App
    Surface -->|release| Restore["Restore source placement and tab ownership"]
    New["New browser pane"] --> Web["WKWebView"]
```

An NSView in another process cannot simply be added as a child view. Launching another copy of the app, importing a screenshot or opening a URL would discard the live interaction the user wants. A captured view can fit a nested pane and remain clipped while the source window belongs to its original application. The costs are capture latency, input mapping, macOS permissions and handling protected content or closed sources explicitly.

### Verification gates

1. Attach a running Blender window with a known live scene. Orbit, interact by keyboard, resize and switch away and back. Release the panel and verify scene continuity.
2. Create two disposable Chrome tabs. Put unsaved state in the background one. Select it by ID, interact from YAM and return it. Verify its original ID, state and sibling. Verify a separate built-in browser can navigate independently.
3. Split each case beside an SSH terminal. Verify machine labels and focus and ensure a missing source offers a conscious reattachment choice.
