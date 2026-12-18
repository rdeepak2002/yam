"""Protocol and argument boundaries. The real process path is exercised in sessions.py."""
from contextlib import ExitStack
import fcntl
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import uuid

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "runtime"))
import workspace_tools as mcp
from controls import Controls


class ControlReplies(unittest.TestCase):
    def test_fragmented_utf8_and_batched_replies_skip_abandoned_caller(self):
        with tempfile.TemporaryDirectory() as directory, ExitStack() as stack:
            root = Path(directory)
            controls = Controls(root)
            first, stale, last = (str(uuid.uuid4()) for _ in range(3))
            paths = [root / ("reply-" + token) for token in (first, stale, last)]
            for path in (paths[0], paths[2]):
                stream = stack.enter_context(path.open("x+b"))
                fcntl.flock(stream, fcntl.LOCK_EX)
            paths[1].touch()  # Process exited before collecting its reply.
            records = [(first, {"title": "音楽"}), (stale, {}), (last, {"pane": "third"})]
            wire = b"".join(json.dumps(record, ensure_ascii=False).encode() + b"\n"
                            for record in records)
            split = wire.index("音".encode()) + 1
            controls._receive(wire[:split])
            self.assertEqual(paths[0].read_bytes(), b"")
            controls._receive(wire[split:])
            self.assertEqual(json.loads(paths[0].read_bytes()), records[0][1])
            self.assertFalse(paths[1].exists())
            self.assertEqual(json.loads(paths[2].read_bytes()), records[2][1])


class Tools(unittest.TestCase):
    def test_server(self):
        messages = [
            {"id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"method": "notifications/initialized"},
            {"id": 2, "method": "tools/list"},
            {"id": 3, "method": "tools/call", "params": {"name": "inspect"}},
        ]
        output = io.StringIO()
        with patch("sys.stdin", io.StringIO("\n".join(map(json.dumps, messages)))), \
                patch("sys.stdout", output), patch.object(mcp, "invoke", return_value="this space"):
            mcp.serve("yam", True)
        init, tools, inspect = map(json.loads, output.getvalue().splitlines())
        self.assertEqual(init["result"]["protocolVersion"], "2025-06-18")
        self.assertEqual({item["name"] for item in tools["result"]["tools"]}, set(mcp.tools))
        self.assertEqual(inspect["result"]["content"][0]["text"], "this space")

    def test_panel(self):
        self.assertEqual(mcp.panel({"kind": "editor", "file": "src/hello world.rs"}),
                         ["split", "editor", "--value=src/hello world.rs"])
        self.assertEqual(mcp.panel({"kind": "review", "placement": "down"}), ["split", "review", "--down"])
        for kind in mcp.KINDS:
            for where in ("tab", "space"):
                self.assertEqual(mcp.panel({"kind": kind, "placement": where}), [where, kind])

    def test_double_click(self):
        pane = str(uuid.uuid4())
        schema = mcp.describe("control", *mcp.tools["control"])["inputSchema"]
        self.assertIn("double_click", schema["properties"]["action"]["enum"])
        args = dict(pane=pane, action="double_click", x=237, y=347)
        self.assertEqual(mcp.visual_command("control", args), ["control", pane, "double_click", "237", "347"])
        for invalid in [dict(x=-1), dict(y=True), dict(x=0.2), dict(text="unexpected"), dict(y=4097)]:
            with self.assertRaises(ValueError):
                mcp.visual_command("control", {**args, **invalid})

    def test_only_scoped_requests(self):
        pane = str(uuid.uuid4())
        for name, args in [
            ("screenshot", {"pane": pane, "from": "another"}),
            ("screenshot", {"pane": "../../other"}),
            ("control", {"pane": pane, "action": "eval", "text": "1+1"}),
            ("control", {"pane": pane, "action": "key", "key": "Command-Q"}),
            ("control", {"pane": pane, "action": "click", "x": -1, "y": 2}),
            ("control", {"pane": pane, "action": "click", "x": True, "y": 2}),
            ("control", {"pane": pane, "action": "type", "text": "x" * 4097}),
        ]:
            with self.assertRaises(ValueError):
                mcp.visual_command(name, args)
        cases = [("inspect", {"from": "another"}), ("send", {}), ("app", {"name": "--from"}),
                 ("open", {"pane": pane, "file": "../other"}), ("open", {"pane": pane, "file": "/tmp/other"}),
                 ("open", {"pane": "not-a-pane", "file": "a.pdf"}),
                 ("open", {"pane": pane, "file": "a.pdf", "from": pane}),
                 ("preview", {"url": "file:///etc/hosts"}), ("preview", {"url": "https://example.org/"}),
                 ("preview", {"url": "http://secret@localhost/"}), ("cwd", {"path": "."}),
                 ("panel", {"kind": "command"}), ("panel", {"kind": "shell", "file": "x"}),
                 ("panel", {"kind": "editor", "file": "../other"}), ("panel", {"kind": "editor", "from": "x"}),
                 ("panel", {"kind": "editor", "placement": "--local"})]
        with patch.object(mcp.subprocess, "run") as run:
            for name, args in cases:
                with self.assertRaises(ValueError):
                    mcp.invoke("yam", False, name, args)
            run.assert_not_called()


if __name__ == "__main__":
    unittest.main()
