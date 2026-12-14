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


# Follow-up reads pass only the path, revision and poll number. Leave a
# final read after the last pull so late replies can be collected.
DIAGNOSTIC_DELAYS_MS = (120, 240, 480, 800, 1500, 2000, 3000, 4000, 2000)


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
        self.pulls = {}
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
                "signatureHelp": {"signatureInformation": {
                    "documentationFormat": ["plaintext", "markdown"],
                    "parameterInformation": {"labelOffsetSupport": True},
                    "activeParameterSupport": True,
                }},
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
        if not method:
            # A deferred diagnostic can arrive while we're waiting for a
            # navigation response. Edits and closes invalidate its request ID.
            uri = next((path for path, seq in self.pulls.items() if seq == message.get("id")), None)
            if uri is not None:
                del self.pulls[uri]
                items = (message.get("result") or {}).get("items")
                if items:
                    self.diagnostics[uri] = items[:200]
            return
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

    def sync(self, uri, language, text, wait=True):
        doc = dict(uri=uri)
        if uri not in self.documents:
            self.documents[uri] = (1, text)
            self.notify("textDocument/didOpen", dict(textDocument=dict(uri=uri, languageId=language,
                                                                       version=1, text=text)))
            if wait:
                self.pump(0.35, lambda: False)
                self.pump(6, lambda: not self.busy)
        elif self.documents[uri][1] != text:
            version = self.documents[uri][0] + 1
            before = self.documents[uri][1]
            self.documents[uri] = (version, text)
            self.diagnostics.pop(uri, None)
            self.pulls.pop(uri, None)
            change = dict(text=text)
            sync = self.capabilities.get("textDocumentSync", {})
            if (sync.get("change") if isinstance(sync, dict) else sync) == 2:
                last = before.rsplit("\n", 1)[-1]
                change["range"] = dict(start=dict(line=0, character=0),
                                       end=dict(line=before.count("\n"), character=len(last.encode("utf-16-le")) // 2))
            self.notify("textDocument/didChange", dict(textDocument=dict(doc, version=version),
                                                       contentChanges=[change]))

    def can_pull(self):
        provider = self.capabilities.get("diagnosticProvider")
        return provider is not None and provider is not False

    def background_diagnostics(self, request, uri, language):
        # Never monopolize the single project pipe while a server indexes
        # or waits to publish errors. Follow-up reads send only a version.
        if "revision" in request:
            if uri not in self.documents or str(self.documents[uri][0]) != request["revision"]:
                return {}
        else:
            self.sync(uri, language, request["text"], wait=False)
        # Project discovery can race several empty or cancelled replies.
        # Drain queued responses before deciding whether to repeat a pull.
        poll = int(request.get("poll", 0))
        if poll:
            self.pump(0.01, lambda: bool(self.diagnostics.get(uri)))
        if (poll in (0, 4, 6, 8) and not self.diagnostics.get(uri)
                and self.can_pull() and uri not in self.pulls):
            self.sequence += 1
            self.pulls[uri] = self.sequence
            self.send(id=self.sequence, method="textDocument/diagnostic",
                      params=dict(textDocument=dict(uri=uri)))
        if not poll:
            self.pump(0.01, lambda: bool(self.diagnostics.get(uri)))
        issues = self.diagnostics.get(uri)
        if issues:
            return diagnostic_items(request["path"], issues)
        if not 0 <= poll < len(DIAGNOSTIC_DELAYS_MS):
            return {}
        # A warm, idle server with a clean report needs no more retries.
        if (poll >= 5 and time.monotonic() - self.started > 15 and not self.busy
                and uri in self.diagnostics and uri not in self.pulls):
            return dict(items=[])
        return dict(partial=True, revision=str(self.documents[uri][0]),
                    retryAfterMs=DIAGNOSTIC_DELAYS_MS[poll])

    def query(self, request, language, file):
        op = request["op"]
        uri = file.as_uri()
        document = dict(uri=uri)
        if op == "close":
            if self.documents.pop(uri, None):
                self.notify("textDocument/didClose", dict(textDocument=document))
                self.diagnostics.pop(uri, None)
                self.pulls.pop(uri, None)
            return {}
        if op == "diagnostics" and request.get("background") == "1":
            return self.background_diagnostics(request, uri, language)
        self.sync(uri, language, request["text"])
        if op == "sync":
            return {}
        position = dict(line=int(request["line"]), character=int(request["column"]))
        params = dict(textDocument=document, position=position)
        if op == "diagnostics":
            # Some servers advertise pull support but send syntax errors
            # only as asynchronous, versioned publishDiagnostics events.
            self.pump(3, lambda: uri in self.diagnostics and not self.busy)
            if self.diagnostics.get(uri) == []:
                self.pump(0.35, lambda: bool(self.diagnostics.get(uri)) and not self.busy)
            results = self.diagnostics.get(uri)
            if not results and self.can_pull():
                # A versioned empty publication can precede a nonempty pull
                # for that same version. Preserve either source of errors.
                pulled = self.ask("textDocument/diagnostic", dict(textDocument=document))["items"]
                if not pulled and uri not in self.diagnostics:
                    self.pump(0.5, lambda: uri in self.diagnostics)
                results = pulled or self.diagnostics.get(uri, [])
            if results is None:
                return dict(error="Diagnostics are pending. Check again after indexing.")
            return diagnostic_items(request["path"], results)
        if op not in ("definition", "implementation", "typeDefinition", "references",
                      "signatureHelp", "hover", "completion"):
            raise ValueError("Unknown language action.")
        if op in ("implementation", "typeDefinition", "signatureHelp"):
            provider = self.capabilities.get(op + "Provider")
            if provider is None or provider is False:
                return dict(text=f"{self.command[0]} does not offer this action for this project.")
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
        if op == "signatureHelp":
            return dict(text=parameter_info(result))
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


def diagnostic_items(path, results):
    return dict(items=[dict(path=path, line=d["range"]["start"]["line"] + 1,
                column=d["range"]["start"]["character"], snippet=d["message"][:1000],
                end=d["range"]["end"]["character"] if d["range"]["end"]["line"] == d["range"]["start"]["line"] else None,
                severity=d.get("severity", 1)) for d in results[:200]])


def parameter_info(result):
    signatures = (result or {}).get("signatures") or []
    if not signatures:
        return "Place the cursor inside a function call to see its parameters."
    index = result.get("activeSignature")
    current = signatures[index if isinstance(index, int) and 0 <= index < len(signatures) else 0]
    label = current["label"]
    lines = [label]
    parameters = current.get("parameters") or []
    active = current.get("activeParameter", result.get("activeParameter", 0))
    doc = current.get("documentation")
    if isinstance(active, int) and 0 <= active < len(parameters):
        parameter = parameters[active]
        name = parameter["label"]
        if isinstance(name, list) and len(name) == 2:
            # LSP offsets index UTF-16 units, including in signature labels.
            start, end = name
            raw = label.encode("utf-16-le")
            name = (raw[2 * start:2 * end].decode("utf-16-le", errors="replace")
                    if 0 <= start <= end <= len(raw) // 2 else "")
        if name:
            lines.append(f"Argument {active + 1} of {len(parameters)} · {name}")
        doc = parameter.get("documentation") or doc
    if isinstance(doc, dict):
        doc = doc.get("value")
    if doc:
        lines.append(doc)
    return "\n".join(lines)[:8000]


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
