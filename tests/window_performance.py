"""Combine --measure with --verify-frames to time sampled observations on a stalled stream."""
import json
import math
from pathlib import Path
import signal
import statistics
import subprocess
import time


def usage(pid):
    cpu, rss = subprocess.check_output(
        ["ps", "-p", str(pid), "-o", "time=", "-o", "rss="], text=True).split()
    minutes, seconds = cpu.split(":")
    files = subprocess.check_output(["lsof", "-nP", "-p", str(pid), "-Ff"], text=True)
    return (int(minutes) * 60 + float(seconds), round(int(rss) / 1024, 1),
            sum(line[1:].isdigit() for line in files.splitlines() if line.startswith("f")))


def report(label, samples):
    assert all(value >= 0 for value in samples), samples
    p95 = sorted(samples)[math.ceil(len(samples) * .95) - 1]
    print(f"{label} ({len(samples)}) median {statistics.median(samples):.1f} ms, p95 {p95:.1f} ms")


def profile(host, probe, identifier, root, yam, frame, wait_for, *, measure, verify_frames):
    observer = root / "WindowFrames"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "6", "-O", "-parse-as-library",
                    Path(__file__).with_name("WindowFrames.swift"), "-o", observer], check=True)
    window = (root / "host.log").read_text().split("YAM_WINDOW=")[1].split()[0]
    log = root / "meter.log"
    with log.open("w") as output:
        mode = ["--verify-frames"] if verify_frames else []
        meter = subprocess.Popen([observer, str(host.pid), window, *mode], stdout=output, stdin=subprocess.PIPE)

    def seen(color, since):
        def read():
            assert meter.poll() is None, "Permission or capture failure in window observer"
            for line in reversed(log.read_text().splitlines()):
                code, stamp, count = line.split()
                if float(stamp) < since:
                    break
                if int(code) == color:
                    return float(stamp), int(count)

        return wait_for(read, f"marker {color} in rendered YAM window")

    def pulse(value):
        start = time.monotonic()
        probe.send_signal(signal.SIGUSR2)
        when, count = seen(value, start)
        drawn = next(float(line.split()[2]) for line in (root / "geometry.log").read_text().splitlines()
                     if line.startswith(f"DRAW {value} ") and float(line.split()[2]) >= start)
        return (when - drawn) * 1000, count

    try:
        seen(-1, 0)
        original = frame()
        start = time.monotonic()
        panel = yam("app", identifier)
        first, _ = seen(0, start)
        if not measure:
            for i in range(6):
                pulse((i + 1) % 2)
            start = time.monotonic()
            yam("tab", "selector")
            seen(-1, start)
            start = time.monotonic()
            yam("focus", panel)
            seen(0, start)
            pulse(1)
            start = time.monotonic()
            yam("close", panel)
            seen(-1, start)
            wait_for(lambda: frame() == original, "original source bounds after frame check")
            print("Verified visible changes, tab switch, reattachment and release in the rendered YAM window")
            return
        if verify_frames:
            print("Sampled observations include screenshot time and polling delay. No presentation timestamps.")
        print(f"First attach to visible marker {(first - start) * 1000:.1f} ms")
        time.sleep(1)
        cpu, rss, files = usage(host.pid)
        start = time.monotonic()
        time.sleep(5)
        after, _, _ = usage(host.pid)
        print(f"Idle host {(after - cpu) * 100 / (time.monotonic() - start):.1f}% CPU, {rss} MiB, {files} FDs")
        readings = [pulse((i + 1) % 2)[0] for i in range(24)]
        report("Draw to observed screenshot" if verify_frames else "Source draw to YAM presentation", readings)
        split = json.loads(yam("list"))["spaces"][0]["tabs"][0]["root"]["id"]
        _, before = pulse(1)
        for i in range(90):
            yam("resize", split, str(round(.5 + .12 * math.sin(i * math.pi / 15), 4)))
            time.sleep(.018)
        time.sleep(.4)
        _, after = pulse(0)
        unit = "Screenshots" if verify_frames else "Rendered frames"
        print(f"{unit} during 90 divider updates", after - before - 1)
        start = time.monotonic()
        background = yam("tab", "selector")
        seen(-1, start)
        hidden, visible, delays = [], [], []
        for cycle in range(1, 31):
            start = time.monotonic()
            yam("focus", panel)
            when, _ = seen(0, start)
            delays.append((when - start) * 1000)
            if cycle % 5 == 0:
                visible.append(usage(host.pid)[1:])
            start = time.monotonic()
            yam("focus", background)
            seen(-1, start)
            if cycle % 5 == 0:
                time.sleep(.3)
                hidden.append(usage(host.pid)[1:])
        report("Tab return observed by screenshot" if verify_frames else "Return to app tab", delays)
        print("Attached (MiB, FDs)", visible, "hidden", hidden)
        start = time.monotonic()
        yam("focus", panel)
        seen(0, start)
        pulse(1)
        yam("close", panel)
        wait_for(lambda: frame() == original, "original source bounds after profiling")
        time.sleep(.5)
        print("After release (MiB, FDs)", usage(host.pid)[1:])
    finally:
        meter.stdin.close()
        try:
            meter.wait(timeout=4)
        except subprocess.TimeoutExpired:
            meter.kill()
            meter.wait()
