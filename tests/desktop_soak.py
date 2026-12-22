"""Exercise split and tab lifetimes in a private Mac workspace with sharing disabled."""
import argparse
from contextlib import ExitStack
import json
import math
from pathlib import Path
import statistics
import subprocess
import tempfile
import time

from terminal_focus import READY_COMMAND, desktop, wait_for, wait_for_terminal


def run(yam, root, rounds, interval):
    durations = []

    def call(*args):
        start = time.monotonic()
        result = yam(*args, timeout=10)
        durations.append((time.monotonic() - start) * 1000)
        return result

    def expect(panel, message):
        def read():
            try:
                return message in call("capture", panel)
            except subprocess.CalledProcessError:
                return False  # A new tmux client can still be attaching.

        wait_for(read, f"terminal echo of {message}", timeout=15)

    base = call("choose", "command", "--local", "--cwd", str(root),
                "--value", READY_COMMAND + r"printf 'ready-base\n'; exec /bin/cat")
    try:
        wait_for_terminal(yam, base)
        expect(base, "ready-base")
        start = time.monotonic()
        for i in range(rounds):
            durations.clear()
            with ExitStack() as panels:
                direction = ["--down"] if i % 2 else []
                selector = call("--from", base, "split", "selector", *direction)
                call("--from", selector, "target", "local", "--cwd", str(root))
                child = call("--from", selector, "choose", "command", "--value",
                             rf"printf 'ready-{i}\n'; exec /bin/cat")
                panels.callback(call, "close", child)
                expect(child, f"ready-{i}")
                for panel, label in ((base, "base"), (child, "child")):
                    message = f"probe-{label}-{i}"
                    call("send", panel, message, "--enter")
                    expect(panel, message)
                assert f"probe-child-{i}" not in call("capture", base)
                assert f"probe-base-{i}" not in call("capture", child)
                for _ in range(3):
                    call("focus", base)
                    call("focus", child)
            call("focus", base)

            for frequency, kind, value in ((4, "editor", ""), (5, "browser", "about:blank")):
                if i % frequency == 0:
                    tab = call("tab", kind, "--cwd", str(root), "--value", value)
                    try:
                        time.sleep(0.9)
                    finally:
                        call("close", tab)
            tab, = json.loads(call("inspect"))["tabs"]
            assert [panel["id"] for panel in tab["panes"]] == [base]
            rss = int(subprocess.check_output(["ps", "-p", str(yam.pid), "-o", "rss="], timeout=5))
            print(f"round={i+1} calls={len(durations)} median_ms={statistics.median(durations):.2f} "
                  f"max_ms={max(durations):.2f} rss_kib={rss}", flush=True)
            time.sleep(max(0, start + (i + 1) * interval - time.monotonic()))
        expect(base, f"probe-base-{rounds-1}")
    finally:
        call("close", base)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("--rounds", type=int, default=6)
    parser.add_argument("--interval", type=float, default=0, help="Minimum seconds per round on average")
    args = parser.parse_args()
    if args.rounds < 1 or not math.isfinite(args.interval) or args.interval < 0:
        parser.error("Use at least one round and a finite nonnegative interval.")
    with tempfile.TemporaryDirectory(prefix="yam-soak-") as folder:
        home = Path(folder).resolve() / "isolated"
        with desktop(args.app.resolve(), home) as yam:
            run(yam, home, args.rounds, args.interval)
    print("Desktop soak passed")
