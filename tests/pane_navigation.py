"""Exercise native views in an isolated Mac workspace. No global keystrokes or credentials."""
from contextlib import contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

import ApplicationServices as ax
import Quartz

from editor_review import attribute, descendants
from window_lifecycle import wait_for


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b'<title>Fixture</title><a href="/result" target="_blank">Open result</a>'
                         b'<button onclick="window.open(\'/other\')">Open popup</button>')

    def log_message(self, *args):
        pass


@contextmanager
def isolated(app, root):
    env = dict(os.environ, YAM_HOME=str(root), YAM_CWD=str(root), YAM_PRINT_WINDOW="1")
    env.pop("YAM_PANE", None)
    version = subprocess.check_output(["sw_vers", "-productVersion"], text=True).strip()
    process = subprocess.Popen([app / "Contents/MacOS/YAM", "-acknowledgedMacOSVersion", version,
                                "-SUEnableAutomaticChecks", "NO"], env=env)
    try:
        def yam(*args):
            return subprocess.check_output([app / "Contents/Helpers/yam", *args], env=env,
                                           text=True, timeout=10).strip()

        wait_for((root / "yam.sock").exists, "isolated app", 30)
        yield yam, ax.AXUIElementCreateApplication(process.pid)
    finally:
        process.terminate()
        process.wait(timeout=20)


def check(app, home, server):
    config = dict(onboardingComplete=True, resumeSharing=False, notifications=False,
                  defaultPanel="selector", disabledPermissions=["screen", "chrome", "accessibility"],
                  appShortcuts=True, fitApps=True, overrides={}, vim=True,
                  vimMappings="nnoremap <Space> :NERDTreeFocus<CR>\ninoremap jk <Esc>")
    (home / "settings.json").write_text(json.dumps(config))
    project = home / "project"
    project.mkdir()
    (project / "doc.py").write_text("print(123)\n")
    (project / "bad.pdf").write_bytes(b"Bad file")
    (project / "art.PNG").write_bytes(Path("docs/agent-inspection.png").read_bytes())
    pdf = Quartz.CGPDFContextCreateWithURL(Quartz.CFURLCreateFromFileSystemRepresentation(
        None, os.fsencode(project / "note.pdf"), len(os.fsencode(project / "note.pdf")), False),
        Quartz.CGRectMake(0, 0, 320, 240), None)
    Quartz.CGPDFContextBeginPage(pdf, None)
    Quartz.CGContextFillRect(pdf, Quartz.CGRectMake(12, 12, 80, 80))
    Quartz.CGPDFContextEndPage(pdf)
    Quartz.CGPDFContextClose(pdf)
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=purple:s=240x160:d=1",
                    "-pix_fmt", "yuv420p", "-c:v", "libx264", str(project / "clip.mp4")], check=True)
    originals = {p: p.read_bytes() for p in project.iterdir()}

    def element(name):
        return next((item for item in descendants(window)
                     if name in (attribute(item, "Description"), attribute(item, "Title"),
                                 attribute(item, "Help"), attribute(item, "Value"))), None)

    def press(name):
        item = wait_for(lambda: element(name), name, 12)
        assert ax.AXUIElementPerformAction(item, "AXPress") == 0, name

    def spaces():
        return json.loads(yam("list"))["spaces"]

    def first_root():
        return spaces()[0]["tabs"][0]["root"]

    with isolated(app, home) as (yam, window):
        base = f"http://127.0.0.1:{server.server_port}"
        browser = yam("choose", "browser", "--value", base + "/")
        wait_for(lambda: element("Open in Default Browser"), "external browser button")
        for name, path in [("Open result", "/result"), ("Open popup", "/other")]:
            press(name)
            wait_for(lambda: first_root().get("value") == base + path, name + " navigated in place")
            assert len(spaces()[0]["tabs"]) == 1 and first_root()["id"] == browser
        print("Target-blank and scripted result stayed in the original browser", flush=True)
        editor = yam("split", "editor", "--cwd", str(project))
        wait_for(lambda: element("Open Folder…"), "empty folder view")
        press("Editor Shortcuts  ⌥⌘K")
        for key in ["Move between file tree and editor", "Focus the file tree", "jk", "Space"]:
            wait_for(lambda: element(key), key)
        press("Done")
        for file, label in [("art.PNG", "Image preview"), ("note.pdf", "PDF preview"),
                            ("clip.mp4", "Video preview"), ("bad.pdf", "Try Again")]:
            editor = yam("--from", editor, "choose", "editor", "--value", file, "--cwd", str(project))
            wait_for(lambda: element(label), file, 12)
            if file == "note.pdf":
                assert any(attribute(item, "Role") == "AXPage" for item in descendants(window))
            press("Close Preview")
            wait_for(lambda: element("Open Folder…"), "back to file tree")
            assert len(spaces()[0]["tabs"]) == 1
            print(file, "passed", flush=True)
        second = home / "other"
        second.mkdir()
        yam("--from", editor, "choose", "editor", "--value", "", "--cwd", str(second))
        yam("space", "editor", "--cwd", str(project))
        time.sleep(.4)
        previous = spaces()
        assert len(previous) == 2 and len(previous[0]["tabs"]) == 1

    with isolated(app, home) as (yam, window):
        wait_for(lambda: element("Open Folder…"), "restored editor", 12)
        restored = spaces()
        assert restored == previous, "Saved layout or browser location changed after relaunch"
        assert all(p.read_bytes() == data for p, data in originals.items())
        print("Restored two spaces, tab, split, browser URL and folder. Source files unchanged.")


if __name__ == "__main__":
    if not ax.AXIsProcessTrusted():
        sys.exit("The Mac UI test requires Accessibility access.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Page) as server, tempfile.TemporaryDirectory() as temp:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            check(Path(sys.argv[1]).resolve(), Path(temp).resolve(), server)
        finally:
            server.shutdown()
