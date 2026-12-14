# 09 · Language tools on the project host

The Code Intelligence menu starts an installed language server after a project-specific Enable Until Quit decision. Language servers can execute project code. Trust covers the displayed directory and host during this YAM process. The project worker and language worker use separate pipes so that indexing never queues ahead of file saves. No language service is required for normal editing.

```mermaid
sequenceDiagram
    actor User
    participant Editor
    participant Rust
    participant Worker as Python bridge on file host
    participant Server as Language server
    User->>Editor: Go to Declaration
    Editor->>User: Request trust on first use
    User->>Editor: Enable Until Quit
    Editor->>Rust: Pane ID, project and host
    Rust->>Rust: Validate saved pane identity
    Rust->>Worker: Start over local pipes or SSH
    Worker->>Server: Initialize with project folder
    Editor->>Worker: Open buffers and UTF-16 position
    Worker->>Server: Synchronize documents and request definition
    Server-->>Worker: Location
    Worker-->>Editor: Project-relative file, line and column
    Editor-->>User: Focus existing editor or open file
```

Each host, directory and server family shares one serialized worker. Document versions include unsaved text. The bridge uses the [Language Server Protocol](https://microsoft.github.io/language-server-protocol/) with UTF-16 positions so a non-BMP character before a symbol occupies two AppKit units. Restrict jumps to files inside the project. Insert only direct text replacements. Skip snippets, additional edits and commands supplied by servers. Diagnostics use versioned publish notifications or a pull request. No actions modify source until the user selects a completion.

The server runs on the machine that owns the file. Rust uses rust-analyzer with build scripts and procedural macros disabled in initialization options. C and C++ use clangd, Swift uses sourcekit-lsp, Python uses pyright-langserver, Go uses gopls and JavaScript or TypeScript uses typescript-language-server. Each must already be installed on that host. Language availability, indexing time and supported features depend on those programs. Opening an external SDK definition and applying multi-file code actions remain outside the current viewer.

The SwiftUI host retains the AppKit text view across tabs. This keeps its selection and undo history. The saved workspace stores the selection for a normal app restart. A rapid shortcut following a tab switch waits briefly for the new first responder. Cancel pending input on mouse interaction, app deactivation or timeout.

## Following a call

Choose **Go to Implementation** (⌃⌘B) on a trait or **Go to Type Declaration** (⌃⌘T) on a variable. A single match opens directly if the cursor is still in place. Multiple matches open a list. **Parameter Info** (⌃⌘P) shows the signature and active argument inside a call. The server determines which actions are available.

Use ⌃⌘← and ⌃⌘→ to retrace jumps. Each space remembers up to 100 positions while YAM runs. History distinguishes panels even when their files have the same name on different machines. It skips closed editors and clamps old positions to the current text. The editor shares a lazy index of line starts between the gutter, cursor and navigation. An edit invalidates the changed portion, including a possible split line ending.

After 550 ms without typing, the editor sends unsaved text up to 512 KiB to the trusted worker. Short reads leave time for navigation while the server computes diagnostics. Follow-up reads carry the document version and path. New edits cancel pending reads and clear old marks. Use **Check for Problems** to wait longer during indexing.

## Evidence

During initial indexing, rust-analyzer published an empty diagnostic list for a new version with a syntax error. A pull for that same version returned two problems. The explicit check now consults the pull provider after an empty publication. The automatic check processes messages for up to 10 ms per visit. While indexing, it can request a report at the start and again after roughly 1.6, 5 and 12 seconds, with at most one pull outstanding for that revision. It stops after nine follow-up reads or sooner when an issue arrives. A warm, idle server can finish a clean check after about three seconds. Both the Mac and the integration test take their delays from the worker.

The indexing regression test replays an obsolete response, two empty reports and a cancellation before the final pull returns a problem. Five consecutive real Rust and C++ runs passed with separate temporary caches and a single Cargo build job. A separate SSH test ran the worker and clangd against a temporary project on Linux. Implementation, type and active parameter checks passed. The test removed the temporary compiler and project.

Run `cargo build --locked` and `RUSTUP_TOOLCHAIN=1.100.1 python3 tests/language.py`. The CLI checks a temporary Rust crate for definitions, implementations, types, parameter help, docs, references, completion after an emoji, unsaved syntax errors and stale diagnostic replies. When clangd is available the test also checks a C++ implementation, type and active parameter.

In the Mac editor, a variable in `lib.rs` opened the type in `effects.rs`. Back and Forward returned to the two original columns. The trait opened its implementation. Parameter Info identified the second argument of `blend(0.2, 0.8)`. Typing an incomplete function surfaced a syntax error. Undo cleared the error, and a declaration jump followed by Back restored the call site at line 7, column 8.

In the Mac app, ⌘B opened an existing split at line 3 column 8. ⌥F7 returned five locations. ⌃J displayed the signature and documentation. Completion replaced just the prefix. Diagnostics found two syntax errors on line seven and the edit was undone. A two-character selection survived quit and reopen. Rapid tab switching followed by Undo returned the correct file to clean. Hermes lacked rust-analyzer and displayed the installation hint. The remote editor and search continued to work. Other language servers have separate capabilities and have not all been exercised.

A cold server can briefly report no progress between project discovery and indexing. For an empty navigation result in the first six seconds, the worker processes pending progress and tries the request once more. Five consecutive launches passed the real Rust project test after this change.
