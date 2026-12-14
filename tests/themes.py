"""Drive the real Python theme process, including pinned user scripts."""
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import os
import sys
import tempfile

host = [sys.executable, "-I", "-B", "-u", "runtime/theme_host.py"]


def render(process, **event):
    process.stdin.write(json.dumps({"space": "example", "tab": "home", "dark": True, "agents": [], **event}) + "\n")
    process.stdin.flush()
    return json.loads(process.stdout.readline())


package = Path(os.environ.get("YAM_TEST_THEME", ".build/whisker-quest.yam"))
with tempfile.TemporaryDirectory() as temp:
    validator = Path(temp) / "verify"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "mac/ThemeCatalog.swift",
                    "tests/ThemeValidation.swift", "-o", validator], check=True)
    subprocess.run([validator, package, *sys.argv[1:]], check=True)
    bundle = Path(temp) / "theme.yam"
    bundle.write_bytes(base64.b64decode(json.loads(package.read_bytes())["payload"]))
    digest = hashlib.sha256(bundle.read_bytes()).hexdigest()
    with subprocess.Popen([*host, bundle, digest], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
        before = render(process)
        after = render(process, action="travel", dark=False)
        assert before["label"] != after["label"] and before["colors"] != after["colors"]
        active = [dict(id=str(i), attention=False) for i in range(5)]
        working = render(process, agents=active)
        assert working["label"] == after["label"] and len(working["layers"][-1]["frames"]) == 12
        active[0]["attention"] = True
        waiting = render(process, agents=active)
        assert len(waiting["layers"][2]["frames"]) == 2
        assert render(process, action="camp")["buttons"][0]["title"] == "Explore"
        for layer in working["layers"]:
            for frame in layer["frames"]:
                assert len(base64.b64decode(frame)) == layer["width"] * layer["height"] * 4
        process.stdin.close()
    assert process.returncode == 0

    file = Path(temp) / "my theme.py"
    file.write_text("""from yam_theme import scene
def render(state):
    return scene(height=0, colors={"blue":"#123abc"}, label=state["space"])
""")
    digest = hashlib.sha256(file.read_bytes()).hexdigest()
    command = [*host, file, digest]
    payload = '{"space":"one"}\n'
    result = json.loads(subprocess.check_output(command, text=True, input=payload))
    assert result["colors"]["blue"] == 0x123ABC and result["label"] == "one"
    file.write_text('raise RuntimeError("must never execute")')
    changed = subprocess.run(command, text=True, capture_output=True, input=payload)
    assert changed.returncode == 1 and "changed" in json.loads(changed.stdout)["error"]
    for expr in ["open('/etc/hosts')", "__import__('socket')", "state.__class__", "eval('1')",
                 "range(999999)", "2 ** 999999999", "'x' * 999999999", "Sprite(2049, 10)"]:
        file.write_text(f"def render(state):\n    {expr}\n    return scene(height=0)")
        blocked = subprocess.run([*host, file, hashlib.sha256(file.read_bytes()).hexdigest()],
                                 text=True, input=payload, capture_output=True, timeout=5)
        assert blocked.returncode == 1 and "error" in json.loads(blocked.stdout), expr

# Test the process policy directly, independently of the language evaluator.
probe = """
import socket, sys
sys.path.insert(0, 'runtime')
from theme_host import isolate
isolate()
for operation in [lambda: open('/etc/hosts'), lambda: socket.socket().connect(('127.0.0.1', 9))]:
    try:
        operation()
    except PermissionError:
        continue
    raise AssertionError('Sandbox failed')
"""
subprocess.run([sys.executable, "-IB", "-c", probe], check=True, timeout=5)
print("Theme actions, animation frames, signature checks, local pins and process isolation passed")
