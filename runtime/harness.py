"""Agent commands shared by presets and interactive Terminal sessions."""
import json
import os
from pathlib import Path
import shlex
import shutil
import signal
import subprocess
import sys
import uuid

from recovery import atomic

KINDS = ("codex", "claude", "pi")


def claude_hooks(driver):
    def hook(event, matcher=""):
        command = shlex.join([str(driver), "_activity", event])
        return [{"matcher": matcher, "hooks": [{"type": "command", "command": command, "timeout": 3}]}]

    return json.dumps({"hooks": {
        "UserPromptSubmit": hook("started"),
        "Stop": hook("claude-finished"),
        "Notification": hook("claude-input", "permission_prompt|elicitation_dialog|agent_needs_input"),
    }})


def command(driver, kind, instructions, identifier, session):
    if kind == "codex":
        hook = [str(driver), "_codex", identifier]
        args = ["codex", "-c", "developer_instructions=" + json.dumps(instructions),
                "-c", "notify=" + json.dumps(hook), "-c", "check_for_update_on_startup=false",
                "-c", "mcp_servers.yam.command=" + json.dumps(str(driver)),
                "-c", 'mcp_servers.yam.args=["_mcp"]',
                "-c", 'mcp_servers.yam.env_vars=["YAM_HOME","YAM_EXECUTABLE","YAM_PYTHON"]']
        if session:
            args.extend(["resume", session])
        return args
    if kind not in ("claude", "pi"):
        raise ValueError("Unknown agent")
    flag = "--resume" if kind == "claude" and session else "--session-id"
    args = [kind, flag, session or identifier, "--append-system-prompt", instructions]
    if kind == "claude":
        config = {"mcpServers": {"yam": {"command": str(driver), "args": ["_mcp"]}}}
        # Claude 2.0 writes inline --settings to TMPDIR and watches its
        # entire parent. On macOS even an unrelated Unix socket there can
        # break startup. Keep the watch inside this pane, also on resume.
        directory = driver.parent.parent / "claude-settings"
        directory.mkdir(mode=0o700, exist_ok=True)
        settings = directory / "hooks.json"
        atomic(settings, claude_hooks(driver))
        args.extend(["--mcp-config", json.dumps(config), "--settings", str(settings)])
    else:
        args.extend(["-e", str(driver.with_name("pi.js"))])
    return args


def shell_setup():
    # Install functions only in the pane's own interactive shell, after the
    # user's rc files. Never place agent shims on PATH or export functions.
    code = ""
    for kind in KINDS:
        code += f"""
if [[ "$(command -v {kind})" == /* ]]; then
    function {kind} {{
        if [[ $# == 0 && -t 0 && -t 1 && -t 2 ]]; then
            "$YAM_DIR/bin/yam" _interactive {kind}
        else
            command {kind} "$@"
        fi
    }}
fi
"""
    return code + """
if [[ -f "$YAM_DIR/interactive.json" ]]; then
    "$YAM_DIR/bin/yam" _interactive resume
fi
"""


def active(root):
    try:
        info = json.loads((root / "interactive.json").read_text())
        if (info["kind"] in KINDS and str(uuid.UUID(info["id"])) == info["id"]
                and Path(info["cwd"]).is_absolute()):
            return info
    except (FileNotFoundError, ValueError, TypeError, KeyError, AttributeError):
        pass
    return None


def remember_codex(root, identifier, session):
    # Never let a delayed callback from one launch replace a newer conversation.
    current = active(root)
    if current and current["kind"] == "codex" and current["id"] == identifier:
        atomic(root / "interactive-thread", identifier + " " + session)
        return True
    return False


def saved_session(root, info):
    if info["kind"] != "codex":
        return info["id"]
    try:
        launch, session = (root / "interactive-thread").read_text().split()
        if launch == info["id"]:
            return str(uuid.UUID(session))
    except (FileNotFoundError, ValueError):
        pass
    return ""


def interactive(root, driver, preset, action):
    if preset["kind"] != "shell" or not sys.stdin.isatty() or not sys.stdout.isatty():
        sys.exit("Start an agent in an interactive YAM terminal.")
    marker = root / "interactive.json"
    if action == "resume":
        info = active(root)
        if not info:
            sys.exit("YAM could not read the saved agent. Start a new agent to replace it.")
        session = saved_session(root, info)
        if not session:
            sys.exit("No saved Codex thread was available. Use codex resume to choose one.")
    elif action in KINDS:
        if os.tcgetpgrp(0) != os.getpgrp() or not preset.get("resume_terminal_agents", True):
            os.execvp(action, [action])
        info = {"kind": action, "id": str(uuid.uuid4()), "cwd": os.getcwd()}
        session = ""
    else:
        sys.exit("Unknown agent")
    kind = info["kind"]
    if not shutil.which(kind):
        sys.exit(f"Install {kind} on this machine or check your PATH, then reopen the terminal.")
    if not Path(info["cwd"]).is_dir():
        sys.exit(f"The original folder for {kind} is unavailable. Restore it before resuming.")
    # Preset arguments can change approval permissions. A plain command
    # always keeps the harness defaults, including after a restart.
    args = command(driver, kind, preset["instructions"], info["id"], session)
    atomic(marker, json.dumps(info))
    # The shell and agent share a foreground process group. Let the agent
    # handle Ctrl-C. On hangup or process loss the checkpoint stays on disk.
    signal.signal(signal.SIGINT, lambda *_: None)
    try:
        status = subprocess.run(args, cwd=info["cwd"]).returncode
    except OSError:
        sys.exit(f"Could not start {kind}. Check the executable and project folder.")
    if action == "resume" and status not in (0, 130, -signal.SIGINT):
        print(f"{kind} could not resume. YAM kept the checkpoint for the next restart.", file=sys.stderr)
    elif status not in (-signal.SIGHUP, -signal.SIGTERM, -signal.SIGKILL):
        marker.unlink(missing_ok=True)
        (root / "interactive-thread").unlink(missing_ok=True)
    sys.exit(status if status >= 0 else 128 - status)
