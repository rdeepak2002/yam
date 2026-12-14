# Embedded window acceptance tests

Use expendable documents in an isolated YAM_HOME. Record macOS and app versions and check results inside the source application. A visible cursor or moving capture alone does not establish successful input. Retest both live attachment and agent launch after changes to routing or placement.

## Sources and privacy

- [ ] Window picker shows app icons and identifies each document. Exclude AutoFill, YAM and transient helpers. Filter by app and document. Test an empty result and Refresh.
- [ ] Select one of two windows from the same process, then repeat with matching titles. Only the chosen document moves or receives input. Reject ambiguous ownership.
- [ ] Verify missing Screen Recording, Accessibility and Chrome Automation permissions individually. Grant, reconnect and check recovery. Handle protected or absent content.
- [ ] No secrets, app image data or user paths in diagnostic logs or published screenshots.

## Presentation and input

- [ ] Launch a new installed app from a local and a remote agent. YAM stays visible. No competing original window. Repeated requests reuse the intended pane.
- [ ] Attach an existing unsaved Blender scene. Check the workspace tool, cube selection, transform, undo, orbit, zoom, context menus and timeline scrubbing against Blender state.
- [x] Attach a background Chrome tab with unsaved form data. Check typing, paste, scroll, navigation, tab identity and preservation of sibling tabs on release.
- [ ] Check left, right, middle and double clicks, drag across pane bounds, modifier drag, precise trackpad scroll and release outside the content. Test both at native size and with scaling.
- [ ] Test text, repeated keys, modifiers, editing shortcuts, app shortcuts that conflict with YAM, and focus changes with a modifier held. Check per-pane and global preference precedence after restart.
- [ ] Click repeatedly between terminal and app. Only the target accepts input. Test single-pane, split and zoom modes. No duplicated headings or inactive terminal cursor in the wrong pane.
- [ ] Check menus, modal dialogs and app-owned auxiliary windows. Show Original Window must remain usable if native interaction is required.

To check browser focus, run `python3 tests/preview.py` and use its loopback origin with path `/menu`. Click Profile and then Settings. An activation change between clicks can dismiss the menu. Check for **open selected** in the event log and the URL ending in `/preferences?view=account#settings`. On the Chrome default this passed, including a quit and reopen at that URL. Command-L, paste, Return and typing `abcX` in the form also passed in this mode. This test does not access an actual account.

The first Chrome run passed the background-tab identity, unsaved input, selection, click, scroll and detach checks. Two identical tabs still need a separate check.

## Geometry and lifetime

- [ ] Verify Calculator stays at natural size in large panes and cannot extend beyond the outer window in small panes. Measure source stacking after individual clicks, rapid clicks and drag, including after mouse-up. Keep the divider grip visible on hover and after focus loss.
- [ ] Check Slack, Obsidian, Blender, a dedicated Chrome window and an existing Chrome tab. For each, verify identity, click, keyboard, switching to a terminal, app restart and document or URL recovery using disposable content.

- [ ] Attach at a different size. Repeatedly resize an adjacent terminal, side rail and workspace. Full application stays visible. Preserve aspect ratio below the native minimum.
- [ ] Drag horizontal and vertical dividers into both neighbors. Double-click reset. Verify actual split ratios survive relaunch. Resize an underlying native edge and check for feedback loops.
- [ ] Move YAM, including across displays with different scale factors and negative origins. Check placement and pointer accuracy. Disconnect a display and restore.
- [ ] Enter and exit native full screen. Check the first click, keyboard, zoom, divider and return to the original desktop.
- [ ] Minimize and restore YAM. Hide and unhide. Switch apps and macOS Spaces. Never steal focus during a restore, timer or launch. No orphaned native window covering other work.
- [ ] Switch YAM tabs and spaces, zoom and restore, move between two embedded apps. Unmounted streams stop. Restore only windows previously parked by YAM.
- [ ] Move the original document independently. Detach and verify bounds restoration without clobbering an explicit user move. Closing a pane must preserve unsaved documents.
- [ ] Quit YAM with an attached app and tabs, a newly opened app and a YAM-created Chrome tab with an unrelated sibling. Only the created sources should close. Reopen the same URL and project. Test an app with an unsaved document and never dismiss a save prompt automatically.
- [ ] Close or quit the source, relaunch it, quit YAM, simulate abrupt YAM exit, restore with a missing source. Do not attach a different window with a reused numeric ID.
- [ ] Reopen from disk after update and simulated laptop restart. Use an available document or an explicit reattachment path.
- [ ] Measure idle resource use, capture latency, redraws during resize, file descriptors and repeated attach/detach. Check capture stream teardown and memory growth.

### December 13 results on macOS 26.5.2

- Launched Blender 5.0.1, saved the original Pulse.blend fixture and restarted YAM. A fresh Blender process reopened the 97-object document. The visible title was reduced to Blender with the full title in help. Increased the split width from 638 to 778 pt and checked the actual window bounds. A rapid 90-pixel drag along the blue gizmo moved Pad 10 from Z 0.485 to −0.4223. The reverse drag returned to exactly 0.485. Right Arrow twice advanced the timeline from 1 to 3. The YAM window stayed above Blender after mouse-up. Typing a shell command in the adjacent pane produced the expected output.

- Opened a second tab with Chrome’s native +, navigated to a distinct route, switched tabs and verified the selected page. Closing YAM removed its created tab and kept the manually opened sibling. With the original window gone, both routes reopened in order with the second selected. A separate pane close removed its dedicated tab.
- Restored two Chrome panes and a terminal together. Window order checks placed both sources behind YAM. Native widths matched both splits at 500 and 565 pt. The host frame was the same on restart. A link probe detected a synthetic Command modifier on an automated click. The corrected event stream delivered a normal left click. A separate Command-L selected the address bar.
- The Chrome default rendered the SSH preview and navigated to a new route. See [the session record](architecture/03-sessions.md). On the mixed restore test the manually opened sibling had the same Chrome ID and remained second and selected. A new ID replaced the closed first tab at its original position. In the other pane both tabs were recreated with the second selected.
- A Calculator launched via `yam app` closed on app quit. After a relaunch its new process opened in the same pane. Closing that pane also ended the new process. The close request uses the attached Accessibility object before its frame changes. The single-window check is repeated at close so newly opened documents receive protection.

- Checked Calculator with 5 × 5, then narrowed the split. The fixed 230 × 408 pt window remained behind YAM. Minimizing YAM removed both windows from the on-screen list. Restoring YAM restored their positions. Calculator accepted input in full screen. After reserving ⌃⌘F in YAM, the same shortcut changed a 2600 px window to 3456 px full screen and back with the displayed digit intact. [Measurements and flame graphs](performance.md) cover resizing, capture and relaunch.

## Reproducible native input reference

For a resize regression test, keep a real web document open in an attached Chrome pane. Widen the pane, narrow it and widen it again without reloading. Compare actual bounds using `tests/WindowOrder.swift`. The window should occupy the pane without stale margins, retain the same document and remain behind YAM. Repeat after quit and reopen. Passed with Google Sheets on macOS 26.5.2.

Compile `xcrun swiftc tests/InputProbe.swift -o .build/YAMInputProbe` and run the executable. Attach **YAM input test**. Drag its circle and compare the printed local coordinates with the intended points. The probe window should receive the entire gesture, including mouse-up, at its own window number. Press A to toggle the circle color, right-click and scroll. Inspect the resulting text. Stop the disposable probe after detaching.
