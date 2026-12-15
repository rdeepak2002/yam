"""Real local agent CLIs, disposable profiles and a loopback model.

Run one harness at a time. The fixture returns a random string that never
appears in the user's prompt. After process loss the next model request must
contain the previous assistant response. A restored screen alone cannot pass.
"""
import argparse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import shlex
import shutil
import socket
import tempfile
import threading
import time
import uuid

from sessions import attached, cli, run, server, stop_session, tmux_command, wait_for


class Model(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.end_headers()
        self.wfile.write(b'{"data":[],"models":[]}')

    def do_POST(self):
        data = self.rfile.read(int(self.headers.get("Content-Length", 0)))
        route = self.path.split("?")[0]
        if not route.endswith(("/responses", "/messages", "/chat/completions")):
            self.send_error(404)
            return
        payload = json.loads(data)
        messages = json.dumps(payload.get("input", payload.get("messages")))
        if "second-probe" in messages:
            answer = "recovery-confirmed" if self.server.proof in messages else "missing-context"
        elif "first-probe" in messages:
            answer = self.server.proof
        else:
            answer = "ok"  # Background requests such as title generation.
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        model = payload["model"]
        if route.endswith("/messages"):
            self.anthropic(model, answer)
        elif route.endswith("/responses"):
            self.send_responses(model, answer)
        else:
            self.completions(model, answer)

    def send(self, event=None, **data):
        if event:
            self.wfile.write(f"event: {event}\n".encode())
            data["type"] = event
        self.wfile.write(f"data: {json.dumps(data)}\n\n".encode())
        self.wfile.flush()

    def anthropic(self, model, answer):
        message = dict(id="msg_" + uuid.uuid4().hex, type="message", role="assistant", model=model,
                       content=[], stop_reason=None, stop_sequence=None, usage=dict(input_tokens=10, output_tokens=0))
        self.send("message_start", message=message)
        self.send("content_block_start", index=0, content_block=dict(type="text", text=""))
        self.send("content_block_delta", index=0, delta=dict(type="text_delta", text=answer))
        self.send("content_block_stop", index=0)
        self.send("message_delta", delta=dict(stop_reason="end_turn", stop_sequence=None), usage=dict(output_tokens=7))
        self.send("message_stop")

    def send_responses(self, model, answer):
        item = dict(type="message", role="assistant", id="msg_" + uuid.uuid4().hex, status="completed",
                    content=[dict(type="output_text", text=answer, annotations=[])])
        response = dict(id="resp_" + uuid.uuid4().hex, object="response", created_at=int(time.time()),
                        model=model, status="in_progress", output=[])
        self.send(type="response.created", response=response)
        self.send(type="response.output_item.added", output_index=0,
                  item={**item, "status": "in_progress", "content": []})
        self.send(type="response.output_text.delta", item_id=item["id"], output_index=0, content_index=0, delta=answer)
        self.send(type="response.output_item.done", output_index=0, item=item)
        self.send(type="response.completed", response={**response, "status": "completed", "output": [item]})

    def completions(self, model, answer):
        common = dict(id="chatcmpl-" + uuid.uuid4().hex, model=model,
                      object="chat.completion.chunk", created=int(time.time()))
        self.send(**common, choices=[dict(index=0, delta=dict(role="assistant", content=answer), finish_reason=None)])
        self.send(**common, choices=[dict(index=0, delta={}, finish_reason="stop")])
        self.wfile.write(b"data: [DONE]\n\n")


def configure(home, url, kind):
    project = home / "code"
    for name in ("code", ".codex", ".pi", ".claude", "tmp"):
        (home / name).mkdir()
    keep = ("PATH", "LANG", "LC_CTYPE", "USER", "LOGNAME", "YAM_TEST_EXECUTABLE")
    allowed = {k: os.environ[k] for k in keep if k in os.environ}
    # On macOS /etc/zprofile runs path_helper. Keep the CLI under test
    # ahead of any other installation in this disposable login shell.
    bins = [str(Path(exe).parent) for exe in (shutil.which(kind), shutil.which("node")) if exe]
    (home / ".zlogin").write_text('export PATH=' + shlex.quote(os.pathsep.join(bins)) + ':"$PATH"\n')
    os.environ.clear()
    os.environ.update(allowed, SHELL="/bin/zsh", HOME=str(home), ZDOTDIR=str(home),
                      YAM_CWD=str(project), YAM_HOME=str(home / ".yam"), TERM="xterm-256color",
                      TMPDIR=str(home / "tmp"), CODEX_HOME=str(home / ".codex"),
                      CLAUDE_CONFIG_DIR=str(home / ".claude"), PI_CODING_AGENT_DIR=str(home / ".pi"),
                      ANTHROPIC_BASE_URL=url, ANTHROPIC_AUTH_TOKEN="local-fixture", DISABLE_TELEMETRY="1",
                      CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC="1", NO_UPDATE_NOTIFIER="1", DISABLE_AUTOUPDATER="1")
    (home / ".codex/config.toml").write_text(f'''model = "gpt-5"
model_provider = "fixture"
[model_providers.fixture]
name = "YAM test"
base_url = "{url}/v1"
wire_api = "responses"
[projects."{project}"]
trust_level = "trusted"
''')
    provider = dict(api="openai-completions", baseUrl=url + "/v1", apiKey="local-fixture",
                    models=[dict(id="yam-sample", name="YAM sample")])
    (home / ".pi/models.json").write_text(json.dumps({"providers": {"yam-local": provider}}))
    (home / ".pi/settings.json").write_text(json.dumps(dict(
        defaultProvider="yam-local", defaultModel="yam-sample", quietStartup=True)))
    (home / ".claude/.claude.json").write_text(json.dumps(dict(
        hasCompletedOnboarding=True, theme="light", projects={str(project): dict(hasTrustDialogAccepted=True)})))
    return project


def exercise(home, http, kind, direct=False):
    project = configure(home, f"http://127.0.0.1:{http.server_port}", kind)
    if kind == "claude":
        # Claude 2.0 watches the siblings of its settings file. An unrelated
        # local socket left in TMPDIR must never break a new or resumed panel.
        with socket.socket(socket.AF_UNIX) as ipc:
            ipc.bind(str(home / "tmp/discord-ipc-0"))
    with server():
        pane = cli("tab", kind if direct else "shell", "--cwd", str(project))
    marker = home / (".yam-session-" + pane) / ("conversation" if direct else "interactive.json")
    session = tmux_command(pane, None)

    def machine(*args):
        return run(*args, check=False)

    def turn(prompt, expected, previous=None):
        # Each turn gets a new controller and a new private tmux server.
        def ready_for_input():
            # A dedicated Codex panel records its thread only when a turn
            # finishes. Before the first reply it has no marker to wait for.
            if not (direct and kind == "codex"):
                if not marker.exists() or (previous and marker.stat().st_mtime_ns == previous[1]):
                    return False
            # The last saved screen can already contain the prompt, even
            # while the replacement agent is still loading in the shell.
            screen = cli("capture", pane).rpartition("── Restored output · new process ──")[2]
            return expected_screen in screen.lower()

        agents = {}
        with server(agents=agents) as events, attached(pane, None):
            wait_for(lambda: "ready" in events, "terminal")
            if not previous and not direct:
                cli("send", pane, kind, "--enter")
            expected_screen = {"pi": "yam-sample", "claude": "claude code", "codex": "openai codex"}[kind]
            wait_for(ready_for_input, "agent startup")
            label = {"pi": "Pi", "claude": "Claude Code", "codex": "Codex"}[kind]
            wait_for(lambda: agents.get(pane) == label, label + " in the agent list", timeout=6)
            if kind == "claude":
                screen = cli("capture", pane)
                assert "discord-ipc-0" not in screen and "FSWatcher" not in screen
                assert not list((home / "tmp").glob("claude-settings-*.json"))
            if previous:
                assert previous[0] == marker.read_text()
            cli("--from", pane, "clear")
            cli("send", pane, prompt, "--enter")
            wait_for(lambda: expected in cli("capture", pane), kind + " response")
            wait_for(lambda: "finished" in json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["alert"],
                     kind + " turn completion")
            return marker.read_text(), marker.stat().st_mtime_ns

    try:
        launch = turn("first-probe", http.proof)
        stop_session(machine, session)
        turn("second-probe", "recovery-confirmed", launch)
    finally:
        with server():
            cli("close", pane)
            wait_for(lambda: not json.loads(cli("list")).get("closing"), "shutdown")
        stop_session(machine, session)
        assert not marker.parent.exists()
    launch_mode = "panel" if direct else "shell"
    print(f"{kind} {launch_mode} recovered the original assistant reply across controller and agent process loss")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kind", choices=("codex", "claude", "pi"))
    agent = parser.parse_args().kind
    if not shutil.which(agent):
        parser.error(f"Install {agent} before running this test.")
    with ThreadingHTTPServer(("127.0.0.1", 0), Model) as http, tempfile.TemporaryDirectory(dir="/tmp") as temp:
        http.proof = "stored-reply-" + uuid.uuid4().hex[:9]
        threading.Thread(target=http.serve_forever, daemon=True).start()
        try:
            exercise(Path(temp).resolve(), http, agent)
            with tempfile.TemporaryDirectory(dir="/tmp") as panel_home:
                http.proof = "stored-reply-" + uuid.uuid4().hex[:9]
                exercise(Path(panel_home).resolve(), http, agent, direct=True)
        finally:
            http.shutdown()
