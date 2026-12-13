# 05 · macOS startup permissions

Run a minimal native setup view before starting the workspace service. Request permissions using macOS APIs, explain what the app needs and how to change a denial. A permission check is the authority for opening a workspace. Opening a system prompt alone is insufficient.

```mermaid
flowchart TD
    Launch --> Check[Check recording and input permissions]
    Check --> Chrome{Chrome integration enabled?}
    Chrome -->|yes| Automation[Check Chrome Automation]
    Chrome -->|no| Ready
    Automation --> Ready{All checks passed?}
    Ready -->|no| Explain[Explain missing permissions and request access]
    Explain --> Check
    Ready -->|yes| Start[Open workspace and restore panes]
```

ScreenCaptureKit captures a selected window without audio. Accessibility supports sizing and input. The optional Chrome tab feature uses Apple Events to target Chrome windows and tabs. Its first use requests access and subsequent launches check that grant. A missing permission keeps the workspace closed. Use Relaunch when macOS requires a restart. Do not modify privacy databases or grant permissions on the user's behalf.
