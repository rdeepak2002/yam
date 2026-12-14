"""Check real Mac keyboard focus through the focus events received by tmux."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from window_lifecycle import wait_for


@contextmanager
def desktop(app, root):
    env = dict(os.environ, YAM_HOME=str(root), YAM_CWD=str(root))
    for key in ("YAM_PANE", "YAM_PRINT_WINDOW"):
        env.pop(key, None)
    root.mkdir(mode=0o700)
    (root / "settings.json").write_text(json.dumps(dict(
        onboardingComplete=True, disabledPermissions=["chrome", "screen", "accessibility"],
        defaultPanel="selector", appShortcuts=True, fitApps=True, overrides={})))
    # Accept the current OS for this isolated process only, including on CI
    # runners with a different patch release. No persistent defaults change.
    version = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    version = ".".join((version.split(".") + ["0", "0"])[:3])
    process = subprocess.Popen([app / "Contents/MacOS/YAM", "-acknowledgedMacOSVersion", version], env=env)

    def yam(*args):
        return subprocess.check_output([app / "Contents/Helpers/yam", *args],
                                       env=env, text=True, timeout=5).strip()

    try:
        wait_for((root / "yam.sock").exists, "workspace startup", timeout=30)
        yield yam
    finally:
        failed = sys.exc_info()[0] is not None
        process.terminate()
        try:
            process.wait(timeout=15)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)
            if not failed:
                raise
            print("Stopped the unresponsive test window after failure", file=sys.stderr)


def check(app, root):
    tmux = app / "Contents/Helpers/tmux"
    with desktop(app, root / "first") as yam:
        # tmux marks a new client focused before the terminal can send it
        # events. Wait for an OSC title to go through Ghostty, AppKit and
        # the workspace service before moving the keyboard to another split.
        pane = yam("tab", "command", "--value", r"printf '\033]2;YAM focus ready\007'; exec /bin/cat")

        def ready():
            tabs = json.loads(yam("list"))["spaces"][0]["tabs"]
            return any(t["root"]["id"] == pane and t["root"]["title"] == "YAM focus ready" for t in tabs)

        last = None

        def focused(expected):
            nonlocal last
            # Missing clients are never evidence of a focus-out event.
            result = subprocess.run([tmux, "-L", "yam-" + pane, "list-clients", "-F",
                                     "#{client_flags} #{client_width}x#{client_height}"],
                                    capture_output=True, text=True, timeout=3)
            rows = result.stdout.splitlines()
            if rows != last:
                print("Terminal client", rows, flush=True)
                last = rows
            if result.returncode or len(rows) != 1:
                return False
            flags = rows[0].partition(" ")[0].split(",")
            return "attached" in flags and ("focused" in flags) == expected

        try:
            wait_for(ready, "terminal title in the Mac workspace", timeout=60)
            wait_for(lambda: focused(True), "foreground terminal", timeout=15)
            yam("split", "selector")
            wait_for(lambda: focused(False), "terminal losing focus to a split", timeout=15)
            yam("focus", pane)
            wait_for(lambda: focused(True), "refocused terminal", timeout=15)
            with desktop(app, root / "second"):
                wait_for(lambda: focused(False), "terminal losing focus to another window", timeout=15)
            print("Terminal focus followed the selected split and the active Mac window")
        finally:
            yam("close", pane)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-focus-", dir="/tmp") as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder))
