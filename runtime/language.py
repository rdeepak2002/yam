"""One language server per trusted project and language. stdio on the file host."""
import json
import os
from pathlib import Path
import re
import selectors
import shutil
import subprocess
import sys
import time
from urllib.parse import unquote, urlparse


# Only launch known programs with fixed arguments. Do not install packages,
# search project-local binaries or accept a command from the document.
SERVERS = {
    "rs": ("rust", ["rust-analyzer"]),
    "swift": ("swift", ["sourcekit-lsp"]),
    "py": ("python", ["pyright-langserver", "--stdio"]),
    "go": ("go", ["gopls"]),
    "c": ("c", ["clangd"]),
    "h": ("c", ["clangd"]),
    "cc": ("cpp", ["clangd"]),
    "cpp": ("cpp", ["clangd"]),
    "hpp": ("cpp", ["clangd"]),
    "ts": ("typescript", ["typescript-language-server", "--stdio"]),
    "js": ("javascript", ["typescript-language-server", "--stdio"]),
    "tsx": ("typescriptreact", ["typescript-language-server", "--stdio"]),
    "jsx": ("javascriptreact", ["typescript-language-server", "--stdio"]),
}


class Server:
    def __init__(self, root, command):
        self.root = root
        self.command = command
        self.buffer = bytearray()
        self.sequence = 0
        self.documents = {}
        self.diagnostics = {}
        self.busy = set()
        self.started = time.monotonic()
        self.reader = selectors.DefaultSelector()
        search = os.pathsep.join(p for p in os.get_exec_path() if os.path.isabs(p))
        executable = shutil.which(command[0], path=search)
        if not executable:
            raise ValueError(f"Install {command[0]} on the project host and check the login PATH.")
        self.process = subprocess.Popen([executable, *command[1:]], cwd=root, stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        self.reader.register(self.process.stdout, selectors.EVENT_READ)

    def initialize(self):
        folder = dict(uri=self.root.as_uri(), name=self.root.name)
        config = {"cargo": {"buildScripts": {"enable": False}}, "procMacro": {"enable": False}}
        capabilities = {
            "general": {"positionEncodings": ["utf-16"]},
            "workspace": {"workspaceFolders": True},
            "window": {"workDoneProgress": True},
            "textDocument": {
                "hover": {"contentFormat": ["plaintext", "markdown"]},
                "completion": {"completionItem": {"snippetSupport": False}},
                "publishDiagnostics": {"versionSupport": True},
            },
        }
        reply = self.ask("initialize", dict(processId=os.getpid(), rootUri=folder["uri"],
                         workspaceFolders=[folder], capabilities=capabilities,
                         initializationOptions=config if self.command[0] == "rust-analyzer" else {}))
        self.capabilities = reply["capabilities"]
        self.notify("initialized", {})

    def close(self):
        self.reader.close()
        try:
            self.process.stdin.close()
        except BrokenPipeError:
            pass
        try:
            self.process.wait(timeout=1)
        except subprocess.TimeoutExpired:
            self.process.terminate()
            try:
                self.process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()

    def send(self, **message):
        data = json.dumps(dict(jsonrpc="2.0", **message)).encode()
        self.process.stdin.write(f"Content-Length: {len(data)}\r\n\r\n".encode() + data)
        self.process.stdin.flush()

    def notify(self, method, params):
        self.send(method=method, params=params)

    def receive(self, deadline):
        while True:
            end = self.buffer.find(b"\r\n\r\n")
            if end >= 0:
                match = re.search(rb"(?im)^Content-Length: *(\d+)", self.buffer[:end])
                if not match or int(match[1]) > 16 * 1024 * 1024:
                    raise ValueError("Invalid language server response length.")
                length = end + 4 + int(match[1])
                if len(self.buffer) >= length:
                    message = json.loads(self.buffer[end + 4:length])
                    del self.buffer[:length]
                    return message
            elif len(self.buffer) > 8192:
                raise ValueError("Invalid language server headers.")
            if time.monotonic() >= deadline or not self.reader.select(deadline - time.monotonic()):
                return None
            chunk = os.read(self.process.stdout.fileno(), 65536)
            if not chunk:
                raise ValueError(f"{self.command[0]} stopped. Verify its installation on the project host.")
            self.buffer.extend(chunk)

    def handle(self, message):
        method = message.get("method")
        params = message.get("params") or {}
        if method == "textDocument/publishDiagnostics":
            uri = params["uri"]
            if uri in self.documents and params.get("version") in (None, self.documents[uri][0]):
                self.diagnostics[uri] = params["diagnostics"][:200]
        elif method == "$/progress":
            token = params["token"]
            if params["value"].get("kind") == "begin":
                self.busy.add(token)
            if params["value"].get("kind") == "end":
                self.busy.discard(token)
        if method and "id" in message:
            if method in ("window/workDoneProgress/create", "client/registerCapability",
                          "client/unregisterCapability", "workspace/diagnostic/refresh", "window/showMessageRequest"):
                self.send(id=message["id"], result=None)
            elif method == "workspace/configuration":
                self.send(id=message["id"], result=[None] * len(params["items"]))
            else:
                self.send(id=message["id"], error={"code": -32601, "message": "Unsupported request"})

    def ask(self, method, params, retries=2):
        self.sequence += 1
        self.send(id=self.sequence, method=method, params=params)
        deadline = time.monotonic() + 15
        while True:
            message = self.receive(deadline)
            if message is None:
                raise ValueError("Language server timed out. Try again when indexing has finished.")
            if "method" not in message and message.get("id") == self.sequence:
                if message.get("error"):
                    if message["error"].get("code") in (-32802, -32801, -32800) and retries:
                        self.pump(0.15, lambda: False)
                        return self.ask(method, params, retries - 1)
                    raise ValueError(message["error"]["message"][:500])
                return message.get("result")
            self.handle(message)

    def pump(self, seconds, done):
        deadline = time.monotonic() + seconds
        while not done():
            message = self.receive(deadline)
            if not message:
                return
            self.handle(message)

    def sync(self, uri, language, text):
        doc = dict(uri=uri)
        if uri not in self.documents:
            self.documents[uri] = (1, text)
            self.notify("textDocument/didOpen", dict(textDocument=dict(uri=uri, languageId=language,
                                                                       version=1, text=text)))
            self.pump(0.35, lambda: False)
            self.pump(6, lambda: not self.busy)
        elif self.documents[uri][1] != text:
            version = self.documents[uri][0] + 1
            before = self.documents[uri][1]
            self.documents[uri] = (version, text)
            self.diagnostics.pop(uri, None)
            change = dict(text=text)
            sync = self.capabilities.get("textDocumentSync", {})
            if (sync.get("change") if isinstance(sync, dict) else sync) == 2:
                last = before.rsplit("\n", 1)[-1]
                change["range"] = dict(start=dict(line=0, character=0),
                                       end=dict(line=before.count("\n"), character=len(last.encode("utf-16-le")) // 2))
            self.notify("textDocument/didChange", dict(textDocument=dict(doc, version=version),
                                                       contentChanges=[change]))

    def query(self, request, language, file):
        op = request["op"]
        uri = file.as_uri()
        document = dict(uri=uri)
        if op == "close":
            if self.documents.pop(uri, None):
                self.notify("textDocument/didClose", dict(textDocument=document))
                self.diagnostics.pop(uri, None)
            return {}
        self.sync(uri, language, request["text"])
        if op == "sync":
            return {}
        position = dict(line=int(request["line"]), character=int(request["column"]))
        params = dict(textDocument=document, position=position)
        if op == "diagnostics":
            # Some servers advertise pull support but send syntax errors
            # only as asynchronous, versioned publishDiagnostics events.
            provider = self.capabilities.get("diagnosticProvider")
            self.pump(3, lambda: uri in self.diagnostics and not self.busy)
            # An empty publication can clear the previous edit before the
            # syntax pass finishes. Allow a bounded window for its replacement.
            if self.diagnostics.get(uri) == []:
                self.pump(0.35, lambda: bool(self.diagnostics.get(uri)) and not self.busy)
            if uri in self.diagnostics:
                results = self.diagnostics[uri]
            elif provider:
                response = self.ask("textDocument/diagnostic", dict(textDocument=document))
                if not response["items"] and uri not in self.diagnostics:
                    self.pump(0.5, lambda: uri in self.diagnostics)
                results = self.diagnostics.get(uri, response["items"])
            else:
                return dict(error="Diagnostics are pending. Check again after indexing.")
            return dict(items=[dict(path=request["path"], line=d["range"]["start"]["line"] + 1,
                        column=d["range"]["start"]["character"], snippet=d["message"][:1000],
                        end=d["range"]["end"]["character"] if d["range"]["end"]["line"] == d["range"]["start"]["line"] else None,
                        severity=d.get("severity", 1)) for d in results[:200]])
        if op not in ("definition", "references", "hover", "completion"):
            raise ValueError("Unknown language action.")
        if op == "references":
            params["context"] = dict(includeDeclaration=True)
        method = "textDocument/" + op
        result = self.ask(method, params)
        # A newly started server can report an idle gap between discovering
        # the project and indexing its roots. Only retry an empty cold lookup.
        if not result and time.monotonic() - self.started < 6:
            self.pump(0.25, lambda: False)
            self.pump(3, lambda: not self.busy)
            result = self.ask(method, params)
        if op == "hover":
            contents = (result or {}).get("contents", [])
            values = contents if isinstance(contents, list) else [contents]
            return dict(text="\n".join(x if isinstance(x, str) else x["value"] for x in values)[:8000])
        if op == "completion":
            return completions(result, position, request["text"])
        return dict(items=self.locations(result or []))

    def locations(self, values):
        items = []
        for row in values if isinstance(values, list) else [values]:
            uri = urlparse(row.get("uri") or row["targetUri"])
            if uri.scheme != "file" or uri.netloc:
                continue
            try:
                path = str(Path(unquote(uri.path)).resolve().relative_to(self.root))
            except ValueError:
                continue
            start = (row.get("range") or row["targetSelectionRange"])["start"]
            items.append(dict(path=path, line=start["line"] + 1, column=start["character"]))
        return items[:200]


def completions(result, cursor, text):
    entries = result.get("items") if isinstance(result, dict) else result
    entries = entries or []
    line = text.split("\n")[cursor["line"]].encode("utf-16-le")[:cursor["character"] * 2].decode("utf-16-le")
    token = re.search(r"\w*$", line)[0]
    items = []
    for row in sorted(entries, key=lambda x: x.get("sortText", x["label"])):
        edit = row.get("textEdit") or {}
        replacement = edit.get("newText", row.get("insertText", row["label"]))
        span = edit.get("range") or edit.get("replace")
        if row.get("insertTextFormat") == 2 or row.get("additionalTextEdits"):
            continue
        if span and any(span[side]["line"] != cursor["line"] for side in ("start", "end")):
            continue
        if token and token.casefold() not in row.get("filterText", row["label"]).casefold():
            continue
        start = span["start"]["character"] if span else cursor["character"] - len(token.encode("utf-16-le")) // 2
        end = span["end"]["character"] if span else cursor["character"]
        items.append(dict(path=row["label"][:300], snippet=(row.get("detail") or "")[:300],
                          column=start, end=end, insert=replacement))
        if len(items) == 100:
            break
    return dict(items=items)


def serve(root, source, output):
    server = None
    try:
        for line in source:
            try:
                request = json.loads(line)
                path = (root / request["path"]).resolve(strict=True)
                path.relative_to(root)
                if not path.is_file() or len(request.get("text", "").encode()) > 2 * 1024 * 1024:
                    raise ValueError("Choose a project file up to 2 MiB.")
                language, command = SERVERS.get(path.suffix.lower()[1:], ("", None))
                if not command:
                    raise ValueError("No language server configured for this file type.")
                if server is None or command != server.command:
                    if server:
                        server.close()
                    server = None
                    server = Server(root, command)
                    server.initialize()
                result = server.query(request, language, path)
            except (OSError, ValueError, KeyError, TypeError, IndexError, RuntimeError) as error:
                if server:
                    server.close()
                    server = None
                result = dict(error=str(error)[:500])
            print(json.dumps(result), file=output, flush=True)
    finally:
        if server:
            server.close()


if __name__ == "__main__":
    serve(Path(sys.argv[1]).expanduser().resolve(strict=True), sys.stdin, sys.stdout)
