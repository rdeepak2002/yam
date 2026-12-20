# 02 · Live application windows and Chrome tabs

The title bar’s **+** menu adds a pane beside the active one. Restrict the window picker to visible, non-helper windows. Keep Chrome tab discovery separate, including background tabs. Google Drive for desktop exposed two offscreen windows on the test machine. A persisted background source now explains the problem and offers a Chrome tab or Finder window. Replacing a source changes only that leaf ID, releasing the previous lease and retaining the split and any manual title. During automatic recovery show the error and wait time. Offer manual choices after the bounded retries.

**Decision** — Use an interactive capture of the selected native window. Keep its owning process and state alive. Treat a selected Chrome tab as a specific object identified by its tab ID. Keep built-in browsing as a separate pane type.

```mermaid
flowchart TD
    Picker["Attach existing UI"] --> App["Running app and window ID"]
    Picker --> Tab["Chrome window and tab ID"]
    Tab --> Isolate["Select tab by stable ID in its owning window"]
    Isolate --> App
    App -->|live frames| Surface["YAM pane"]
    Surface -->|"mapped pointer, scroll and keys"| App
    Surface -->|release| Restore["Restore source placement and prior tab selection"]
    New["New browser pane"] --> Route["Local address or SSH tunnel"]
    Route --> Web["WKWebView"]
    Route --> Chrome["New tab in installed Chrome"]
    Chrome --> Tab
```

An NSView in another process cannot simply be added as a child view. Launching another copy of the app, importing a screenshot or opening a URL would discard the live interaction the user wants. A captured view can fit a nested pane and remain clipped while the source window belongs to its original application. The costs are capture latency, input mapping, macOS permissions and handling protected content or closed sources explicitly.

YAM owns split geometry. With auto-fit enabled, a matching Accessibility window is positioned behind the pane. The initial bounds are saved for release. Capture and input use the frame the source app accepted as soon as the fit completes. Waiting for a later window server poll could display the old size briefly. AppKit dividers track the drag in window coordinates and persist a ratio at mouse-up. YAM compares the source to the last frame that app accepted so fixed-size windows and native minimums do not trigger resizing loops. Source resizes never write layout ratios. Switching tabs pauses capture and leaves the native window behind YAM without a Dock animation. Hiding or minimizing YAM hides the source app only if its sole Accessibility window is the attached one. Otherwise, YAM asks just that window to minimize. It records which action succeeded so it can undo it on return or release. A window that refuses both may remain visible. Fixed-size sources are centered without enlargement and provide minimum dimensions for adjacent split handles.

Pointer events include the target PID, window number, global and local coordinates. The latter requires a dynamically resolved CoreGraphics export, `CGEventSetWindowLocation`, outside the public Swift headers. Losing that symbol disables pointer forwarding and leaves Show Original Window available. Do not assume App Store compatibility. Existing macOS input permissions still apply. An app that rejects background clicks can use native focus under the workspace. This can change the active macOS menu bar. Modal and auxiliary windows remain owned by the application. Use the gear in the pane header for shortcuts, native focus compatibility and manual access to the original window.

An inactive AppKit window can accept text and ignore menu commands even when Accessibility reports it as the main document. For Select All, Copy, Paste, Cut, Undo and Redo, YAM lets a native document handle the edit with keyboard focus under the workspace. The same input queue preserves the order of keys typed during activation. An explicit native focus setting takes precedence. Browser panels retain their own focus behavior.

Accessibility can return the destination of an unfinished animation. When an app must both move and resize, wait for Window Server to confirm placement before sending the resize, with a 500 ms limit. During attachment the connecting view stays visible while the move settles. YAM checks again every 30 ms without blocking the main thread. After 550 ms of continuous layout changes, ordinary resize handling takes over so capture can start. Managed Chrome windows accept a single bounds update. A deliberate move in **Show Original Window** becomes the release position when focus returns to YAM. If a resize interrupts the move on release, make one correction only when the source still matches the observed frame. Reattaching cancels that correction.

A panel can display a sheet with a different window ID from its document. Check the focused Accessibility sheet's parent chain and require a unique matching frame and process above the document in Window Server. Send a new click or key to that sheet. Ignore presses on the covered document. If identification fails for an attached sheet, pause input and offer **Show Original Window**. A drag stays with the window that received its press through mouse-up, including when a sheet opens during the gesture.

AppKit may track the physical cursor on a context menu even when the captured image is scaled. For an attached menu, map the press and release to the same enabled Accessibility item before invoking it. Moving away cancels the selection. Menus can extend outside the pane. For a separate window or a custom dialog, use **Pane Settings → Show Original Window**. This suspends auto-fit for that window until you return to YAM.

[Window test plan](../window-tests.md) tracks the remaining product checks. A native reference app received press at (220, 220), drag and release at (439, 385), then context click and scroll at the same point. In Blender 5.0.1 the Move tool, object transform, undo and frame selection were confirmed in scene state. The operating system and app still own modal dialogs, pointer grabs and hardware cursor warping. When Blender receives a single large drag event, its transform can start at the endpoint. The input adapter groups the first burst for up to 32 ms, supplies a point just past the threshold and flushes before mouse-up. Regular movement and other apps skip this delay. A pane detach ends any held gesture. Key events target the native source window number.

YAM checks the relative order of the two windows on attach and after interaction. Only a foreground workspace uses a raised level. A background launch can place YAM directly above its managed source without activating either app. A source that vanishes between window enumeration and the first capture frame enters bounded recovery.

### When the first frame never arrives

A successful start can still produce zero frames. On one Mac, the per-user capture service exhausted its file descriptors and could no longer create the queues that deliver frames. See the [reproduction and measurements](../performance.md#capture-queue-exhaustion). After 250 ms without a usable stream frame, YAM requests one still at a time from the selected window. The default uses [ScreenCaptureKit single sample buffers](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager/capturesamplebuffer(contentfilter:configuration:completionhandler:)).

For an attached Chrome window, repeated ScreenCaptureKit requests could take longer than a scroll gesture. Where the legacy Core Graphics `CGWindowListCreateImage` entry point is available and macOS screen capture access is already granted, YAM can instead read that single window by ID. A serial worker converts the image to a reusable video buffer with its RGB profile. The host checks the process, window, capture generation and size before presenting. If the function is missing or fails, YAM uses the default snapshot path.

During interaction, the next request can start 17 ms after the previous request began, once the outstanding read finishes. Input interrupts the 100 ms idle delay. A failed read or an occluded window backs off for 650 ms. Scroll input retains its deltas, phases and momentum. YAM sends hover on entry or a target change and defers browser metadata queries during the gesture.

The first displayed live frame cancels polling. Both paths use the same delivery queue, which rejects snapshots after video takes over. A tab switch or disconnect retires the renderer and invalidates outstanding requests. The eight-second no-picture message remains available if neither path can show the source. Switching to a different window still requires a new selection.

### Stopping capture

A tab switch immediately retires the old renderer. `WindowCapture` waits for the matching start to finish before asking ScreenCaptureKit to stop exactly once. A new view can start while the previous stop is in flight. On normal quit, YAM counts outstanding stops across all panes, including ones already removed from the workspace. It shares the existing two-second quit limit with native window restoration. A forced exit or a system service that never responds can still interrupt cleanup. YAM never restarts system services or changes process limits.

### Window identity

Before using Accessibility to move or close a window, match its process and bounds. A title can distinguish two matches only if it picks a single window. With indistinguishable candidates YAM asks the user to separate them. On relaunch, prefer the most recently observed document URL over the initial launch file. A missing file requires a new selection. Full bracketed paths in Blender titles also identify projects when Accessibility omits the file URL.

The capture layer and pointer routing use the same `WindowProjection`. AppKit coordinates are in points with a bottom-left origin. The window server measures down from the primary display's top edge. Only capture resolution changes with backing density. Recompute it when the backing properties change, even if the view size stays constant. If a stream fails to deliver its first frame within eight seconds, offer reconnect and source selection.

Each pressed mouse button owns its drag until release or suspension. Ignore a press on a margin or resize edge and ignore its subsequent drag and release. Forward releases for accepted presses outside the visible image. When a panel goes away, release any buttons already sent to the still-valid source.

The picker records the process launch time when available, PID, bundle ID and window number. Labels disambiguate repeated titles with the window position or Chrome tab number. Those hints never drive attachment. A targeted on-screen lookup can miss hidden windows. Check the full window list for the same ID and process before attempting recovery. Some command-line GUI apps have no bundle ID. Normalize an empty identifier and a missing one only for live matching. A closed unbundled source needs reattachment. Never use its display name as an instruction to execute a program. Closing resources that YAM created requires a separate ownership record.

### Chrome identity and rendering

The picker matches an ordinary Chrome window to ScreenCaptureKit by geometry and disambiguates by its current title. It skips ambiguous matches and excludes Incognito from the tab list. The selected tab ID stays independent of tab order, caption changes and duplicate URLs. The pane follows the active tab in the attached window. New tabs and previously selected tabs form an ordered group, keyed by Chrome ID. Unvisited sibling URLs stay out of the saved group. Release restores the previously active tab if the selection has not changed. A closed tab can reopen its last HTTP(S) URL, losing any unsaved page state. This differs from reconnecting to a surviving tab. New browser panes remember their engine individually and share the same SSH forwarding logic.

An opaque window over Chrome caused page content to stop updating while the tab title still changed. A near-opaque host allows Chrome to keep rendering. In a two-tab test the background tab retained its ID, unsaved note and connection count. The next click advanced that count from two to three. Release returned to the sibling New Tab. Closing the source tab reopened its saved URL under the same YAM pane ID.

### Focus during navigation

Opening a new start page selects its address once. WebKit keeps edits in progress through redirects. For Chrome, YAM looks for a single text field within the exact window's toolbar and stops before page content. It leaves already focused fields alone. Chrome extensions, nonstandard toolbars or a page that later requests focus can change the result. The shortcut is ⌘L. Restores and explicit previews leave page focus alone.

Chrome accepts targeted keyboard and pointer events with YAM in front. Keeping that focus avoids repeatedly interrupting menus that dismiss themselves when the page loses focus. Use the pane gear to override this per application. Other browsers and Blender still request native focus on the first click.

Use the Chrome window ID to set the entire frame in one operation, both at creation and on resize. During a live Sheets session Chrome sometimes accepted a position change while ignoring the Accessibility size request. Taking that old size as a new minimum locked the divider. Managed Chrome windows now use the tested 500 pt floor even when older saved layouts contain a transient larger value. The same sheet followed a sequence of 630, 832, 567 and 706 pt widths after reopening.

### Safari, Firefox and Arc

The browser preference is captured when a pane is created. For an installed browser outside Chrome, Launch Services opens the URL. YAM matches a new window or a single existing window reporting the requested URL. It excludes windows already used by other panes. Multiple candidates require manual selection. The address comes from the selected window’s Accessibility document URL, or the outer web area when the window itself exposes no address. This traversal is bounded and stops before the page content. A browser may block inspection or prefer an existing tab. Use Attach Window if there is no separate source. When a browser does not expose the current URL, only the last known launch URL can be recovered.

The browser keeps control of native tabs. Only the Chrome adapter has individual tab IDs. Other adapters leave a window in place if Accessibility reports additional tabs when closing. Native save or close prompts may still occur. Tab grouping and private windows vary by browser. Never treat opening a browser as proof of full tab recovery.

On macOS 26.5.2, Safari 26.5.2 and Firefox 131.0.3 both navigated from separate local URLs to the exact metrics route with its query and fragment. After YAM quit, both source windows closed. After restart both had new window numbers and the same pane IDs. Both returned Connected when clicked. Firefox kept the last width it accepted during some sidebar resizes. Arc 1.177.0 is installed. Its first launch, input and restoration are unverified.

### Who closes each window

Launch Services can create a window after its requesting panel closes. Once YAM submits the request, the pending launch belongs to the pane independently of capture. Reopening the tab joins that launch. If the pane closes first, YAM uses the arriving ownership record to request normal closure. Quitting gives pending launches up to two seconds to report their windows. An unusually slow app may outlive that deadline. YAM leaves an unidentified window alone.

When capture stops, Accessibility sometimes reports an extra window for a single query. Before requesting an application quit, YAM checks for the exact attached window. If there are extra entries it requires a fresh query to return that window alone. A sibling or an uncertain result limits cleanup to the owned window. A user-opened browser tab also prevents closing its enclosing window.

Only the Mac launcher can create an ownership record. It checks the process, launch date, bundle ID and window number before closing. Chrome records the IDs returned by its tab creation commands. A new tab created manually stays open when YAM closes, even if it shares the same window. YAM reuses surviving IDs when possible. A cold reopen recreates saved HTTP(S) pages in tab order and restores the selected page. The preview route translates each tunneled address to the new local listener. This restores URLs and selection. It cannot reconstruct unsaved form state after a tab is destroyed.

```mermaid
flowchart TD
    Close["Close pane or quit YAM"] --> Stop["Stop capture and restore native geometry"]
    Stop --> Check{"Known owner still alive?"}
    Check -->|No| Leave["Leave the window alone"]
    Check -->|Yes| Type{"Source type"}
    Type -->|Chrome| Tabs["Close only IDs explicitly created by YAM"]
    Type -->|Borrowed window| Leave
    Type -->|Created window| Count{"YAM launched the app and owns its only window?"}
    Count -->|Yes| Quit["Request normal app quit"]
    Count -->|No| Button["Request close on that exact window"]
```

Unsaved changes can cause the application to prompt or refuse closure. YAM never force quits it. Forced termination of YAM itself cannot run this cleanup. A later launch checks the recorded identities again. The workspace remembers its frame, sidebar, collapse state, zoom and measured minimum dimensions independently of process state. It waits for a first video frame before fading in captured content and respects Reduce Motion.

### Returning a borrowed window after a crash

YAM keeps a small local record in `window-frames.json` while it manages a window. It contains the process and window identity, original and last accepted frames and whether YAM hid the app or minimized the window. The record contains no titles, URLs, screen images or tab contents. Only the separate launch receipt can authorize closing a window.

The Mac checks the bundle, PID, launch time and Window Server ID. When Launch Services has no date for a shell-launched app, YAM reads its process start time from the kernel. It compares the live frame to the last accepted frame before recovering the original position. An independent move becomes the new starting point. If the original display has gone away, YAM fits the window to the main display so its title bar is reachable.

```mermaid
flowchart TD
    Open["Resume a panel or close an inactive tab"] --> Identity{"Same process and window?"}
    Identity -->|No| Ignore["Leave the old window alone"]
    Identity -->|Yes| Frame{"Still at the last fitted frame?"}
    Frame -->|No| Respect["Keep the more recent desktop position"]
    Frame -->|Yes| Remember["Recover original frame and undo YAM parking"]
    Remember --> Active{"Panel still open?"}
    Active -->|Yes| Fit["Fit to the current panel"]
    Active -->|No| Release["Return the borrowed window"]
```

Writes run in order off the UI thread. Normal shutdown drains the queue. A crash during a move can interrupt the latest write. A missing, unreadable or mismatching record leaves the current frame as the starting point. If the source has disappeared, the usual document and launch rules still apply.

### Verification gates

1. Attach a running Blender window with a known live scene. Orbit, interact by keyboard, resize and switch away and back. Release the panel and verify scene continuity.
2. Create two disposable Chrome tabs. Put unsaved state in the background one. Select it by ID, interact from YAM and return it. Verify its original ID, state and sibling. Verify a separate built-in browser can navigate independently.
3. Split each case beside an SSH terminal. Verify machine labels and focus and ensure a missing source offers a conscious reattachment choice.
