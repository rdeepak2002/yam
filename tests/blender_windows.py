"""Opt-in test on a Mac with Blender and Codex. Launch only fresh documents."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import tempfile
import time

from terminal_focus import desktop, wait_for


def exercise(yam, during_resize):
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

    def capture(panel, *, hidden=False):
        # No retries here. Capturing immediately after a split or close
        # exercises the resize while the renderer is switching buffers.
        file = Path(yam("--from", agent, "capture", panel, timeout=15,
                        stderr=subprocess.PIPE if hidden else None))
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
            if not during_resize or panel == panes[0]:
                capture(panel)
        if during_resize:
            # On a cold stream, close the sibling while screenshotFrame is
            # awaiting its first buffer. No second capture request on failure.
            with ThreadPoolExecutor(max_workers=1) as worker:
                pending = worker.submit(capture, panes[1])
                time.sleep(0.15)
                yam("close", panes[0])
                panes.pop(0)
                pending.result(timeout=15)
        else:
            yam("close", panes[0])
            panes.pop(0)
        assert window(panes[0])["pid"] == sources[1]["pid"]
        capture(panes[0])
        other = yam("tab", "selector")
        try:
            capture(panes[0], hidden=True)
        except subprocess.CalledProcessError as error:
            assert error.returncode == 1 and "native window's tab" in error.stderr, error.stderr
        else:
            raise AssertionError("A hidden native window returned an image")
        finally:
            yam("close", other)
    finally:
        for panel in panes:
            yam("close", panel)
        yam("close", agent)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--during-resize", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="yam-blender-") as folder:
        with desktop(args.app.resolve(), Path(folder) / "test",
                     disabledPermissions=["chrome"], agentPanelAccess="view") as command:
            exercise(command, args.during_resize)
    print("Verified two Blender processes, exact targeting and captures across resize")
