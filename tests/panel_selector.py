"""Mac UI test for the nine panel selector actions. Requires PyObjC,
Accessibility access, screen access and installed Codex, Claude Code and Pi.
Uses disposable settings and --version for agents. See agent_recovery.py for turns.
"""
import json
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import time

import ApplicationServices as ax

from editor_review import attribute, descendants
from terminal_focus import desktop, wait_for


OPTIONS = {"Terminal": "shell", "Browser": "browser", "Editor": "editor", "Changes (Diff)": "review",
           "Codex": "codex", "Claude Code": "claude", "Pi": "pi", "Window or Chrome Tab…": "window",
           "More Presets…": "preset"}


def check(app, root):
    args = {kind: "--version" for kind in ("codex", "claude", "pi")}
    with desktop(app, root, disabledPermissions=[], agentArguments=args, browserURL="about:blank") as yam:
        window = ax.AXUIElementCreateApplication(yam.pid)
        subprocess.run(["git", "init", "-q", str(root)], check=True)

        def buttons():
            result = {}
            for item in descendants(window):
                if attribute(item, "Role") == "AXButton":
                    title = attribute(item, "Title") or attribute(item, "Description") or ""
                    result[title.split(", ")[0]] = item
            return result

        def press(title):
            item = wait_for(lambda: buttons().get(title), title)
            assert ax.AXUIElementPerformAction(item, "AXPress") == 0, title
            time.sleep(.2)

        def panel():
            tab, = json.loads(yam("inspect"))["tabs"]
            pane, = tab["panes"]
            return pane

        def agent_output(pane):
            try:
                return yam("capture", pane, stderr=subprocess.DEVNULL)
            except subprocess.CalledProcessError:
                return ""

        wait_for(lambda: "More Presets…" in buttons(), "panel choices")
        assert [key for key in buttons() if key in OPTIONS] == list(OPTIONS), buttons().keys()
        for title, kind in OPTIONS.items():
            assert panel()["kind"] == "selector"
            press(title)
            if kind == "window":
                wait_for(lambda: "Refresh" in buttons(), "window picker")
                press("Cancel")
                assert panel()["kind"] == "selector"
                print("Window picker opened and cancelled")
                continue
            if kind == "preset":
                wait_for(lambda: "Custom Command" in buttons(), "preset picker")
                press("Choose Preset")
                kind = "shell"
            wait_for(lambda: panel()["kind"] == kind, title + " panel")
            pane = panel()
            assert pane["host"] == "local"
            if kind in args:
                def version():
                    output = agent_output(pane["id"])
                    assert "FSWatcher" not in output and "Unable to launch" not in output
                    return re.search(r"\b\d+\.\d+\.\d+\b", output)

                wait_for(version, title + " version", timeout=15)
            print(title, "opened", kind, flush=True)
            yam("tab", "selector")
            yam("close", pane["id"])
            wait_for(lambda: "More Presets…" in buttons(), "next selector")


    # Disabled capture removes the window option. Ignore unknown and repeated
    # order entries, while appending every other available choice once.
    with desktop(app, root.with_name("restricted"), panelOrder=["editor", "bogus", "editor", "shell"]) as yam:
        window = ax.AXUIElementCreateApplication(yam.pid)
        wait_for(lambda: "More Presets…" in buttons(), "restricted selector")
        labels = [key for key in buttons() if key in OPTIONS or key == "Attach Window…"]
        assert labels == ["Editor", "Terminal", "Browser", "Changes (Diff)",
                          "Codex", "Claude Code", "Pi", "More Presets…"], labels
        print("Restricted access and custom ordering passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-panels-", dir="/tmp") as tmp:
        check(Path(sys.argv[1]).resolve(), Path(tmp).resolve() / "workspace")
