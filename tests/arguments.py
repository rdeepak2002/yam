"""Launch the actual driver with isolated harness stand-ins, including on SSH."""
import argparse
import json
from pathlib import Path
import subprocess
import sys


def exercise(driver, recovery, controls):
    import os
    import tempfile
    import uuid

    with tempfile.TemporaryDirectory() as temp:
        pane = str(uuid.uuid4())
        root = Path(temp) / (".yam-session-" + pane)
        tools = root / "bin"
        tools.mkdir(parents=True)
        entry = tools / "driver.py"
        entry.write_text(driver)
        (tools / "recovery.py").write_text(recovery)
        (tools / "controls.py").write_text(controls)
        record = root / "conversation"
        probe = root / "argv"
        # No login profile, real agent, approval changes or shell expansion.
        env = dict(os.environ, SHELL="/usr/bin/true", HOME=temp, PATH=str(tools))
        if not Path(env["SHELL"]).exists():
            env["SHELL"] = "/bin/true"

        def launch(kind, flags):
            probe.unlink(missing_ok=True)
            (root / "preset.json").write_text(json.dumps({
                "kind": kind, "instructions": "fixture", "agent_arguments": flags,
            }))
            return subprocess.run([sys.executable, "-EsB", entry, "yam", "_launch"], cwd=root, env=env,
                                  check=True, capture_output=True, text=True).stdout

        for kind in ("codex", "claude", "pi"):
            record.unlink(missing_ok=True)
            fake = tools / kind
            fake.write_text(f"#!{sys.executable}\nimport json,sys\n"
                            "with open('argv', 'w') as f: json.dump(sys.argv[1:], f)\n")
            fake.chmod(0o700)
            assert "Check " + kind in launch(kind, "--model 'incomplete")
            assert not record.exists() and not probe.exists()
            flags = "--profile 'with spaces' '$HOME' '$(echo test)'"
            launch(kind, flags)
            argv = json.loads(probe.read_text())
            assert argv[:4] == ["--profile", "with spaces", "$HOME", "$(echo test)"]
            if kind != "codex":
                assert record.read_text().strip() == pane
            previous = str(uuid.uuid4())
            record.write_text(previous)
            launch(kind, flags)
            resumed = json.loads(probe.read_text())
            flag = {"claude": "--resume", "codex": "resume", "pi": "--session-id"}[kind]
            assert resumed[:4] == argv[:4] and resumed[resumed.index(flag) + 1] == previous
            fake.unlink()
            record.unlink()
            assert "Unable to launch" in launch(kind, "")
            assert not record.exists()
        print("Launch options, resume IDs, malformed quoting and missing harnesses passed")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    host = parser.parse_args().ssh
    runtime = Path(__file__).resolve().parents[1] / "runtime"
    files = [(runtime / name).read_text() for name in ("driver.py", "recovery.py", "controls.py")]
    if host:
        source = Path(__file__).read_text().split('if __name__ ==', 1)[0]
        subprocess.run(["ssh", "-oBatchMode=yes", "--", host, "python3 -"],
                       text=True, input=source + "\nexercise(*" + repr(files) + ")\n", check=True)
    else:
        exercise(*files)
