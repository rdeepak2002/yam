"""Run inside a local or remote YAM terminal. Serves only this test page."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import os
import platform
import socketserver
import subprocess

page = """<!doctype html><meta charset="utf-8"><title>Service monitor</title>
<style>
body{background:#f6f7fa;color:#1c2636;margin:0;font:15px -apple-system,sans-serif}
main{max-width:630px;margin:0 auto;padding:9% 7%}
header{display:flex;align-items:center;gap:10px;font-weight:600}
b{background:#425de7;color:white;border-radius:9px;padding:7px 11px}
h1{letter-spacing:-1.2px;margin-top:48px;font-size:32px}
section{background:white;border:1px solid #dae0e9;border-radius:13px;padding:22px}
p{margin:0 0 16px;line-height:1.5;color:#516279}
div{display:flex;align-items:center;justify-content:space-between;padding:13px 0;border-top:1px solid #edf0f3}
span{color:#65738b}strong{font-size:14px}
button{background:#425de7;border:none;border-radius:7px;padding:10px 15px;font:600 14px -apple-system;color:white}
output{font-size:13px;color:#23714e;margin-left:11px}
</style>
<main><header><b>↗</b> Service monitor</header>
<h1>Preview environment</h1><p>The HTTP server is listening on loopback.</p>
<section><div><span>Operating system</span><strong>PLATFORM</strong></div>
<div><span>Architecture</span><strong>ARCH</strong></div>
<div><span>Server process</span><strong>PID</strong></div>
<div><span>Route</span><strong id="path"></strong></div></section><br>
<button onclick="ping()">Check connection</button><output id="result"></output>
<div><input aria-label="Unsaved note" placeholder="Unsaved note">
<a href="/details?view=live#metrics">View metrics</a></div></main>
<script>
path.innerText=location.pathname+location.search+location.hash
let count=0
async function ping(){
 const response=await fetch('/ping')
 result.innerText=await response.text()+' · '+(++count)
 document.title='Connected '+count
}
</script>"""


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/ping":
            payload = b"Connected"
        else:
            payload = page.replace("PLATFORM", platform.system()).replace("ARCH", platform.machine())
            payload = payload.replace("PID", str(os.getpid())).encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)


class LoopbackServer(ThreadingHTTPServer):
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address


with LoopbackServer(("127.0.0.1", 0), Handler) as server:
    address = f"http://127.0.0.1:{server.server_port}/status?view=live#host"
    print("Serving on", address, flush=True)
    if os.environ.get("YAM_PANE"):
        subprocess.run(["yam", "preview", address], check=True)
    server.serve_forever()
