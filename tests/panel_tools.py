"""Exercise the installed MCP adapter against an isolated YAM and WebKit page."""
import argparse
import base64
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import time
from urllib.parse import parse_qs, urlsplit

from terminal_focus import desktop, wait_for


# A canvas uses an offscreen editing host in another document. Its input
# event, rather than the tool response, is the evidence that typing worked.
EDITOR = b"""
<canvas style="position:fixed;top:0;left:0;width:25%;height:25%"></canvas>
<iframe id="keyboard" style="position:fixed;left:-500px"></iframe>
<iframe sandbox srcdoc="<input>" style="position:fixed;left:30%;top:0;width:20%;height:25%"></iframe>
<iframe srcdoc="<input type=password style='position:fixed;inset:0;width:100%;height:100%'>"
        style="position:fixed;left:55%;top:0;width:20%;height:25%"></iframe>
<label style="position:fixed;left:80%;top:0;width:20%;height:25%">File<input type=file hidden></label>
<script>
const canvas = document.querySelector("canvas");
const clicks = [];
canvas.onmousedown = event => { if (event.buttons === 1) clicks.push(event.detail); };
canvas.ondblclick = event => {
    if (event.detail !== 2 || clicks.join() !== "1,2") return;
    const editor = document.querySelector("#keyboard").contentDocument.body;
    editor.contentEditable = "true";
    editor.addEventListener("input", () => {
        canvas.getContext("2d").fillText(editor.textContent, 12, 24);
        fetch("/edit?q=" + encodeURIComponent(editor.textContent));
    });
    editor.focus();
};
</script>"""


class Form(BaseHTTPRequestHandler):
    def do_GET(self):
        request = urlsplit(self.path)
        if request.path == "/edit":
            self.server.edit = parse_qs(request.query).get("q")
            self.send_response(204)
            self.end_headers()
            return
        if request.path == "/result":
            self.server.result = parse_qs(request.query).get("q")
        body = b"""<!doctype html><meta charset=utf-8><title>Panel fixture</title>
        <style>body {height:200vh; background:#f9f9ff} input {position:fixed; inset:30%;
        height:40%; width:40%; color:#173acc; border:5px solid navy; font:18px sans-serif}</style>
        <form action="/result"><input placeholder="Find" name="q"></form>"""
        if request.path == "/result":
            body = body.replace(b"Find", b"Search complete").replace(b"#f9f9ff", b"#a5e6ca") + EDITOR
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)
        self.server.loaded.set()

    def log_message(self, *_):
        pass


def exercise(app, root, server, host, mode=None):
    settings = {"agentPanelAccess": mode} if mode else {}
    server.loaded.clear()
    with desktop(app, root / (mode or "mac"), **settings) as yam:
        source = yam("tab", "command", "--value", "exec /bin/cat", *(["--ssh", host] if host else []))
        driver = Path(".yam-session-" + source) / "bin/yam"
        command = ["ssh", "-oBatchMode=yes", "--", host, str(driver), "_mcp"] if host else [Path.home() / driver, "_mcp"]
        try:
            target = yam("split", "browser", "--local", "--value", f"http://127.0.0.1:{server.server_port}/")
            if host:
                def ready():
                    return subprocess.run(["ssh", "-oBatchMode=yes", "--", host, "test", "-x", str(driver)],
                                          timeout=10).returncode == 0
                wait_for(ready, "SSH adapter", timeout=60)
            else:
                wait_for((Path.home() / driver).exists, "YAM adapter", timeout=60)
            # Cold hosted runners can take more than 30s to start the
            # terminal alone. Require an actual HTTP response before input.
            wait_for(server.loaded.is_set, "local WebKit page", timeout=90)

            def call(tool, pane=target, error=None, **args):
                params = dict(name=tool, arguments=dict(pane=pane, **args))
                request = dict(jsonrpc="2.0", id=1, method="tools/call", params=params)
                raw = subprocess.check_output(command, input=json.dumps(request) + "\n",
                                              text=True, timeout=25)
                result = json.loads(raw)["result"]
                message = result["content"][0]["text"]
                if error:
                    assert result.get("isError") and error.lower() in message.lower(), message
                elif result.get("isError"):
                    raise AssertionError(message)
                return result["content"]

            previous = None

            def waiting(reason):
                nonlocal previous
                if reason != previous:
                    print("Waiting for browser capture:", reason, flush=True)
                    previous = reason
                # Avoid starving a cold WebKit renderer by flooding it with snapshots.
                time.sleep(0.25)

            def snapshot():
                try:
                    content = call("screenshot")
                except AssertionError as error:
                    if any(reason in str(error) for reason in
                           ("No frame available", "no rendered content", "Take a new screenshot")):
                        return waiting(str(error))
                    raise
                text = content[0]["text"]
                if "Browser control available" not in text:
                    return waiting(text)
                assert content[1]["mimeType"] == "image/jpeg"
                image = base64.b64decode(content[1]["data"], validate=True)
                assert image.startswith(b"\xff\xd8") and image.endswith(b"\xff\xd9")
                w, _, h = text.split()[:3]
                return int(w), int(h), image

            if mode:
                call("control", action="click", x=10, y=10, error="restricted")
                call("control", action="double_click", x=10, y=10, error="restricted")
                if mode == "off":
                    call("screenshot", error="restricted")
                else:
                    assert "View only" in call("screenshot")[0]["text"]
                    call("control", action="key", key="Enter", error="restricted")
                print(f"Verified access mode {mode}")
                return
            call("control", action="click", x=10, y=10, error="screenshot")
            def initial_frame():
                # Hosted runners can leave WebKit suspended on a cold start.
                # On a developer Mac the pane must also work in the background.
                if os.environ.get("GITHUB_ACTIONS") == "true":
                    yam.require_foreground()
                return snapshot()

            w, h, _ = wait_for(initial_frame, "WebKit capture", timeout=90)
            call("control", action="click", x=w, y=0, error="inside")
            call("control", action="scroll", dy=40)
            call("control", action="click", x=20, y=20, error="screenshot")
            w, h, before = wait_for(snapshot, "new frame")
            call("control", action="click", x=w // 2, y=h // 2)
            query = """music "mix" & 'π' + $()"""
            call("control", action="type", text=query)
            call("control", action="key", key="Enter")
            wait_for(lambda: server.result == [query], "literal form submission")
            call("control", action="key", key="Enter", error="screenshot")
            wait_for(lambda: (frame := snapshot()) and frame[2] != before, "updated result image")
            w, h, _ = wait_for(snapshot, "editor ready")
            for x, reason in [(40, "restricted frame"), (65, "enabled"), (90, "enabled")]:
                call("control", action="double_click", x=w * x // 100, y=h // 8, error=reason)
            call("control", action="double_click", x=w // 8, y=h // 8)
            wait_for(snapshot, "caret in the editing frame")
            cell = "Company & Role <a> 'π'"
            call("control", action="type", text=cell)
            wait_for(lambda: server.edit == [cell], "canvas editor input via its focused frame")
            print("Verified double-click, frame editing, sandbox, password and upload restrictions.")
            if not host:
                path = Path(subprocess.check_output([Path.home() / driver, "screenshot", target], text=True, timeout=20).strip())
                try:
                    assert path.stat().st_mode & 0o077 == 0 and path.read_bytes().startswith(b"\xff\xd8")
                finally:
                    path.unlink()
            call("control", pane=source, action="key", key="Enter", error="WebKit")
            yam("tab", "selector")
            wait_for(snapshot, "same-space background tab")
            outside = yam("space", "selector")
            call("screenshot", pane=outside, error="own space")
            print(f"Verified {w} × {h} image, scroll, click, typing, submit, navigation, tabs and space boundary.")
        finally:
            yam("close", source)
            wait_for(lambda: source not in json.loads(yam("list")).get("closing", {}), "session cleanup", timeout=45)
            if host:
                subprocess.run(["ssh", "-oBatchMode=yes", "--", host, "test", "!", "-e",
                                str(driver.parents[1])], check=True, timeout=10)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--ssh")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="yam-panel-", dir="/tmp") as folder, \
            ThreadingHTTPServer(("127.0.0.1", 0), Form) as server:
        server.loaded = threading.Event()
        server.result = server.edit = None
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            exercise(args.app.resolve(), Path(folder), server, args.ssh)
            if not args.ssh:
                for mode in ("off", "view"):
                    exercise(args.app.resolve(), Path(folder), server, None, mode)
        finally:
            server.shutdown()
