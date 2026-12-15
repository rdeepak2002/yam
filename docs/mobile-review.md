# YAM Mobile review guide

YAM Mobile is a native iOS and iPadOS companion for YAM on macOS. The owner starts sharing explicitly and can restrict the panels and input permissions. The default includes every current and future panel and allows input. The client renders selectable terminal history or mirrors terminal frames, shows read-only browser and app previews, and displays editor and diff excerpts. Shell execution, agent processes and SSH access stay on the paired Mac or its configured hosts. The client has no service login, subscriptions, code downloads or ad tracking.

## Try the client without a Mac

1. On first launch choose **Try Offline Demo**. The pairing screen also offers it in the toolbar menu. The offline label stays visible. The same native Spaces, terminal, input and appearance controls are used as in a paired session.
2. Choose Mix review. Press Down, then Return. The example displays the limiter change. Send `test` or `diff`. Other text shows help. Nothing executes on the device.
3. Select Preview server and confirm that it has no input controls. Rotate an iPad. Check the two Soundstage panels side by side. Type a draft in one, focus the other and confirm each retains its own text. Expand and restore the pair. Switch the gear menu between System, Light and Dark. Choose **Exit Demo** to return to the screen you started on. Choose **Connect to a Mac** for live setup.

## Test the live connection

Use the [Mac setup guide](mobile.html) and a dedicated, empty test workspace. No production credentials are needed. Include a compatible Mac build and a pairing walkthrough with the submission. Pairing keys must be generated for the test session. A public or static QR would grant access to a real machine. Disable input first. Try a view-only terminal, then enable input, run a benign command, disable input and stop sharing. Check that Retry Now starts a fresh attempt. Restart sharing and use **Use New Pairing Code** to scan the new invitation. Verify that **Unpair and Reset App** returns to the introduction.

## Build the App Store candidate

Archive with the App Store override. Keep the developer build with Tailscale separate.

```sh
xcodebuild -project ios/YAMMobile.xcodeproj -scheme YAMMobile -configuration Release \
  -destination 'generic/platform=iOS' -xcconfig ios/AppStore.xcconfig \
  -archivePath .build/YAMMobile.xcarchive archive
app=.build/YAMMobile.xcarchive/Products/Applications/YAMMobile.app
bash scripts/check-duo.sh "$app"
bash scripts/check-mobile-store.sh "$app"
```

The override requires a private Mac address on a directly attached Wi-Fi subnet, rechecks it after a network change and requires the Wi-Fi interface. The developer build retains Tailscale. Use the Mac you own. Confirm a saved VPN pairing cannot reconnect in the store build. CI compiles both variants without signing and checks packaged metadata. A distribution archive needs a team and provisioning profile.

## Before submitting

- Test camera consent, paste, denied permissions, VoiceOver, large type, suspend and resume, local networking, VPN changes and rotation on physical devices. Supply accurate device screenshots, a signing team, privacy and support URLs, export compliance answers and a review contact.
- Explain the user-owned Mac, local connection and selectable terminal UI to App Review. Review every panel type against 4.2.7, including the Mac’s SSH support. Confirm the age rating, attachment handling, customer support, privacy disclosures and export answers in App Store Connect. Only include accurate screenshots of the store variant. Validate the signed archive in Organizer.
- The demo is an offline tutorial. It cannot demonstrate a live handshake by itself. Supply any extra access or hardware Apple requests and obtain prior approval if relying on a demo in place of required account access. See [App Review Guidelines](https://developer.apple.com/app-store/review/guidelines/), especially 2.1, 4.2.7 and 5.1. No App Store approval has been obtained.
