"""Protocol and argument boundaries. The real process path is exercised in sessions.py."""
import io
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "runtime"))
import workspace_tools as mcp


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

    def test_only_scoped_requests(self):
        cases = [("inspect", {"from": "another"}), ("send", {}), ("app", {"name": "--from"}),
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
