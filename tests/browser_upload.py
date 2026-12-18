"""Run with Accessibility permission and an English macOS file picker in list view.

Use the real native dialog in a temporary workspace. The loopback page reads a
temporary PDF in memory and never posts a form. No global clicks or keystrokes.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import threading

import ApplicationServices as ax
from Foundation import NSURL
from Quartz import (CGPDFContextBeginPage, CGPDFContextClose, CGPDFContextCreateWithURL,
                    CGPDFContextEndPage, CGRectMake)

from editor_review import attribute, descendants
from terminal_focus import desktop, wait_for


class Form(BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.end_headers()
        self.wfile.write(b"""<title>Upload test</title>
          <input hidden id="resume" type="file" accept=".pdf">
          <button onclick="document.getElementById('resume').click()">Upload file</button>
          <output>Empty</output>
          <script>
          document.getElementById('resume').onchange = async event => {
            const file = event.target.files[0];
            const hash = await crypto.subtle.digest("SHA-256", await file.arrayBuffer());
            document.querySelector('output').textContent =
              Array.from(new Uint8Array(hash), b => b.toString(16).padStart(2,'0')).join('');
          };
          </script>""")

    def log_message(self, *args):
        pass


def find(parent, role, name=None):
    return next((item for item in descendants(parent) if attribute(item, "Role") == role and
                 (name is None or any(attribute(item, key) == name
                                      for key in ("Title", "Description", "Value")))), None)


def press(item):
    assert ax.AXUIElementPerformAction(item, "AXPress") == 0


def select(sheet, *labels):
    def matching_row():
        for item in descendants(sheet):
            if attribute(item, "Role") not in ("AXStaticText", "AXTextField", "AXRow", "AXCell"):
                continue
            if any(attribute(item, key) in labels for key in ("Title", "Value", "Description")):
                while item and attribute(item, "Role") not in ("AXRow", "AXSheet"):
                    item = attribute(item, "Parent")
                if item and attribute(item, "Role") == "AXRow":
                    return item

    row = wait_for(matching_row, "matching file picker row", 12)
    assert ax.AXUIElementSetAttributeValue(row, "AXSelected", True) == 0
    wait_for(lambda: attribute(row, "Selected"), "file selection")
    return row


def check(app, root, server, target):
    pdf = CGPDFContextCreateWithURL(NSURL.fileURLWithPath_(str(target)), CGRectMake(0, 0, 50, 50), None)
    CGPDFContextBeginPage(pdf, None)
    CGPDFContextEndPage(pdf)
    CGPDFContextClose(pdf)
    digest = hashlib.sha256(target.read_bytes()).hexdigest()
    with desktop(app, root / "home") as yam:
        window = ax.AXUIElementCreateApplication(yam.pid)
        pane = yam("choose", "browser", "--value", f"http://127.0.0.1:{server.server_port}/")

        def open_picker():
            press(wait_for(lambda: find(window, "AXButton", "Upload file"), "upload button", 12))
            return wait_for(lambda: find(window, "AXSheet"), "attached open panel", 8)

        sheet = open_picker()
        press(wait_for(lambda: find(sheet, "AXButton", "Cancel"), "Cancel"))
        wait_for(lambda: not find(window, "AXSheet"), "cancelled picker")
        assert find(window, "AXStaticText", "Empty")
        sheet = open_picker()
        select(sheet, "Downloads")
        row = select(sheet, target.name, target.stem)
        button = wait_for(lambda: find(sheet, "AXButton", "Open"), "Open")
        wait_for(lambda: attribute(button, "Enabled"), "Open enabled")
        assert attribute(row, "Selected")
        press(button)
        wait_for(lambda: find(window, "AXStaticText", digest), "PDF contents in WebKit", 10)
        tabs = json.loads(yam("inspect"))["tabs"]
        assert len(tabs) == 1 and tabs[0]["active_pane"] == pane
        print("Cancelled, retried and read the exact PDF bytes in the original browser panel.")


if __name__ == "__main__":
    if not ax.AXIsProcessTrusted():
        sys.exit("The Mac upload test requires Accessibility access.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Form) as server, tempfile.TemporaryDirectory() as temp:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            with tempfile.NamedTemporaryFile(dir=Path.home() / "Downloads", prefix="YAM test ", suffix=".pdf") as f:
                check(Path(sys.argv[1]).resolve(), Path(temp), server, Path(f.name))
        finally:
            server.shutdown()
