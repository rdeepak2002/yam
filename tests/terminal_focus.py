"""Check real Mac keyboard focus through the focus events received by tmux."""
from contextlib import contextmanager
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile

from window_lifecycle import wait_for


# tmux can echo a command before Ghostty has attached. Wait for an OSC
# title to travel through the Mac view and back to the workspace service
# before splitting the first terminal in a freshly launched app.
READY_TITLE = "YAM terminal ready"
READY_COMMAND = rf"printf '\033]2;{READY_TITLE}\007'; "


def wait_for_terminal(yam, pane, *, require_focus=False):
    def ready():
        tabs = json.loads(yam("list"))["spaces"][0]["tabs"]
        return any(t["root"]["id"] == pane and t["root"]["title"] == READY_TITLE for t in tabs)

    wait_for(ready, "terminal title in the Mac workspace", timeout=90)
    if require_focus or os.environ.get("GITHUB_ACTIONS") == "true":
        yam.require_foreground()


@contextmanager
def desktop(app, root, **settings):
    env = dict(os.environ, YAM_HOME=str(root), YAM_CWD=str(root), YAM_TRACE_FOCUS="1", YAM_TRACE_CAPTURE="1")
    for key in ("YAM_PANE", "YAM_PRINT_WINDOW"):
        env.pop(key, None)
    root.mkdir(mode=0o700)
    # Isolated UI tests must not advertise the test workspace or trigger
    # macOS permission prompts over the WebKit/terminal window on clean Macs.
    settings.setdefault("resumeSharing", False)
    settings.setdefault("notifications", False)
    settings.setdefault("disabledPermissions", ["chrome", "screen", "accessibility"])
    (root / "settings.json").write_text(json.dumps(dict(
        onboardingComplete=True,
        defaultPanel="selector", appShortcuts=True, fitApps=True, overrides={}, **settings)))
    # Accept the current OS for this isolated process only, including on CI
    # runners with a different patch release. No persistent defaults change.
    version = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    version = ".".join((version.split(".") + ["0", "0"])[:3])
    process = subprocess.Popen([app / "Contents/MacOS/YAM", "-acknowledgedMacOSVersion", version,
                                "-SUEnableAutomaticChecks", "NO"], env=env)

    def yam(*args, timeout=5, stderr=None):
        return subprocess.check_output([app / "Contents/Helpers/yam", *args],
                                       env=env, text=True, timeout=timeout, stderr=stderr).strip()

    def app_id(*args):
        return subprocess.check_output(["lsappinfo", "-nonames", *args], text=True, timeout=3).strip()

    def frontmost():
        if process.poll() is not None:
            raise RuntimeError(f"{root.name} YAM exited with status {process.returncode}")
        return app_id("front") == instance

    def require_foreground():
        # The socket can be ready before activation, and starting WebKit
        # can move another app in front. Only request focus on hosted CI.
        # Use a normal Launch Services request. macOS can reject setfront
        # even when lsappinfo exits successfully. Verify the exact process
        # afterwards since both test windows use the same app bundle.
        if not frontmost() and os.environ.get("GITHUB_ACTIONS") == "true":
            front = app_id("front")
            if front:
                subprocess.run(["lsappinfo", "info", "-only", "bundleID", front], timeout=3)
            print(f"Activating {root.name} YAM {instance}", flush=True)
            subprocess.run(["/usr/bin/open", "-a", str(app)], check=True, timeout=10)
        wait_for(frontmost, f"{root.name} YAM instance to own the keyboard", timeout=20)

    try:
        wait_for((root / "yam.sock").exists, "workspace startup", timeout=30)
        instance = wait_for(lambda: app_id("find", f"pid={process.pid}"),
                            f"{root.name} YAM to register with Launch Services", timeout=20)
        require_foreground()
        yam.pid = process.pid
        yam.frontmost = frontmost
        yam.require_foreground = require_foreground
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
        pane = yam("tab", "command", "--value", READY_COMMAND + "exec /bin/cat")
        last = None

        def focused(expected, smaller_than=None):
            nonlocal last
            # Missing clients are never evidence of a focus-out event.
            result = subprocess.run([tmux, "-L", "yam-" + pane, "list-clients", "-F",
                                     "#{client_flags} #{client_width}x#{client_height}"],
                                    capture_output=True, text=True, timeout=3)
            rows = result.stdout.splitlines()
            if rows != last:
                print("Terminal client", rows, "first window frontmost", yam.frontmost(), flush=True)
                last = rows
            if result.returncode or len(rows) != 1:
                return False
            raw, _, size = rows[0].partition(" ")
            flags = raw.split(",")
            if "attached" not in flags or ("focused" in flags) != expected:
                return False
            width = int(size.partition("x")[0])
            return width if smaller_than is None or width < smaller_than else False

        try:
            # tmux marks new clients focused even in a background window.
            wait_for_terminal(yam, pane, require_focus=True)
            width = wait_for(lambda: focused(True), "foreground terminal", timeout=15)
            yam("split", "selector")
            # Detaching the old full-width view also emits focus-out.
            # Only accept focus-out in the new, narrower terminal.
            wait_for(lambda: focused(False, width), "unfocused split terminal", timeout=15)
            yam("focus", pane)
            wait_for(lambda: focused(True, width), "refocused split terminal", timeout=15)
            with desktop(app, root / "second"):
                wait_for(lambda: focused(False, width), "terminal losing focus to another window", timeout=15)
            print("Terminal focus followed the selected split and the active Mac window")
        finally:
            yam("close", pane)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-focus-", dir="/tmp") as folder:
        check(Path(sys.argv[1]).resolve(), Path(folder))
