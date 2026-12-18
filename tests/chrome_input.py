"""Verify native Chrome typing on a Mac with YAM window permissions.

Start a local form and a new Chrome profile. Target only that process and a
disposable YAM. Never send a system-wide keystroke or submit a search.
"""
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

import ApplicationServices as ax
import Quartz

from editor_review import attribute, descendants
from terminal_focus import desktop, wait_for


class Form(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b'<title>YAM input fixture</title><input type="text" autofocus>')

    def log_message(self, *args):
        pass


def key(pid, code, modifiers=0):
    for down in (True, False):
        event = Quartz.CGEventCreateKeyboardEvent(None, code, down)
        Quartz.CGEventSetFlags(event, modifiers)
        Quartz.CGEventPostToPid(pid, event)


def type_text(pid, text):
    codes = {"a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "q": 12, "w": 13,
             "e": 14, "r": 15, "t": 17, "y": 16}
    for char in text:
        key(pid, codes[char])
        time.sleep(.035)


def check(app, root, chrome):
    native = ax.AXUIElementCreateApplication(chrome.pid)

    def field(expected, toolbar):
        for item in descendants(native):
            if attribute(item, "Role") != "AXTextField" or attribute(item, "Value") != expected:
                continue
            parent = attribute(item, "Parent")
            while parent and attribute(parent, "Role") not in ("AXToolbar", "AXWebArea", "AXWindow"):
                parent = attribute(parent, "Parent")
            if parent and attribute(parent, "Role") == ("AXToolbar" if toolbar else "AXWebArea"):
                return item

    wait_for(lambda: field("", False), "test page in a fresh Chrome profile", 15)
    key(chrome.pid, 17, Quartz.kCGEventFlagMaskCommand)
    wait_for(lambda: field("", True), "new Chrome tab")

    def bounds():
        windows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, 0)
        for w in windows:
            if (w["kCGWindowOwnerPID"] == chrome.pid and w["kCGWindowLayer"] == 0
                    and w["kCGWindowBounds"]["Width"] > 500):
                return w["kCGWindowNumber"], dict(w["kCGWindowBounds"])

    window, original = wait_for(bounds, "Chrome's new tab window")
    # Use the same selection payload as WindowChooser, scoped to the test profile.
    source_data = dict(window=window, pid=chrome.pid, application="Google Chrome",
                       bundle="com.google.Chrome", title="New Tab - Google Chrome")
    selection = base64.b64encode(json.dumps(source_data).encode()).decode()
    with desktop(app, root / "home", disabledPermissions=[]) as yam:
        selector = yam("tab", "selector")
        yam.require_foreground()
        panel = yam("--from", selector, "choose", "window", "--value", selection)

        def attached():
            return next((p.get("window") for tab in json.loads(yam("inspect"))["tabs"]
                         for p in tab["panes"] if p["id"] == panel), None)

        source = wait_for(attached, "attached Chrome window", 12)
        assert source["pid"] == chrome.pid and source["window_id"] == window
        # The server accepts the choice before SwiftUI mounts the pane. Start
        # typing as soon as YAM fits Chrome, before capture necessarily starts.
        def fitted():
            current = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionIncludingWindow, window)
            return current and dict(current[0]["kCGWindowBounds"]) != original

        wait_for(fitted, "YAM to fit Chrome", 8)
        assert yam.frontmost(), "YAM lost keyboard focus during the test"
        type_text(yam.pid, "asdfgh")
        def first_letters():
            if not yam.frontmost():
                raise AssertionError("The test window lost focus during attachment")
            return field("asdfgh", True)

        wait_for(first_letters, "first letters in Chrome's address bar", 6)
        # Cross a tab polling interval and check for truncation, duplicate
        # characters and a delayed select-all replacing earlier input.
        type_text(yam.pid, "qwerty" * 4)
        wait_for(lambda: field("asdfgh" + "qwerty" * 4, True), "uninterrupted typing", 3)
        key(yam.pid, 37, Quartz.kCGEventFlagMaskCommand)  # Command-L
        type_text(yam.pid, "qwerty")
        wait_for(lambda: field("qwerty", True), "explicit address selection")
        key(yam.pid, 18, Quartz.kCGEventFlagMaskCommand)  # Command-1
        wait_for(lambda: field("", False), "original form")
        type_text(yam.pid, "asdfghqwerty")
        wait_for(lambda: field("asdfghqwerty", False), "typing on the original page")
        assert attached()["window_id"] == window
        print("Initial address, rapid typing, Command-L, tab switch and form input passed.")


if __name__ == "__main__":
    if not ax.AXIsProcessTrusted():
        sys.exit("The Chrome test needs Accessibility access.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Form) as server, tempfile.TemporaryDirectory() as temp:
        root = Path(temp)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        chrome = subprocess.Popen([
            "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
            "--no-first-run", "--no-default-browser-check", "--disable-background-networking",
            "--disable-sync", "--disable-component-update", "--disable-search-engine-choice-screen",
            "--disable-extensions", "--force-renderer-accessibility",
            "--user-data-dir=" + str(root / "profile"),
            "--host-resolver-rules=MAP * ~NOTFOUND,EXCLUDE localhost,EXCLUDE 127.0.0.1",
            "--window-position=91,117", "--window-size=840,650",
            f"http://127.0.0.1:{server.server_port}/",
        ], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
        try:
            check(Path(sys.argv[1]).resolve(), root, chrome)
        finally:
            server.shutdown()
            if chrome.poll() is None:
                chrome.terminate()
            chrome.wait(timeout=10)
