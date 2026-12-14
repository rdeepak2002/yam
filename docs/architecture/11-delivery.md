# 11 · Distribution and updates

## Build and test

Use Apple silicon with Xcode, rustup, pkgconf and zstd. The first release build downloads checksum-pinned archives and builds libevent 2.1.13 and utf8proc 2.12.0 from source for static linking. Stock development builds reuse the installed Python and tmux and omit the updater.

```sh
bash scripts/build.sh release
bash scripts/package.sh
bash tests/installer.sh dist/YAM-0.1.0-arm64.dmg
python3 tests/updates.py
```

```mermaid
flowchart LR
    Rust["Rust workspace and CLI"] --> Bundle
    Host["AppKit and GhosttyKit"] --> Bundle
    Runtime["tmux and private CPython"] --> Bundle
    Updater["Sparkle framework"] --> Bundle
    Bundle --> Sign["Sign from inside out"]
    Sign --> Image["DMG with Applications link"]
    Image --> Test["Clean install and PTY tests"]
    Image --> Notary["Developer ID and notarization"]
    Notary --> Feed["Sign feed and image"]
    Feed --> Validate["Verify app ID and signatures"]
    Validate --> Upgrade["Replace application on quit"]
    Upgrade --> Restore["Load workspace and reconnect sessions"]
```

Release builds use the standalone CPython 3.14.11 interpreter for internal workers. YAM leaves the user's project Python selection alone. The release script includes standard library modules, excludes pip and Tk, and copies the upstream license directory from the matching full archive. Scripts disable bytecode writes to preserve the bundle signature. Remote hosts still supply their own dependencies. Git, language servers, optional editors and agent programs belong to the project machine.

The bundle contains tmux 3.8a with static libevent and utf8proc. The system provides ncurses. A static jemalloc build crashed in client cleanup on the test Mac. The build uses the system allocator and explicitly zeroes the checked allocation in tmux's xcalloc. The startup, command, reattachment and recovery tests exercise multiple independent tmux clients. The bundle is signed after all components are in place. It must pass strict verification before and after testing.

## Signing a release

Set a higher integer `YAM_BUILD` and a three-component `YAM_VERSION`. Export `YAM_IDENTITY` with the Developer ID Application identity and `YAM_NOTARY_PROFILE` with the configured notarytool Keychain profile. Run the release build followed by `bash scripts/package.sh --feed`. The named Sparkle Keychain account is `dev.yam.workspace`. The private key stays in the publisher's Keychain. Back it up separately. Never commit a signing key. A fork needs its own key and feed URL.

Upload the exact DMG to the repository release tagged `v$YAM_VERSION`, verify its SHA-256 and only then publish the matching unmodified `dist/appcast.xml` to the Pages root. Keep the previous release available to recover from app-level defects. Ad-hoc local builds lack a trusted Apple identity and can trigger Gatekeeper or another permission request. No Developer ID, notarization or production feed was available for the initial test.

The [Sparkle publishing guide](https://sparkle-project.org/documentation/publishing/) explains archive signatures. We also require [pre-extraction validation, a signed feed and a matching application identifier](https://sparkle-project.org/documentation/customization/). Automatic checks default on. Users may opt into automatic download and installation on quit in General. A normal quit flushes drafts and layout and preserves the tmux servers outside the application directory.

## Test boundary

On macOS 26.5.2 the installer test copied the mounted image to a new path containing spaces, ejected it and ran the installed bundle's real local PTY and session suite with Homebrew absent from PATH. A separate isolated Sparkle test used a new throwaway signing key and a loopback feed. A one-byte change to the archive produced a pre-extraction signature error and left version 1 intact. The valid archive installed and relaunched version 2. This is a real Sparkle upgrade of a test app. A production YAM upgrade with Apple signing is still unverified.

## Continuous integration

The [workflow](../../.github/workflows/ci.yml) runs on pull requests, main pushes and manual dispatch. Each job has its own Apple Silicon runner and read-only source access. Checkout discards its credentials. The cache contains only compiled Ghostty resources and is keyed by Xcode, architecture and build scripts.

```mermaid
flowchart LR
    Source[GitHub revision] --> Tests[Review inventory and scripts/check.sh]
    Source --> Mobile[Unsigned simulator and device builds]
    Source --> Desktop[Ad hoc Mac build]
    Desktop --> Install[Mount DMG and exercise installed sessions]
    Install --> Update[Loopback Sparkle upgrade with disposable key]
    Update -->|Push to main| Artifact[Retain DMG for seven days]
```

The artifact is a test build. Developer ID signing, notarization and publishing the update feed stay outside this workflow. A device build without a profile checks compilation and linking. Physical installation, a paired camera, native windows with macOS grants, real agent credentials and SSH host restarts require separate checks.
