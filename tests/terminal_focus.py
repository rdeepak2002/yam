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
        wait_for((root / "yam.sock").exists, "workspace startup", timeout=15)
        yield yam
    finally:
        process.terminate()
        process.wait(timeout=8)


def check(app, root):
    tmux = app / "Contents/Helpers/tmux"
    with desktop(app, root / "first") as yam:
        pane = yam("tab", "command", "--value", "exec /bin/cat")

        def focused(expected):
            # Missing clients are never evidence of a focus-out event.
            result = subprocess.run([tmux, "-L", "yam-" + pane, "list-clients", "-F", "#{client_flags}"],
                                    capture_output=True, text=True, timeout=3)
            rows = result.stdout.splitlines()
            if result.returncode or len(rows) != 1:
                return False
            flags = rows[0].split(",")
            return "attached" in flags and ("focused" in flags) == expected

        try:
            wait_for(lambda: focused(True), "foreground terminal")
            yam("split", "selector")
            wait_for(lambda: focused(False), "terminal losing focus to a split")
            yam("focus", pane)
            wait_for(lambda: focused(True), "refocused terminal")
            with desktop(app, root / "second"):
                wait_for(lambda: focused(False), "terminal losing focus to another window")
            print("Terminal focus followed the selected split and the active Mac window")
        finally:
            yam("close", pane)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-focus-", dir="/tmp") as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder))
