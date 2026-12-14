# 07 · Files and Git on the active machine

Identify a project by its pane, host and working directory. The shell observer follows directory changes. Agents can also send `yam cwd "$PWD"` or call the cwd tool. A file opened from that location stays pinned to it even if the terminal moves on.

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

Save compares the original SHA-256 digest, writes a temporary file next to the original, checks for a concurrent edit and replaces the file atomically. Ordinary permission bits survive. Hard links, binary files and files above 2 MiB need a different editor. Replacing a file may lose extended attributes or ACLs. Search returns up to 200 matches and skips common dependency and build folders.

Review uses Git's NUL-delimited porcelain status for the entire repository. A path with both index and worktree edits has two independent entries. Staged compares HEAD to index, unstaged compares index to working tree, and new uses a no-index comparison to an empty file. A new symbolic link shows just its target. Git's external diff and text conversion are disabled. A patch larger than 4 MiB reports an error. Keep review state tied to the exact patch digest.

Run `python3 tests/project.py` after `cargo build --locked`. Add `--ssh your-alias` for the remote test. The fixture makes a private temporary repository and checks both sides of a partially staged file, renames, a symbolic link to a directory, binary and new files, literal path characters, search, CRLF text, executable bits and a stale save. Both local and Hermes runs passed on December 13.
