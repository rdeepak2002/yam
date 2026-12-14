# 08 · Live appearance

The default IntelliJ style follows the Mac. Settings stores the style independently from System, Light or Dark mode. An appearance observer responds to a system change. A single observable palette supplies the title bar, tabs, lists, editor and Ghostty. VS Code uses square edges, divided tabs, a top selection rule and its own palettes. The diff preserves its review colors in both modes.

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
