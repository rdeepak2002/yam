"""Trusted, event-driven Python themes. Animation runs in the Mac compositor."""
import base64
import hashlib
import json
from pathlib import Path
import sys


def color(value):
    raw = value.lstrip("#")
    if len(raw) != 6:
        raise ValueError("Use six-digit RGB colors.")
    return int(raw, 16)


class Sprite:
    """An unscaled transparent pixel grid. Rectangles clip to its bounds."""
    def __init__(self, width, height):
        if not (1 <= width <= 2048 and 1 <= height <= 320):
            raise ValueError("Sprite dimensions must be 1–2048 by 1–320.")
        self.width = width
        self.height = height
        self.pixels = bytearray(width * height * 4)

    def rect(self, x, y, width, height, fill):
        left, right = max(0, x), min(self.width, x + width)
        if right <= left:
            return
        row = (color(fill).to_bytes(3, "big") + b"\xff") * (right - left)
        for line in range(max(0, y), min(self.height, y + height)):
            offset = (line * self.width + left) * 4
            self.pixels[offset:offset + len(row)] = row

    def stamp(self, x, y, rows, palette):
        for dy, row in enumerate(rows):
            for dx, key in enumerate(row):
                if key in palette:
                    self.rect(x + dx, y + dy, 1, 1, palette[key])


def layer(*frames, x=0, y=0, anchor=0, speed=0, bob=0, period=3, fps=5, tile=False):
    """Anchor is a fraction of available width. Positions and speed are in sprite pixels."""
    if not frames or len(frames) > 48:
        raise ValueError("Supply 1–48 frames per layer.")
    width, height = frames[0].width, frames[0].height
    if any((f.width, f.height) != (width, height) for f in frames):
        raise ValueError("All animation frames must have the same dimensions.")
    if tile and width < 8:
        raise ValueError("Tiles must be at least eight pixels wide.")
    return dict(width=width, height=height, x=x, y=y, anchor=anchor, speed=speed, bob=bob,
                period=max(0.1, period), fps=min(24, max(0, fps)), tile=tile,
                frames=[base64.b64encode(f.pixels).decode() for f in frames])


def scene(*layers, height=96, scale=2, placement="top", colors=None, syntax=None,
          ansi=None, buttons=None, label=""):
    """Return a native scene. Omit layers for a palette-only theme."""
    if len(layers) > 64 or len(buttons or []) > 5:
        raise ValueError("Use at most 64 layers and five actions.")
    if placement not in ("top", "bottom"):
        raise ValueError("Place the scene at the top or bottom.")
    if (syntax and len(syntax) != 6) or (ansi and len(ansi) != 16):
        raise ValueError("Supply six syntax colors and sixteen ANSI colors.")
    return dict(layers=layers, height=max(0, min(200, int(height))), scale=max(1, min(6, int(scale))),
                placement=placement, colors={k: color(v) for k, v in (colors or {}).items()},
                syntax=list(map(color, syntax or [])), ansi=list(map(color, ansi or [])),
                buttons=buttons or [], label=label)


def serve(path, expected):
    # A digest pins the selected script. A theme has the user's normal Python
    # privileges, including access to local files and any modules it imports.
    protocol = sys.stdout
    sys.stdout = sys.stderr
    source = path.read_bytes()
    if expected and hashlib.sha256(source).hexdigest() != expected:
        raise ValueError("This theme changed. Review the file and choose it again.")
    sys.modules["yam_theme"] = sys.modules[__name__]
    namespace = {"__name__": "theme", "__file__": str(path)}
    exec(compile(source, str(path), "exec"), namespace)
    for line in sys.stdin:
        reply = json.dumps(namespace["render"](json.loads(line)), allow_nan=False, separators=(",", ":"))
        if len(reply) > 2 * 1024 * 1024:
            raise ValueError("The theme scene exceeds 2 MiB.")
        print(reply, file=protocol, flush=True)


if __name__ == "__main__":
    output = sys.stdout
    try:
        serve(Path(sys.argv[1]), sys.argv[2])
    except Exception as error:
        print(json.dumps({"error": str(error)[:300]}), file=output, flush=True)
        sys.exit(1)
