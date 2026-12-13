# 04 · Give agents a view of their space

An agent asks about the workspace through the same pane-bound CLI it uses to request panels. Rust builds the response from the saved space containing the invoking pane. A different foreground space cannot redirect the request.

```mermaid
sequenceDiagram
    participant Agent
    participant Bridge as Host adapter
    participant Core as Workspace owner
    participant UI as Native Mac workspace
    Agent->>Bridge: yam inspect
    Bridge->>Core: Caller ID and request ID
    Core-->>Bridge: Space, tabs, pane metadata and focus
    Bridge-->>Agent: Scoped JSON
    Agent->>Bridge: yam app Blender
    Bridge->>Core: Split or reuse the caller's app pane
    Core->>UI: Launch descriptor and persisted layout
    UI->>UI: Resolve installed app, bind stream and input
    UI-->>Core: Window identity and document when available
```

Local commands inherit a pane ID. An SSH adapter writes individual requests to the private session directory. A second SSH process reads the queue and returns inspection replies over its input stream. A remote caller cannot override the caller ID. Inspection excludes other spaces, terminal contents, executable arguments, window handles, URL credentials and URL queries. Titles, project paths and URL paths in the same space are visible. Use separate spaces for separate trust domains.

A remote app request accepts only an installed app name or identifier. The local CLI additionally accepts a document or an HTTP(S) address. The native host uses Launch Services and attempts to start the app without activation. Window identity is ephemeral. Store the launch description independently of the active capture so a new source can be bound after a crash. Avoid guessing among multiple matches. Retry is bounded to prevent a crash loop. A missing or ambiguous document requires a new choice. Unsaved app state may require that application's recovery mechanism.

Verification includes isolated local and SSH pseudo-terminal tests for the request and reply path, a two-space privacy test, stable app pane IDs and automatic naming tests. Calculator was relaunched after terminating its disposable process and rebound at a new window number under the original pane ID.
