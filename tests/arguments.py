"""Launch the actual driver with isolated harness stand-ins, including on SSH."""
import argparse
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import time


def check_claude_settings(root, args):
    root = root.resolve()
    path = Path(args[args.index("--settings") + 1])
    assert path.parent == root / "claude-settings" and path.is_file()
    assert path.stat().st_mode & 0o077 == path.parent.stat().st_mode & 0o077 == 0
    settings = json.loads(path.read_text())
    assert set(settings) == {"hooks"}, "YAM must leave the user's model and permission settings alone"
    hooks = settings["hooks"]
    for event, activity in (("UserPromptSubmit", "started"), ("Stop", "claude-finished"),
                            ("Notification", "claude-input")):
        assert shlex.split(hooks[event][0]["hooks"][0]["command"]) == [
            str(root / "bin/yam"), "_activity", activity]


def terminal_agents(root, shell):
    """Drive the real shell startup files and simulate host loss in a private tmux."""
    home = root.parent
    folder = home / "project with spaces"
    folder.mkdir(exist_ok=True)
    tools = root / "bin"
    driver = tools / "yam"
    driver.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} -EsB "$YAM_DIR/bin/driver.py" yam "$@"\n')
    driver.chmod(0o700)
    for name in ("codex", "claude", "pi"):
        fake = tools / name
        fake.write_text(f"#!{sys.executable}\n" + """
import json, os, subprocess, sys
from pathlib import Path
args = sys.argv[1:]
root = Path(os.environ["YAM_DIR"])
if "-c" in args:
    hook = next(a for a in args if a.startswith("notify="))
    data = {"type": "agent-turn-complete", "thread-id": root.name[-36:]}
    subprocess.run([*json.loads(hook[7:]), json.dumps(data)], check=True)
if args == ["--version"] or not sys.stdout.isatty():
    print("direct", *args)
    sys.exit()
pending = root / "seen.tmp"
pending.write_text(json.dumps([os.getcwd(), args]))
pending.replace(root / "seen")
input()
""")
        fake.chmod(0o700)

    seen = root / "seen"
    checkpoint = root / "interactive.json"
    socket = home / "test.sock"

    def tmux(*args, check=True):
        result = subprocess.run(["tmux", "-S", str(socket), "-f", "/dev/null", *args],
                                text=True, capture_output=True, check=check, timeout=5)
        return result.stdout

    def start(enabled=True):
        (root / "preset.json").write_text(json.dumps({
            "kind": "shell", "instructions": "fixture", "resume_terminal_agents": enabled,
            "agent_arguments": "--preset-only",
        }))
        tmux("new-session", "-d", "-c", str(home), "env", "HOME=" + str(home),
             "SHELL=" + shell, "YAM_DIR=" + str(root), "ZDOTDIR=" + str(home),
             "PATH=" + str(tools) + os.pathsep + os.environ["PATH"], str(driver), "_launch")

    def stop():
        pid = tmux("display-message", "-p", "#{pane_pid}", check=False).strip()
        if pid:
            tmux("kill-server")
            # The shell can still be writing history when tmux returns.
            wait(lambda: subprocess.run(["ps", "-p", pid, "-o", "stat="], text=True,
                                        capture_output=True).stdout.strip()[:1] in ("", "Z"))

    def send(command):
        tmux("send-keys", "-l", command)
        tmux("send-keys", "Enter")

    def wait(predicate):
        deadline = time.monotonic() + 7
        while not predicate():
            if time.monotonic() > deadline:
                raise AssertionError(tmux("capture-pane", "-p", check=False)[-600:])
            time.sleep(0.05)

    # Distinct server sockets avoid reattaching to an exiting process.
    startup = home / (".zlogin" if shell.endswith("zsh") else ".bash_profile")
    try:
        for name, flag in (("codex", "resume"), ("claude", "--resume"), ("pi", "--session-id")):
            start()
            send("cd 'project with spaces' && " + name)
            wait(seen.exists)
            cwd, args = json.loads(seen.read_text())
            if name == "claude":
                check_claude_settings(root, args)
            assert Path(cwd).samefile(folder) and "--preset-only" not in args
            session = root.name[-36:] if name == "codex" else args[args.index("--session-id") + 1]
            assert checkpoint.is_file() and session
            stop()
            seen.unlink()
            socket = home / (name + ".sock")
            start()
            wait(seen.exists)
            cwd, args = json.loads(seen.read_text())
            if name == "claude":
                check_claude_settings(root, args)
            assert Path(cwd).samefile(folder) and args[args.index(flag) + 1] == session
            assert "--preset-only" not in args
            send("")
            wait(lambda: not checkpoint.exists())
            (home / "redirected").unlink(missing_ok=True)
            send("codex --version > version; pi > redirected")
            wait(lambda: (home / "redirected").exists() and (home / "redirected").stat().st_size)
            version = (home / "version").read_text().strip()
            assert version == "direct --version", version[:80]
            assert (home / "redirected").read_text().strip() == "direct"
            assert not checkpoint.exists()
            seen.unlink()
            stop()
            socket = home / (name + "-next.sock")
        startup.write_text("alias codex='echo my-alias'\nfunction claude { echo my-function; }\n")
        start()
        send("codex > a; claude > b")
        wait(lambda: (home / "b").exists())
        assert (home / "a").read_text().strip() == "my-alias"
        assert (home / "b").read_text().strip() == "my-function"
        stop()
        startup.unlink()
        socket = home / "disabled.sock"
        start(enabled=False)
        send("pi")
        wait(seen.exists)
        assert not checkpoint.exists() and json.loads(seen.read_text())[1] == []
        seen.unlink()
        print(f"{shell}: three interactive restores, clean exits, flags, redirects, aliases and opt-out passed")
    finally:
        stop()
        startup.unlink(missing_ok=True)


def exercise(driver, recovery, controls, harness):
    import tempfile
    import uuid

    with tempfile.TemporaryDirectory(prefix="yam-args-", dir="/tmp") as temp:
        pane = str(uuid.uuid4())
        root = Path(temp) / (".yam-session-" + pane)
        tools = root / "bin"
        tools.mkdir(parents=True)
        entry = tools / "driver.py"
        entry.write_text(driver)
        (tools / "recovery.py").write_text(recovery)
        (tools / "controls.py").write_text(controls)
        (tools / "harness.py").write_text(harness)
        record = root / "conversation"
        probe = root / "argv"
        # The stand-ins record argv without running a real agent or changing approval settings.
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
            launch(kind, "")
            defaults = json.loads(probe.read_text())
            assert not {"--model", "--permission-mode", "--dangerously-skip-permissions",
                        "--yolo", "--dangerously-bypass-approvals-and-sandbox"}.intersection(defaults)
            if kind == "codex":
                launch(kind, "--yolo")
                opted_in = json.loads(probe.read_text())
                assert opted_in[0] == "--yolo" and opted_in.count("--yolo") == 1
            record.unlink(missing_ok=True)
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
            if kind == "claude":
                check_claude_settings(root, argv)
                check_claude_settings(root, resumed)
            if kind == "codex":
                launch(kind, "--yolo")
                opted_in = json.loads(probe.read_text())
                assert opted_in[0] == "--yolo" and opted_in[-2:] == ["resume", previous]
            fake.unlink()
            record.unlink()
            assert "Unable to launch" in launch(kind, "")
            assert not record.exists()
        # Exercise both tmux's direct name and an interpreter's foreground tty.
        subprocess.run([sys.executable, "-EsB", "-c", r"""
from unittest.mock import patch
from driver import foreground_agent
for name in ("claude", "claude.exe", "/path with spaces/bin/claude.exe"):
    assert foreground_agent(name, "/dev/ttys001") == ("Claude Code", None)
assert foreground_agent("claude-helper", "/dev/ttys001") == ("", None)
with patch("driver.subprocess.run") as ps:
    ps.return_value.stdout = " 1 2 1 claude.exe\n 2 2 3 /usr/bin/claude.exe\n"
    assert foreground_agent("python3", "/dev/ttys001") == ("Claude Code", 3)
"""], cwd=tools, env=env, check=True)
        print("Launch options, resume IDs, malformed quoting, foreground agent names and missing harnesses passed")
        for shell in ("bash", "zsh"):
            if path := shutil.which(shell):
                terminal_agents(root, path)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--ssh")
    host = parser.parse_args().ssh
    runtime = Path(__file__).resolve().parents[1] / "runtime"
    files = [(runtime / name).read_text() for name in ("driver.py", "recovery.py", "controls.py", "harness.py")]
    if host:
        source = Path(__file__).read_text().split('if __name__ ==', 1)[0]
        subprocess.run(["ssh", "-oBatchMode=yes", "--", host, "python3 -"],
                       text=True, input=source + "\nexercise(*" + repr(files) + ")\n", check=True)
    else:
        exercise(*files)
