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

## Evidence

Run `cargo build --locked` and `RUSTUP_TOOLCHAIN=1.100.1 python3 tests/language.py`. This uses the installed analyzer, a temporary crate and the real CLI. It checks cross-file definitions, docs, references, completion after an emoji, unsaved syntax errors and recovery without changing the source.

In the Mac app, ⌘B opened an existing split at line 3 column 8. ⌥F7 returned five locations. ⌃J displayed the signature and documentation. Completion replaced just the prefix. Diagnostics found two syntax errors on line seven and the edit was undone. A two-character selection survived quit and reopen. Rapid tab switching followed by Undo returned the correct file to clean. Hermes lacked rust-analyzer and displayed the installation hint. The remote editor and search continued to work. Other language servers have separate capabilities and have not all been exercised.

A cold server can briefly report no progress between project discovery and indexing. For an empty navigation result in the first six seconds, the worker processes pending progress and tries the request once more. Five consecutive launches passed the real Rust project test after this change.
