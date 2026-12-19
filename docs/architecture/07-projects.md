# 07 · Files and Git on the active machine

The Files tree belongs to an editor pane. The Spaces sidebar always retains project navigation and pending agent requests. The folder control and ⌘⇧E toggle Files, with a resizable tree beside the document on wider panels. A click, Return or Vim’s `o` opens the selected file in that editor. ⌘-click, Open in New Tab and Vim’s `t` request a separate tab and can reuse a matching editor. The tree retains expanded paths by machine and directory. An active editor reveals its parent folders. Each editor has its own undo history and an atomic recovery draft in the user's private YAM directory. Remote drafts therefore also live on the Mac. The CLI alternative passes the executable and arguments separately to the session adapter. Shell quoting rules split the arguments, then the adapter inserts the file as one literal argument. A separate login shell is unnecessary.

Open Folder targets the editor that opened the picker. For an open document, the workspace confirms the close before the editor switches directories. A canceled save or a conflicting edit keeps the document. The controller replaces the empty editor leaf even if another tab already displays the destination folder.

Image, PDF and video previews bypass the text buffer. The project service checks the path and file type. Local viewers can seek in the original file. SSH previews fetch 768 KiB chunks into a private temporary directory, checking the revision at each step. The viewer owns this copy and removes it on release. A remote response cannot select a path on the Mac.

`yam open --pane ID FILE` targets an editor within the caller’s space. The target supplies the project directory and host. SSH callers stay on their own host. The command leaves focus unchanged. The legacy `navigate` command changes its origin pane. Both print the target ID. For a split, the server reads back the saved space and checks the resulting pane ID, type and editor file before returning success.

Changing a pane’s file resets its document state. The editor discards late results from the previous load. Visible previews check file metadata before fetching new content. A revised PDF replaces the PDFKit view and restores the page when possible. Playback stops when the video changes. The preview recovers from partial writes or a temporary removal during compilation. Polling pauses while YAM is hidden. Right-click the document path to force a reload.

The built-in editor uses an AppKit text view with temporary syntax colors and a line-number ruler. Clip drawing to the ruler bounds. During tests, painting the entire dirty rectangle obscured the whole backing layer. The native review view parses hunk offsets independently for each side, keeps original text available and confirms the digest again before recording a viewed file.

Identify a project by its pane, host and working directory. The shell observer follows directory changes. Agents can also send `yam cwd "$PWD"` or call the cwd tool. A file opened from that location stays pinned to it even if the terminal moves on.

The watcher checks the active document every second locally and every two seconds over SSH. The tree checks the root and expanded folders every second locally or every three seconds over SSH, in batches of up to 256 folders. A failed folder load retries automatically. Right-click Files for a manual refresh, including the current search results. We replaced a file atomically in both environments and added a sibling file. The clean buffer and tree updated automatically. With a local draft the same test preserved the draft and displayed a conflict. Undoing the final edit picked up the external revision. At 335 pt the tree temporarily occupies the editor and returns to code on selection. Spaces remains visible throughout.

```mermaid
flowchart LR
    Agent -->|cwd| Workspace
    Terminal -->|observed directory| Workspace
    Workspace -->|pane, host, folder| Project
    Project -->|check against saved pane| Rust
    Rust -->|local| Worker[Python project service]
    Rust -->|SSH stdio| Worker
    Worker --> Files[UTF-8 files]
    Worker --> Git[Git status and patch]
    Files -->|text and digest| Project
    Git -->|layer, paths and diff| Project
```

The Rust helper checks identity and starts one standard-library Python service over the same SSH configuration as terminals. Requests travel over stdin. No remote installation or network listener is required. File paths are relative to the selected directory. Reject parent traversal and symbolic links. This protects against accidental edits in a trusted workspace. It is not a sandbox for adversarial concurrent filesystem changes.

Visible documents poll the project host for a metadata revision every second locally and every two seconds over SSH. Expanded folders share one batch request and return changed listings. A clean file reloads with its selection and scroll position. Unsaved work stays visible with a conflict warning.

Save compares the original SHA-256 digest, writes a temporary file next to the original, checks for a concurrent edit and replaces the file atomically. Ordinary permission bits survive. Hard links, binary files and files above 2 MiB need a different editor. Replacing a file may lose extended attributes or ACLs. Search returns up to 200 matches and skips common dependency and build folders.

Changes looks up the worktree root on the selected host, then goes directly to the review. Its file list supplies the only changed-file navigator. Spaces stays in place. Repeating the command in a review refreshes the patch. The workspace serializes open requests and reuses a review within its space, host and directory. A new file selection updates that pane. On startup YAM combines old unnamed standalone duplicates, keeping the active selection and carrying forward viewed digests for revalidation. Named tabs and splits stay intact.

Review uses Git's NUL-delimited porcelain status for the entire repository. A path with both index and worktree edits has two independent entries. Staged compares HEAD to index, unstaged compares index to working tree, and new uses a no-index comparison to an empty file. A new symbolic link shows just its target. Git's external diff and text conversion are disabled. A patch larger than 4 MiB reports an error. The canonical patch includes full object IDs. An expanded or whitespace-filtered preview is bracketed with two canonical reads to detect concurrent edits. Revalidation requests only the digest over SSH. YAM disables new checkmarks while whitespace changes are hidden.

Unified and split presentations share one line-number parser. The split view pairs successive deletions and additions by index, pads unmatched rows and highlights the span between common prefixes and suffixes. It retains original diff text separately. This is a local approximation of Files changed. GitHub may choose different rename or line matching heuristics, and the inspector displays one file at a time.

```mermaid
flowchart LR
    Git --> Original[Full patch]
    Original --> Digest[SHA-256]
    Git --> Options[Context and whitespace options]
    Options --> Parse[Hunks with old and new line numbers]
    Parse --> Unified
    Parse --> Split[Paired rows]
    Digest --> Compare{Still current?}
    Compare -->|Yes| Viewed
    Compare -->|No| Refresh
```

Compile `mac/Patch.swift` with `tests/PatchTests.swift` to exercise asymmetric hunks, Unicode, CRLF and binary changes. The QA app on Hermes passed switching views, increasing context, selecting a new file by filter and preserving a staged Viewed check while suppressing new checks with whitespace hidden.

Run `python3 tests/project.py` after `cargo build --locked`. Add `--ssh your-alias` for the remote test. The fixture makes a private temporary repository and checks both sides of a partially staged file, renames, a symbolic link to a directory, binary and new files, literal path characters, search, CRLF text, executable bits and a stale save. Both local and Hermes runs passed on December 13.

## Vim keys

Turn on **Use Vim key bindings** under General when using the built-in editor. AppKit still owns text input, selection and undo. The mode indicator appears next to the cursor position. Normal and Visual mode support motions such as `h j k l`, `w b e`, `0 ^ $`, `gg` and `G`. Try `v` to select, `y` to copy, `p` to paste, `dd` to delete a line, `u` to undo and ⌃R to redo. Use `i`, `a` or `o` to start typing and Escape to finish.

Vim uses hybrid line numbers in all modes. The current line shows its absolute number, and the other lines show their distance from it. The gutter and position readout follow the active end of a Visual selection, even if `o` swaps the ends without changing the selected range. The ordinary editor uses absolute numbers.

Normal mode draws a block cursor. ⌃D and ⌃U move by half a viewport. Try `:w`, `:wq` or `:q` and Return. When installed in Homebrew or ~/.local/bin, Neovim interprets keys in an in-memory document. It receives no project path. Native mode supplies a smaller set when Neovim is unavailable. The code editor keeps the file tree and guards writes with its existing local or SSH conflict checks.

```mermaid
sequenceDiagram
    participant View as AppKit editor
    participant Keys as Headless Neovim
    participant File as Local or SSH file
    View->>Keys: Key, viewport and changed document
    Keys-->>View: Mode, motion, selection and any edit
    Keys-->>View: Write and close request
    View->>File: Save against last observed revision
    File-->>View: Conflict or confirmed save
    Note over View: Close only after a successful write
```

⌃N moves focus between the document and its tree. In the tree the selected row has an absolute number. Other rows show their distance from the selection. Move with `5j`, `2k`, `12G`, `gg` or `G`. Use `h` for collapse or parent, `l` for expand or child and Return or `o` to open. A short input queue waits for the expanded folders to load, including over SSH. Escape cancels pending input.

**Custom Vim mappings** accepts a single Normal mode key mapped to a supported motion, edit, save, find or tree action. Insert mode accepts one or two characters mapped to Escape. Import reads supported mappings once, skips other lines and never executes Vimscript. Examples follow.

```vim
nnoremap H ^
nnoremap L $
nnoremap <Space> :NERDTreeToggle<CR>
inoremap jk <Esc>
```

For plugins, shell commands or full Vim configuration choose the terminal editor. Run `python3 tests/embedded_vim.py` to exercise motions, partial commands, Unicode and the save bridge. Run `xcrun swiftc -swift-version 6 mac/Vim.swift tests/VimTests.swift -o .build/vim-test && .build/vim-test` to exercise native editing and mapping behavior.

## Inline feedback

Comments belong to the space. Closing a review preserves them. Closing the space removes them. The review window rechecks the canonical patch before submitting a note. During a concurrent edit the author can copy the draft and refresh. The original digest stays on each comment, so a later edit can only move a note into history. A new patch never inherits the old line's feedback. The speech bubbles include resolved comments and comments on files that disappeared. Replies share the original line and patch. Resolving hides the entire thread from open feedback. Replying to a resolved thread reopens it. Edits and deletes target a unique comment or reply ID in the current space, host and project. Deleting a reply leaves its siblings intact. Deleting the opening comment removes the whole thread. Old workspaces load with empty reply lists.

```mermaid
flowchart LR
    Line["Old or new line"] --> Check{"Patch digest still current?"}
    Check -->|No| Draft["Retain the draft"]
    Check -->|Yes| Space["Space comments"]
    Space --> Match{"Same host, root, layer, file and digest?"}
    Match -->|Yes| Inline["Show under the row"]
    Match -->|No| History["Keep in review history"]
    Space -->|Unresolved only| Inspect["Agent inspection within this space"]
```

The agent receives the comment body and location metadata including the original hash. Inspection does not run Git. Agents must check whether feedback still applies. Remote control cannot resolve or create review notes. No GitHub account or outgoing GitHub request is involved.
