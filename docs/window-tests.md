# Embedded window acceptance tests

Use expendable documents in an isolated YAM_HOME. Record macOS and app versions and check results inside the source application. A visible cursor or moving capture alone does not establish successful input. Retest both live attachment and agent launch after changes to routing or placement.

## Two Blender windows in a single space

On a Mac with Blender and Codex installed, grant the test build Screen Recording and Accessibility access. Run the following opt-in check with the installed application path.

```sh
python3 tests/blender_windows.py "$HOME/Applications/YAM.app"
python3 tests/blender_windows.py "$HOME/Applications/YAM.app" --during-resize
```

The test uses a temporary workspace. It opens two fresh Blender processes through one Codex panel, checks their real titles, process IDs and window IDs, targets both panels again and captures both. It closes one panel and immediately captures the survivor while the split resizes. A failed first capture fails the test. Do not dismiss startup screens or edit the test documents.

The second run requests a screenshot just before closing the sibling. If the stream restarts while the screenshot is pending, the agent must still receive an image of the same window. Both runs switch to an empty tab and confirm that the hidden native window cannot return an image.

The original startup failure selected an offscreen window. A separate resize failure left the renderer without a readable frame. The latter repeated in three consecutive tests before the fix. YAM 0.1.3 passed three consecutive checks and a separate run against the Desktop installation with Blender 5.3.0.

## Sources and privacy

- [x] Window picker shows app icons and identifies each document. Exclude AutoFill, YAM and transient helpers. Filter by app and document. Test an empty result and Refresh.
- [x] Select one of two windows with matching titles in the same process. Only the chosen document moves or receives input.
- [x] Check two windows with identical bounds and title. Reject ambiguous ownership.
- [x] Restore an unavailable saved file with an identically titled window still present. Leave the other window in place and show a recovery choice.
- [ ] Verify missing Screen Recording, Accessibility and Chrome Automation permissions individually. Grant, reconnect and check recovery. Handle protected or absent content.
- [x] Compare console output with an editor and a forwarded preview on an unavailable loopback host. The earlier build emitted the hostname. The updated build emitted neither the hostname nor the test directory.
- [x] Check the published image set and sample the film once per second for private identifiers, paths and secrets. The latest gallery pass checked all 24 images (including three GIF frames) and 80 film samples. Repeat the check on new media. Sampling cannot rule out a transient frame.

## Presentation and input

- [x] Run `python3 tests/terminal_focus.py dist/YAM.app` on a Mac with a GUI session. Two temporary instances with optional permissions disabled check tmux's focus flag across a split, a return to the terminal and a change of key window. The test verifies each foreground process and waits for the terminal to narrow before accepting the first loss of focus. An absent client must fail the check. This also runs in the Mac installer job.
- [x] Restore an attached text view beside a terminal with the text view selected. The old build showed a filled 16 × 34 cursor in the inactive terminal. The signed build drew only the outline at launch, filled it on a terminal click and restored the outline on focus loss. Alternating text and digits reached only their intended panels. Command-Return zoomed and restored the split with the per-panel YAM shortcut override, including after relaunch.
- [x] Launch the [input probe](../tests/InputProbe.swift) with `--editing` and attach its window without activating it separately. Type `ab`, press Command-A, type `x`, then press Command-Z. Repeat with a different letter. The signed release logged `EDIT 1 changed` and `EDIT 2 original` for each cycle, including two more cycles after selecting **Use YAM shortcuts** and restarting the host. Command-T opened the panel selector. Previously the edit appended a third letter and Undo did nothing.

- [x] Run the agent launch command from both a local session and a remote session. YAM stays visible. No competing original window. Repeated requests reuse the intended pane.
- [x] Attach an existing unsaved Blender scene. Check the workspace tool, cube selection, transform, undo, orbit, zoom, context menus and timeline scrubbing against Blender state.
- [x] Attach a background Chrome tab with unsaved form data. Check typing, paste, scroll, navigation, tab identity and preservation of sibling tabs on release.
- [x] Check left, right, middle and double clicks, wheel input, a drag across the image boundary and release outside the content at natural size.
- [ ] Repeat at reduced scale with a physical trackpad, including modifier drag and precise scrolling.
- [x] Alternate clicks and keys between a terminal and a text app. Check shifted and repeated characters, Command-T and Command-Return with per-pane routing, and headings in single-panel, split and zoom modes. The terminal received only the digits. The text app received the letters and handled Undo.
- [ ] Hold a physical modifier through a focus change and test sustained key repeat. Reverse the global default and verify both explicit overrides and an inherited choice after restart.
- [x] Confirm and cancel a sheet, ignore the covered parent, reattach with an open sheet and choose or cancel a context-menu item in a scaled native pane.
- [ ] Check custom dialogs, independent tool palettes and submenus. Verify that **Show Original Window** remains available for interactions that depend on the source application.

Use `tests/InputProbe.swift` for disposable tests. In a split, alternate commands in the terminal with **A** in the app. Three commands printed once each and the circle changed green → blue → green. Maximize the app pane, press **S**, then Escape. The probe recorded Cancel (1001) and the split restored. With a 600 × 432 point fixed window in a narrower pane, a click at (220, 220) arrived at (219, 219). A drag from (49, 255) to (505, 93) stayed with the same window through release.

Press **S** again and click outside the sheet. The parent should receive no click. Restart YAM with the sheet open. Click **Change Color** in the capture and verify one confirmation (1000) and one color change. Right-click the app, choose **Toggle Circle Color**, then repeat but drag away before release. Only the first gesture should change the color. These checks passed on macOS 26.5.2.

To check browser focus, run `python3 tests/preview.py` and use its loopback origin with path `/menu`. Click Profile and then Settings. An activation change between clicks can dismiss the menu. Check for **open selected** in the event log and the URL ending in `/preferences?view=account#settings`. On the Chrome default this passed, including a quit and reopen at that URL. Command-L, paste, Return and typing `abcX` in the form also passed in this mode. This test does not access an actual account.

With two terminals and an attached Chrome window in a nested split, dragging the vertical divider changed the saved ratio from 0.500 to 0.346. Dragging the horizontal divider changed it from 0.500 to 0.342. The site in the lower right pane reflowed on both drags. This checks the original stuck-divider report on one display. Mixed display scales still need hardware testing.

The packaged build distinguished two identical Service monitor titles by their actual numbers, Tab 2 and Tab 3. Selecting the background Tab 2 opened the first route. After typing into that form, the third tab accepted Profile → Settings and reported **open selected**. A quit and reopen restored its selected state, query and fragment. Switching back to Tab 2 showed the unsaved form text. Closing the borrowed pane preserved both Chrome tabs.

## Geometry and lifetime

- [x] Close a native panel while its app is launching, close after attachment and quit during launch. Check that the YAM-launched test process exits. Run `python3 tests/window_lifecycle.py dist/YAM.app` from a built checkout with screen access and Accessibility already granted. The test uses an isolated profile with Chrome Automation disabled.
- [x] Launch a single-window app, then create a second document in that process. Close the YAM panel. Confirm the other window and its owner remain alive.

Track both axes with a nested split. Drag the vertical handle beside a Chrome window, then drag the horizontal handle between the two terminals. Check the saved ratios after restart. The split no longer saves a native window's transient size as a constraint. When minimum sizes exceed available space, the split leaves room for both captures and the divider remains movable.

- [ ] Verify Calculator stays at natural size in large panes and cannot extend beyond the outer window in small panes. Measure source stacking after individual clicks, rapid clicks and drag, including after mouse-up. Keep the divider grip visible on hover and after focus loss.
- [x] With a disposable Obsidian profile and vault, open a note in an attached window, type, switch to a terminal and back, relaunch the test workspace and type again. Verify all edits once on disk. The existing vault stayed separate.
- [ ] Check Slack, Blender, a dedicated Chrome window and an existing Chrome tab. For each, verify identity, click, keyboard, switching to a terminal, app restart and document or URL recovery using disposable content.

- [ ] Attach at a different size. Repeatedly resize an adjacent terminal, side rail and workspace. Full application stays visible. Preserve aspect ratio below the native minimum.
- [x] Drag horizontal and vertical dividers. Double-click reset. Verify actual split ratios survive relaunch.
- [x] Change a borrowed window’s position and size from its own process while attached. Verify that it returns to its fitted frame, emits no further frame changes across two monitor intervals and returns to its original frame at release. Covered by `tests/window_lifecycle.py`.
- [x] Fit the nonresizable AppKit probe at three divider positions. Verify that the window moves, its native dimensions stay constant, and closing the pane restores the original frame.
- [ ] Drag the underlying native edge by hand during a continuous resize and check for feedback loops.
- [ ] Move YAM, including across displays with different scale factors and negative origins. Check placement and pointer accuracy. Disconnect a display and restore.
- [x] Enter and exit native full screen. The independent test app recorded the first click at the center of its target (220, 220) and a key event. Dragging the divider moved the split from 50% to 38.6%. Zoom widened the source from 907 to 1,487 points. Leaving zoom and full screen preserved the split. Detaching restored the original 600 × 432 window.
- [x] Minimize and restore YAM. Hide and unhide. The journal recorded parking for the sole test window and cleared it after restoration. A subsequent key changed the source color once.
- [ ] Switch apps and macOS Spaces. Never steal focus during a restore, timer or launch. No orphaned native window covering other work.
- [ ] Switch YAM tabs and spaces, zoom and restore, move between two embedded apps. Unmounted streams stop. Restore only windows previously parked by YAM.
- [x] Use **Show Original Window** and press **M** in the probe. Check that the original stays put until returning to YAM. Verify restoration on both detach and quit.
- [ ] Verify third-party save prompts and unsaved documents during detach and quit.
- [ ] Quit YAM with an attached app and tabs, a newly opened app and a YAM-created Chrome tab with an unrelated sibling. Only the created sources should close. Reopen the same URL and project. Test an app with an unsaved document and never dismiss a save prompt automatically.
- [x] Terminate the disposable app after attachment. Verify a new process in the same pane and normal cleanup when the panel closes. Check that an app declining a quit request remains running.
- [x] Terminate only the disposable YAM host abruptly. Reopen and close the inactive tab without selecting it. Check the original frame in the source process. Repeat with an independent move while YAM is down and verify the new position survives release.
- [x] Replace a YAM-launched process with a separately opened copy of the same app and title during downtime. Verify the previous ownership record is gone and the replacement stays open at its own frame after release.
- [ ] Verify actual Window Server number reuse with a different document. Recheck hidden and minimized windows after a crash and a physical display disconnect. The geometry tests cover simulated display removal.
- [ ] Reopen from disk after update and simulated laptop restart. Use an available document or an explicit reattachment path.
- [x] Quit during attachment with `python3 tests/window_lifecycle.py PATH/TO/YAM.app --capture-quit`. Verify the host finishes stopping the stream before exit and restores the borrowed window. Crash simulations wait for settled capture or completed release.
- [x] Measure idle costs, frame latency, divider redraws and file counts through repeated panel switches with `--measure`. See [results and limitations](performance.md#switching-back-to-a-live-window).
- [x] Verify the rendered window independently with `--verify-frames`. The color bar changed six times in the attached panel, disappeared on another tab, returned when selected and changed again. Closing the panel removed the bar and restored the borrowed window. This requires local screen access for the observer.

### December 14 · Blender 5.0.1 on macOS 26.5.2

Attached an existing unsaved scene through the window picker. Read back the application state after each gesture. The Move tool became active. Clicking empty space deselected the cube, clicking the cube selected it, and G X 2 Return moved it two units. Command-Z restored its location. Shade Smooth in the context menu changed all six faces. The viewport distance went from 18.388 to 15.323. Scrubbing moved the timeline to frame 120 and back to 72. The same Blender process kept the unsaved scene when the isolated YAM host quit.

On a Retina display, dragging the navigation widget by 72 pixels along both axes could leave the viewport unchanged. The first intermediate sample now advances four points on the larger axis. In the signed build, two such drags and their reverses returned the viewport quaternion to its starting value at three decimal places. Two 85 by 48 pixel drags also rotated the view. On the return path the largest component difference was 0.005. This covers rapid pointer events. Physical trackpad gestures remain a separate check.

### December 13 results on macOS 26.5.2

- Sampled 12 frames of a release build attaching a borrowed 600 × 432 pt probe. The source reported 525 × 692 pt by the second sample. The first three samples showed connection progress. The nine visible samples showed the same circle position and viewport, including the fade. This checks one display and one source app.

- The probe’s **M** action moved and resized it to 510 × 380 at (144, 577) in Window Server coordinates. Returning to the terminal refitted it to 558 × 598 at (695, 372). Dragging the divider widened it to 655 at x = 598. In separate checks, closing the pane and quitting YAM each returned the original to (144, 577) at 510 × 380. The lifecycle test also compares the initial and released frame reported by an independently launched probe.
- Before the launch fix, closing 140 ms after requesting the probe left a process behind. The lifecycle test now waits for the exact process, interrupts the launch before the ownership record arrives and checks that the process disappears. It passed three consecutive runs. In the separate sibling check a second 440 × 362 pt window opened at (200, 655) after the first was embedded. Closing the panel removed only the original window. The sibling kept its position and size.

- With `--overlap --fixed`, two 600 × 432 pt windows occupied the same position. YAM refused an ambiguous attachment. Removing the duplicate and choosing Reconnect attached the correct window. A saved source with a missing document and an old window ID produced the moved-file explanation.
- Click, scroll and drag from the margin into the picture produced no events. A drag from (219, 220) to (631, 224) reached the original window including the release 31 pt beyond the right edge. The probe recorded click counts 1 and 2, right and middle buttons, wheel and A. The original stayed behind YAM.
- With app shortcuts enabled globally and YAM shortcuts selected for the probe, ⌘D split the workspace. A divider reset from 0.686 to 0.500 on double-click. After a second split and dragging both dividers, the saved ratios of 0.66476 and 0.76611 and the pane override survived quit and reopen. Quitting returned the borrowed window to (120, 575).
- [Local and remote commands](architecture/04-agent-control.md) opened the Mac probe in a single panel per request pair. [Thirty tab cycles](performance.md) checked capture teardown and reattachment.

- Launched Blender 5.0.1, saved the original Pulse.blend fixture and restarted YAM. A fresh Blender process reopened the 97-object document. The visible title was reduced to Blender with the full title in help. Increased the split width from 638 to 778 pt and checked the actual window bounds. A rapid 90-pixel drag along the blue gizmo moved Pad 10 from Z 0.485 to −0.4223. The reverse drag returned to exactly 0.485. Right Arrow twice advanced the timeline from 1 to 3. The YAM window stayed above Blender after mouse-up. Typing a shell command in the adjacent pane produced the expected output.

- Opened a second tab with Chrome’s native +, navigated to a distinct route, switched tabs and verified the selected page. Closing YAM removed its created tab and kept the manually opened sibling. With the original window gone, both routes reopened in order with the second selected. A separate pane close removed its dedicated tab.
- Restored two Chrome panes and a terminal together. Window order checks placed both sources behind YAM. Native widths matched both splits at 500 and 565 pt. The host frame was the same on restart. A link probe detected a synthetic Command modifier on an automated click. The corrected event stream delivered a normal left click. A separate Command-L selected the address bar.
- The Chrome default rendered the SSH preview and navigated to a new route. See [the session record](architecture/03-sessions.md). On the mixed restore test the manually opened sibling had the same Chrome ID and remained second and selected. A new ID replaced the closed first tab at its original position. In the other pane both tabs were recreated with the second selected.
- A Calculator launched via `yam app` closed on app quit. After a relaunch its new process opened in the same pane. Closing that pane also ended the new process. The close request uses the attached Accessibility object before its frame changes. The single-window check is repeated at close so newly opened documents receive protection.

- Checked Calculator with 5 × 5, then narrowed the split. The fixed 230 × 408 pt window remained behind YAM. Minimizing YAM removed both windows from the on-screen list. Restoring YAM restored their positions. Calculator accepted input in full screen. After reserving ⌃⌘F in YAM, the same shortcut changed a 2600 px window to 3456 px full screen and back with the displayed digit intact. [Measurements and flame graphs](performance.md) cover resizing, capture and relaunch.

- The non-minimizable input probe attached from the filtered picker after testing no matches and Refresh. Click, drag, release, A, right-click and wheel input reached the selected window. The pane widened from 525 to 628 pt and reopened at 628 pt. A zoomed pane reached 1059 pt. The maximized host was 1728 pt wide. With the selector tab active, hiding YAM removed both windows. Bringing YAM back left the probe hidden until its tab was selected. A drag from (220, 221) to (324, 362) and a color toggle reached the same window after restoration. A quit while hidden returned the borrowed window to its original 600 × 432 pt frame.

- Two same-title windows in the same process appeared as Left window and Right window. The left window received the drag and A key. Hiding YAM from another tab minimized only the chosen window. The sibling stayed visible at its original position and size. Relaunching with a zoomed pane restored its 1059 × 723 pt frame. Restore split returned it to 568 × 692 pt. Closing the space returned it to the original frame without moving or closing the sibling.
- A sequence of frames taken during reattachment showed the old frame at the wrong scale until the next poll. Using the dimensions accepted by the application in the initial capture configuration removed that intermediate frame in the repeat test.

## Reproducible native input reference

For a resize regression test, keep a real web document open in an attached Chrome pane. Widen the pane, narrow it and widen it again without reloading. Compare actual bounds using `tests/WindowOrder.swift`. The window should occupy the pane without stale margins, retain the same document and remain behind YAM. Repeat after quit and reopen. Passed with Google Sheets on macOS 26.5.2.

Compile `xcrun swiftc tests/InputProbe.swift -o .build/YAMInputProbe` and run the executable. Attach **YAM input test**. Drag its circle and compare the printed local coordinates with the intended points. The probe window should receive the entire gesture, including mouse-up, at its own window number. Press A to toggle the circle color, right-click and scroll. Inspect the resulting text. Stop the disposable probe after detaching.

Run the same executable with `--twins` to open two documents with identical titles and different starting colors. Pick the left document. Check the event log against the first window number. Switch tabs, hide YAM and confirm the right document remains visible. Return, zoom the pane, quit and reopen. Restore the split and close it. Both original windows should remain open.

Use `--overlap` to put both windows at the same origin. YAM should ask you to move one aside. Add `--fixed` to remove native resizing and test the surrounding margins. Compare down, drag and up coordinates with the event log, then check that the original window has returned to its starting frame on release.
