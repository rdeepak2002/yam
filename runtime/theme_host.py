"""Render data-only scenes using a constrained Python subset in a separate process."""
import ctypes
import zlib
import base64
import hashlib
import json
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from theme_language import Program


class Layer(dict):
    pass


class Scene(dict):
    pass


def spend(size):
    global remaining
    remaining -= size
    if remaining < 0:
        raise ValueError("The theme exceeded its pixel budget.")


def isolate():
    if sys.platform == "darwin":
        sandbox = ctypes.CDLL("/usr/lib/libsandbox.1.dylib")
        if sandbox.sandbox_init(b"(version 1)(deny default)", 0, None) != 0:
            raise RuntimeError("Could not isolate the theme process.")
    else:
        raise RuntimeError("Themes require a macOS sandbox.")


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
        spend(width * height)
        self.width = width
        self.height = height
        self.pixels = bytearray(width * height * 4)

    def rect(self, x, y, width, height, fill):
        left, right = max(0, x), min(self.width, x + width)
        if right <= left:
            return
        spend((right - left) * max(0, min(self.height, y + height) - max(0, y)))
        row = (color(fill).to_bytes(3, "big") + b"\xff") * (right - left)
        for line in range(max(0, y), min(self.height, y + height)):
            offset = (line * self.width + left) * 4
            self.pixels[offset:offset + len(row)] = row

    def stamp(self, x, y, rows, palette):
        for dy, row in enumerate(rows):
            spend(len(row))
            for dx, key in enumerate(row):
                if key in palette:
                    self.rect(x + dx, y + dy, 1, 1, palette[key])


def layer(*frames, x=0, y=0, anchor=0, speed=0, bob=0, period=3, fps=5, tile=False,
          end_anchor=None, end_x=0):
    """Anchor is a fraction of available width. Positions and speed are in sprite pixels."""
    if not frames or len(frames) > 48:
        raise ValueError("Supply 1–48 frames per layer.")
    if not all(type(v) in (float, int) for v in (x, y, anchor, speed, bob, period, fps)) or type(tile) is not bool:
        raise ValueError("Invalid layer geometry.")
    width, height = frames[0].width, frames[0].height
    if any((f.width, f.height) != (width, height) for f in frames):
        raise ValueError("All animation frames must have the same dimensions.")
    if tile and width < 8:
        raise ValueError("Tiles must be at least eight pixels wide.")
    if end_anchor is not None and (tile or speed or type(end_anchor) not in (float, int)
                                   or not 0 <= end_anchor <= 1 or type(end_x) not in (float, int)
                                   or abs(end_x) > 4096):
        raise ValueError("A stretched layer needs a fixed end anchor between 0 and 1.")
    spend(len(frames) * width * height)
    return Layer(width=width, height=height, x=x, y=y, anchor=anchor, speed=speed, bob=bob,
                endAnchor=end_anchor, endX=end_x,
                period=max(0.1, period), fps=min(24, max(0, fps)), tile=tile,
                frames=[base64.b64encode(f.pixels).decode() for f in frames])


def scene(*layers, height=96, scale=2, placement="top", colors=None, syntax=None,
          ansi=None, buttons=None, label="", appearance="auto", wallpaper=None, opacity=0.8,
          font=None, monospace=None, badges=None, space_badges=None):
    """Return a native scene. Omit layers for a palette-only theme."""
    if appearance not in ("auto", "light", "dark"):
        raise ValueError("Choose auto, light or dark appearance.")
    if wallpaper is not None and (type(wallpaper) is not Layer or len(wallpaper["frames"]) != 1):
        raise ValueError("A wallpaper needs a single frame.")
    if type(opacity) not in (float, int) or not 0.35 <= opacity <= 1:
        raise ValueError("Set opacity between 0.35 and 1.")
    for face in (font, monospace):
        if face is not None and (type(face) is not str or not 1 <= len(face) <= 72 or
                                 any(not c.isascii() or not (c.isalnum() or c in " ._-") for c in face)):
            raise ValueError("Use an installed font name.")
    for group in (badges or [], space_badges or []):
        seen = set()
        if len(group) > 64:
            raise ValueError("Use at most 64 badges per group.")
        for badge in group:
            if (type(badge) is not dict or set(badge) != {"id", "title", "icon"} or
                    type(badge["icon"]) is not Layer or
                    not all(type(badge[k]) is str and 0 < len(badge[k]) <= 100 for k in ("id", "title"))
                    or badge["id"] in seen):
                raise ValueError("Each badge needs a unique id, short title and image strip.")
            seen.add(badge["id"])
    if len(layers) > 64 or len(buttons or []) > 5:
        raise ValueError("Use at most 64 layers and five actions.")
    if placement not in ("top", "panels", "bottom"):
        raise ValueError("Use top, panels or bottom for placement.")
    if (syntax and len(syntax) != 6) or (ansi and len(ansi) != 16):
        raise ValueError("Supply six syntax colors and sixteen ANSI colors.")
    if not all(type(item) is Layer for item in layers):
        raise ValueError("Only layers and sheets can be drawn.")
    if sum(len(f) for item in layers for f in item["frames"]) > 6 * 1024 * 1024:
        raise ValueError("Too many frames.")
    if type(label) is not str or len(label) > 160:
        raise ValueError("Use a short text label.")
    for button in buttons or []:
        if set(button) != {"title", "id"} or not all(type(s) is str and 0 < len(s) <= 32 for s in button.values()):
            raise ValueError("Each button needs a short title and id.")
    return Scene(layers=layers, height=max(0, min(200, int(height))), scale=max(1, min(6, int(scale))),
                placement=placement, colors={k: color(v) for k, v in (colors or {}).items()},
                syntax=list(map(color, syntax or [])), ansi=list(map(color, ansi or [])),
                buttons=buttons or [], label=label, appearance=appearance, wallpaper=wallpaper,
                opacity=opacity, font=font, monospace=monospace, badges=badges or [], spaceBadges=space_badges or [])


def sheet(name, start=0, count=1, **options):
    width, height, total, encoded = sheets[name]
    if not (1 <= width <= 2048 and 1 <= height <= 320 and 1 <= count <= 48
            and 0 <= start < start + count <= total and total <= 512):
        raise ValueError("Invalid sprite range.")
    length = width * height * 4
    if name not in decoded:
        size = length * total
        if sum(map(len, decoded.values())) + size > 64 * 1024 * 1024:
            raise ValueError("Too much decompressed artwork.")
        reader = zlib.decompressobj()
        raw = reader.decompress(base64.b64decode(encoded, validate=True), size + 1)
        if not reader.eof or len(raw) != size:
            raise ValueError("Invalid compressed artwork.")
        decoded[name] = raw
    frames = []
    for i in range(start, start + count):
        frame = Sprite(width, height)
        frame.pixels[:] = decoded[name][length * i:length * (i + 1)]
        frames.append(frame)
    return layer(*frames, **options)


def remember(key, value):
    if type(key) is not str or len(key) > 64 or type(value) not in (int, bool, float, str):
        raise ValueError("Remember only named numbers, flags or text.")
    if len(memory) >= 256 and key not in memory:
        raise ValueError("Too many theme variables.")
    memory[key] = value


def seed(text):
    return int(hashlib.sha256(text.encode()).hexdigest()[:8], 16)


def serve(path, expected):
    global remaining, sheets, decoded, memory
    with path.open("rb") as stream:
        source = stream.read(6 * 1024 * 1024 + 1)
    if len(source) > 6 * 1024 * 1024 or hashlib.sha256(source).hexdigest() != expected:
        raise ValueError("This theme changed. Review the file and choose it again.")
    isolate()
    sheets, decoded, memory = {}, {}, {}
    if path.suffix == ".yam":
        package = json.loads(source)
        source, sheets = package["source"], package["sheets"]
    else:
        source = source.decode("utf-8")
    program = Program(source, dict(Sprite=Sprite, layer=layer, scene=scene, sheet=sheet,
                                   remember=remember, recall=memory.get, seed=seed))
    for line in sys.stdin:
        remaining = 2_000_000
        result = program.render(json.loads(line))
        if type(result) is not Scene:
            raise ValueError("Return a scene.")
        reply = json.dumps(result, allow_nan=False, separators=(",", ":"))
        if len(reply) > 6 * 1024 * 1024:
            raise ValueError("The theme scene exceeds 6 MiB.")
        print(reply, flush=True)


if __name__ == "__main__":
    output = sys.stdout
    try:
        serve(Path(sys.argv[1]), sys.argv[2])
    except Exception as error:
        print(json.dumps({"error": str(error)[:300]}), file=output, flush=True)
        sys.exit(1)
