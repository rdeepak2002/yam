"""Exercise the actual CLI, a pseudoterminal, a server restart and session loss."""
import argparse
import hashlib
import contextlib
import json
import os
from pathlib import Path
import pty
import select
import shlex
import signal
import subprocess
import tempfile
import threading
import time

executable = Path(os.environ.get("YAM_TEST_EXECUTABLE", "target/debug/yam")).resolve()


def wait_for(condition, label, timeout=18):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if condition():
            return
        time.sleep(0.25)
    raise AssertionError("Timed out waiting for " + label)


def run(*args, check=True):
    return subprocess.run(args, capture_output=True, text=True, check=check, timeout=15)


def cli(*args):
    return run(executable, *args).stdout.strip()


def tmux_command(pane, host):
    # A developer's PATH may contain an incompatible tmux. Follow the same
    # resolution as the shipped helper, even if it was launched from a shell.
    bundled = executable.with_name("tmux")
    program = str(bundled) if not host and bundled.is_file() else "tmux"
    return ["env", "LC_ALL=C", program, "-L", "yam-" + pane]


def session_gone(machine, command):
    result = machine(*command, "has-session")
    if result.returncode == 0:
        return False
    # An SSH error or protocol mismatch is not evidence of a stopped server.
    reason = result.stderr.strip().rpartition("\n")[2]
    if reason == "server exited unexpectedly":
        # The shutdown raced the probe. Recheck the socket on the next poll.
        return False
    socket = "/" + command[-1]
    if result.returncode == 1 and (
        (reason.startswith("no server running on ") and reason.endswith(socket))
        or reason.endswith(socket + " (No such file or directory)")
    ):
        return True
    raise AssertionError(f"Could not verify tmux shutdown: {result.stderr}")


def stop_session(machine, command):
    machine(*command, "kill-server")
    wait_for(lambda: session_gone(machine, command), "tmux shutdown")


@contextlib.contextmanager
def server(env=None, agents=None):
    child = subprocess.Popen([executable, "serve"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env=env)
    connections = []

    def drain():
        for line in child.stdout:
            event = json.loads(line)
            if status := event.get("connection"):
                connections.append(status["phase"])
            if agents is not None and (agent := event.get("agent")):
                agents[agent["id"]] = agent["name"]

    try:
        assert "state" in json.loads(child.stdout.readline())
        reader = threading.Thread(target=drain, daemon=True)
        reader.start()
        yield connections
    finally:
        child.stdin.close()
        assert child.wait(timeout=5) == 0


@contextlib.contextmanager
def attached(pane, marker=b"yam_probe_ready", *, redirected_input=False):
    master, slave = pty.openpty()
    child = subprocess.Popen([executable, "attach", pane],
                             stdin=subprocess.DEVNULL if redirected_input else slave,
                             stdout=slave, stderr=slave)
    os.close(slave)
    output = bytearray()

    def ready():
        if select.select([master], [], [], 0.15)[0]:
            with contextlib.suppress(OSError):
                output.extend(os.read(master, 65536))
        if child.poll() is not None:
            raise AssertionError(f"attach exited: {bytes(output[-1500:])!r}")
        return marker in output if marker else bool(output)

    try:
        wait_for(ready, "test process")
        yield child
    finally:
        os.close(master)
        try:
            child.wait(timeout=5)
        except subprocess.TimeoutExpired:
            child.terminate()
            child.wait(timeout=5)


def interrupt_controls(attachment, host):
    # Signal only the observer that is a direct child of this test's
    # attachment. Its interactive SSH sibling uses -tt, never -T.
    pattern = r"ssh -T .*_observe" if host else r"/driver\.py yam _observe$"
    matches = run("pgrep", "-P", str(attachment.pid), "-f", pattern).stdout.split()
    assert len(matches) == 1
    os.kill(int(matches[0]), signal.SIGTERM)


def check_offline_requests(host, folder):
    # Keep tmux alive with both Mac connections closed. One requester
    # times out, another dies, and only the durable callback should arrive.
    script = """
import subprocess, sys, time
from pathlib import Path
root = Path(sys.argv[1])
driver = root / "bin/yam"
cancelled = subprocess.Popen([driver, "app", "Cancelled Probe"])
try:
    for _ in range(100):
        if any(root.glob("event-*")):
            break
        time.sleep(0.05)
    else:
        raise AssertionError("No queued request")
finally:
    cancelled.terminate()
    cancelled.wait(timeout=3)
expired = subprocess.run([driver, "tab", "shell"], capture_output=True, timeout=20)
assert expired.returncode and b"offline" in expired.stderr
subprocess.run([driver, "notify", "Approve the test preview?"], timeout=3, check=True)
subprocess.run([driver, "_activity", "claude-finished"], timeout=3, check=True)
"""
    subprocess.run(["ssh", "-oBatchMode=yes", "--", host, shlex.join(["python3", "-", folder])],
                   text=True, input=script, timeout=36, check=True)


def check_concurrent_requests(machine, folder, pane):
    batch = """
import json, subprocess, sys
from pathlib import Path
root = Path(sys.argv[1])
driver = root / "bin/yam"
jobs = [subprocess.Popen([driver, "inspect"], stdout=subprocess.PIPE) for _ in range(6)]
for job in jobs:
    data, _ = job.communicate(timeout=10)
    assert job.returncode == 0 and json.loads(data)["your_pane"] == sys.argv[2]
assert not list(root.glob("reply-*"))
"""
    result = machine("python3", "-c", batch, folder, pane)
    assert result.returncode == 0, result.stderr
    print("Six simultaneous SSH inspections passed", flush=True)


def check_images(machine, pane, host):
    data = bytes.fromhex("89504e470d0a1a0a") + bytes(range(256)) * 1024
    digest = hashlib.sha256(data).hexdigest()
    header = dict(size=len(data), ext="png", sha256=digest)

    def paste(items, payload, target=host or "local"):
        return subprocess.run([executable, "paste-images", pane, target],
                              input=json.dumps(items).encode() + b"\n" + payload,
                              capture_output=True, timeout=20)

    assert paste([header], data, "wrong-machine").returncode
    assert paste([header, header], data + data[:12]).returncode
    assert paste([dict(header, sha256="0" * 64)], data).returncode
    assert paste([dict(header, ext="../txt")], data).returncode
    result = paste([header, dict(header, ext="swift"), dict(header, ext="pdf")], data * 3)
    assert not result.returncode, result.stderr
    first, second, pdf = json.loads(result.stdout)
    inspect = """
import hashlib, pathlib, sys
first, second, pdf = map(pathlib.Path, sys.argv[1:4])
assert first.suffix == ".png" and second.suffix == ".swift" and first.parent == second.parent
assert pdf.suffix == ".pdf" and pdf.parent == first.parent
assert first.parent.parent.name == ".yam-session-" + sys.argv[5]
assert list(first.parent.parent.glob('paste-*')) == [first.parent]
assert first.parent.stat().st_mode & 0o777 == 0o700
for path in (first, second, pdf):
    assert path.stat().st_mode & 0o777 == 0o600
    assert hashlib.sha256(path.read_bytes()).hexdigest() == sys.argv[4]
"""
    # In the installer suite python3 is inside the sealed app bundle.
    observed = machine("python3", "-B", "-c", inspect, first, second, pdf, digest, pane)
    assert not observed.returncode, observed.stderr


def exercise(host):
    def machine(*args):
        if host:
            return run("ssh", "-oBatchMode=yes", "--", host, shlex.join(args), check=False)
        return run(*args, check=False)

    def capture():
        return cli("capture", pane)

    def alert():
        state = json.loads(cli("list"))
        return state["spaces"][0]["tabs"][-1]["root"]["alert"]

    with tempfile.TemporaryDirectory(prefix="yam-", dir="/tmp") as temp:
        os.environ.update(YAM_HOME=temp, YAM_CWD="/tmp", TERM="xterm-256color")
        os.environ.pop("YAM_PANE", None)
        command = "echo yam_probe_ready; exec /bin/bash --noprofile --norc -i"
        # Reproduce a Mac app that exits before reading the first snapshot.
        read, write = os.pipe()
        os.close(read)
        with os.fdopen(write, "wb") as gone:
            crashed = subprocess.run([executable, "serve"], stdin=subprocess.DEVNULL,
                                     stdout=gone, stderr=subprocess.PIPE, timeout=5)
        assert crashed.returncode != 0 and b"Broken pipe" in crashed.stderr, crashed
        assert not (Path(temp) / "yam.sock").exists(), "stale service socket after GUI exit"
        with server():
            # A pipeline consumer may exit before the CLI writes its response.
            read, write = os.pipe()
            os.close(read)
            with os.fdopen(write, "wb") as closed_pipe:
                for action in ("list", "inspect"):
                    subprocess.run([executable, action], stdout=closed_pipe, check=True, timeout=5)
            args = ["tab", "command", "--value", command, "--resume", "echo restored; " + command]
            if host:
                args.extend(["--ssh", host])
            pane = cli(*args)
        session = tmux_command(pane, host)
        folder = ".yam-session-" + pane
        try:
            # The local login wrapper may hand off a redirected stdin.
            # The real PTY must still accept input and survive reattachment.
            with server() as connections, attached(pane, redirected_input=not host) as attachment:
                check_images(machine, pane, host)
                if not host and executable.with_name("tmux").is_file():
                    external = subprocess.check_output(
                        [executable, "capture", pane], text=True, timeout=5,
                        env={**os.environ, "PATH": "/usr/bin:/bin"})
                    assert "yam_probe_ready" in external
                cli("send", pane, "export YAM_PROBE=alive; yam notify probe-ready", "--enter")
                wait_for(lambda: alert() == "probe-ready", "agent notification")
                cli("send", pane, "yam _activity started; yam _activity claude-finished", "--enter")
                wait_for(lambda: alert() == "Claude finished its turn", "queued turn callback")
                print("Agent control and queued notification passed", flush=True)
                cli("--from", pane, "clear")
                assert alert() == ""
                interrupt_controls(attachment, host)
                cli("send", pane, 'echo "still-$YAM_PROBE"; yam _activity pi-finished', "--enter")
                wait_for(lambda: "still-alive" in capture(), "surviving interactive terminal")
                wait_for(lambda: alert() == "Pi finished its turn", "independent control reconnect")
                assert connections[-3:] == ["ready", "controls", "ready"], connections
                print("Controls reconnected with the same shell still running", flush=True)
                request = json.dumps({"id": 1, "jsonrpc": "2.0", "method": "tools/call",
                                      "params": {"name": "inspect"}})
                verify = ('import json,sys,os; m=json.load(sys.stdin); '
                          'data=json.loads(m["result"]["content"][0]["text"]); '
                          'assert data["your_pane"] == os.environ["YAM_PANE"]; print("tool-"+"verified")')
                cli("send", pane, "echo " + shlex.quote(request) + " | yam _mcp | python3 -c "
                    + shlex.quote(verify), "--enter")
                wait_for(lambda: "tool-verified" in capture(), "scoped MCP inspection")
                print("MCP inspection passed", flush=True)
                review = cli("--from", pane, "tab", "review")
                cli("--from", review, "comment", "Staged", "src/lib.rs", "a" * 64, "new", "9",
                    "Check boundary cases")
                check_note = ('import json,sys; notes=json.load(sys.stdin)["review_comments"]; '
                              'assert len(notes)==1 and notes[0]["body"]=="Check boundary cases" '
                              'and notes[0]["host"]==' + repr(host or "local") + '; print("note-"+"visible")')
                cli("send", pane, "yam inspect | python3 -c " + shlex.quote(check_note), "--enter")
                wait_for(lambda: "note-visible" in capture(), "space review comment")
                identifier = json.loads(cli("--from", pane, "inspect"))["review_comments"][0]["id"]
                cli("--from", review, "resolve", identifier)
                cli("close", review)
                assert not json.loads(cli("--from", pane, "inspect"))["review_comments"]
                print("Open review feedback and resolution passed", flush=True)
                settings = Path(temp) / "settings.json"
                settings.write_text(json.dumps({"disabledPermissions": ["accessibility"]}))
                probe = ('import json,sys; c=json.load(sys.stdin)["capabilities"]; '
                         'assert c["webkit"] and not c["native_windows"] and not c["chrome_automation"]; '
                         'print("limited-"+"verified")')
                cli("send", pane, 'yam app "YAM Test Viewer" || yam inspect | python3 -c '
                    + shlex.quote(probe), "--enter")
                wait_for(lambda: "limited-verified" in capture(), "disabled app and inspection flags")
                assert json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["id"] == pane
                settings.unlink()
                print("Limited access blocks app requests and reports capabilities", flush=True)
                cli("send", pane, 'yam app "YAM Test Viewer"; yam inspect | python3 -c '
                    + shlex.quote('import json,sys,os; s=json.load(sys.stdin); '
                    'assert s["your_pane"]==os.environ["YAM_PANE"]; '
                    'print("space-result-"+s["tabs"][-1]["panes"][-1]["title"])'), "--enter")
                wait_for(lambda: "space-result-YAM Test Viewer" in capture(), "space inspection")
                state = json.loads(cli("list"))
                root = state["spaces"][0]["tabs"][-1]["root"]
                assert root["children"][1]["host"] == "local"
                cli("close", root["children"][1]["id"])
                print("Agent app request and scoped space inspection passed", flush=True)
                def tool(name, arguments, expected):
                    body = {"id": 7, "method": "tools/call", "params": {"name": name, "arguments": arguments}}
                    check = ('import json,sys; r=json.load(sys.stdin)["result"]; '
                             'assert not r.get("isError") and ' + repr(expected) + ' in r["content"][0]["text"]; '
                             'print("confirmed-" + ' + repr(name) + ')')
                    cli("send", pane, "echo " + shlex.quote(json.dumps(body)) + " | yam _mcp | python3 -c "
                        + shlex.quote(check), "--enter")
                    wait_for(lambda: "confirmed-" + name in capture(), name)

                tool("cwd", {"path": "/tmp"}, "/tmp")
                tool("panel", {"kind": "editor", "file": "demo.rs"}, "pane ")
                left, right = json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["children"]
                assert left["id"] == pane and left["cwd"].endswith("/tmp") and right["cwd"] == left["cwd"]
                assert right["kind"] == "editor" and right["host"] == (host or "local")
                assert right["value"] == "demo.rs"
                tool("open", {"pane": right["id"], "file": "updated report.pdf"}, right["id"])
                assert json.loads(cli("--from", pane, "inspect"))["tabs"][-1]["panes"][-1]["file"] == "updated report.pdf"
                # Both the local driver and the SSH request channel must print the
                # pane we can subsequently inspect, including when a split is reused.
                probe = ('import json,subprocess; cmd=lambda *a: subprocess.check_output(["yam",*a],text=True).strip(); '
                         'p=cmd("open","--pane","' + right["id"] + '","demo.rs"); '
                         'q=cmd("split","editor","--value","demo.rs"); '
                         'assert p==q and any(v["id"]==q and v["file"]=="demo.rs" for t in json.loads(cmd("inspect"))["tabs"] for v in t["panes"]); '
                         'print("panel-"+"again")')
                cli("send", pane, "python3 -c " + shlex.quote(probe), "--enter")
                wait_for(lambda: "panel-again" in capture(), "pane reuse")
                assert json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["children"][1]["id"] == right["id"]
                cli("close", right["id"])
                tool("browser", {"url": "https://example.org/demo?test=1#sheet"}, "pane ")
                browser = json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["children"][1]
                assert browser["kind"] == "browser" and browser["host"] == "local" and not browser["via"]
                assert browser["value"] == "https://example.org/demo?test=1#sheet"
                cli("close", browser["id"])
                print("Project root, editor placement, acknowledgement and reuse passed", flush=True)
                if host:
                    check_concurrent_requests(machine, folder, pane)
                # Leave the readiness line in the viewport after the long tool calls.
                cli("send", pane, "clear; echo yam_probe_''ready", "--enter")
                wait_for(lambda: "yam_probe_ready" in capture(), "ready marker")
                clients = run("pgrep", "-P", str(attachment.pid)).stdout.split()
                assert len(clients) == 2
                attachment.send_signal(signal.SIGHUP)
                assert attachment.wait(timeout=4) == 0
                for pid in clients:
                    assert run("ps", "-p", pid, "-o", "pid=", check=False).stdout.strip() == ""
            wait_for(lambda: machine(*session, "display-message", "-p", "-t", "main",
                                     "#{session_attached}").stdout.strip() == "0", "detached session")
            print("Hangup reaped both clients and left a detached session", flush=True)
            if host:
                check_offline_requests(host, folder)
            with server(), attached(pane):
                if host:
                    wait_for(lambda: alert() == "Approve the test preview?", "durable notification")
                    assert json.loads(cli("list"))["spaces"][0]["tabs"][-1]["root"]["id"] == pane
                    check_concurrent_requests(machine, folder, pane)
                    print("Expired and cancelled requests skipped, durable callback delivered", flush=True)
                cli("send", pane, 'echo "marker-$YAM_PROBE"', "--enter")
                wait_for(lambda: "marker-alive" in capture(), "surviving shell")
                print("Reattach after UI restart passed", flush=True)
            stop_session(machine, session)
            with server():
                with attached(pane):
                    assert "restored" in capture()
                    print("Cold resume passed", flush=True)
            # The app bundle supplies its own tmux. Only the development
            # binary should see this stand-in for an incompatible client.
            deferred = not host and not executable.with_name("tmux").is_file()
            if deferred:
                broken = Path(temp) / "tmux"
                broken.write_text('#!/bin/sh\necho mismatch >&2\ntouch "$YAM_HOME/attempted"\nexit 1\n')
                broken.chmod(0o700)
                with server(dict(os.environ, PATH=temp + os.pathsep + os.environ["PATH"])):
                    cli("close", pane)
                    wait_for(lambda: (Path(temp) / "attempted").exists(), "failed cleanup attempt")
                    assert json.loads(cli("list"))["closing"] == {pane: "local"}
                assert not session_gone(machine, session) and (Path.home() / folder).is_dir()
            with server():
                if not deferred:
                    cli("close", pane)
                wait_for(lambda: not json.loads(cli("list")).get("closing"), "closure confirmation")
                wait_for(lambda: machine("test", "!", "-e", folder if host else str(Path.home() / folder)).returncode == 0,
                         "automatic cleanup")
                assert session_gone(machine, session)
                if deferred:
                    print("Unconfirmed close retried on restart and verified", flush=True)
        finally:
            stop_session(machine, session)
            if host:
                machine("rm", "-rf", "--", folder)
            else:
                import shutil
                shutil.rmtree(Path.home() / folder, ignore_errors=True)
            assert machine("test", "!", "-e", folder if host else str(Path.home() / folder)).returncode == 0
            print(f"Verified cleanup for {host or 'local'} / {pane}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    exercise(parser.parse_args().ssh)
