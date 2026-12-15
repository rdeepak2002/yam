"""Opt-in test on a Mac with Blender and Codex. Launch only fresh documents."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from terminal_focus import desktop, wait_for


def exercise(yam):
    old = subprocess.run(["pgrep", "-x", "Blender"], text=True, capture_output=True)
    assert old.returncode in (0, 1), old.stderr
    existing = set(map(int, old.stdout.split()))
    agent = yam("choose", "codex", "--name", "Blender test")
    panes = []

    def call(*args):
        return yam("--from", agent, *args, timeout=15)

    def window(panel):
        tabs = json.loads(call("inspect"))["tabs"]
        assert len(tabs) == 1
        for row in tabs[0]["panes"]:
            if row["id"] == panel:
                source = row.get("window")
                if source and "Blender" in source.get("title", ""):
                    return source

    def capture(panel):
        # No retries here. Capturing immediately after a split or close
        # exercises the resize while the renderer is switching buffers.
        file = Path(call("capture", panel))
        try:
            image = file.read_bytes()
            assert image.startswith(b"\xff\xd8\xff") and len(image) > 5000
        finally:
            file.unlink(missing_ok=True)

    try:
        sources = []
        for _ in range(2):
            panel = call("app", "Blender", "--new")
            panes.append(panel)
            source = wait_for(lambda: window(panel), "fresh Blender window", timeout=30)
            assert source["pid"] not in existing
            sources.append(source)
        for key in ("pid", "window_id"):
            assert sources[0][key] != sources[1][key]
        for panel, source in zip(panes, sources):
            assert call("app", "Blender", "--pid", str(source["pid"])) == panel
            assert call("app", "Blender", "--window-id", str(source["window_id"])) == panel
            capture(panel)
        yam("close", panes[0])
        panes.pop(0)
        assert window(panes[0])["pid"] == sources[1]["pid"]
        capture(panes[0])
    finally:
        for panel in panes:
            yam("close", panel)
        yam("close", agent)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-blender-") as folder:
        with desktop(Path(sys.argv[1]).resolve(), Path(folder) / "test",
                     disabledPermissions=["chrome"], agentPanelAccess="view") as command:
            exercise(command)
    print("Verified two Blender processes, exact targeting and captures across resize")
