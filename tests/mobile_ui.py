"""Exercise YAM Mobile against a loopback Mac host on a disposable iPad."""
import json
from pathlib import Path
import subprocess
import tempfile
import time


ROOT = Path(__file__).resolve().parents[1]
PROJECT = "ios/YAMMobile.xcodeproj"
BUNDLE = "dev.yam.mobile.uitest"


def run(*args, **options):
    return subprocess.run(args, cwd=ROOT, check=True, **options)


def simctl(*args):
    return run("xcrun", "simctl", *args, text=True, stdout=subprocess.PIPE).stdout.strip()


def make_device():
    runtimes = json.loads(simctl("list", "-j", "runtimes", "available"))["runtimes"]
    for runtime in sorted(runtimes, key=lambda r: tuple(map(int, r["version"].split("."))), reverse=True):
        if not runtime["name"].startswith("iOS "):
            continue
        for device in runtime["supportedDeviceTypes"]:
            if "iPad-Pro-11-inch" in device["identifier"]:
                return simctl("create", "YAM Mobile CI", device["identifier"], runtime["identifier"])
    raise RuntimeError("No installed iOS Simulator runtime supports an 11-inch iPad Pro.")


def exercise(device, build):
    print("Booting the disposable iPad", flush=True)
    simctl("boot", device)
    host = build / "host"
    print("Compiling the Mac test host", flush=True)
    run("xcrun", "swiftc", "-swift-version", "6", "shared/Palette.swift", "shared/MobileLink.swift",
        "mac/MobileServer.swift", "shared/MobileTerminalText.swift", "tests/MobileUIHost.swift", "-o", host)
    xcode = ["xcodebuild", "-quiet", "-project", PROJECT, "-configuration", "Debug",
             "-destination", f"platform=iOS Simulator,id={device}", "-derivedDataPath", build,
             "COPY_PHASE_STRIP=NO"]
    print("Building the simulator app", flush=True)
    run(*xcode, "-scheme", "YAMMobile", f"PRODUCT_BUNDLE_IDENTIFIER={BUNDLE}", "build")
    print("Waiting for the iPad home screen", flush=True)
    simctl("bootstatus", device)
    print("Installing the simulator app", flush=True)
    simctl("install", device, build / "Build/Products/Debug-iphonesimulator/YAMMobile.app")
    container = Path(simctl("get_app_container", device, BUNDLE, "data"))
    payload = container / "tmp/test-pairing"
    payload.parent.mkdir(exist_ok=True)
    # Xcode can move the simulator container when installing the test app.
    receipt = build / "submission.txt"
    server = subprocess.Popen([host, payload, receipt], cwd=ROOT)
    try:
        for _ in range(100):
            if payload.is_file():
                break
            if server.poll() is not None:
                raise RuntimeError("Mobile host exited before pairing.")
            time.sleep(0.1)
        else:
            raise TimeoutError("Timed out starting the loopback Mac host.")
        result = build / "sharing.xcresult"
        print("Testing shared panels, reconnect and reset", flush=True)
        run(*(option for option in xcode if option != "-quiet"), "-scheme", "YAMMobileUITests", "-parallel-testing-enabled", "NO",
            "-resultBundlePath", result, "test", timeout=420)
        report = run("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", result,
                     text=True, stdout=subprocess.PIPE)
        summary = json.loads(report.stdout)
        if summary.get("result") != "Passed" or not summary.get("passedTests"):
            raise RuntimeError("No passing mobile UI test in the Xcode results.")
        # Check the decrypted request itself, including the destination. A
        # cleared draft alone doesn't prove it reached the correct terminal.
        if receipt.read_text() != "terminal\nMake the beams hot pink.\n":
            raise RuntimeError("Mac host did not receive the expected terminal submission.")
        if receipt.with_suffix(".txt.open").read_text() != "terminal\nbuilder\nshell\ntab":
            raise RuntimeError("Mac host did not receive the selected machine, panel or placement.")
        print("Panels, machine selection, full alert, input, reconnect and reset passed on iPad Simulator.")
    finally:
        server.terminate()
        server.wait(timeout=5)


if __name__ == "__main__":
    (ROOT / ".build").mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="mobile-ui-", dir=ROOT / ".build") as build:
        print("Selecting a runtime and creating a disposable iPad", flush=True)
        device = make_device()
        try:
            exercise(device, Path(build))
        finally:
            subprocess.run(["xcrun", "simctl", "shutdown", device], check=False)
            simctl("delete", device)
