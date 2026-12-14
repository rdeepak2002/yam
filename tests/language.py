"""Exercise the installed rust-analyzer via the same project bridge as AppKit."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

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
        def request(op, text=original, line=1, column=start + 2, **extra):
            payload = dict(op=op, path="src/lib.rs", line=str(line), column=str(column), **extra)
            if "revision" not in extra:
                payload["text"] = text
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
            edited = original + ("pub trait Effect { fn apply(&self); }\n"
                                 "pub struct Echo;\n"
                                 "impl Effect for Echo { fn apply(&self) {} }\n"
                                 "pub fn blend(dry: f32, wet: f32) -> f32 { dry + wet }\n"
                                 "fn mix() { let sink = Echo; sink.apply(); blend(0.2, 0.8); }\n")
            implementations = request("implementation", edited, 2, 12)["items"]
            assert any(row["line"] == 5 and row["path"] == "src/lib.rs"
                       for row in implementations), implementations
            call = edited.splitlines()[6]
            locations = request("typeDefinition", edited, 6, call.index("sink.apply") + 1)["items"]
            assert any(row["line"] == 4 for row in locations), locations
            hint = request("signatureHelp", edited, 6, call.index("0.8"))["text"]
            assert "Argument 2 of 2" in hint and "wet: f32" in hint, hint
            # The automatic check releases the worker for interactive lookups.
            # Polls for its old version must never overwrite the new buffer.
            clean = request("diagnostics", original, background="1")
            assert clean.get("partial"), clean
            broken = original + "fn broken(\n"
            pending = request("diagnostics", broken, background="1")
            assert request("definition", broken)["items"] == declaration
            assert request("diagnostics", revision=clean["revision"], background="1") == {}
            for poll in range(24):
                if not pending.get("partial"):
                    break
                time.sleep(0.12)
                pending = request("diagnostics", revision=pending["revision"], background="1",
                                  recheck="1" if poll == 13 else "0")
            assert any(row["severity"] == 1 for row in pending.get("items", [])), pending
            issues = request("diagnostics", original + "fn incomplete(\n")["items"]
            assert any(row["severity"] == 1 and row["line"] >= 3 for row in issues), issues
            assert not request("diagnostics")["items"]
            assert (root / "src/lib.rs").read_text() == original
            request("close")
        finally:
            process.stdin.close()
        assert process.wait(timeout=8) == 0
    cli("close", pane)


def exercise_cpp(root):
    source = ("struct Effect { virtual void apply() = 0; };\n"
              "struct Echo: Effect { void apply() override {} };\n"
              "float blend(float dry, float wet) { return dry + wet; }\n"
              "void mix() { Echo track; track.apply(); blend(0.2, 0.8); }\n")
    path = "audio.cpp"
    (root / path).write_text(source)
    pane = cli("tab", "editor", "--cwd", str(root), "--value", path)
    try:
        call = source.splitlines()[3]
        queries = [
            ("implementation", 0, source.index("Effect") + 1),
            ("typeDefinition", 3, call.index("track.apply") + 1),
            ("signatureHelp", 3, call.index("0.8")),
        ]
        payload = "".join(json.dumps(dict(op=op, path=path, text=source, line=str(line), column=str(col))) + "\n"
                          for op, line, col in queries)
        result = subprocess.run([executable, "language", pane, root, "local"], text=True, input=payload,
                                stdout=subprocess.PIPE, check=True, timeout=50)
        impl, type_info, hint = map(json.loads, result.stdout.splitlines())
        for reply in (impl, type_info):
            assert any(row["path"] == path and row["line"] == 2 for row in reply["items"]), reply
        assert "Argument 2 of 2" in hint["text"] and "float wet" in hint["text"], hint
    finally:
        cli("close", pane)
    print("C++ implementation, type declaration and active parameter passed")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as home, tempfile.TemporaryDirectory(prefix="yam language ") as folder:
        os.environ.update(YAM_HOME=home, YAM_CWD=folder)
        os.environ.pop("YAM_PANE", None)
        with server():
            exercise(Path(folder))
            if shutil.which("clangd"):
                exercise_cpp(Path(folder))
    print("Declarations, implementations, types, parameter hints, docs, references, UTF-16 edits and diagnostics passed")
