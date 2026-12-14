# 08 · Live appearance

The default is IntelliJ Light. System mode follows the Mac. Settings stores the style independently from System, Light or Dark mode. An appearance observer responds to a system change. A single observable palette supplies the title bar, tabs, lists, editor and Ghostty. VS Code uses square edges, divided tabs, a top selection rule and its own palettes. The diff preserves its review colors in both modes.

```mermaid
flowchart LR
    Settings --> Style
    Settings --> Mode
    System[macOS appearance] --> Mode
    Style --> Palette
    Mode --> Palette
    Palette --> SwiftUI
    Palette --> AppKit[Editor and gutter]
    Palette --> Base[Generated terminal colors]
    Base --> User[User terminal.conf overrides]
    User --> Ghostty[Update existing surfaces]
```

Only hex colors go into the generated Ghostty file in the private workspace folder. User configuration loads last. Reload the existing app configuration and update its color scheme in place. Keep the editor's storage and undo manager alive while replacing temporary syntax attributes. External applications, web content and terminal programs using explicit RGB values can choose their own colors.

On the QA Mac, switching between IntelliJ and VS Code in both light and dark modes preserved the terminal PID. Test output included ANSI green, 256-color violet, RGB orange and Cargo output next to Rust source. Changing appearance preserved an unsaved edit. Verified Tab on two selected lines against the recovery draft, then Shift-Tab, Undo and Redo against the original file.

## Scripted scenes

The [theme API](../themes.md) uses a long-lived CPython process in isolated mode. We evaluated [embedding RustPython](https://docs.rs/rustpython/latest/rustpython/). The project already needs Python for session recovery and project workers. Reusing the same interpreter avoids shipping a second Python implementation and lets a stalled theme terminate independently of AppKit, Ghostty and workspace persistence. Isolated mode suppresses user startup imports. It does not restrict filesystem or network access.

```mermaid
sequenceDiagram
    participant App as Workspace
    participant Python as Trusted script
    participant Native as SwiftUI Canvas
    App->>Python: Change in space, agents, appearance or action
    Python-->>App: Palette, pixel layers and controls
    App->>Native: Decode sprite frames once
    loop Visible and motion enabled
        Native->>Native: Draw at the current time
    end
    Native->>App: Click a theme action
```

The runner coalesces state changes while a reply is outstanding. It checks a 2 MiB message limit, sprite dimensions and response time. Animated scenes suspend while the window is occluded. Reduce Motion freezes animation. The bundled Skyport script draws the rail line, balloon, sky, buildings and train in code. Run `python3 tests/themes.py` to check frame buffers, action state, a palette-only theme and script replacement after selection.
