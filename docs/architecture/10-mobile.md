# 10 · Pairing a phone

YAM Mobile is an iOS 17+ SwiftUI client for shared workspace panels. The Mac already owns the SSH connections and the Ghostty surfaces. Sharing a terminal therefore requires no service on an SSH host and no SSH keys on the phone.

```mermaid
sequenceDiagram
    actor Owner
    participant Mac
    participant Phone
    participant Terminal
    Owner->>Mac: Choose network, scope and input permissions
    Mac-->>Owner: Private QR with address, port and random key
    Owner->>Phone: Scan QR
    Phone->>Mac: Authenticate using TLS PSK
    loop While foregrounded
        Phone->>Mac: Refresh selected pane
        Mac->>Terminal: Read authorized viewport
        Mac-->>Phone: Titles, alerts and selected panel text or preview
    end
    opt Owner grants input
        Phone->>Mac: Send one line
        Mac->>Terminal: Paste and press Return
    end
    Owner->>Mac: Stop sharing
    Mac--xPhone: Close sockets and discard key
```

## Scope

The Mac listens only on the selected IPv4 address. The picker offers active private Ethernet and Wi-Fi addresses, loopback for Simulator when `YAM_SHOW_IOS_SIMULATOR=1` and active utun addresses in 100.64.0.0/10. Check the latter against [Tailscale](https://tailscale.com/docs/reference/troubleshooting/network-configuration/cgnat-conflicts) because another VPN may use the same address range. A tunnel requires explicit selection. At startup the server rechecks the address and refuses wildcard or stale selections. Keep the Mac awake and allow the phone to connect under the tailnet policy. The pairing code includes the allocated TCP port. Do not forward ports on your router. Manual Start creates a fresh 256-bit key. By default the Mac saves the grant and endpoint in its Keychain for relaunch. Quit closes sockets. A relaunch waits for the same address and reuses the port and key. Stop Sharing or removing the last selected panel revokes the grant. The App Store configuration checks the directly attached Wi-Fi subnet on each attempt. Anyone with the code can read all shared panels and, when input is enabled, execute arbitrary commands as the user on those hosts. Only enable sharing on a trusted network. Protect the code like a password. Avoid pasting it through clipboard managers or saving screenshots of it.

The [Network framework](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol) handles TLS 1.2 with the PSK AES-128-GCM SHA-256 suite. Both peers check the negotiated suite. There is no forward secrecy in this suite. A single invitation is shared by up to four connected clients. Stop and restart sharing to rotate it. The phone stores a successfully authenticated pairing in the [device-only Keychain](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly). Unpair Mac removes it on that device. Unpair and Reset App also restores the introduction and System appearance. Network access is subject to [local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

The client polls in the foreground, with one outstanding request at a time. Reconnect never replays a command. Terminal mirroring requests a frame from the selected Ghostty layer (up to 2,048 pixels and 104 KiB). It preserves ANSI and truecolor output, cursors and cell placement. Native scrolling uses styled terminal history on supported hosts. Older clients can use viewport text. Modifiers apply to a single key. Remote strokes are limited to the terminal key list and sent directly to the terminal. The host checks the same permissions for paste, keys and line submission. New sessions default to all spaces and future panels, including input and focus changes. The first session requires explicit setup. Disabling Share all spaces freezes membership. Uncheck panels to remove access. Turning off input also disables Mac focus changes.

For native text the Mac reads up to 32 KiB of the selected terminal’s tmux history, joining soft wraps and retaining ANSI colors. `MobileTerminalText` stacks recognized Claude welcome columns and removes large Codex logo art. It also closes the gaps in right-aligned Claude, Codex and Pi status lines. Incomplete or unfamiliar boxes pass through unchanged. The same formatter runs when mobile build 21 or later redraws text from an older Mac. Applying it twice leaves recognized output unchanged. From mobile build 22, agent text drawn directly over the terminal background adapts low-contrast foreground colors to the active phone appearance. Explicit cell backgrounds and inverse video retain their original colors. **Mirror Mac Terminal** preserves the desktop grid for applications that depend on cursor placement. Neither mode resizes the terminal.

The sharing boundary is the selected panel’s screen and history. The Mac does not search project folders for agent conversation logs. A future conversation view would need explicit permission to share that data, a validated session ID for the current panel and a fallback to the terminal whenever the ID is ambiguous or a prompt requires interaction.

The editor sends up to 32 KiB of its buffer, including unsaved changes. Review sends a text excerpt of the active patch. A requested browser preview uses WebKit’s per-view snapshot. An attached app provides its latest displayed frame while visible. The Mac scales app and browser previews to at most 1,280 pixels on the longer edge and limits each JPEG to 104 KiB. No other desktop pixels are captured for the phone. These panels are view-only. If a preview is unavailable, bring the panel into view on the Mac. Alerts are visible while connected. There is no cloud relay or background push service.

## Recovering the connection

Each reply has a 256 KiB wire limit. If a reply is too large, the Mac shortens sidebar labels and keeps a larger allowance for alerts on the two most recently requested panels. This lets a wide display alternate between previews without collapsing either open message. The server remembers panel IDs and size limits only. It checks the current sharing scope and reads the current text on every request.

In a compact reply, each open alert can use up to 32 KiB. If the encoded reply still exceeds the limit, the Mac reduces that allowance before dropping any rows. It keeps the same allowance between full previews and unchanged frames for the pair. Truncated messages end with an ellipsis. Read the original on the Mac. If even short labels exceed the budget, the Mac keeps the first rows and the recent panels in workspace order, then suggests narrowing the sharing scope. All panels return when their count fits that reduced limit or a new connection fits the normal limit.

Only a size rejection before the first network write permits re-encoding. The server handles the input request once. The 101-panel loopback test with long Unicode alerts and a 104 KiB frame reduced the encoded reply from 299,748 to 177,448 bytes. All IDs and the image survived. A separate 2,001-panel fixture exercises the last-resort limit and verifies the requested pair survives, subsequent requests work, and no input is repeated.

A temporary interruption starts a visible countdown between attempts. **Retry Now** cancels the wait and opens a fresh connection with the saved code. A new sharing session on the Mac always requires a new code. Choose **Use New Pairing Code** on the phone to replace it directly. Changing pairings clears drafts and selection. The phone updates its Keychain item after authentication succeeds. Unpair deletes the item. An interrupted input request is never replayed.

## Responsive previews

The phone waits 800 ms after refreshing one panel, 400 ms between alternating panels or 1.6 seconds when the list is empty. Input, panel changes and the terminal mirror toggle interrupt the wait. A request already in flight finishes before the next one starts. ImageIO decompresses new previews off the main thread. A cancelled task cannot replace a newer frame.

On a wide screen the app compares the visible area of both frames in columns and rows. Two wide desktop panels can fill a stacked layout, while tall panels, text and compact keyboard layouts keep columns. Tap a header to focus that panel. A single toolbar spans the work area and sends input only to the selected terminal. The layout picker in Settings overrides the automatic choice where there is room.

A refresh can include the SHA-256 digest of the last JPEG held for that panel. When it matches, the Mac sends updated panel and activity metadata with a reuse flag. Dropping a buffer clears its digest. The app requests full frames from older hosts. A loopback test covers eviction, re-selection and reconnect. In the fixed single-panel test a 104 KiB image took 142,231 bytes of JSON on the first frame and 246 on the unchanged reply. This measures payload size, excluding transport overhead. The Mac still captures and encodes each requested frame.

## One selection across widths

Clearing search or turning off the alerts filter reveals the active row again. Changing filters only changes the sidebar. The input target follows an explicit panel selection.

The client resolves the selected panel once per layout pass and filters by its space ID. The sidebar scrolls to the selection unless a search, alert filter or compact layout takes priority. With enough room, search stays above the scrollable panel list and Agents stays below it. An alert gets two lines in each panel. Tap it to read or select the delivered message. The Mac may shorten that message to fit the transport limit.

The Mac shares stable space IDs with each authorized pane. A single project mark component supplies colors and initials on both platforms. On older hosts the phone groups by name. The selected ID lives in the session and drafts stay in memory by pane ID. The transport discards late output for a different selection. It checks the input target at enqueue time, and the Mac checks it again before typing and before sending Return.

| Available width | Workspace |
| --- | --- |
| Under 520 pt | The selected panel fills the display. Open Spaces for alerts and other terminals. |
| 520–747 pt | A horizontal terminal strip appears when height permits and several terminals are shared. |
| 748 pt or wider | Two shared panels in the same space can appear side by side. The grouped Spaces sidebar opens alongside a single panel, and alongside two panels from 810 pt. Tap the sidebar button to hide or restore it. The collapsible Agents list stays at the bottom. Large accessibility text retains the single-column view. |

The foreground client alternates two read requests on the same authenticated connection when comparing panels. Only the selected panel accepts input. Both IDs are checked against the current authorized list and revoked text is removed. When a panel leaves the layout its output is dropped. Drafts remain separate by panel ID.

An initial connection selects the first pane requesting attention, or the first shared panel. A new alert cannot move input focus. If the connection drops, remove text and previews and show retry status. Retain only the selection ID until a fresh response confirms access. The sender never silently targets a different pane.

The Mac includes the built-in style, resolved light or dark appearance and pane symbols with refreshes. iOS draws from the same Swift palette as the desktop. The phone follows its own system appearance unless Light or Dark is explicitly selected. The gear menu holds appearance and help, leaving the host label to indicate connectivity. No scripts or theme paths cross the link. Older replies fall back to IntelliJ Light and terminal icons.

For Duo, use the [iOS 27.1 or newer SDK](https://developer.apple.com/iphone-duo/prepare/). A build with an older SDK opened in a narrow compatibility window on the inner display.

## Verification

A synthetic read from a separate Linux device over Tailscale negotiated the expected TLS suite and returned the selected test pane. The same listener rejected connections via localhost and the Mac’s Wi-Fi address. The test sent no real terminal text. A physical phone changing from Wi-Fi to cellular remains untested.

In iOS 26.5 Simulator, Vision decoded a real QA pairing image locally. Only the selected terminal appeared. Switching on input exposed the keyboard controls. A test command entered on the phone echoed back from the Mac's tmux session. After reinstalling the app the Keychain restored the connection. A new alert showed up in both appearances. Stop Sharing cleared the output and switched to a retry screen. The separate transport tests cover wrong credentials, multi-record Unicode replies and a revoked connection. Physical camera scanning and Wi-Fi are unverified.

Also tested adaptive layout with a synthetic loopback listener on iOS 26.5. Checked iPhone 17 Pro and rendered the native views in 466 × 678, 626 × 890 and 890 × 626 point frames on an iPad simulator. A draft remained in its own pane after switching to a view-only terminal and back. Submitting it echoed the expected ID on the listener. Stopping the server cleared content and showed retry time. The size checks cannot verify a physical [iPhone Duo layout transition](https://developer.apple.com/iphone-duo/prepare/) or camera cutouts. Retest with the current device SDK and hardware before shipping.

The wide layout keeps both panels visible and routes input to the one with focus. A loopback test verified that switching focus sends input to the selected session. The gear offers System, Light and Dark. System uses the device appearance even if the Mac has a different preference. The two-panel view was captured under both device appearances.

In a separate test, two simulator clients connected to the same Mac over loopback. The folded, portrait and wide layouts displayed live terminal output. Revoking the active Codex pane cleared its output, explained the change and selected another shared terminal. Sharing it again restored the agent alert. The film uses a rendered phone, animated taps and the app’s native views in Simulator with example sessions. It shows the switch from Interview Prep to Soundstage and the move from Audio engine to Mix review. Device registration, development signing and installation on an iPhone Duo passed. The physical fold transition and QR pairing are still unverified. Compare the full [light](../gallery/mobile-light.png) and [dark](../gallery/mobile-dark.png) screenshots without the device frame.

Run `python3 tests/mobile_ui.py` for a native iPad check against an encrypted loopback host. The test supplies synthetic images and oversized metadata, uses a temporary simulator with a separate bundle ID and verifies that an app reset survives another launch. Run the loopback tests in the root README for transport and input coverage. To check the app, select an iPhone in Xcode and use **This Mac · iOS Simulator** in the desktop settings. The simulator has no camera. In debug simulator builds only, an automated test can substitute a decoded loopback QR payload in the app container's temporary file `test-pairing`. The app removes it on startup. Never put a real pairing in source control.
