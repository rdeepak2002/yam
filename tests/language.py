"""Exercise the installed rust-analyzer via the same project bridge as AppKit."""
import json
import os
from pathlib import Path
import subprocess
import tempfile

from sessions import cli, executable, server


def exercise(root):
    (root / "src").mkdir()
    (root / "Cargo.toml").write_text('[package]\nname = "yam_example"\nversion = "0.1.0"\nedition = "2021"\n')
    (root / "src/mixer.rs").write_text("/// Scale a sample.\npub fn gain(x: f32) -> f32 { x }\n")
    prefix = 'pub fn play() -> f32 { /* 🎧 */ mixer::'
    original = "mod mixer;\n" + prefix + "gain(0.5) }\n"
    (root / "src/lib.rs").write_text(original)
    start = len(prefix.encode("utf-16-le")) // 2
    pane = cli("tab", "editor", "--cwd", str(root), "--value", "src/lib.rs")
    with subprocess.Popen([executable, "language", pane, root, "local"], text=True,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        def request(op, text=original):
            payload = dict(op=op, text=text, path="src/lib.rs", line="1", column=str(start + 2))
            process.stdin.write(json.dumps(payload) + "\n")
            process.stdin.flush()
            result = json.loads(process.stdout.readline())
            assert "error" not in result, (op, result)
            return result

        try:
            declaration = request("definition")["items"]
            assert declaration == [dict(path="src/mixer.rs", line=2, column=7)], declaration
            assert "Scale a sample" in request("hover")["text"]
            assert {row["path"] for row in request("references")["items"]} == {"src/lib.rs", "src/mixer.rs"}
            completion = request("completion", original.replace("gain", "ga"))["items"]
            assert any(row["insert"] == "gain" and (row["column"], row["end"]) == (start, start + 2)
                       for row in completion), completion
            issues = request("diagnostics", original + "fn incomplete(\n")["items"]
            assert any(row["severity"] == 1 and row["line"] >= 3 for row in issues), issues
            assert not request("diagnostics")["items"]
            assert (root / "src/lib.rs").read_text() == original
            request("close")
        finally:
            process.stdin.close()
        assert process.wait(timeout=8) == 0
    cli("close", pane)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory(prefix="yam language ") as folder:
        os.environ.update(YAM_HOME=home, YAM_CWD=folder)
        os.environ.pop("YAM_PANE", None)
        with server():
            exercise(Path(folder))
    print("Language navigation, docs, references, UTF-16 edits, unsaved diagnostics and cleanup passed")
