# Custom themes

Choose **Settings → Appearance → Custom** to try [Whisker Quest](https://github.com/rdeepak2002/yam-whisker-quest). Each agent gets a cat. The visible tab sends up to four cats into battle. A completed turn brings treasure, a question wakes a cat and the party camps while idle. Switch spaces to change the landscape. Working agents charge attacks. Beams and counterattacks animate above a stationary background. The gauges represent battle progress. Choose IntelliJ or VS Code to suspend Custom. Your custom source stays available.

Choose **Add from GitHub…** and paste a public repository URL such as `https://github.com/rdeepak2002/yam-whisker-quest`. The same dialog offers local import for a `.py` file or a signed `.yam` package. Local scripts are pinned by SHA-256. Select a changed file again. Packages include a publisher key. Confirm the key with the author before subscribing. The key proves continuity of authorship after that first choice. It cannot vouch for the quality of a theme.

## A complete example

Save this as `signal.py` and choose it in Appearance. The bar follows the active space. The button changes speed without restarting the script.

```python
from yam_theme import Sprite, layer, scene, recall, remember

def render(state):
    speed = recall("speed", 12)
    if state.get("action") == "toggle":
        speed = 4 if speed == 12 else 12
        remember("speed", speed)
    waiting = False
    for agent in state["agents"]:
        if agent["attention"]:
            waiting = True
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

- Implement `render(state)`. YAM calls it when focus, space, tab or pane count, agent status or light mode changes. `state` includes `space`, `tab` and `focus` IDs, integer `tabs` and `panes`, boolean `dark` and the active space's `agents`. Each agent has `id`, detected `name` and boolean `attention`, `tab` and `activity`. Match `agent["tab"]` to `state["tab"]` to select the visible party. `spaceIndex` is the current zero-based order. Use `spaceSlot` for scenery that should survive reordering. A closed space frees its slot. `turn` advances during active work. The host samples open agent terminals about every 1.5 seconds. Activity hints include `idle`, `waiting`, `done`, `working`, `test`, `build`, `git`, `install`, `search`, `read`, `write`, `delete` and `web`. Treat them as cosmetic hints. Button clicks add `action`. Ordinary refreshes omit it. State is per script process and lasts until you switch themes or quit.
- Use `Sprite(width, height)` for an initially transparent grid. `rect(x, y, width, height, color)` clips to the grid. `stamp(x, y, rows, palette)` maps characters in strings to six-digit RGB values. Unmapped characters remain unchanged. Coordinates start at the top left.
- Pass one or more equal-size frames to `layer(*frames, x=0, y=0, anchor=0, speed=0, bob=0, period=3, fps=5, tile=False)`. Anchor is a fraction of the available width. Offsets, vertical amplitude and horizontal speed use sprite pixels and seconds. Tile for continuous horizontal motion. Layers draw back to front.
- `scene(*layers, height=96, scale=2, placement="top", colors={}, syntax=[], ansi=[], buttons=[], label="")` sets the height in points, scale, placement above the workspace (`top`), below the tabs beside the sidebar (`panels`) or at the bottom (`bottom`), controls and accessible name. Use height zero for a palette only. Honor the Mac's Reduce Motion preference by relying on native animation.
- Pass `appearance="auto"` to follow the user's mode or force `"light"` or `"dark"`. Whisker Quest forces dark. Use `wallpaper=sheet("landscape"), opacity=0.77` for a single-frame backdrop under the chrome. Opacity ranges from 0.35 through 1. External apps keep their own background.
- Set `font="Avenir"` or `monospace="Menlo"` to use installed fonts. YAM checks the font name and fixed pitch before use. A missing face falls back to the system font. Set `badges=[{"id": agent["id"], "title": "Reading", "icon": sheet("cat", 4)}]` to illustrate an agent. Pick a different strip for each activity when the scene updates. Use `space_badges` with a space ID for space art. Both groups accept up to 64 unique badges with still or animated art. Whisker Quest uses the bundled Galmuri9 face for its interface.
- Override any of `base chrome border hover selected blue accent text muted green amber`. Supply six syntax colors in comment, string, keyword, number, type and callable order. Supply 16 ANSI colors in terminal index order. Explicit Ghostty configuration takes precedence.
- Keep the script under 64 KiB and its serialized scene under 6 MiB. Limit scenes to 64 layers, 48 frames per layer, five buttons and 200 points of height. The worker stops after five seconds without a reply. Errors appear under Appearance. Use the built-in theme to recover.

## Language and isolation

Write a small subset of Python. Use plain assignments, lists, dictionaries, indexing, comparisons, arithmetic, `if`, and bounded `for` loops. Helpers include `len`, `range`, `min`, `max`, `abs`, `int`, `round`, `sin`, `cos`, `seed(text)`, list append and dictionary get. Store numbers, booleans and short strings between events with `remember(key, value)` and `recall(key, default)`. Each event gets 20,000 operations and loops can visit up to 256 items.

YAM parses Python syntax. Only supported drawing operations are evaluated. The language has no filesystem, network, process or arbitrary import functions. The host also enters a deny-by-default macOS sandbox before parsing source. Theme event data excludes command lines, terminal output, project paths and screen captures. Errors appear under Appearance. Switch to IntelliJ or VS Code to recover.

## Publish a theme

1. Copy [pack.py and Sign.swift](https://github.com/rdeepak2002/yam-whisker-quest) into a new project. Write `theme.py` and test it locally.
2. Optionally include frame strips in `.build/art`. The name `mochi-160-64-76.rgba` means 76 consecutive 160 × 64 premultiplied RGBA frames, with rows ordered from top to bottom. Use `sheet("mochi", 0, 4, fps=3)` just like a layer to loop the first four frames. The [example exporter](https://github.com/rdeepak2002/yam-whisker-quest/blob/main/Export.swift) illustrates the format.
3. Run `python3 pack.py owner/repository 1` on macOS. Back up your signing key outside Git. The signing tool keeps it under `~/Library/Application Support/YAM Theme Publisher`. Share the public key through a trusted channel.
4. Publish `theme.yam` in the repository root on GitHub’s main branch. Use a public repository with a name containing letters, digits, underscores or hyphens. Increase the integer release for each update. Import the package in Appearance to subscribe.

Choose **Update** to check for a newer release. **Auto-update on launch** is off by default. Enabling it checks GitHub when the theme starts. An ETag avoids repeating unchanged downloads. GitHub receives a request for that repository. No theme state is sent. The app verifies the repository, schema, signature, key and increasing release number, then accepts the new cache only after a scene renders successfully. The bundled Whisker Quest package or an imported local copy can start offline. Uncheck Auto-update to stop future launch checks. [Read the architecture decision](architecture/08-appearance.md).
