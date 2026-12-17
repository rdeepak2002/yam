"""Exercise the bundled project worker through the UI's actual Rust entry point."""
import argparse
import base64
import json
import os
import shlex
import subprocess
import tempfile

from sessions import cli, executable, server

fixture = r"""
from pathlib import Path
import tempfile, subprocess, sys
with tempfile.TemporaryDirectory(prefix="yam project's ") as temp:
    root = Path(temp)
    def git(*args):
        subprocess.run(["git", "-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                        "-c", "commit.gpgsign=false", "-c", "core.hooksPath=/dev/null", *args],
                       cwd=root, check=True, stdout=subprocess.DEVNULL)
    git("init", "-q")
    git("config", "core.autocrlf", "false")
    file = root / "main.rs"
    file.write_bytes(b"initial\r\n")
    file.chmod(0o755)
    whitespace = root / "indent"
    whitespace.write_text("one two\n")
    (root / "original").write_text("preserve unchanged text")
    git("add", ".")
    git("commit", "-qm", "Initial")
    git("mv", "original", "new name")
    file.write_bytes(b"staged\r\n")
    git("add", "main.rs")
    file.write_bytes(b"unstaged\r\n")
    whitespace.write_text("one    two\n")
    (root / "src").mkdir()
    (root / "src" / "a' $[1].rs").write_text("fn preview() {}")
    (root / "binary").write_bytes(b"\0abc")
    (root / "jump").symlink_to("/etc")
    print(root.resolve(), flush=True)
    if sys.stdin.readline():
        assert file.read_bytes() == b"saved\r\n" and file.stat().st_mode & 0o111
"""

def test(host, cwd):
    def send(op, **args):
        process.stdin.write(json.dumps(dict(op=op, **args)) + "\n")
        process.stdin.flush()
        return json.loads(process.stdout.readline())

    with server():
        pane = cli("tab", "editor", *(["--ssh", host] if host else []))
        cli("--from", pane, "cwd", cwd)
        alias = host or "local"
        cli("--from", pane, "space-cwd", "/tmp")
        result = subprocess.run([executable, "project", pane, "/tmp", alias],
                                input='{"op":"root"}\n', capture_output=True, text=True, check=True)
        outside = json.loads(result.stdout)
        assert outside["outsideRepository"] and "fatal" not in outside["error"]
        cli("--from", pane, "space-cwd")
        assert subprocess.run([executable, "project", pane, cwd + "/other", alias],
                              capture_output=True).returncode != 0
        with subprocess.Popen([executable, "project", pane, cwd, alias], text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
            try:
                assert {"src", "main.rs"} <= {i["path"] for i in send("files")["items"]}
                media = send("media", path="binary")
                assert media["size"] == 4 and media["mediaPath"].endswith("/binary")
                chunk = send("media", path="binary", offset="1", revision=media["revision"])
                assert base64.b64decode(chunk["chunk"]) == b"abc"
                assert "error" in send("media", path="binary", offset="0", revision="stale")
                for offset in ("-1", "4", "err"):
                    assert "error" in send("media", path="binary", offset=offset, revision=media["revision"])
                for path in ("jump/hosts", "../main.rs", ".git/config", "/etc/hosts", "src"):
                    assert "error" in send("media", path=path)
                assert "error" in send("read", path="jump/hosts")
                assert "error" in send("read", path="../main.rs")
                assert "error" in send("read", path="binary")
                assert send("search", query="main")["items"][0]["path"] == "main.rs"
                new = "src/a' $[1].rs"
                assert send("find", query="preview")["items"][0]["path"] == new
                status = send("changes")["items"]
                assert send("root") == {"repo": cwd}
                assert len(status) == 7, status
                args = dict(path="indent", layer="Unstaged")
                full = send("patch", **args)
                hidden = send("patch", **args, whitespace="hide")
                assert hidden["text"] == "" and "+one    two" in full["text"]
                assert full["hash"] == hidden["hash"] == send("patch", **args, digest="only")["hash"]
                assert send("patch", layer="New", path="jump")["text"].endswith("\n/etc")
                assert next(i for i in status if i["code"] == "R")["old"] == "original"
                patch = send("patch", layer="New", path=new)["text"]
                assert "+fn preview() {}" in patch and "No newline" in patch, patch
                assert "Binary files" in send("patch", layer="New", path="binary")["text"]
                assert "rename from original" in send("patch", layer="Staged", path="new name")["text"]
                assert "+staged\r\n" in send("patch", layer="Staged", path="main.rs")["text"]
                before = send("patch", layer="Unstaged", path="main.rs")
                assert "-staged\r\n+unstaged\r\n" in before["text"]
                file = send("read", path="main.rs")
                assert file["text"] == "unstaged\r\n"
                check = dict(path="main.rs", revision=file["revision"])
                assert "text" not in send("read", **check)
                folders = json.dumps({"": send("files")["revision"], "src": ""})
                assert list(send("folders", revisions=folders)["folders"]) == ["src"]
                saved = send("save", path="main.rs", text="saved\r\n", hash=file["hash"])
                assert "hash" in saved, saved
                assert send("patch", layer="Unstaged", path="main.rs")["hash"] != before["hash"]
                assert "changed" in send("save", path="main.rs", text="bad", hash=file["hash"])["error"]
                assert send("read", **check)["text"] == "saved\r\n"
                assert "" in send("folders", revisions=folders)["folders"]
            finally:
                process.stdin.close()
        cli("close", pane)
    print("Project, patch, search, conflict protection and save passed on", alias)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    host = parser.parse_args().ssh
    args = ["python3", "-c", fixture]
    if host:
        args = ["ssh", "-oBatchMode=yes", "--", host, shlex.join(args)]
    with tempfile.TemporaryDirectory() as home:
        os.environ.update(YAM_HOME=home, YAM_CWD="~")
        os.environ.pop("YAM_PANE", None)
        with subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as setup:
            try:
                project = setup.stdout.readline().rstrip("\n")
                assert project
                test(host, project)
                setup.stdin.write("check\n")
            finally:
                setup.stdin.close()
            assert setup.wait(timeout=10) == 0
