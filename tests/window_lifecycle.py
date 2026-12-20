"""Run against a built Mac app that already has screen and Accessibility access."""
import json
from contextlib import contextmanager
import os
from pathlib import Path
import plistlib
import signal
import subprocess
import sys
import tempfile
import time
import uuid

REGISTER = Path("/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                "LaunchServices.framework/Support/lsregister")


def wait_for(check, description, timeout=6):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if value := check():
            return value
        time.sleep(0.035)
    raise AssertionError(f"Timed out waiting for {description}")


def exercise(app, root, bundle, measure=False, verify_frames=False, targeting=False, capture_quit=False):
    binary = bundle / "Contents/MacOS/InputProbe"
    identifier = "dev.yam.test." + uuid.uuid4().hex
    binary.parent.mkdir(parents=True)
    with (bundle / "Contents/Info.plist").open("wb") as file:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleName="InputProbe", ProbeRoot=str(root),
                           CFBundlePackageType="APPL", CFBundleExecutable=binary.name), file)
    subprocess.run(["xcrun", "swiftc", Path(__file__).with_name("InputProbe.swift"),
                    "-o", binary], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", bundle], check=True)

    settings = root / "settings.json"
    config = dict(onboardingComplete=True, disabledPermissions=["chrome"],
                  defaultPanel="selector", appShortcuts=True, fitApps=True, overrides={})
    if targeting:
        config["agentPanelAccess"] = "view"
    settings.write_text(json.dumps(config))
    env = dict(os.environ, YAM_HOME=str(root), YAM_CWD=str(root), YAM_PRINT_WINDOW="1", YAM_TRACE_CAPTURE="1")
    env.pop("YAM_PANE", None)

    def yam(*args):
        return subprocess.check_output([app / "Contents/Helpers/yam", *args],
                                       text=True, env=env, timeout=10 if "capture" in args else 5).strip()

    def probes():
        processes = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
        return [int(line.split()[0]) for line in processes.splitlines()
                if line.strip() and line.split(None, 1)[-1] == str(binary)]

    def lease(panel):
        return json.loads(settings.read_text()).get("leases", {}).get(panel)

    def owned(panel):
        receipt = wait_for(lambda: lease(panel), "window ownership")
        assert receipt["createdWindow"] and receipt["launchedApp"]
        assert probes() == [receipt["pid"]]
        assert yam("app", identifier) == panel
        return receipt["pid"]

    def start():
        nonlocal host
        with (root / "host.log").open("w") as log:
            host = subprocess.Popen([app / "Contents/MacOS/YAM"], env=env, stdout=log)
        wait_for((root / "yam.sock").exists, "YAM startup with existing permissions", 12)

    def captures():
        result = {}
        for line in (root / "host.log").read_text().splitlines():
            if line.startswith("YAM_CAPTURE "):
                _, token, event = line.split()
                result.setdefault(token, []).append(event)
        return result

    def running_capture():
        # A fitted window can still be waiting for its first frame.
        for events in reversed(captures().values()):
            if events[-1] not in ("stopped", "failed", "stop-error"):
                return "started" in events and ("live" in events or "snapshot" in events)
        return False

    def drained():
        history = captures()
        return history and all(events[-1] == "stopped" for events in history.values())

    def crash(*, inactive=False):
        # These are recovery tests. Killing a host mid-start can strand
        # capture queues in the user's replayd for the rest of the session.
        wait_for(drained if inactive else running_capture, "capture settled before simulated crash")
        host.kill()
        host.wait(timeout=4)
        wait_for(lambda: not (root / "yam.sock").exists(), "workspace service exit")

    @contextmanager
    def independent_window(*options):
        log = root / "geometry.log"

        def frame():
            return next(line.split()[1:] for line in reversed(log.read_text().splitlines())
                        if line.startswith("FRAME "))

        with log.open("w") as output:
            borrowed = subprocess.Popen([binary, *options], stdout=output, env=env)
        try:
            wait_for(lambda: "WINDOW " in log.read_text(), "borrowed window")
            yield borrowed, frame
        finally:
            if borrowed.poll() is None:
                borrowed.terminate()
            borrowed.wait(timeout=4)

    def settled_frame(frame):
        # Allow AppKit's move and resize to finish. Observe two 650 ms
        # monitor ticks without another geometry change to rule out loops.
        log = root / "geometry.log"
        previous = None
        since = time.monotonic()

        def settled():
            nonlocal previous, since
            size = log.stat().st_size
            if size != previous:
                previous, since = size, time.monotonic()
            if time.monotonic() - since > 1.4:
                return frame()

        return wait_for(settled, "stable native window geometry")

    def check_targeting():
        terminal = yam("choose", "shell")
        title = "YAM input test"

        def attach(*args):
            return yam("--from", terminal, "app", identifier, *args)

        def source(panel):
            return next((p.get("window") for tab in json.loads(yam("inspect"))["tabs"]
                         for p in tab["panes"] if p["id"] == panel), None)

        with independent_window() as (borrowed, frame):
            first_id = int(frame()[0])
            first = attach("--pid", str(borrowed.pid), "--window-title", title)
            original = wait_for(lambda: source(first), "attach an existing process")
            assert (original["pid"], original["window_id"], original["title"]) == (borrowed.pid, first_id, title)
            assert attach() == first and probes() == [borrowed.pid]
            second = attach("--new")
            fresh = wait_for(lambda: source(second), "launch a second process", 12)
            assert fresh["title"] == title and fresh["pid"] != borrowed.pid
            assert fresh["window_id"] != first_id and first != second
            for pane, window in ((first, original), (second, fresh)):
                assert attach("--window-id", str(window["window_id"])) == pane
                assert attach("--pid", str(window["pid"]), "--window-title", title) == pane
                assert source(pane) == window
                image = Path(yam("capture", pane))
                try:
                    assert image.read_bytes().startswith(bytes.fromhex("ffd8ff"))
                finally:
                    image.unlink()
            assert set(probes()) == {borrowed.pid, fresh["pid"]}
            receipt = lease(second)
            assert receipt["launchedApp"] and receipt["window"] == fresh["window_id"]
            yam("close", second)
            # An auxiliary sharing window can keep an app alive after closing
            # its document. Observe the document, rather than requiring quit.
            closed = root / f"closed-{fresh['window_id']}"
            wait_for(lambda: closed.exists() or fresh["pid"] not in probes(), "new document close")
            assert lease(second) is None and source(second) is None
            assert source(first) == original and borrowed.poll() is None
            yam("close", first)
            assert borrowed.poll() is None and not (root / f"closed-{first_id}").exists()
            yam("close", terminal)
            print("two same-title processes targeted, inspected, captured and released independently")

    def check_fixed_window():
        with independent_window("--fixed") as (borrowed, frame):
            original = frame()
            attached = yam("app", identifier)
            wait_for(lambda: frame() != original, "position a fixed-size window")
            split = json.loads(yam("list"))["spaces"][0]["tabs"][0]["root"]["id"]
            positions = set()
            for ratio in ("0.24", "0.66", "0.35"):
                yam("resize", split, ratio)
                current = settled_frame(frame)
                assert current[-2:] == original[-2:], (original, current)
                positions.add(tuple(current[1:3]))
            assert len(positions) > 1, "No visible response to divider changes"
            yam("close", attached)
            wait_for(lambda: frame() == original, "fixed-size window release")
            assert borrowed.poll() is None
            print("fixed-size app repositioned without resizing and returned to its original frame")

    def check_borrowed_window():
        with independent_window() as (borrowed, frame):
            original = frame()
            attached = yam("app", identifier)
            # Observe the source process. A two-step fit can move before it resizes.
            wait_for(lambda: frame()[-2:] != original[-2:], "native resize")
            fitted = settled_frame(frame)
            moved = [original[0], "144.0", "160.0", "510.0", "380.0"]
            assert fitted != moved
            borrowed.send_signal(signal.SIGUSR1)
            log = root / "geometry.log"
            wait_for(lambda: "FRAME " + " ".join(moved) in log.read_text(), "resize behind YAM")
            wait_for(lambda: frame() == fitted, "refit after independent resize")
            assert settled_frame(frame) == fitted
            yam("close", attached)
            wait_for(lambda: frame() == original, "original position and size")
            assert borrowed.poll() is None
            print("independent resize, stable refit and borrowed window release passed")

            attached = yam("app", identifier)
            wait_for(lambda: frame()[-2:] != original[-2:], "fit before switching tabs")
            wait_for(running_capture, "attached window before tab switch")
            yam("tab", "selector")
            crash(inactive=True)
            start()
            yam("close", attached)
            wait_for(lambda: frame() == original, "original frame after a crash")
            assert borrowed.poll() is None
            print("borrowed window returned from an inactive tab after abrupt exit")

            attached = yam("app", identifier)
            wait_for(lambda: frame()[-2:] != original[-2:], "fit before moving")
            crash()
            borrowed.send_signal(signal.SIGUSR1)
            wait_for(lambda: frame() == moved, "independent move while YAM is down")
            start()
            wait_for(lambda: frame()[-2:] != moved[-2:], "reconnect and fit")
            assert yam("app", identifier) == attached
            yam("close", attached)
            wait_for(lambda: frame() == moved, "updated desktop position and size")
            assert borrowed.poll() is None
            print("intentional move while YAM is down preserved")

    def check_replacement():
        panel = yam("app", identifier)
        pid = owned(panel)
        crash()
        os.kill(pid, signal.SIGTERM)
        wait_for(lambda: not probes(), "old process exit")
        with independent_window() as (borrowed, frame):
            original = frame()
            start()
            wait_for(lambda: frame()[-2:] != original[-2:], "fresh app in restored pane")
            assert yam("app", identifier) == panel
            assert lease(panel) is None
            yam("close", panel)
            wait_for(lambda: frame() == original, "fresh window returned")
            assert borrowed.poll() is None
            print("replacement app kept its own size and ownership")

    def check_cancelled_quit():
        panel = yam("app", identifier)
        pid = owned(panel)
        marker = root / "unsaved"
        marker.touch()
        try:
            yam("close", panel)
            wait_for((root / "declined").exists, "native app cancelling quit")
            assert probes() == [pid] and not lease(panel)
            print("native app allowed to decline quit")
        finally:
            marker.unlink()
            if probes() == [pid]:
                os.kill(pid, signal.SIGTERM)
            wait_for(lambda: not probes(), "probe cleanup")

    host = None
    subprocess.run([REGISTER, "-f", bundle], check=True)
    try:
        start()
        if capture_quit:
            with independent_window() as (borrowed, frame):
                original = frame()
                yam("app", identifier)
                wait_for(captures, "capture startup")
                host.terminate()
                assert host.wait(timeout=4) == 0
                assert drained(), captures()
                assert borrowed.poll() is None
                wait_for(lambda: frame() == original, "window restoration on quit")
                print("Quit during attachment finished capture shutdown before exit")
            return
        if targeting:
            check_targeting()
            return
        if measure or verify_frames:
            from window_performance import profile
            with independent_window("--meter") as (probe, frame):
                profile(host, probe, identifier, root, yam, frame, wait_for,
                        measure=measure, verify_frames=verify_frames)
                if measure and not verify_frames:
                    wait_for(drained, "all measured streams to stop")
                    history = captures()
                    assert len(history) >= 32 and all("live" in events for events in history.values()), history
                    print("Confirmed live frames inside YAM on all", len(history), "attachments")
            return
        check_fixed_window()
        check_borrowed_window()
        check_replacement()
        check_cancelled_quit()
        for scenario in ("close during launch", "close after attach", "quit during launch"):
            pane = yam("app", identifier)
            started = wait_for(probes, "a new probe process")
            if scenario == "close after attach":
                pid = owned(pane)
                os.kill(pid, signal.SIGTERM)
                wait_for(lambda: (lease(pane) or {}).get("pid", pid) != pid, "source relaunch", 12)
                assert owned(pane) != pid
                print("source app relaunched in the original pane")
            else:
                assert not lease(pane), "The probe attached before the test could interrupt launch"
            if scenario == "quit during launch":
                host.terminate()
                assert host.wait(timeout=4) == 0
            else:
                yam("close", pane)
            wait_for(lambda: not probes(), "normal probe exit")
            assert not (root / "window-frames.json").exists()
            print(scenario, "passed")
    finally:
        if host is not None and host.poll() is None:
            host.terminate()
            try:
                host.wait(timeout=4)
            except subprocess.TimeoutExpired:
                host.kill()
                host.wait()
        # Only this run's unique bundle can match the exact executable path.
        for pid in probes():
            os.kill(pid, signal.SIGTERM)
        subprocess.run([REGISTER, "-u", bundle], check=False)


if __name__ == "__main__":
    # Launch Services excludes /tmp from bundle lookup. Keep only the
    # workspace there so the Unix socket has a short path.
    with tempfile.TemporaryDirectory(prefix="yam-launch-", dir="/tmp") as temp, \
            tempfile.TemporaryDirectory(prefix="probe-", dir=".build") as build:
        exercise(Path(sys.argv[1]).resolve(), Path(temp).resolve(), Path(build).resolve() / "InputProbe.app",
                 measure="--measure" in sys.argv[2:], verify_frames="--verify-frames" in sys.argv[2:],
                 targeting="--targeting" in sys.argv[2:], capture_quit="--capture-quit" in sys.argv[2:])
