"""Verify native Chrome typing and scrolling on a Mac with YAM window permissions.

Start a local form and a new Chrome profile. Target only that process and a
disposable YAM. Never send a system-wide keystroke or submit a search.
"""
import base64
import ctypes
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import time

import AppKit
import ApplicationServices as ax
import objc
import Quartz

from editor_review import attribute, descendants
from terminal_focus import desktop, wait_for


class Form(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"""
            <title>YAM input fixture</title><input type="text" autofocus>
            <div style="height:12000px;background:repeating-linear-gradient(#123,#abc 160px)"></div>
            <div id="marker" style="position:fixed;inset:20%;background:red;pointer-events:none"></div>
            <script>
            let timer, frames = 0, previous = 0;
            addEventListener('scroll', () => {
                document.getElementById('marker').style.background = scrollY > previous ? 'lime' : 'blue';
                previous = scrollY;
                ++frames;
                clearTimeout(timer);
                timer = setTimeout(() => {
                    fetch('/scroll', {method: 'POST', body: JSON.stringify([scrollY, frames])});
                    frames = 0;
                }, 120);
            });
            </script>""")

    def do_POST(self):
        if self.path != '/scroll':
            return self.send_error(404)
        self.server.progress = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        self.send_response(204)
        self.end_headers()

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


def displayed(yam, panel, channel):
    # Read the frame displayed by YAM itself. A responsive web page can
    # still leave a frozen image in the pane if capture falls behind.
    path = Path(yam("capture", panel))
    try:
        image = AppKit.NSBitmapImageRep.imageRepWithContentsOfFile_(str(path))
        pixel = image.colorAtX_y_(image.pixelsWide() // 2, image.pixelsHigh() // 2)
        rgb = pixel.colorUsingColorSpace_(AppKit.NSColorSpace.sRGBColorSpace())
        return (rgb.redComponent(), rgb.greenComponent(), rgb.blueComponent())[channel] > .8
    finally:
        path.unlink()


def scroll(yam, chrome, server, delta, reached):
    # Native keyboard handoff can leave Chrome in front after Command-1.
    # Both permitted foreground processes belong to this disposable fixture.
    front = AppKit.NSWorkspace.sharedWorkspace().frontmostApplication()
    assert front and front.processIdentifier() in (yam.pid, chrome.pid), "Test lost focus"
    window = next(w for w in Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, 0)
                  if w["kCGWindowOwnerPID"] == yam.pid and w["kCGWindowLayer"] == 0
                  and w["kCGWindowBounds"]["Width"] > 500)
    frame = window["kCGWindowBounds"]
    point = (frame["X"] + .7 * frame["Width"], frame["Y"] + .6 * frame["Height"])
    # Posting to a PID doesn't translate the screen point to a window
    # point. Supply both, as YAM does when forwarding to the native app.
    class Point(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

    set_local = ctypes.CDLL(None).CGEventSetWindowLocation
    set_local.argtypes = [ctypes.c_void_p, Point]
    set_local.restype = None
    server.progress = None
    start = time.monotonic()
    for i in range(60):
        mouse = AppKit.NSEvent.mouseEventWithType_location_modifierFlags_timestamp_windowNumber_context_eventNumber_clickCount_pressure_(
            Quartz.kCGEventMouseMoved, (.7 * frame["Width"], .4 * frame["Height"]), 0,
            time.monotonic(), window["kCGWindowNumber"], None, 0, 0, 0)
        event = Quartz.CGEventCreateCopy(mouse.CGEvent())
        Quartz.CGEventSetType(event, Quartz.kCGEventScrollWheel)
        Quartz.CGEventSetLocation(event, point)
        set_local(objc.pyobjc_id(event), Point(.7 * frame["Width"], .6 * frame["Height"]))
        Quartz.CGEventSetIntegerValueField(event, Quartz.kCGScrollWheelEventIsContinuous, 1)
        Quartz.CGEventSetIntegerValueField(event, Quartz.kCGScrollWheelEventPointDeltaAxis1, delta)
        Quartz.CGEventSetIntegerValueField(event, Quartz.kCGScrollWheelEventDeltaAxis1, delta // 12)
        Quartz.CGEventSetDoubleValueField(event, Quartz.kCGScrollWheelEventFixedPtDeltaAxis1, delta / 12)
        for field in (Quartz.kCGMouseEventWindowUnderMousePointer,
                      Quartz.kCGMouseEventWindowUnderMousePointerThatCanHandleThisEvent):
            Quartz.CGEventSetIntegerValueField(event, field, window["kCGWindowNumber"])
        Quartz.CGEventPostToPid(yam.pid, event)
        time.sleep(max(0, start + (i + 1) / 60 - time.monotonic()))
    wait_for(lambda: server.progress and reached(server.progress[0]), "scrolling in the attached page", 4)
    y, frames = server.progress
    assert frames > 1, "Scroll arrived as one jump"
    print(f"Chrome scrolled to {y}px in {frames} page updates.")
    return y


def check(app, root, chrome, server):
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
        yam("tab", "shell")  # Local caller for the pane capture checks below.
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
        scroll_down = scroll(yam, chrome, server, -24, lambda y: y > 500)
        wait_for(lambda: displayed(yam, panel, 1), "green frame after scrolling down")
        scroll(yam, chrome, server, 12, lambda y: 0 < y < scroll_down - 200)
        wait_for(lambda: displayed(yam, panel, 2), "blue frame after scrolling back up")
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
            check(Path(sys.argv[1]).resolve(), root, chrome, server)
        finally:
            server.shutdown()
            if chrome.poll() is None:
                chrome.terminate()
            chrome.wait(timeout=10)
