"""Exercise a bad download then a real Sparkle update on a private loopback feed."""
import functools
import http.server
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
import threading
import time
import uuid

sparkle = Path(".build/distribution/sparkle").resolve()


def run(*args):
    return subprocess.run(args, check=True, capture_output=True, text=True).stdout.strip()


def verify(folder, prefix):
    status = folder / "status"
    status.unlink(missing_ok=True)
    binary = folder / "Probe.app/Contents/MacOS/Probe"
    child = subprocess.Popen([binary], stdout=subprocess.DEVNULL)
    try:
        for _ in range(300):
            result = status.read_text() if status.exists() else "starting"
            if result.startswith(prefix):
                child.wait(timeout=10)
                return result
            if result.startswith("rejected"):
                break
            time.sleep(0.2)
        raise AssertionError(f"Expected {prefix}, last result {result}")
    finally:
        if child.poll() is None:
            child.terminate()
            child.wait(timeout=5)


def exercise(folder, base):
    app = folder / "Probe.app"
    executable = app / "Contents/MacOS/Probe"
    executable.parent.mkdir(parents=True)
    run("ditto", sparkle / "Sparkle.framework", app / "Contents/Frameworks/Sparkle.framework")
    run("xcrun", "swiftc", "-parse-as-library", "-swift-version", "6", "-F", sparkle, "-framework", "Sparkle",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks", "tests/UpdateProbe.swift", "-o", executable)
    # Generate a throwaway key without touching any Keychain items.
    key = folder / "key"
    public = run("xcrun", "swift", "-e", """
import CryptoKit
import Foundation
let key = Curve25519.Signing.PrivateKey()
try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
print(key.publicKey.rawRepresentation.base64EncodedString())
""", key)
    info = plistlib.loads(Path("mac/Info.plist").read_bytes())
    info.update(CFBundleName="Probe", CFBundleExecutable="Probe", CFBundleIdentifier="dev.yam.probe." + uuid.uuid4().hex,
                SUFeedURL=base + "appcast.xml", SUPublicEDKey=public, SUAutomaticallyUpdate=True, LSUIElement=True)
    feed = folder / "feed"
    archive = feed / "Probe.zip"
    plist = app / "Contents/Info.plist"
    for version in ("2", "1"):
        info.update(CFBundleVersion=version, CFBundleShortVersionString=version + ".0")
        plist.write_bytes(plistlib.dumps(info))
        run("codesign", "--force", "-s", "-", app)
        if version == "2":
            run("ditto", "-c", "-k", "--keepParent", app, archive)
            run(sparkle / "bin/generate_appcast", "--ed-key-file", key, "--download-url-prefix", base, feed)
            run(sparkle / "bin/sign_update", "--ed-key-file", key, "--verify", feed / "appcast.xml")
            key.unlink()
    original = archive.read_bytes()
    archive.write_bytes(original[:-1] + bytes([original[-1] ^ 1]))
    print(verify(folder, "rejected SUSparkleErrorDomain 4005"))
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "1"
    run("codesign", "--verify", "--deep", "--strict", app)
    archive.write_bytes(original)
    print(verify(folder, "restarted"))
    assert plistlib.loads(plist.read_bytes())["CFBundleVersion"] == "2"
    run("codesign", "--verify", "--deep", "--strict", app)
    print("Corrupted update refused. Genuine update installed and relaunched.")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="yam-sparkle-") as temp:
        folder = Path(temp)
        (folder / "feed").mkdir()
        handler = functools.partial(http.server.SimpleHTTPRequestHandler, directory=str(folder / "feed"))
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
            threading.Thread(target=server.serve_forever, daemon=True).start()
            try:
                exercise(folder, f"http://127.0.0.1:{server.server_port}/")
            except subprocess.CalledProcessError as error:
                print(error.stderr)
                raise
            finally:
                server.shutdown()
