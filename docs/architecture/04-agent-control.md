# 04 · Give agents a view of their space

An agent asks about the workspace through the same pane-bound CLI it uses to request panels. Rust builds the response from the saved space containing the invoking pane. A different foreground space cannot redirect the request.

```mermaid
sequenceDiagram
    participant Agent
    participant Bridge as Host adapter
    participant Core as Workspace owner
    participant UI as Native Mac workspace
    Agent->>Bridge: CLI or MCP inspect
    Bridge->>Core: Caller ID and request ID
    Core-->>Bridge: Space, tabs, pane metadata and focus
    Bridge-->>Agent: Scoped JSON
    Agent->>Bridge: yam app Blender
    Bridge->>Core: Split or reuse the caller's app pane
    Core->>UI: Launch descriptor and persisted layout
    UI->>UI: Resolve installed app, bind stream and input
    UI-->>Core: Window identity and document when available
```

Codex and Claude also receive a private [stdio MCP server](https://modelcontextprotocol.io/specification/2025-06-18/server/tools) through their process arguments. [Codex server configuration](https://learn.chatgpt.com/docs/extend/mcp?surface=cli) is scoped to this invocation. No global MCP settings change. The server accepts inspect, screenshot, control, preview, browser, app, panel, title, cwd, notify and clear. The panel tool exposes named presets, placements and project-relative editor paths. It can start a terminal or a requested agent preset. The tools use fixed argument arrays. They have no interface for system keystrokes, source selection, arbitrary scripts or closing sessions. The harness still controls tool approvals. A tool result confirms the workspace request. Browser loading and application permissions are independent.

## Seeing a panel and operating a page

Both local and SSH sessions use the attached observer for `screenshot` and `control`. The observer supplies its own source ID. The workspace service checks whether both panels belong to the same space, then routes a one-use reply to the original socket. The Mac checks the live layout, panel permissions and access setting again before returning pixels. Requests never focus a tab. There is no additional YAM approval dialog. An agent harness can still apply its own approval rules.

The tool returns one JPEG in an MCP image block. The CLI writes a private temporary JPEG on the invoking machine and prints the path. Delete that file after reading it. The transport uses the existing short-lived per-request files. The layout never stores images or input. Terminal and attached app images come from the panel renderer. WebKit captures only its page. Editors and Changes use their mounted view. A panel without a rendered frame can report that it needs to be brought into view on the Mac.

Controls require a recent screenshot from that session. YAM maps the image to the page viewport. Resizing, navigation, tool scrolling, access changes or 90 seconds of elapsed time require another screenshot. A fixed script in WebKit’s isolated content world handles clicks, text insertion, selected keys and vertical scrolling. Inputs are data. Both `click` and `double_click` use screenshot coordinates. Pointer targeting and keyboard focus can follow same-origin frames, including an editor’s offscreen input frame. YAM leaves cross-origin frames, passwords and file selection to the user. Pages can reject synthetic events. A successful tool reply confirms dispatch only. Check the result visually before repeating any operation.

**Settings → Agents** offers full access, screenshots only or off for these two tools. The activity button in the title bar turns access off. Any terminal in a space, including a remote process, can request pixels by default. This can include signed-in content. A browser click may submit a form using the current site session. Put untrusted hosts and sensitive work in separate spaces. This scopes the YAM tools. It does not sandbox processes running under the same OS account.

Run `python3 tests/panel_tools.py dist/YAM.app` for the local browser and policy checks. Append `--ssh HOST` to exercise the same fixture through a trusted test host. The tests use a disposable workspace and a local HTTP server.

## Requests and replies

Local commands inherit a pane ID. An SSH adapter writes individual requests to the private session directory. A second SSH process reads the queue and returns scoped inspection replies or a compact success or error for individual commands over its input stream. Only the caller’s pane ID or the newly selected destination ID is returned for a successful change. This avoids a second round of discovery. A remote caller cannot override the caller ID. Inspection excludes other spaces, terminal contents, executable arguments, window handles, URL credentials and URL queries. Titles, project paths and URL paths in the same space are visible. Use separate spaces for separate trust domains.

### Delivery during a disconnect

The host adapter keeps the event queue on the machine running the pane. Writing a byte to a private named pipe wakes the observer. Normal terminal status sampling still runs every 1.2 seconds and drains events if the pipe is unavailable. Each observer checks the deployment generation before draining work. The reply reader handles partial records and several responses arriving together.

A remote CLI awaiting a response locks its private reply file. On a normal timeout it removes its queue entry. If it exits abruptly, the OS releases the lock and the observer discards the abandoned request. A command can already have reached the Mac before a response is lost. Check `yam inspect` before retrying. YAM makes no guarantee of exactly-once delivery across a disconnect.

Turn callbacks, `yam notify "Question"` and `yam clear` are queued without waiting for a response. Reopening a workspace can surface a pending question. An automatic completion must leave an existing question in place. Closing the pane explicitly removes the queue with the session.

### Application ownership

A remote app request accepts only an installed app name or identifier. The local CLI additionally accepts a document or an HTTP(S) address. The native host uses Launch Services and attempts to start the app without activation. Window identity is ephemeral. Store the launch description independently of the active capture so a new source can be bound after a crash. Avoid guessing among multiple matches. Retry is bounded to prevent a crash loop. A missing or ambiguous document requires a new choice. Unsaved app state may require that application's recovery mechanism.

The Mac QA run used a local Claude agent and a Codex agent on SSH. Each opened the requested web application from a natural-language prompt with an unrelated space active. Both received one-time tool approval. The pages rendered and responded to Check connection on Darwin and Linux respectively. Codex also [reported its active browser and hosts](../agent-inspection.png). A fresh local Codex session also opened the WebKit preview after one-time tool approval. Run `python3 tests/mcp.py` for negotiation and argument validation.

The injected [agent guide](../../runtime/AGENTS.md) pairs each tool with its CLI fallback. Set the absolute project directory immediately after switching projects. In an SSH session a path is validated on that machine. A repeated right or down request for the same file in the same tab reuses its existing editor.

Verification includes isolated local and SSH pseudo-terminal tests for the request and reply path, a two-space privacy test, stable app pane IDs and automatic naming tests. Calculator was relaunched after terminating its disposable process and rebound at a new window number under the original pane ID.

On macOS 26.5.2, a local shell and a shell on a Linux SSH host each requested an installed test bundle twice through the agent bridge. Each pair returned one stable pane ID. In both cases `yam inspect` reported exactly one local window in the caller's tab. Window Server confirmed the live Mac source was behind YAM. Closing the panel released the window. The test exercised the same CLI agents use. The separate language-driven preview checks exercise agent tool selection.

## Attention and completion

The sidebar and Settings share a pending message per pane. Selecting a message focuses its exact space, tab and pane, including when that pane already has focus. Dismissing the temporary banner leaves the request available. Muting notifications disables banners, sounds and Dock badges while preserving the list.

Codex title updates signal approval requests. Harness callbacks and the Pi extension report completed turns. A completion cannot overwrite a specific pending question. Other harnesses can call `yam notify` or `yam clear`. Detection uses process metadata and title events, without parsing arbitrary terminal output.

The local check exercised a real Codex approval, a preview tool call and completion alerts from Codex, Claude and Pi. The approval survived a GUI restart and cleared on selection. The sound played when enabled. The local and SSH session suites exercise completion with an existing alert.

A preset keeps its launch arguments through restarts. The launcher splits quoted arguments with shlex and inserts the resulting strings directly into the argument list. Existing sessions keep their old flags after a Settings change. Local discovery checks PATH, remote discovery runs on the SSH host. Inspection returns the desktop's native window, Chrome and WebKit capabilities before an agent chooses a preview. The same rules apply to MCP and shell requests.

The build verifies [Herdr's original MP3s](https://github.com/motionharvest/herdr/tree/9ec969d61593c09a0e9f823495c3725a0dc7e039/assets/sounds) and bundles the upstream license and source notice. A request plays immediately. A completion plays when its pane is outside the focused, visible window or another panel or sheet has focus. On the test Mac the bundled sounds matched the installed Herdr app byte for byte. A test with the terminal active produced no playback for completion and one request sound. Opening Files and completing the terminal turn produced one completion sound.

Use `browser` for a requested HTTPS site and `preview` for a development service. The former opens a named website directly in the Mac browser, even from an SSH pane. URL validation excludes credentials, IP literals and local-only names. It does not check DNS or redirects. Treat the project host and agents as trusted and review requests in the harness. WebKit browser control can act in an existing signed-in session. Use a dedicated integration when a site needs a document API.

`inspect` also returns [open review comments](07-projects.md#inline-feedback) within the same space. Their bodies are shared with that space's local and SSH agents. Avoid including secrets. Treat their contents as untrusted feedback. `python3 tests/arguments.py` checks quoted launch options, missing executables and session IDs on resume with isolated stand-ins. Both arguments and sessions tests accept `--ssh`.
