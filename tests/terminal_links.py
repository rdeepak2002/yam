"""Exercise the Mac terminal without taking desktop focus or opening a browser."""
import os
from pathlib import Path
import shlex
import subprocess
import sys
import tempfile


def check(app):
    contents = app.resolve() / "Contents"
    os.environ["YAM_TEST_EXECUTABLE"] = str(contents / "Helpers/yam")
    from sessions import cli, server

    with tempfile.TemporaryDirectory(prefix="yam-links-", dir="/tmp") as temp:
        root = Path(temp)
        os.environ.update(YAM_HOME=temp, YAM_CWD=temp, TERM="xterm-256color")
        os.environ.pop("YAM_PANE", None)
        # Use the app's actual CLI, tmux and configuration with an offscreen
        # AppKit entry point. Events go directly to this test's TerminalView.
        probe = root / "Probe.app/Contents"
        (probe / "MacOS").mkdir(parents=True)
        for entry in ("Helpers", "Resources"):
            (probe / entry).symlink_to(contents / entry)
        kit = Path(".build/ghostty-1.4.0/macos/GhosttyKit.xcframework/macos-arm64")
        binary = probe / "MacOS/YAM"
        subprocess.run([
            "xcrun", "swiftc", "-swift-version", "6", "-target", "arm64-apple-macos15.0",
            "-j", "4", "-I", kit / "Headers", *Path("shared").glob("*.swift"),
            *(p for p in Path("mac").glob("*.swift") if p.name != "main.swift"),
            "tests/TerminalLinkIntegration.swift", kit / "libghostty-internal.a",
            "-framework", "Carbon", "-framework", "AppKit", "-framework", "Metal",
            "-framework", "CoreText", "-framework", "IOSurface", "-framework", "QuartzCore",
            "-lc++", "-o", binary,
        ], check=True)
        plain = "https://example.test/page?a=one&b=two#here"
        labeled = "https://example.test/hidden?value=a%20b"
        wrapped = "http://localhost:4321/" + "abcd" * 40 + "?end=here"
        output = (f"\033[2J\033[H{plain}\n\033]8;;{labeled}\007Open docs\033]8;;\007\n"
                  f"\033]8;;javascript:alert(1)\007Unsafe link\033]8;;\007\n{wrapped}\nlinks_ready\n")
        with server():
            pane = cli("tab", "command", "--value", f"printf %s {shlex.quote(output)}; exec sleep 90")
            try:
                for stage in ("initial", "reattached"):
                    subprocess.run([binary, pane, plain, labeled, wrapped], check=True, timeout=30)
                    print(f"Terminal links passed on {stage} connection", flush=True)
            finally:
                cli("close", pane)


if __name__ == "__main__":
    check(Path(sys.argv[1]))
