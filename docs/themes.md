# Python themes

**Settings → Appearance → Skyport** runs the [included example](../themes/skyport.py). Click **Express train** to change its speed. Each space has its own landscape. An empty space gets a sightseeing balloon. With agents running, up to eight balloons represent individual agents. An exclamation mark signals an attention request.

**Choose Script…** runs a local Python file as your account. Only use code you trust. Scripts can read files, start commands, use the network and invoke `yam`. YAM checks the selected script's SHA-256 digest at startup. Choose it again to accept a change. The check does not cover imported modules or provide a sandbox. **Off** returns to your base theme. Choose an IntelliJ or VS Code card to reset a script and change the base.

## A complete example

Save this as `signal.py` and choose it in Appearance. The bar follows the active space. The button changes speed without restarting the script.

```python
from yam_theme import Sprite, layer, scene

speed = 12

def render(state):
    global speed
    if state.get("action") == "toggle":
        speed = 4 if speed == 12 else 12
    waiting = any(agent["attention"] for agent in state["agents"])
    color = "e99b41" if waiting else "358be8"
    tile = Sprite(32, 8)
    tile.rect(0, 3, 12, 2, color)
    return scene(layer(tile, tile=True, speed=speed),
                 height=24, scale=3, placement="bottom",
                 colors={"blue": color},
                 label="Waiting for input" if waiting else "Signal",
                 buttons=[{"id": "toggle", "title": "Change speed"}])
```

## API

- Implement `render(state)`. YAM calls it when focus, space, tab or pane count, agent status or light mode changes. `state` includes `space`, `tab` and `focus` IDs, integer `tabs` and `panes`, boolean `dark` and the active space's `agents`. Each agent has `id`, detected `name` and boolean `attention`. Button clicks add `action`. Ordinary refreshes omit it. State is per script process and lasts until you switch themes or quit.
- Use `Sprite(width, height)` for an initially transparent grid. `rect(x, y, width, height, color)` clips to the grid. `stamp(x, y, rows, palette)` maps characters in strings to six-digit RGB values. Unmapped characters remain unchanged. Coordinates start at the top left.
- Pass one or more equal-size frames to `layer(*frames, x=0, y=0, anchor=0, speed=0, bob=0, period=3, fps=5, tile=False)`. Anchor is a fraction of the available width. Offsets, vertical amplitude and horizontal speed use sprite pixels and seconds. Tile for continuous horizontal motion. Layers draw back to front.
- `scene(*layers, height=96, scale=2, placement="top", colors={}, syntax=[], ansi=[], buttons=[], label="")` sets the height in points, scale, top or bottom placement, controls and accessible name. Use height zero for a palette only. Honor the Mac's Reduce Motion preference by relying on native animation.
- Override any of `base chrome border hover selected blue accent text muted green amber`. Supply six syntax colors in comment, string, keyword, number, type and callable order. Supply 16 ANSI colors in terminal index order. Explicit Ghostty configuration takes precedence.
- Keep the script under 1 MiB and its serialized scene under 2 MiB. Limit scenes to 64 layers, 48 frames per layer, five buttons and 200 points of height. The worker stops after five seconds without a reply. Errors appear under Appearance. Use the built-in theme to recover.

The Python process receives no terminal output, environment dumps, clipboard samples or screen captures in its event payload. The app runs trusted scripts under the same permissions as its user. See [the architecture decision](architecture/08-appearance.md).
