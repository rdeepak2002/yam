# 08 · Live appearance

The default is IntelliJ Light. System mode follows the Mac. Choose one of IntelliJ, VS Code or Custom. The app remembers the last custom source while a built-in style is active. A script may override System, Light or Dark. An appearance observer responds to a system change. A single observable palette supplies the title bar, tabs, lists, editor and Ghostty. VS Code uses square edges, divided tabs, a top selection rule and its own palettes. The diff preserves its review colors in both modes.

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

The generated Ghostty file in the private workspace folder includes hex colors, validated font names and background opacity. User configuration loads last. Reload the existing app configuration and update its color scheme in place. Keep the editor's storage and undo manager alive while replacing temporary syntax attributes. External applications, web content and terminal programs using explicit RGB values can choose their own colors.

On the QA Mac, switching between IntelliJ and VS Code in both light and dark modes preserved the terminal PID. Test output included ANSI green, 256-color violet, RGB orange and Cargo output next to Rust source. Changing appearance preserved an unsaved edit. Verified Tab on two selected lines against the recovery draft, then Shift-Tab, Undo and Redo against the original file.

## Scripted scenes

The [theme API](../themes.md) uses a long-lived CPython process in isolated mode. We evaluated [embedding RustPython](https://docs.rs/rustpython/latest/rustpython/). The project already needs Python for session recovery and project workers. Reusing the same interpreter avoids shipping a second Python implementation and lets a stalled theme terminate independently of AppKit, Ghostty and workspace persistence. Interpreter choice alone provides no security boundary. The child opens the pinned bytes, verifies the digest, enters a deny-by-default macOS sandbox, then interprets an allowlist of drawing expressions. If the sandbox fails, rendering stops. The application owns GitHub access.

```mermaid
sequenceDiagram
    participant App as Workspace
    participant Python as Isolated drawing host
    participant Native as SwiftUI Canvas
    App->>Python: Change in space, agents, appearance or action
    Python-->>App: Palette, pixel layers and controls
    App->>Native: Decode sprite frames once
    loop Visible and motion enabled
        Native->>Native: Draw at the current time
    end
    Native->>App: Click a theme action
```

The runner coalesces state changes while a reply is outstanding. It checks a 6 MiB message limit, sprite dimensions and response time. Animated scenes suspend while the window is occluded. Reduce Motion freezes animation. The theme host evaluates only allowed syntax. Arbitrary Python scripts from early previews need porting.

```mermaid
flowchart LR
    Bundle[Bundled or imported package] --> Check
    Cache[Last working update] --> Check
    Check{Pinned signature and repository} --> Active[Start best valid version]
    Active -->|Update or opt-in startup check| Fetch[Ephemeral GitHub request]
    Fetch --> New{Valid and newer?}
    New -->|Yes| Render[Try first scene]
    Render -->|Success| Cache
    Render -->|Failure| Active
    New -->|No| Keep[Keep current version]
```

A conditional request uses the cached ETag only if the local digest matches. On a first install show the repository and signing key. Auto-update defaults to off. The script can request a fixed appearance, single-frame wallpaper, pane badges and installed fonts. Only the host classifies visible terminal work. A theme gets activity categories and opaque IDs.

Whisker Quest pins the author’s public key in the binary. Other publishers require explicit first-use acceptance. Verify exactly the payload bytes passed to the worker. Restrict the URL to the public raw GitHub host, disallow redirects, cap the response and keep the last working version during outages. Publisher signatures address authenticity. A malicious theme can still draw deceptive colors or imagery. Use only authors you trust.

Run `python3 tests/themes.py` after building. It exercises signatures, activation of multiple agent sprites, stable backgrounds, visible gauges, beams and victory, script replacement, and separate language and OS denials. Add `--online` to compare the GitHub package to the test input and check repeat downloads. Set `YAM_TEST_THEME` to an updated signed package when the publisher advances main.
