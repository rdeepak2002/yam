#!/usr/bin/env python3
"""Portable tmux-side adapter. The same file runs on macOS and SSH hosts."""
import json
import os
import select
import shlex
from pathlib import Path
import shutil
import subprocess
import sys
import time
import uuid
import recovery
from recovery import atomic

root = Path(__file__).resolve().parents[1]
pane = root.name.removeprefix(".yam-session-")
uuid.UUID(pane)
tmux = ["tmux", "-L", "yam-" + pane]
driver = root / "bin" / "yam"
record = root / "conversation"
preset = json.loads((root / "preset.json").read_text())


def emit(args):
    if preset["local"]:
        executable = os.environ["YAM_EXECUTABLE"]
        os.execv(executable, [executable, "--from", pane, *args])
    enqueue(args)


def enqueue(args):
    # Harness callbacks must not wait for an SSH round trip, or for the Mac
    # to reopen. The observer drains these on its next connection.
    event = root / ("event-%020d-%s" % (time.time_ns(), uuid.uuid4().hex))
    atomic(event, json.dumps(args))


def attach():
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
set -g set-titles on
set -g set-titles-string '#{pane_title}'
set -g history-limit 50000
set -g default-terminal tmux-256color
set -as terminal-features ',xterm-256color:RGB'
set -sg escape-time 5
set -g allow-passthrough on
""")
    os.execvp("tmux", [*tmux, "-u", "-f", str(config), "new-session", "-A",
                         "-s", "main", "-c", str(folder), str(driver), "_launch"])


agents = {"codex": "Codex", "claude": "Claude Code", "pi": "Pi",
          "aider": "Aider", "gemini": "Gemini", "opencode": "OpenCode"}


def foreground_agent(name, tty):
    name = name.lower()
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
    saved = None
    parent = os.getppid()
    while parent != 1 and os.getppid() == parent:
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
        if agent == "Codex" and preset["kind"] == "codex" and time.monotonic() >= check_identity:
            session = recovery.codex_identity(pid)
            if session and (not record.exists() or record.read_text().strip() != session):
                atomic(record, session)
            check_identity = time.monotonic() + (30 if session else 4)
        if agent != previous_agent:
            print(json.dumps(["_agent", agent]), flush=True)
            previous_agent = agent
        if cwd and cwd != previous:
            if previous is not None or preset["cwd"] == "~":
                print(json.dumps(["cwd", cwd]), flush=True)
            previous = cwd
        for event in sorted(root.glob("event-*-*")):
            print(event.read_text(), flush=True)
            event.unlink(missing_ok=True)
        if select.select([sys.stdin], [], [], 1.2)[0]:
            line = sys.stdin.readline()
            if not line:
                return
            token, data = json.loads(line)
            atomic(root / ("reply-" + str(uuid.UUID(token))), json.dumps(data))


def remote_request(args):
    token = str(uuid.uuid4())
    reply = root / ("reply-" + token)
    inspect = args == ["inspect"]
    emit(["_inspect", token] if inspect else ["_request", token, *args])
    for _ in range(150):
        if reply.is_file():
            data = json.loads(reply.read_text())
            reply.unlink(missing_ok=True)
            if "error" in data:
                sys.exit(data["error"])
            print(json.dumps(data) if inspect else data["pane"])
            return
        time.sleep(0.1)
    sys.exit("YAM is offline. Reconnect the pane and retry.")


def codex_event(event):
    # Some releases report a different backend thread UUID in notify.
    thread = recovery.codex_identity(os.getppid()) or event.get("thread-id") or event.get("session_id")
    if thread:
        atomic(record, str(uuid.UUID(thread)))
    if event.get("type") == "agent-turn-complete":
        enqueue(["notify", "--if-idle", "Codex finished its turn"])


def claude_hooks():
    def hook(event, matcher=""):
        command = shlex.join([str(driver), "_activity", event])
        return [{"matcher": matcher, "hooks": [{"type": "command", "command": command, "timeout": 3}]}]

    return json.dumps({"hooks": {
        "UserPromptSubmit": hook("started"),
        "Stop": hook("claude-finished"),
        "Notification": hook("claude-input", "permission_prompt|elicitation_dialog|agent_needs_input"),
    }})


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
    elif kind == "codex":
        hook = json.dumps([str(driver), "_codex"])
        command = ["codex", "-c", "developer_instructions=" + json.dumps(instructions),
                   "-c", "notify=" + hook, "-c", "check_for_update_on_startup=false",
                   "-c", "mcp_servers.yam.command=" + json.dumps(str(driver)),
                   "-c", 'mcp_servers.yam.args=["_mcp"]',
                   "-c", 'mcp_servers.yam.env_vars=["YAM_HOME","YAM_EXECUTABLE"]']
        if session:
            command.extend(["resume", session])
    elif kind in ("claude", "pi"):
        identifier = session or pane
        flag = "--resume" if kind == "claude" and session else "--session-id"
        command = [kind, flag, identifier, "--append-system-prompt", instructions]
        if kind == "claude":
            config = {"mcpServers": {"yam": {"command": str(driver), "args": ["_mcp"]}}}
            command.extend(["--mcp-config", json.dumps(config), "--settings", claude_hooks()])
        else:
            command.extend(["-e", str(driver.with_name("pi.js"))])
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
    if command and command[0] in ("codex", "claude", "pi"):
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
    recovery.interactive_shell(root, shell)


def main(args):
    if sys.argv[1] == "nvim":
        recovery.nvim(root, args)
    elif args == ["_attach"]:
        attach()
    elif args == ["_launch"]:
        launch()
    elif args == ["_observe"]:
        observe()
    elif args == ["_mcp"]:
        import workspace_tools
        workspace_tools.serve(driver, preset["local"])
    elif args == ["inspect"] and not preset["local"]:
        remote_request(args)
    elif args and args[0] == "_codex":
        codex_event(json.loads(args[1]) if len(args) > 1 else json.load(sys.stdin))
    elif len(args) == 2 and args[0] == "_activity":
        actions = {
            "started": ["clear"],
            "claude-finished": ["notify", "--if-idle", "Claude finished its turn"],
            "claude-input": ["notify", "Claude needs your input"],
            "pi-finished": ["notify", "--if-idle", "Pi finished its turn"],
        }
        enqueue(actions[args[1]])
    elif not args:
        print(preset["instructions"])
    else:
        if args[0] == "cwd" and len(args) == 2:
            folder = Path(args[1]).expanduser()
            if not folder.is_dir():
                sys.exit("Directory unavailable on this machine. Create the folder first.")
            args[1] = str(folder.resolve(strict=True))
        if not preset["local"] and args[0] in ("cwd", "split", "tab", "space", "app", "preview", "browser", "title", "notify", "clear"):
            remote_request(args)
        else:
            emit(args)


if __name__ == "__main__":
    main(sys.argv[2:])
