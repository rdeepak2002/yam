# YAM Mobile review guide

YAM Mobile is a native iOS and iPadOS terminal companion. The user owns the Mac and explicitly chooses which terminals to share. The app has no service login, subscriptions, code downloads, ad tracking or remote desktop video. It displays terminal text. Shell execution, agent processes and SSH access stay on the paired Mac or its configured hosts.

## Try the client without a Mac

1. On first launch, use **Continue** to tour the app. Choose **Try Offline Demo** from any page or the pairing screen. The offline label stays visible. The same native Spaces, terminal, input and appearance controls are used as in a paired session.
2. Choose Mix review. Press Down, then Return. The example displays the limiter change. Send `test` or `diff`. Other text shows help. Nothing executes on the device.
3. Select Preview server and confirm that it has no input controls. Rotate an iPad. Check the two Soundstage panels side by side. Type a draft in one, focus the other and confirm each retains its own text. Expand and restore the pair. Switch the gear menu between System, Light and Dark. Choose **Exit Demo** to return to the screen you started on. On the tour, tap **Skip** or continue to **Pair with a Mac**.

## Test the live connection

Use the [Mac setup guide](mobile.html) and a dedicated, empty test workspace. No production credentials are needed. Include a compatible Mac build and a pairing walkthrough with the submission. Pairing keys must be generated for the test session. A public or static QR would grant access to a real machine. Disable input first. Try a view-only terminal, then enable input, run a benign command, disable input and stop sharing. Check reconnection and re-pairing.

## Before submitting

- Test camera consent, paste, denied permissions, VoiceOver, large type, suspend and resume, local networking, VPN changes and rotation on physical devices. Supply accurate device screenshots, a signing team, privacy and support URLs, export compliance answers and a review contact.
- Describe Tailscale explicitly to App Review. Ask whether guideline 4.2.7 applies to terminal control and panel previews. If Apple requires LAN-only operation, resolve that requirement before distributing through the store.
- The demo is an offline tutorial. It cannot demonstrate a live handshake by itself. Supply any extra access or hardware Apple requests and obtain prior approval if relying on a demo in place of required account access. See [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/), especially 2.1, 4.2.7 and 5.1. No App Store approval has been obtained.
