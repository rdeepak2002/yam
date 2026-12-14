"""Skyport. A different railway for each space, with a balloon for each agent."""
import math
import random
from yam_theme import Sprite, layer, scene

express = False


def sky(night, rng):
    out = Sprite(360, 52)
    stops = (["191938", "2b2055", "4c327b", "834b87", "ea8281", "ffc084"] if night else
             ["64aadc", "80c5ed", "a4dbf2", "ceeef7", "fff0c0", "ffd58f"])
    for y in range(52):
        pos = min(4.99, y * 5 / 43)
        left = int(pos)
        shade = bytes(round(a + (b - a) * (pos - left)) for a, b in
                      zip(bytes.fromhex(stops[left]), bytes.fromhex(stops[left+1]))).hex()
        out.rect(0, y, 360, 1, shade)
    if night:
        for _ in range(68):
            x, y = rng.randrange(360), rng.randrange(21)
            out.rect(x, y, 1, 1, rng.choice(["ad8bc4", "ffe9a9", "8375b7"]))
    return layer(out, tile=True)


def star(on):
    out = Sprite(177, 19)
    for x, y in [(20, 6), (102, 14), (151, 4)]:
        if on:
            out.rect(x-1, y, 3, 1, "d7c5ff")
            out.rect(x, y-2, 1, 5, "d7c5ff")
        out.rect(x, y, 1, 1, "fffbe0")
    return out


def planet(night):
    out = Sprite(46, 26)
    for y in range(2, 24):
        w = round(math.sqrt(121 - (y - 12.5) ** 2))
        out.rect(23 - w, y, w * 2, 1, ("ffce9e" if y > 14 else "ffebbd") if night else "fff3bc")
    if night:
        for x in range(3, 42):
            y = 18 - x // 4
            out.rect(x, y, 1, 2, "e69886")
            out.rect(x, y + 1, 1, 1, "fff1cf")
    return layer(out, x=-23, y=1, anchor=0.68)


def clouds(night, rng):
    out = Sprite(256, 20)
    for start in [0, 80, 182]:
        y = rng.randrange(7, 17)
        for _ in range(10):
            height = rng.randrange(1, 6)
            out.rect(start + rng.randrange(0, 42), y-height, rng.randrange(7, 26), height,
                     "ae648c" if night else "fffbeb")
        out.rect(start+5, y, 51, 1, "ed9391" if night else "ffddc8")
    return layer(out, tile=True, y=10, speed=-2)


def hills(night, rng, back):
    out = Sprite(240, 52)
    if back:
        a, b, c = (("66407d", "905382", "ffc28d") if night else ("84aabf", "9fc8d7", "fff8df"))
    else:
        a, b, c = (("35265a", "553770", "af618c") if night else ("408494", "61a69e", "c6dfbe"))
    peaks = [rng.randint(13, 28) + (0 if back else 9) for _ in range(8)]
    for x in range(out.width):
        i, dx = divmod(x, 30)
        p, q = peaks[i], peaks[(i+1) % 8]
        y = min(p + dx // 2, q + (30-dx) // 2) + rng.randint(0, 1)
        out.rect(x, y, 1, 52-y, a if p + dx // 2 < q + (30-dx) // 2 else b)
        if min(dx, 30-dx) <= rng.randrange(2, 9):
            out.rect(x, y, 1, rng.randrange(1, 4), c)
    return layer(out, tile=True)


def village(night, rng):
    out = Sprite(300, 52)
    shadow = "211c42" if night else "245265"
    wall = "53345d" if night else "cb805d"
    roof = "bb5267" if night else "98444e"
    for x in range(0, 300, 3):
        h = rng.randint(4, 12)
        for i in range(h):
            width = i // 3
            out.rect(x-width, 40-h+i, 1+width*2, 1, shadow)
    for x in [16, 30, 50, 201, 221]:
        y = rng.randint(24, 33)
        out.rect(x, y, 15, 40-y, wall)
        out.rect(x+1, y-5, 2, 5, shadow)
        for i in range(5):
            out.rect(x+3-i, y-4+i, 9+i*2, 1, roof)
        out.rect(x-1, y+1, 17, 1, shadow)
        for j in range(y+3, 38, 4):
            for k in (2, 6, 10):
                out.rect(x+k, j, 2, 2, "ffcf71" if night and rng.random() > 0.2 else shadow)
    out.rect(0, 39, 300, 2, shadow)
    out.rect(0, 39, 300, 1, "a67980" if night else "6e827c")
    for x in range(0, 300, 20):
        out.rect(x, 41, 4, 11, shadow)
        for i in range(4):
            out.rect(x-4+i, 41+i, 12-i*2, 1, shadow)
    return layer(out, tile=True)


def train(step):
    out = Sprite(260, 24)
    for x in (8, 28, 48):
        out.rect(x, 15, 19, 7, "c74b52")
        out.rect(x, 15, 19, 1, "f79562")
        out.rect(x, 20, 19, 1, "ffc164")
        for i in range(4):
            out.rect(x+2+i*4, 17, 3, 2, "fff1b1")
    out.stamp(68, 11, [
        "rrrrrrrr...........",
        ".rffffr............",
        ".rffffr......zzzz..",
        ".rffffr.......zz...",
        ".rrrrrrzzzzzzzzzz..",
        ".rrrrrrzzzzzzzzzzw.",
        ".ryyyyyyyyyyyyyyww.",
        ".rrrrrrzzzzzzzzzz..",
        ".rrrrrrrrrrrrrrrr..",
        "zzzzzzzzzzzzzzzzzz.",
        "..zyz...zyz...zyz..",
        "...z.....z.....z...",
    ], dict(r="d4544c", f="ffcd79", z="201635", y="f4a658", w="fff8cf"))
    for i in range(5):
        dx = (i * 5 + step) % 25
        out.rect(82-dx, 11-dx//3, 2 + dx//6, 1+dx//10, "f8cebe")
    for x in range(10, 67, 5):
        out.rect(x, 22, 3, 1, "17132e")
    return out


def balloon(color, alert):
    out = Sprite(17, 23)
    out.stamp(0, 0, [
        ".....ddddddd.....",
        "...ddccwwwccdd...",
        "..dccwwcwcwwccd..",
        ".dcccwccwccwcccd.",
        ".dccwwccwccwwccd.",
        "dcccwwccwccwwcccd",
        "dcccwwccwccwwcccd",
        "dcccwwccwccwwcccd",
        "dcccwwccwccwwcccd",
        ".dccwwccwccwwccd.",
        ".dcccwccwccwcccd.",
        "..dccwwcwcwwccd..",
        "...dccwwwwwccd...",
        "....ddcccccdd....",
        ".....dwwwwwd.....",
        ".....d.....d.....",
        "......d.y.d......",
        "......dyyyd......",
        ".....dyyyyyd.....",
        "......dbbbd......",
        "......ddddd......",
    ], dict(c=color, d="452446", w="ffe2ac", b="ab4953", y="ffac46"))
    if alert:
        out.rect(7, 3, 3, 7, "441939")
        out.rect(7, 11, 3, 2, "441939")
    return out


def render(state):
    global express
    if state.get("action") == "speed":
        express = not express
    night = state["dark"]
    rng = random.Random(state["space"])
    layers = [sky(night, rng), planet(night)]
    if night:
        layers += [layer(star(True), star(False), star(False), fps=1.5, tile=True)]
    layers += [clouds(night, rng), hills(night, rng, True), hills(night, rng, False),
               village(night, rng), layer(*(train(i) for i in range(5)), speed=43 if express else 16,
                                          fps=8, tile=True, y=16)]
    agents = state["agents"][:8]
    for i, agent in enumerate(agents or [{}]):
        color = ["ea5164", "6e7cdb", "18aa9c", "dc8b2a"][i % 4]
        layers.append(layer(balloon(color, agent.get("attention")), anchor=0.16 + 0.38*i/max(1, len(agents)-1),
                            x=-8, y=rng.randint(3, 9), bob=2, period=rng.uniform(3, 6)))
    colors = (dict(base="1b1830", chrome="2a2344", border="473862", hover="42365e",
                   selected="513f72", text="f5efff", muted="b7acce", accent="ffc480", blue="f99e75")
              if night else dict(base="fffcf6", chrome="f4ede2", border="dfd3c3", hover="ece1ce",
                                 selected="ffdcbb", text="382944", muted="675c75", accent="873351", blue="b24b3b"))
    return scene(*layers, colors=colors, label=f"Skyport · {len(agents)} " + ("agent" if len(agents) == 1 else "agents"),
                 buttons=[{"id": "speed", "title": "Scenic route" if express else "Express train"}])
