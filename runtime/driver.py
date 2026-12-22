#!/usr/bin/env python3
"""Portable tmux-side adapter. The same file runs on macOS and SSH hosts."""
import json
import os
import shlex
from pathlib import Path
import shutil
import subprocess
import sys
import time
import uuid
import harness
import recovery
from controls import Controls
from recovery import atomic

root = Path(__file__).resolve().parents[1]
pane = root.name.removeprefix(".yam-session-")
uuid.UUID(pane)
tmux = ["tmux", "-L", "yam-" + pane]
driver = root / "bin" / "yam"
record = root / "conversation"
controls = Controls(root)
preset = json.loads((root / "preset.json").read_text())


def emit(args):
    if preset["local"]:
        executable = os.environ["YAM_EXECUTABLE"]
        # Let the CLI apply its normal default without duplicating an
        # explicit --from supplied by a local caller.
        os.environ["YAM_PANE"] = pane
        os.execv(executable, [executable, *args])
    controls.enqueue(args)


def terminal_input():
    """The tmux client passes fd 0 to its server, even when fd 1 is the PTY."""
    if os.isatty(0):
        return
    # A login wrapper can redirect stdin during launch. Only reuse a
    # read/write terminal inherited from this panel, never another console.
    import fcntl
    for fd in (1, 2):
        if os.isatty(fd) and fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDWR:
            os.dup2(fd, 0)
            return
    sys.exit("The panel has no interactive terminal. Press Return to reconnect.")


def attach():
    terminal_input()
    os.environ.update(YAM_PANE=pane, YAM_DIR=str(root), TERM="xterm-256color")
    os.environ.setdefault("COLORTERM", "truecolor")
    if sys.platform == "darwin" and "NO_COLOR" not in os.environ:
        os.environ.setdefault("CLICOLOR", "1")
    folder = Path(preset["cwd"]).expanduser()
    if not folder.is_dir():
        print(f"Folder unavailable: {folder}. Starting in home.", file=sys.stderr)
        folder = Path.home()
    if not shutil.which("tmux"):
        sys.exit("Install tmux on this machine to run terminals in YAM.")
    config = root / "tmux.conf"
    atomic(config, """set -g status off
set -g prefix None
unbind-key -a -T prefix
set -g mouse on
set -g focus-events on
set -s extended-keys on
set -sq extended-keys-format csi-u
set -g set-titles on
set -g set-titles-string '#{pane_title}'
set -g history-limit 50000
set -g default-terminal tmux-256color
set -as terminal-features ',xterm-256color:RGB'
set -sg escape-time 5
set -g allow-passthrough on
""")
    # Advertise OSC 8 on each client, including reattaches to an existing server.
    # Keep older SSH hosts that predate -T usable for ordinary terminal work.
    features = ["-T", "hyperlinks"]
    if not preset["local"] and subprocess.run(
            ["tmux", *features, "-V"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        features = []
    os.execvp("tmux", [*tmux, "-u", *features, "-f", str(config), "new-session", "-A",
                         "-s", "main", "-c", str(folder), str(driver), "_launch"])


# The npm launcher for native Claude Code reports claude.exe even on macOS.
# tmux and ps may report different names for the same foreground process.
agents = {"codex": "Codex", "claude": "Claude Code", "claude.exe": "Claude Code", "pi": "Pi",
          "aider": "Aider", "gemini": "Gemini", "opencode": "OpenCode"}


def foreground_agent(name, tty):
    name = Path(name).name.lower()
    if name != "codex" and name in agents:
        return agents[name], None
    if not name.startswith(("python", "node", "bun", "deno", "codex")) or not tty.startswith("/dev/"):
        return "", None
    # tmux can report a preset's interpreter. Inspect only executable names
    # in this tty's foreground group. Never collect prompts or process argv.
    processes = subprocess.run(["ps", "-t", tty[5:], "-o", "pgid=,tpgid=,pid=,comm="],
                               capture_output=True, text=True)
    for row in processes.stdout.splitlines():
        fields = row.split(None, 3)
        if len(fields) == 4 and fields[0] == fields[1]:
            agent = agents.get(Path(fields[3]).name.lower())
            if agent:
                return agent, int(fields[2])
    return agents.get(name, ""), None


def observe():
    print(json.dumps(["_attached"]), flush=True)
    previous = None
    previous_agent = None
    previous_mouse = None
    check_identity = 0
    previous_pid = None
    saved = None
    for _ in controls.samples(os.environ["YAM_GENERATION"]):
        info = subprocess.run([*tmux, "display-message", "-p", "-t", "main",
                               "#{pane_current_command}\t#{pane_tty}\t#{alternate_on}\t#{window_activity}:#{history_size}:"
                               "#{cursor_x}:#{cursor_y}\t#{mouse_any_flag}#{mouse_standard_flag}"
                               "#{mouse_button_flag}#{mouse_all_flag}\t#{pane_current_path}"], capture_output=True, text=True)
        if info.returncode:
            return
        name, tty, alternate, activity, mouse_flags, cwd = info.stdout.rstrip("\n").split("\t", 5)
        mouse = "1" if "1" in mouse_flags else "0"
        if mouse != previous_mouse:
            print(json.dumps(["_mouse", mouse]), flush=True)
            previous_mouse = mouse
        if alternate == "0" and activity != saved:
            try:
                recovery.snapshot(root, tmux)
                saved = activity
            except OSError as error:
                print(f"Could not save terminal output: {error}", file=sys.stderr)
        agent, pid = foreground_agent(name, tty)
        if agent == "Codex" and (pid != previous_pid or time.monotonic() >= check_identity):
            running = harness.active(root) if preset["kind"] == "shell" else None
            session = recovery.codex_identity(pid) if running or preset["kind"] == "codex" else None
            if session and running:
                if harness.saved_session(root, running) != session:
                    harness.remember_codex(root, running["id"], session)
            elif session and (not record.exists() or record.read_text().strip() != session):
                atomic(record, session)
            check_identity = time.monotonic() + (30 if session else 4)
        previous_pid = pid
        if agent != previous_agent:
            print(json.dumps(["_agent", agent]), flush=True)
            previous_agent = agent
        if cwd and cwd != previous:
            if previous is not None or preset["cwd"] == "~":
                print(json.dumps(["cwd", cwd]), flush=True)
            previous = cwd


def codex_event(event, identifier):
    # Some releases report a different backend thread UUID in notify.
    thread = recovery.codex_identity(os.getppid()) or event.get("thread-id") or event.get("session_id")
    if thread:
        session = str(uuid.UUID(thread))
        if preset["kind"] == "shell":
            if not harness.remember_codex(root, identifier, session):
                return
        else:
            atomic(record, session)
    if event.get("type") == "agent-turn-complete":
        controls.enqueue(["notify", "--if-idle", "Codex finished its turn"])


def launch():
    recovery.restore_output(root)
    os.environ["PATH"] = str(root / "bin") + os.pathsep + os.environ["PATH"]
    for key in ("CODEX_THREAD_ID", "CODEX_SHELL", "CLAUDECODE", "CLAUDE_CODE_ENTRYPOINT"):
        os.environ.pop(key, None)
    kind = preset["kind"]
    instructions = preset["instructions"]
    session = record.read_text().strip() if record.exists() else ""
    shell = os.environ.get("SHELL") or "/bin/sh"
    if (root / "nvim.json").is_file() and shutil.which("nvim"):
        command = [str(root / "bin" / "nvim")]
        os.environ["YAM_NVIM_RESUME"] = "1"
    elif kind in harness.KINDS:
        command = harness.command(driver, kind, instructions, pane, session)
    elif kind == "tool":
        try:
            spec = json.loads(preset["command"])
            arguments = shlex.split(spec.get("arguments", ""))
            if spec.get("file"):
                if "." in arguments:
                    arguments[arguments.index(".")] = spec["file"]
                else:
                    arguments.append(spec["file"])
            command = [os.path.expanduser(spec["program"]), *arguments]
        except (KeyError, TypeError, ValueError) as error:
            print(f"Check the editor command in Settings. {error}")
            command = []
    elif kind == "command":
        script = (preset["resume"] if session else "") or preset["command"]
        command = [shell, "-lc", script]
        atomic(record, pane)
    else:
        command = []
    if command and kind in harness.KINDS:
        try:
            # Parse quoting once, but never evaluate a command or expand variables.
            command[1:1] = shlex.split(preset.get("agent_arguments", ""))
            if kind in ("claude", "pi") and shutil.which(kind):
                atomic(record, session or pane)
        except ValueError as error:
            print(f"Check {kind} arguments in YAM Settings. {error}")
            command = []
    if command:
        try:
            result = subprocess.run(command)
            if result.returncode:
                print(f"{kind} exited with status {result.returncode}.")
        except (OSError, ValueError) as error:
            print(f"Unable to launch {command[0]}. Check your login PATH. {error}")
    os.environ.pop("YAM_NVIM_RESUME", None)
    sys.stdout.flush()
    managed = kind == "shell" and preset.get("resume_terminal_agents", True)
    recovery.interactive_shell(root, shell, harness.shell_setup() if managed else "")


def main(args):
    if sys.argv[1] == "nvim":
        recovery.nvim(root, args)
    elif args == ["_attach"]:
        attach()
    elif args == ["_launch"]:
        launch()
    elif len(args) == 2 and args[0] == "_interactive":
        harness.interactive(root, driver, preset, args[1])
    elif args == ["_observe"]:
        observe()
    elif args == ["_mcp"]:
        import workspace_tools
        workspace_tools.serve(driver, preset["local"])
    elif args and args[0] in ("screenshot", "control"):
        import workspace_tools
        workspace_tools.panel_cli(controls, args)
    elif args == ["inspect"] and not preset["local"]:
        controls.request(args)
    elif args == ["clear"] or (len(args) == 2 and args[0] == "notify" and not args[1].startswith("-")):
        # A question should survive closing the UI, just like turn callbacks.
        controls.enqueue(args)
        print("Queued for this pane.")
    elif args and args[0] == "_codex":
        # Live presets started before this adapter update omitted the launch ID.
        payload = args[1:]
        identifier = payload.pop(0) if payload and not payload[0].lstrip().startswith("{") else pane
        codex_event(json.loads(payload[0]) if payload else json.load(sys.stdin), identifier)
    elif len(args) == 2 and args[0] == "_activity":
        actions = {
            "started": ["clear"],
            "claude-finished": ["notify", "--if-idle", "Claude finished its turn"],
            "claude-input": ["notify", "Claude needs your input"],
            "pi-finished": ["notify", "--if-idle", "Pi finished its turn"],
        }
        controls.enqueue(actions[args[1]])
    elif not args:
        print(preset["instructions"])
    else:
        if args[0] == "cwd" and len(args) == 2:
            folder = Path(args[1]).expanduser()
            if not folder.is_dir():
                sys.exit("Directory unavailable on this machine. Create the folder first.")
            args[1] = str(folder.resolve(strict=True))
        if not preset["local"] and args[0] in ("cwd", "split", "tab", "space", "app", "open", "preview", "browser", "title", "notify", "clear"):
            controls.request(args)
        else:
            emit(args)


if __name__ == "__main__":
    main(sys.argv[2:])
