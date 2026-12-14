"""Run against a built Mac app that already has screen and Accessibility access."""
import json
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


def exercise(app, root, bundle):
    binary = bundle / "Contents/MacOS/InputProbe"
    identifier = "dev.yam.test." + uuid.uuid4().hex
    binary.parent.mkdir(parents=True)
    with (bundle / "Contents/Info.plist").open("wb") as file:
        plistlib.dump(dict(CFBundleIdentifier=identifier, CFBundleName="InputProbe",
                           CFBundlePackageType="APPL", CFBundleExecutable=binary.name), file)
    subprocess.run(["xcrun", "swiftc", Path(__file__).with_name("InputProbe.swift"),
                    "-o", binary], check=True)
    subprocess.run(["codesign", "--force", "--sign", "-", bundle], check=True)

    settings = root / "settings.json"
    settings.write_text(json.dumps(dict(onboardingComplete=True, disabledPermissions=["chrome"],
                                        defaultPanel="selector", appShortcuts=True, fitApps=True, overrides={})))
    env = dict(os.environ, YAM_HOME=str(root), YAM_CWD=str(root), YAM_PRINT_WINDOW="1")
    env.pop("YAM_PANE", None)

    def yam(*args):
        return subprocess.check_output([app / "Contents/Helpers/yam", *args],
                                       text=True, env=env, timeout=5).strip()

    def probes():
        processes = subprocess.check_output(["ps", "-axo", "pid=,comm="], text=True)
        return [int(line.split()[0]) for line in processes.splitlines()
                if line.strip() and line.split(None, 1)[-1] == str(binary)]

    def lease():
        return json.loads(settings.read_text()).get("leases", {}).get(pane)

    def check_borrowed_window():
        log = root / "geometry.log"

        def frame():
            return next(line.split()[1:] for line in reversed(log.read_text().splitlines())
                        if line.startswith("FRAME "))

        with log.open("w") as output:
            borrowed = subprocess.Popen([binary], stdout=output, env=env)
        try:
            wait_for(lambda: "WINDOW " in log.read_text(), "borrowed window")
            original = frame()
            attached = yam("app", identifier)
            # Observe the source process. A two-step fit can move before it resizes.
            wait_for(lambda: frame()[-2:] != original[-2:], "native resize")
            yam("close", attached)
            wait_for(lambda: frame() == original, "original position and size")
            assert borrowed.poll() is None
            print("borrowed window resize and release passed")
        finally:
            if borrowed.poll() is None:
                borrowed.terminate()
            borrowed.wait(timeout=4)

    host = None
    subprocess.run([REGISTER, "-f", bundle], check=True)
    try:
        host = subprocess.Popen([app / "Contents/MacOS/YAM"], env=env)
        wait_for((root / "yam.sock").exists, "YAM startup with existing permissions", 12)
        check_borrowed_window()
        for scenario in ("close during launch", "close after attach", "quit during launch"):
            pane = yam("app", identifier)
            started = wait_for(probes, "a new probe process")
            if scenario == "close after attach":
                receipt = wait_for(lease, "window ownership")
                assert receipt["createdWindow"] and receipt["launchedApp"]
                assert [receipt["pid"]] == started
                assert yam("app", identifier) == pane
            else:
                assert not lease(), "The probe attached before the test could interrupt launch"
            if scenario == "quit during launch":
                host.terminate()
                assert host.wait(timeout=4) == 0
            else:
                yam("close", pane)
            wait_for(lambda: not probes(), "normal probe exit")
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
        exercise(Path(sys.argv[1]).resolve(), Path(temp).resolve(), Path(build).resolve() / "InputProbe.app")
