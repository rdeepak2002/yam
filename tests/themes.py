"""Drive the real Python theme process, including pinned user scripts."""
import base64
import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile

host = [sys.executable, "-I", "-B", "-u", "runtime/theme_host.py"]


def render(process, **event):
    process.stdin.write(json.dumps(dict(space="example", dark=True, agents=[], **event)) + "\n")
    process.stdin.flush()
    return json.loads(process.stdout.readline())


with subprocess.Popen([*host, "themes/skyport.py", ""], text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as process:
    before = render(process)
    after = render(process, action=before["buttons"][0]["id"])
    assert before["layers"][-2]["speed"] < after["layers"][-2]["speed"]
    assert before["layers"][-1]["bob"] > 0
    for layer in before["layers"]:
        for frame in layer["frames"]:
            assert len(base64.b64decode(frame)) == layer["width"] * layer["height"] * 4
    process.stdin.close()
assert process.returncode == 0

with tempfile.TemporaryDirectory() as temp:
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
print("Animation buffers, action state, custom palette and script change detection passed")
