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

from agent_sidebar import geometry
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
        def yam(*args, stderr=None):
            return subprocess.check_output([app / "Contents/Helpers/yam", *args], env=env,
                                           text=True, timeout=10, stderr=stderr).strip()

        wait_for((root / "yam.sock").exists, "isolated app", 30)
        yield yam, ax.AXUIElementCreateApplication(process.pid)
    finally:
        process.terminate()
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait()
            raise


def check(app, home, server):
    config = dict(onboardingComplete=True, resumeSharing=False, notifications=False,
                  defaultPanel="selector", disabledPermissions=["screen", "chrome", "accessibility"],
                  appShortcuts=True, fitApps=True, overrides={}, vim=True,
                  vimMappings="nnoremap <Space> :NERDTreeFocus<CR>\ninoremap jk <Esc>")
    (home / "settings.json").write_text(json.dumps(config))
    project = home / "project"
    project.mkdir()
    (project / "doc.py").write_text("print(123)\n")
    (project / "-two.txt").write_text("Different text\n")
    (project / "bad.pdf").write_bytes(b"Bad file")
    (project / "art.PNG").write_bytes(Path("docs/agent-inspection.png").read_bytes())

    def create_pdf(path, pages):
        url = Quartz.CFURLCreateFromFileSystemRepresentation(None, os.fsencode(path), len(os.fsencode(path)), False)
        pdf = Quartz.CGPDFContextCreateWithURL(url, Quartz.CGRectMake(0, 0, 320, 110), None)
        for page in range(pages):
            Quartz.CGPDFContextBeginPage(pdf, None)
            Quartz.CGContextFillRect(pdf, Quartz.CGRectMake(12 + 40 * page, 12, 30, 80))
            Quartz.CGPDFContextEndPage(pdf)
        Quartz.CGPDFContextClose(pdf)

    create_pdf(project / "note.pdf", 1)
    create_pdf(project / "revised.pdf", 2)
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
        inspected = json.loads(yam("--from", browser, "inspect"))
        assert any(p["id"] == editor for t in inspected["tabs"] for p in t["panes"])
        wait_for(lambda: element("Open Folder…"), "empty folder view")
        press("Editor Shortcuts  ⌥⌘K")
        for key in ["Move between file tree and editor", "Focus the file tree", "jk", "Space"]:
            wait_for(lambda: element(key), key)
        press("Done")
        # Exercise the actual Files rows. The CLI's "choose" path bypasses
        # both the click handler and the decision to create a tab.
        tab = spaces()[0]["active"]

        def row(name):
            return next((v for v in descendants(window) if attribute(v, "Role") == "AXButton"
                         and (attribute(v, "Identifier") or "").startswith("project.row.")
                         and attribute(v, "Help") == name), None)

        def file_button(name):
            return wait_for(lambda: row(name), "Files row " + name, 10)

        def open_row(name, label, count=1):
            button = file_button(name)
            assert ax.AXUIElementPerformAction(button, "AXPress") == 0
            wait_for(lambda: element(label), name + " rendered", 12)
            space = spaces()[0]
            assert len(space["tabs"]) == count and space["active"] == tab, name
            current = space["tabs"][0]
            assert current["active"] == editor and current["id"] == tab
            left, right = current["root"]["children"]
            assert left["id"] == browser and left["value"] == base + "/other"
            assert right["id"] == editor and right["value"] == name, name
            if name == "note.pdf":
                wait_for(lambda: any(attribute(v, "Role") == "AXPage" for v in descendants(window)),
                         "rendered PDF page")
            print(name, "opened in the same split", flush=True)

        def edit(text):
            area = wait_for(lambda: next((v for v in descendants(window)
                            if attribute(v, "Role") == "AXTextArea" and attribute(v, "Value") == "print(123)\n"),
                            None), "test text loaded")
            assert ax.AXUIElementSetAttributeValue(area, "AXValue", text) == 0
            wait_for((home / f"draft-{editor}.json").exists, "draft written")
            return area

        def switch_dirty(answer):
            row = file_button("note.pdf")
            # A modal question can outlive the initiating accessibility request.
            ax.AXUIElementSetMessagingTimeout(row, .4)
            assert ax.AXUIElementPerformAction(row, "AXPress") in (0, ax.kAXErrorCannotComplete)
            press(answer)

        open_row("doc.py", "print(123)\n")
        # The editor is on the right. Restore belongs in its own header,
        # even with the tab strip above it, and must leave both panes intact.
        def zoom_buttons():
            return [item for item in descendants(window)
                    if attribute(item, "Description") == "Zoom Pane  ⌘↩"]

        wait_for(lambda: len(zoom_buttons()) == 2, "both split pane controls")
        zoom = max(zoom_buttons(), key=lambda item: geometry(item, "Position").x)
        assert ax.AXUIElementPerformAction(zoom, "AXPress") == 0
        restore = wait_for(lambda: element("Restore split  ⌘↩"), "expanded pane control")
        shortcuts = wait_for(lambda: element("Editor Shortcuts  ⌥⌘K"), "expanded editor toolbar")
        assert abs(geometry(restore, "Position").y - geometry(shortcuts, "Position").y) < 6
        assert not element("Open in Default Browser")
        assert ax.AXUIElementPerformAction(restore, "AXPress") == 0
        wait_for(lambda: element("Open in Default Browser"), "restored browser")
        assert not element("Restore split  ⌘↩") and element("print(123)\n")
        restored = spaces()[0]["tabs"][0]
        assert restored["active"] == editor and restored["id"] == tab
        assert [p["id"] for p in restored["root"]["children"]] == [browser, editor]
        print("Restore split shared the expanded editor header and preserved both panes", flush=True)

        subfolder = project / "builds"
        subfolder.mkdir()
        assert ax.AXUIElementPerformAction(file_button("builds"), "AXPress") == 0
        generated = subfolder / "a.txt"
        generated.write_text("generated")
        file_button("builds/a.txt")
        renamed = generated.rename(subfolder / "b.txt")
        file_button("builds/b.txt")
        assert not row("builds/a.txt")
        renamed.unlink()
        wait_for(lambda: not row("builds/b.txt"), "removed file")
        subfolder.rmdir()
        wait_for(lambda: not row("builds"), "removed folder")
        assert row("doc.py") and element("print(123)\n")
        print("Root and expanded tree followed creation, rename and deletion", flush=True)

        doc = project / "doc.py"
        doc.write_text("fresh on disk")
        wait_for(lambda: element("fresh on disk"), "external text change")
        doc.write_bytes(originals[doc])
        wait_for(lambda: element("print(123)\n"), "original text restored")
        area = edit("keep this draft")
        doc.write_text("conflicting write")
        wait_for(lambda: element("Changed on disk. Your unsaved edits are still open."), "edit conflict")
        assert attribute(area, "Value") == "keep this draft"
        doc.write_bytes(originals[doc])
        wait_for(lambda: not element("Changed on disk. Your unsaved edits are still open."), "conflict cleared")
        assert attribute(area, "Value") == "keep this draft"
        print("Clean text followed disk and the unsaved draft survived a conflicting write", flush=True)
        try:
            yam("--from", browser, "open", "--pane", editor, "note.pdf", stderr=subprocess.PIPE)
        except subprocess.CalledProcessError as exc:
            assert "unsaved changes" in exc.stderr, exc.stderr
        else:
            raise AssertionError("Agent replaced a document containing an unsaved draft")
        switch_dirty("Cancel")
        assert attribute(area, "Value") == "keep this draft"
        assert first_root()["children"][1]["value"] == "doc.py"
        switch_dirty("Discard Changes")
        wait_for(lambda: element("PDF preview"), "discard confirmed")
        assert (project / "doc.py").read_bytes() == originals[project / "doc.py"]
        open_row("doc.py", "print(123)\n")
        edit("explicit save")
        switch_dirty("Save")
        wait_for(lambda: element("PDF preview"), "switch after saving")
        assert (project / "doc.py").read_text() == "explicit save"
        (project / "doc.py").write_bytes(originals[project / "doc.py"])
        print("Cancel, Discard Changes and Save preserved the expected contents", flush=True)

        def pages(count):
            wait_for(lambda: sum(attribute(v, "Role") == "AXPage" for v in descendants(window)) == count,
                     f"PDF viewer with {count} pages", 10)

        pages(1)
        yam("focus", browser)
        assert yam("navigate", "--from", editor, "revised.pdf") == editor
        pages(2)
        assert yam("--from", browser, "open", "--pane", editor, "note.pdf") == editor
        pages(1)
        assert yam("--from", browser, "open", "--pane", editor, "revised.pdf") == editor
        pages(2)
        assert spaces()[0]["tabs"][0]["active"] == browser
        create_pdf(home / "build.pdf", 3)
        os.replace(home / "build.pdf", project / "revised.pdf")
        pages(3)
        (project / "revised.pdf").write_bytes(originals[project / "revised.pdf"])
        pages(2)
        print("Rendered 1 → 2 → 1 → 2 pages without focus changes, then 3 → 2 after disk replacement and overwrite")
        yam("focus", editor)
        open_row("bad.pdf", "Try Again")
        open_row("note.pdf", "PDF preview")
        for filename, label in [("art.PNG", "Image preview"), ("clip.mp4", "Video preview")]:
            open_row(filename, label)
            path = project / filename
            moved = path.rename(home / filename)
            wait_for(lambda: element("Try Again") and not element(label), filename + " removed")
            moved.rename(path)
            wait_for(lambda: element(label) and not element("Try Again"), filename + " restored", 12)
            assert first_root()["children"][1]["id"] == editor
        print("Image and video previews recovered automatically after removal and restore", flush=True)
        open_row("doc.py", "print(123)\n")
        open_row("-two.txt", "Different text\n")
        duplicate = yam("tab", "editor", "--value", "note.pdf", "--cwd", str(project))
        wait_for(lambda: element("PDF preview"), "standalone preview")
        yam("focus", editor)
        wait_for(lambda: element("Different text\n"), "refocused original pane")
        open_row("note.pdf", "PDF preview", count=2)
        yam("close", duplicate)
        press("Close Preview")
        wait_for(lambda: element("Open Folder…"), "back to file tree")
        assert len(spaces()[0]["tabs"]) == 1
        args = ("--from", browser, "split", "editor", "--value", "revised.pdf", "--cwd", str(project))
        new_pane = yam(*args)
        assert new_pane not in (browser, editor) and yam(*args) == new_pane
        inspected = json.loads(yam("--from", browser, "inspect"))
        assert any(p["id"] == new_pane and p["file"] == "revised.pdf"
                   for t in inspected["tabs"] for p in t["panes"])
        pages(2)
        yam("close", new_pane)
        yam("focus", editor)
        print("New and reused PDF splits matched inspect and rendered the requested pages", flush=True)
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
