# 10 · Pairing a phone

YAM Mobile is an iOS 17+ SwiftUI client for terminal and agent panes. The Mac already owns the SSH connections and the Ghostty surfaces. Sharing a terminal therefore requires no service on an SSH host and no SSH keys on the phone.

```mermaid
sequenceDiagram
    actor Owner
    participant Mac
    participant Phone
    participant Terminal
    Owner->>Mac: Choose interface and terminals
    Mac-->>Owner: Private QR with address, port and random key
    Owner->>Phone: Scan QR
    Phone->>Mac: Authenticate using TLS PSK
    loop While foregrounded
        Phone->>Mac: Refresh selected pane
        Mac->>Terminal: Read authorized viewport
        Mac-->>Phone: Titles, alerts and selected terminal text
    end
    opt Owner grants input
        Phone->>Mac: Send one line
        Mac->>Terminal: Paste and press Return
    end
    Owner->>Mac: Stop sharing
    Mac--xPhone: Close sockets and discard key
```

## Scope

The Mac listens on one chosen private IPv4 address or loopback. It creates a fresh 256-bit key each time sharing starts. The session ends on Stop Sharing, removing the last terminal or quitting YAM. Anyone with the code can read all selected terminal text and, when input is enabled, execute arbitrary commands as the user on those hosts. Only enable sharing on a trusted network. Protect the code like a password. Avoid pasting it through clipboard managers or saving screenshots of it.

The [Network framework](https://developer.apple.com/documentation/network/building-a-custom-peer-to-peer-protocol) handles TLS 1.2 with the PSK AES-128-GCM SHA-256 suite. Both peers check the negotiated suite. There is no forward secrecy in this suite. A single invitation is shared by up to four connected clients. Stop and restart sharing to rotate it. The phone stores a successfully authenticated pairing in the [device-only Keychain](https://developer.apple.com/documentation/security/ksecattraccessiblewhenunlockedthisdeviceonly). Forget Mac removes it on that phone. Network access is subject to [local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy).

The client polls in the foreground, with one outstanding request at a time. Reconnect never replays a command. Terminal text is a plain-text view of the most recent 32 KiB of the viewport. No screenshots, browser or editor contents are shared. Alerts are visible while connected. There is no cloud relay or background push service.

## Verification

In iOS 26.5 Simulator, Vision decoded a real QA pairing image locally. Only the selected terminal appeared. Switching on input exposed the keyboard controls. A test command entered on the phone echoed back from the Mac's tmux session. After reinstalling the app the Keychain restored the connection. A new alert showed up in both appearances. Stop Sharing cleared the output and switched to a retry screen. The separate transport tests cover wrong credentials, multi-record Unicode replies and a revoked connection. Physical camera scanning and Wi-Fi are unverified.

Run the loopback tests in the root README. To check the app, select an iPhone in Xcode and use **This Mac · iOS Simulator** in the desktop settings. The simulator has no camera. In debug simulator builds only, an automated test can substitute a decoded loopback QR payload in the app container's temporary file `test-pairing`. The app removes it on startup. Never put a real pairing in source control.
