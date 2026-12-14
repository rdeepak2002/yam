# 06 · Shell history and editor recovery

Each terminal owns a private directory on its work machine. A pane that is hidden when YAM launches starts its connection in the background, so recovery and agent events do not depend on visiting a tab.

```mermaid
flowchart TD
    Start[Restore pane by UUID] --> Live{Session still running?}
    Live -->|yes| Attach[Attach to the same tmux server]
    Live -->|no| Output[Render saved text and colors]
    Output --> Editor{Neovim checkpoint?}
    Editor -->|yes| Restore[Rebuild tabs and splits]
    Restore --> Match{File unchanged?}
    Match -->|yes| Buf[Restore edited buffer and cursor]
    Match -->|no| Scratch[Recover edits in an unnamed buffer]
    Editor -->|no| Preset[Resume the selected harness or command]
    Preset --> Shell[Start shell with private history]
    Buf --> Shell
    Scratch --> Shell
```

The live path preserves process memory. The cold path reads an atomic snapshot of the normal terminal screen and up to 1,500 previous lines, capped at 512 KiB. Only printable text, tabs, newlines and color or style sequences are replayed as output. A divider marks the new process. zsh and bash load per-pane history after the user's startup files. The observer skips the alternate screen. Snapshots are sampled while connected and may omit recent output. Scrollback, shell history and unsaved text may contain sensitive information. They live under the account's private `~/.yam-session-<uuid>` directory until explicit pane close.

Interactive `nvim` launched through the pane PATH loads a small Lua adapter. It coalesces changes for 350 ms, records data in JSON, and removes its marker on clean exit. Recovery restores ordinary buffers, tabs, split orientation, cursor and view position. Changes on disk leave the recovered text in an unnamed buffer with `b:yam_original_path`. A dead process's swap can be rotated only if its exact path and inode match. Keep a backup in the pane directory. Unrelated swap warnings remain active.

An explicit executable path, embedded or headless Neovim and other editors can bypass the adapter. Plugin windows, unsaved keystrokes since the last checkpoint, undo trees, shell memory and arbitrary subprocesses have no exact reboot guarantee. Never rerun arbitrary command history to reproduce state.

## Mouse ownership

The private tmux server listens for wheel events so scrollback remains available. Default tmux drag bindings also entered copy mode and cleared the selection on release. The observer now checks mouse flags in its existing status sample. At a normal prompt, Ghostty handles the complete left gesture and its selection persists for ⌘C. A mouse-aware application owns clicks and drags. Shift forces local selection. A program changing mouse mode can take one observer interval to be recognized.

## Verification

Run `python3 tests/recovery.py` and `python3 tests/recovery.py --user-init` with Neovim installed. They exercise the PTY, terminate only the test editor and tmux, verify two tabs, split, cursor, edits, an unnamed buffer and external conflict, then check cleanup. The `--ssh` variant covers remote output and shell history. In the Mac QA run the editor and tmux were stopped while YAM was closed. Reopening YAM restored two unsaved buffers with the cursor on the second line.

Closing a terminal stops its dedicated tmux server. The cleanup process waits up to two seconds for the pane process to flush history before removing the directory. The SSH test installs a delayed shell exit hook and checks that the directory stays gone. Quitting the UI leaves the terminal and history in place.

![Recovered Neovim in the native Mac app](../nvim-recovered.png)
