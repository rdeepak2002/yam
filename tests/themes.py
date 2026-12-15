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
    process.stdin.write(json.dumps({"space": "example", "tab": "home", "spaceIndex": 0, "dark": True, "agents": [], **event}) + "\n")
    process.stdin.flush()
    reply = json.loads(process.stdout.readline())
    assert "error" not in reply, reply.get("error")
    return reply


package = Path(os.environ.get("YAM_TEST_THEME") or subprocess.check_output(
    ["bash", "scripts/theme.sh"], text=True).strip())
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
        light = render(process, dark=False, turn=50)
        assert light["appearance"] == "light" and light["colors"] != before["colors"]
        assert light["wallpaper"] == before["wallpaper"]
        assert before == render(process, dark=True, turn=50)
        assert not before["label"] and not before["buttons"]
        assert before["appearance"] == "dark"
        scenes = [render(process, space=str(i), spaceSlot=i) for i in range(7)]
        assert len({scene["wallpaper"]["frames"][0] for scene in scenes}) == 7
        assert len({scene["colors"]["chrome"] for scene in scenes}) == 7
        assert render(process, space="1", spaceSlot=1, spaceIndex=6) == scenes[1]
        assert render(process, space="two", spaceIndex=1) == scenes[1]  # older host

        active = [dict(id=str(i), tab="home", attention=False, activity="test") for i in range(12)]
        locations = [dict(id=str(i), slot=i) for i in range(7)]
        art = render(process, spaces=locations, agents=active[:2], sidebarAgents=active, turn=5)
        assert art["placement"] == "panels" and art["font"] == "Galmuri9"
        assert len({item["icon"]["frames"][0] for item in art["spaceBadges"]}) == 7
        assert len(art["badges"]) == 12
        assert len(set(art["badges"][0]["icon"]["frames"])) > 1
        portraits = []
        for task in ("working", "waiting", "done", "idle"):
            agent = dict(active[0], activity=task)
            updated = render(process, spaces=locations, agents=[agent])
            portraits.append(tuple(updated["badges"][0]["icon"]["frames"]))
        assert len(set(portraits)) == 4
        bolt = next(item for item in art["layers"] if item["height"] == 16)
        assert bolt["anchor"] < .2 and bolt["endAnchor"] > .8
        assert bolt["endAnchor"] == art["layers"][1]["anchor"]
        for width in (500, 1500):
            assert width * bolt["anchor"] + bolt["x"] < width * bolt["endAnchor"] + bolt["endX"]
        # Older hosts still receive a static, compatible theme.
        working = render(process, agents=active)
        assert len(working["badges"]) == 12 and working["badges"][0]["title"].endswith("strikes")
        assert sum(len(layer["frames"]) == 12 for layer in working["layers"]) == 1
        # Each wave uses different enemy art while the scenery stays still.
        waves = [working, render(process, agents=active, turn=12), render(process, agents=active, turn=24)]
        assert len({wave["layers"][1]["frames"][0] for wave in waves}) == 3
        for wave in waves:
            backdrop = wave["layers"][0]
            assert backdrop == before["layers"][0] and backdrop["speed"] == backdrop["bob"] == 0
            assert not wave["buttons"] and not wave["label"]
        assert render(process, agents=active, tab="other")["layers"] == before["layers"]
        special = render(process, agents=active, turn=5)
        assert len(special["layers"]) > len(working["layers"])
        # The HP and SP art occupies the first rows of a 64-pixel strip.
        # Test visible alpha, since a negative offset used to clip both bars.
        def visible(item):
            pixels = base64.b64decode(item["frames"][0])
            stride = 4 * item["width"]
            top = max(0, -item["y"])
            bottom = min(item["height"], working["height"] - item["y"])
            return any(pixels[top * stride + 3:bottom * stride:4])

        health = working["layers"][2]
        assert visible(health) and health["frames"] != special["layers"][2]["frames"]
        meters = [item for item in working["layers"] if item["width"] == 194 and item["height"] == 64]
        assert len(meters) == 4 and all(map(visible, meters))
        beam = next(i for i in special["layers"] if i["height"] == 16)
        assert visible(beam) and len(set(beam["frames"])) > 2
        win = render(process, agents=active, turn=36)
        banner, chest = win["layers"][1:3]
        assert visible(banner) and visible(chest)
        assert banner["y"] >= abs(banner["bob"])
        assert banner["y"] + banner["height"] + abs(banner["bob"]) + 2 <= chest["y"]
        assert chest["y"] + chest["height"] <= win["height"]
        assert render(process, agents=active, turn=38) == working
        active[0]["attention"] = True
        waiting = render(process, agents=active[:1])
        assert waiting["badges"][0]["title"].endswith("needs you")
        active[0]["activity"] = "done"
        done = render(process, agents=active[:1])
        assert done["badges"][0]["title"].endswith("found treasure")
        assert done["layers"][1] == win["layers"][1]
        assert done["badges"][0]["icon"] == waiting["badges"][0]["icon"] == working["badges"][0]["icon"]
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
print("Per-space scenery, pane badges, combat, signature checks, local pins and process isolation passed")
