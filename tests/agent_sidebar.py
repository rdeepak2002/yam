"""Opt-in Mac regression for the desktop Agents list.

Run python3 tests/agent_sidebar.py dist/YAM.app with PyObjC and Accessibility.
Use --battle-only to check native Claude detection and the battle without sending mouse events.
Only the isolated YAM process receives mouse events. The foreground processes
are inert local fixtures so the test never sends an agent prompt.
"""
import argparse
import json
from pathlib import Path
import shlex
import subprocess
import tempfile
import time

import AppKit
import ApplicationServices as ax
import Quartz as cg

from editor_review import attribute, descendants
from terminal_focus import desktop, wait_for


def geometry(item, key):
    value = attribute(item, key)
    return ax.AXValueGetValue(value, ax.AXValueGetType(value), None)[1]


def check(app, root, themed, battle_only=False):
    theme = dict(appearance="Dark" if themed else "Light", style="IntelliJ")
    if themed:
        theme.update(autoUpdate=False, useCustom=True, script=dict(
            path="builtin:whisker-quest", digest="", publisher=dict(
                repository="rdeepak2002/yam-whisker-quest",
                publicKey="nwOjE2tqAR0YI2xePJAFuPpN3M3Rupn+JSjkxrzfL5k=")))
    # Old layouts have no height preference.
    layout = dict(frame="", sidebar="Spaces", width=222, collapsed=[])
    row = 60 if themed else 48
    pair = row * 2 + 2
    manual = pair + 164
    for launch in range(1 if battle_only else 2):
        home = root / f"workspace-{themed}-{launch}"
        with desktop(app, home, theme=theme, layout=layout) as yam:
            application = ax.AXUIElementCreateApplication(yam.pid)
            window = wait_for(lambda: attribute(application, "Windows"), "test window")[0]

            def find(prefix):
                return next((item for item in descendants(window)
                             if (attribute(item, "Description") or "").startswith(prefix)), None)

            def header():
                return find("Agents,")

            def handle():
                return find("Agents height")

            def height():
                button = header()
                if not button or not handle():
                    return None
                bottom = geometry(window, "Position").y + geometry(window, "Size").height
                return bottom - 7 - geometry(button, "Position").y - geometry(button, "Size").height

            def expect(points):
                try:
                    wait_for(lambda: height() == points, f"{points} points")
                except AssertionError:
                    print("Observed height", height(), flush=True)
                    raise

            def saved_height():
                return json.loads((home / "settings.json").read_text())["layout"].get("agentListHeight")

            def gesture(dy=0, clicks=1, release=True):
                yam.require_foreground()
                grip = wait_for(handle, "resizable Agents list")
                pos, size = geometry(grip, "Position"), geometry(grip, "Size")
                assert attribute(grip, "Role") == "AXSlider"
                assert pos.y + size.height == geometry(header(), "Position").y
                x, y = pos.x + size.width / 2, pos.y + size.height / 2

                number = next(w["kCGWindowNumber"] for w in cg.CGWindowListCopyWindowInfo(1, 0)
                              if w["kCGWindowOwnerPID"] == yam.pid and w["kCGWindowLayer"] == 0)

                # An NSEvent with this specific window number, sent only to
                # the test PID. Convert from AX screen to event coordinates.
                origin = geometry(window, "Position")
                x -= origin.x
                y = AppKit.NSScreen.screens()[0].frame().size.height - y + origin.y

                def mouse(kind, offset):
                    event = AppKit.NSEvent.mouseEventWithType_location_modifierFlags_timestamp_windowNumber_context_eventNumber_clickCount_pressure_(
                        kind, (x, y - offset), 0, time.monotonic(), number, None, 1, clicks, 1)
                    cg.CGEventPostToPid(yam.pid, event.CGEvent())
                    time.sleep(.012)

                mouse(cg.kCGEventLeftMouseDown, 0)
                if dy:
                    for step in range(1, 5):
                        mouse(cg.kCGEventLeftMouseDragged, step * dy / 4)
                if release:
                    mouse(cg.kCGEventLeftMouseUp, dy)

            def press(button):
                assert ax.AXUIElementPerformAction(button, "AXPress") == 0
                time.sleep(.12)

            panes = set()

            def agent(name):
                pane = yam("tab", "command", "--value", "exec " + shlex.quote(str(root / name)))
                panes.add(pane)
                return pane

            def close(pane):
                yam("close", pane)
                panes.remove(pane)
                folder = Path.home() / (".yam-session-" + pane)
                wait_for(lambda: not folder.exists(), "fixture session cleanup", timeout=12)


            def exercise():
                assert not handle()
                first = agent("claude.exe" if themed else "claude")
                expect(manual if launch else row)
                if themed:
                    wait_for(lambda: find("Claude Code, Working"), "active native Claude", 12)
                    def battle():
                        return any((attribute(item, "Value") or "").startswith("BATTLE")
                                   for item in descendants(window) if attribute(item, "Role") == "AXStaticText")

                    wait_for(battle, "Whisker Quest battle log", 12)
                    print("Native Claude registered as working and entered battle.", flush=True)
                    if battle_only:
                        return
                second = agent("codex")
                expect(manual if launch else pair)
                print("Restored" if launch else "Initial", theme["appearance"], height(), flush=True)
                if launch:
                    gesture(clicks=2)
                    expect(pair)
                    wait_for(lambda: saved_height() is None, "saved automatic fit")
                    close(second)
                    expect(row)
                    close(first)
                    wait_for(lambda: not handle(), "empty agent list")
                    return
                top = geometry(header(), "Position").y + geometry(header(), "Size").height
                for index, title in enumerate(["Claude Code,", "Codex,"]):
                    card = wait_for(lambda: find(title), title)
                    assert geometry(card, "Position").y == top + index * (row + 2)
                    assert geometry(card, "Size").height == row
                gesture()
                time.sleep(.3)
                assert saved_height() is None
                assert ax.AXUIElementPerformAction(handle(), "AXIncrement") == 0
                wait_for(lambda: (height() or 0) > pair, "accessible increment")
                gesture(clicks=2)
                expect(pair)
                gesture(-164)
                expect(manual)
                wait_for(lambda: saved_height() == manual, "saved manual height")
                press(header())
                assert not handle()
                press(header())
                expect(manual)
                toggle = find("Toggle Spaces")
                press(toggle)
                assert not header()
                press(toggle)
                expect(manual)

                original = geometry(window, "Size")

                def resize(h):
                    value = ax.AXValueCreate(ax.kAXValueCGSizeType, (original.width, h))
                    assert ax.AXUIElementSetAttributeValue(window, "AXSize", value) == 0

                resize(460)
                wait_for(lambda: row <= (height() or 0) < manual, "short window")
                time.sleep(.38)
                assert saved_height() == manual
                resize(original.height)
                expect(manual)

                gesture(500)
                expect(row)
                gesture(-1200)
                wait_for(lambda: (height() or 0) > manual, "maximum height")
                spaces = next(item for item in descendants(window)
                              if attribute(item, "Role") == "AXScrollArea"
                              and geometry(item, "Position").x == geometry(header(), "Position").x)
                assert geometry(spaces, "Size").height == 96
                gesture(clicks=2)
                expect(pair)
                gesture(-36, release=False)
                time.sleep(.35)
                expect(pair + 36)
                gesture(36)
                expect(pair)
                gesture(clicks=2)
                for name in ("pi", "claude", "codex", "gemini"):
                    agent(name)
                expect(4 * row + 6)
                wait_for(lambda: find("Agents, 6"), "six agents")
                scroll = next(item for item in descendants(window)
                              if attribute(item, "Role") == "AXScrollArea"
                              and geometry(item, "Size").height == height())
                bar = wait_for(lambda: attribute(scroll, "VerticalScrollBar"), "scroll bar")
                assert ax.AXUIElementSetAttributeValue(bar, "AXValue", 1.0) == 0

                def last_visible():
                    last = find("Gemini,")
                    if not last:
                        return False
                    distance = geometry(last, "Position").y - geometry(scroll, "Position").y
                    return 0 <= distance <= geometry(scroll, "Size").height - row

                wait_for(last_visible, "scroll to the entire last agent")
                gesture(height() - manual)
                expect(manual)
                wait_for(lambda: saved_height() == manual, "persistent height")

            button = wait_for(header, "Agents header")
            was_collapsed = attribute(button, "Help") == "Show agent activity"
            try:
                if was_collapsed:
                    press(button)
                exercise()
                layout = json.loads((home / "settings.json").read_text())["layout"]
            finally:
                button = header()
                if button and (attribute(button, "Help") == "Show agent activity") != was_collapsed:
                    press(button)
                # YAM normally keeps terminal servers alive across restarts.
                # Close these panels while the test controller can reap them.
                for pane in list(panes):
                    close(pane)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("app", type=Path)
    parser.add_argument("--battle-only", action="store_true")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        # The activity observer recognizes executable names on each pane's tty.
        subprocess.run(["xcrun", "clang", "-x", "c", "-", "-o", root / "claude"],
                       input="#include <unistd.h>\nint main(void) { pause(); }", text=True, check=True)
        for name in ("codex", "pi", "gemini"):
            (root / name).hardlink_to(root / "claude")
        subprocess.run(["xcrun", "clang", "-x", "c", "-", "-o", root / "claude.exe"],
                       input=r"""
#include <stdio.h>
#include <unistd.h>
int main(void) {
    puts("✻ Moonwalking… (39s · ↓ 3.3k tokens)\n❯\n▶▶ auto mode on (shift+tab to cycle) · esc to interrupt");
    fflush(stdout);
    pause();
}
""", text=True, check=True)
        check(args.app.resolve(), root, True, args.battle_only)
        if not args.battle_only:
            check(args.app.resolve(), root, False)
            print("Agents drag, clamp, collapse, empty, overflow, reset and restore passed.")
