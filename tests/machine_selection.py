"""Exercise a mixed-host split in an isolated Mac workspace. SSH is opt-in."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile
import uuid

from terminal_focus import READY_COMMAND, desktop, wait_for, wait_for_terminal


def check(app, root, host):
    profiles = [dict(id=str(uuid.uuid4()), name="Build", host=host, directory="/tmp", kind="shell")] if host else []
    with desktop(app, root, machines=profiles, resumeSharing=False) as yam:
        def panels():
            tab, = json.loads(yam("inspect"))["tabs"]
            return {p["id"]: p for p in tab["panes"]}

        def ready(panel, token):
            try:
                return token in yam("capture", panel)
            except subprocess.CalledProcessError:
                return False  # tmux has not attached yet

        parent, = panels()
        sessions = []
        try:
            yam("--from", parent, "target", host or "local", "--cwd", "/tmp")
            assert panels()[parent]["cwd"] == "/tmp"
            command = "printf 'parent-%s-%s\\n' \"$(uname -s)\" \"$PWD\"; exec /bin/cat"
            parent = yam("--from", parent, "choose", "command", "--value", READY_COMMAND + command)
            sessions.append(parent)
            wait_for_terminal(yam, parent)
            wait_for(lambda: ready(parent, "parent-" + ("Linux" if host else "Darwin") + "-/tmp"),
                     "parent terminal on selected machine", timeout=60)
            child = yam("--from", parent, "split", "selector", "--down")
            split = panels()
            assert split[parent]["host"] == split[child]["host"] == (host or "local")
            yam("--from", child, "target", "local", "--cwd", str(root))
            child = yam("--from", child, "choose", "command", "--value", command.replace("parent-", "child-"))
            sessions.append(child)
            wait_for(lambda: ready(child, "child-Darwin-"), "local child", timeout=45)
            assert panels()[child]["host"] == "local" and panels()[child]["cwd"] == str(root)
            assert panels()[parent]["host"] == (host or "local")
            yam("send", parent, "parent-still-live", "--enter")
            wait_for(lambda: ready(parent, "parent-still-live"), "original session alive")
            assert "parent-still-live" not in yam("capture", child)
        finally:
            for panel in reversed(sessions):
                yam("close", panel)
            if host and sessions:
                # Only the session just created by this test may be inspected.
                token = str(uuid.UUID(parent))
                wait_for(lambda: subprocess.run(
                    ["ssh", "-oBatchMode=yes", "--", host, f'test ! -e "$HOME/.yam-session-{token}"'],
                    timeout=12).returncode == 0, "remote session cleanup", timeout=40)
    print("Panel machine selection, split inheritance and terminal isolation passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--ssh", help="Optional configured Linux SSH alias with tmux and Python 3")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="yam-target-") as root:
        check(args.app.resolve(), Path(root).resolve() / "mac", args.ssh)
