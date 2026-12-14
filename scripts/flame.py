"""Turn macOS sample reports into privacy-preserving main-thread flame graphs.

Run python3 scripts/flame.py PREFIX OUTPUT.svg where the five traces are
PREFIX-{idle,typing,resize,live,restore}.sample. Never publish raw reports.
"""
import argparse
import collections
import re
from pathlib import Path

# Only these fixed labels may appear. Process names, local symbols, binaries,
# addresses, PIDs, paths and timestamps are never copied to the SVG.
MODULES = {
    "YAM": "YAM", "AppKit": "AppKit", "CoreFoundation": "Run loop",
    "AttributeGraph": "AttributeGraph", "QuartzCore": "Core Animation",
    "SwiftUI": "SwiftUI", "SwiftUICore": "SwiftUI", "Metal": "Metal",
    "libsystem_kernel.dylib": "Kernel", "libswiftCore.dylib": "Swift",
    "Foundation": "Foundation", "libdispatch.dylib": "Dispatch",
    "CoreGraphics": "Core Graphics", "CoreText": "Core Text",
    "ScreenCaptureKit": "Capture", "IOSurface": "IOSurface",
    "Security": "Security", "HIToolbox": "Event loop", "UpdateCycle": "Update",
}
FRAME = re.compile(r"^([ +!:|]+)(\d+) (.*?)(?:  \(in ([^)]*)\))?(?:  \+ |  load address |  \[|$)")


def frames(trace):
    """Walk macOS sample's indentation, counting leaves only."""
    active = False
    stack = []
    for line in trace.read_text(errors="replace").splitlines():
        if re.match(r"^    \d+ Thread_", line):
            if active:
                break
            active = "com.apple.main-thread" in line or "Main Thread" in line
            continue
        if not active:
            continue
        match = FRAME.match(line)
        if not match:
            continue
        prefix, count, name, module = match.groups()
        while stack and stack[-1][0] >= len(prefix):
            depth, label, samples = stack.pop()
            if samples:
                yield [frame[1] for frame in stack] + [label], samples
        if stack:
            stack[-1][2] -= int(count)
        label = MODULES.get(module, "System")
        if "__CFRunLoopServiceMachPort" in name:
            label = "Wait for event"
        if "waitUntilCompleted" in name:
            label = "GPU wait"
        stack.append([len(prefix), label, int(count)])
    while stack:
        _, label, samples = stack.pop()
        if samples:
            yield [frame[1] for frame in stack] + [label], samples


def fold(trace):
    counts = collections.Counter()
    total = 0
    for stack, n in frames(trace):
        assert n > 0
        total += n
        if "Wait for event" in stack:
            continue
        path = []
        for name in stack:
            if name == "Run loop":
                continue
            if not path or path[-1] != name:
                path.append(name)
        # Suppress common app entry and event-loop frames for legibility.
        if "Event loop" in path:
            path = path[path.index("Event loop") + 1:]
        path = ["Main"] + path[:8]
        for depth in range(1, len(path) + 1):
            counts[tuple(path[:depth])] += n
    assert total, f"No main thread found in {trace}"
    return counts, total


def render(prefix, title):
    lines = ['<svg xmlns="http://www.w3.org/2000/svg" width="1120" height="1100" viewBox="0 0 1120 1100">',
             '<rect width="100%" height="100%" fill="#11182b"/>',
             '<g font-family="system-ui,sans-serif" fill="#f5f7ff">',
             f'<text x="24" y="36" font-weight="bold" font-size="22">{title}</text>',
             '<text x="24" y="61" font-size="14">Main thread · event-loop waits omitted · each row scaled independently · hover for sample counts</text>']
    colors = ["#ffb763", "#61d7ce", "#8ebaff", "#cca2ff", "#ff9794", "#bcdc81"]

    def bar(path, x, y, width):
        name, count = path[-1], counts[path]
        color = colors[sum(map(ord, name)) % len(colors)]
        if width < 1:
            return
        lines.append(f'<rect x="{x:.1f}" y="{y}" width="{width - 0.6:.1f}" height="16" rx="2" fill="{color}">'
                     f'<title>{" → ".join(path)} · {count} samples</title></rect>')
        if width >= 12 + 7 * len(name):
            lines.append(f'<text x="{x+5:.1f}" y="{y+12}" font-size="11" fill="#101830">{name}</text>')
        for child in children[path]:
            span = width * counts[child] / count
            bar(child, x, y - 17, span)
            x += span

    for row, (task, heading) in enumerate([("idle", "Idle terminal"), ("typing", "Terminal commands"),
                                            ("resize", "Divider updates"), ("live", "Calculator capture"),
                                            ("restore", "Restore a split")]):
        counts, total = fold(Path(f"{prefix}-{task}.sample"))
        children = collections.defaultdict(list)
        for entry in sorted(counts):
            children[entry[:-1]].append(entry)
        kept = counts[("Main",)]
        print(task, kept, total)
        y = 100 + row * 199
        lines.append(f'<text x="24" y="{y}" font-size="16">{heading} · {kept} of {total} samples shown</text>')
        if kept:
            bar(("Main",), 24, y + 150, 1072)
    return "\n".join(lines + ["</g></svg>\n"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("prefix")
    parser.add_argument("output", type=Path)
    parser.add_argument("--baseline", action="store_true")
    args = parser.parse_args()
    args.output.write_text(render(args.prefix, "YAM · " + ("Baseline" if args.baseline else "Incremental layout")))
