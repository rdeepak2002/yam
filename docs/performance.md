# Mac performance measurements

A divider drag used to decode a new copy of every space and publish the entire workspace on every change. The Rust service now sends the affected divider ID and fraction to the UI. SwiftUI observes that fraction at its split. Layout changes still reach disk, and callers of `yam list` see the full updated tree. An attached window also reuses the frame measured during its placement check.

[Baseline flame graphs](baseline.svg) · [After the change](optimized.svg)

| Five-second workload | CPU before → after | Resident MiB at end, before → after |
| --- | ---: | ---: |
| Idle terminal | 0.2% → 0.2% | 111.0 → 107.6 |
| Ten shell commands | 0.8% → 0.8% | 111.1 → 107.9 |
| 110 divider changes | 28.4% → 18.8% | 124.5 → 121.5 |
| Static Calculator capture | 3.8% → 2.8% | 129.2 → 122.3 |
| Relaunch with Calculator and a terminal | 11.0% → 11.4% | 116.6 → 116.8 |

One paired run on an Apple M1 Pro, macOS 26.5.2, 1300 × 810 pt at 2×. Release builds starting from `e607970`. The divider command took 15.2 → 15.0 ms at the median and 21.8 → 17.2 ms at the 95th percentile, including starting the CLI and receiving a reply. This measures command handling. Rendering, monitor latency and perceived typing speed require separate measurements. The CPU change during resize was about 34% relative. The small increase on restore is within the range that needs repeated runs before drawing conclusions.

## Editor navigation

In an optimized Swift test, 200 cursor lookups near the end of 50,000 identical lines of Rust took 2,548 ms scanning each prefix. A shared index took 3.82 ms total including its first scan. Both runs produced the same line checksum. This isolates position calculations from text layout and drawing.

With a local rust-analyzer worker, four consecutive clean edits held the shared request pipe for 2.07–3.51 seconds each while waiting for diagnostics. The first background reads released it in 10.6–11.6 ms each. Subsequent reads collect problems by document version. Indexing still affects response time. One declaration lookup took about a second while the server was busy.

## Mobile panel selection

The previous filter searched for the selected panel again for every row. In a Swift benchmark built with `-O` on the Mac, 20 selections of the last panel among 101 took 32.21 ms. Looking up the selection once per pass took 0.16 ms total. With 500 panels the same workload went from 667.96 to 0.57 ms. The panels were spread across four identically named spaces. Both versions returned the same number of siblings and the same last ID. These figures cover selection and filtering only. They exclude the network, SwiftUI and device rendering.

## SSH command latency

A Linux agent ran eight sequential `yam inspect` commands while its pane was attached to the Mac. Each measurement includes starting the adapter, requesting workspace metadata, decoding the reply and checking the returned pane ID. The terminal was already connected. With periodic sampling alone the median was 1,283 ms (1,077–1,377 ms). Waking the observer on enqueue reduced the median to 180.5 ms (174–220 ms). These are two short runs over the same SSH route. Network and process startup times vary.

To repeat, execute this inside a disposable YAM SSH terminal before and after a change.

```sh
python3 - <<'PY'
import json, os, statistics, subprocess, time
samples = []
for _ in range(8):
    start = time.monotonic()
    state = json.loads(subprocess.check_output(["yam", "inspect"]))
    assert state["your_pane"] == os.environ["YAM_PANE"]
    samples.append(round(1000 * (time.monotonic() - start)))
print(samples, "median", statistics.median(samples), "ms")
PY
```

## Repeat the comparison

For a reattachment check, alternate between a fixed-size app pane and a selector tab 30 times. In a debug build on macOS 26.5.2 the host had 25 open file descriptors while attached both before and after the run. Samples every five cycles on the other tab all had 19. Attached resident memory changed from 128,224 to 132,752 KiB. The image returned after the last switch. These short samples check stream teardown and reconnection. Longer runs and multiple displays still need measurement.

1. Use `YAM_BUILD_DIR=.build/profile bash scripts/build.sh release` on each revision. Run its executable with a separate temporary `YAM_HOME`, the same screen scale, one shell, and the same window bounds. Use that home for CLI commands as well. Finish onboarding before profiling.
2. Record `ps -p "$pid" -o time= -o rss=` at the start and end of each interval. Divide the difference in CPU seconds by elapsed wall seconds and multiply by 100 for percent of one core. Divide RSS in KiB by 1024. These are YAM GUI process measurements. Helper, shell and Calculator processes are excluded.
3. Start `sample "$pid" 5 2 -file ".build/After-$task.sample"` in parallel. Use the names `idle`, `typing`, `resize`, `live` and `restore`. For typing and resize start 200 ms in and space commands evenly over 4.3 seconds.
4. Leave the shell alone. Next send ten numbered `echo render-pass-00` commands via `yam send PANE COMMAND --enter` and verify the last with `yam capture`. Add a second shell with `yam split shell`, wait two seconds, then run `yam resize SPLIT FRACTION` for indices 0 through 109 with the fraction rounded to four decimals from `0.5 + 0.12 * sin(i * π / 18)`. Get pane and split IDs from `yam list`. Confirm both shells still exist and close the new shell.
5. With Calculator initially closed, use `yam app Calculator`, wait three seconds and sample the still panel. Quit the test build and sample the new process as it restores. Check the actual two panels, then close the disposable session.
6. Run `python3 scripts/flame.py .build/After docs/optimized.svg`. Use prefix `.build/Before` and `--baseline` for the first revision. Keep raw traces local.

Graphs group adjacent frames by framework and omit the main run loop waiting for input. Other waits can remain. The counts are main-thread wall samples, scaled separately for each scenario. Hover over blocks to see their grouped stack. Zero retained idle samples means the thread was in the omitted wait at every sample.

## Switching back to a live window

Run `python3 tests/window_lifecycle.py PATH/TO/YAM.app --measure` with a disposable test build. This test uses a color-changing window. It samples 24 changes, 90 divider updates and 30 returns to the window tab on one Mac. It compares an earlier build (`69c7919`) with a build that reuses a validated window reference and discards late frames from a retired stream.

| Metric | Earlier build | Revised build |
| --- | ---: | ---: |
| First frame | 669 ms | 584 ms |
| Return to tab, median / p95 | 315 / 333 ms | 272 / 281 ms |
| Frame display timestamp to draw, median / p95 | 26 / 41 ms | 19 / 30 ms |
| Draws during resize, including redraws | 211 | 213 |
| Idle CPU with the probe attached | 5.8% | 6.8% |
| Attached memory, start → end | 108.3 → 108.6 MiB | 114.7 → 115.0 MiB |
| Open files, attached → hidden → released | 15 → 9 → 9 | 17 → 11 → 11 |

The median return improved by 43 ms in this run. Idle CPU, memory and file counts were higher. Six descriptors closed on hide in both runs, and the count stayed flat after release. Draw timing excludes input processing and panel scanout. Repeat across machines before generalizing these numbers.

### When the stream produces no frames

Run `python3 tests/window_lifecycle.py PATH/TO/YAM.app --measure --verify-frames` to sample the disposable host window independently. This mode includes the time to take each screenshot and the interval between samples. Use it to compare startup and tab switches on the same machine. It cannot establish live frame rate or presentation latency.

On macOS 26.5.2 the stream observer timed out before receiving a sample. In two signed release builds I changed the wait before requesting the first still from 1,200 to 250 ms. The observer checked 24 color changes, 90 divider updates, 30 tab returns and release. Both runs reported 0.6% idle host CPU and nine open files throughout the switch samples and after release.

| Time to observe the requested content | 1,200 ms wait | 250 ms wait |
| --- | ---: | ---: |
| First attachment | 2,766 ms | 1,853 ms |
| Tab return, median / p95 | 2,410 / 2,609 ms | 1,510 / 1,552 ms |
| Color change after startup, median / p95 | 701 / 729 ms | 707 / 878 ms |

The change shortened the blank interval on a switch. Individual color changes remained slow in this mode, with a higher p95 in the second run. When live frames arrive, YAM cancels the still requests.

### Capture queue exhaustion

On macOS 26.5.2, an independent test window alternated green and magenta. ScreenCaptureKit accepted the request, but the per-user `replayd` process logged `SCRemoteQueue_CreateSenderQueue` failures with error 24 (`EMFILE`). It held 254 descriptors, including 246 pipe ends, against a soft limit of 256. All three sender queues were null. After restarting only that service, the same binary and window produced the following results over two seconds.

| Measurement | Before | After |
| --- | ---: | ---: |
| Screen callbacks | 0 | 120 |
| Buffers with an image | 0 | 64 |
| Pipe descriptors after stop | 246 | 0 |

Exiting a disposable client during startup left nine pipe descriptors per affected stream. Two such exits left 18. This reproduces one path to exhaustion. The original descriptors cannot be attributed to individual clients after they disconnect. With ordered shutdown, eight runs requesting exit between 0 and 125 ms after starting returned to zero pipes each time.

Use `python3 tests/window_lifecycle.py PATH/TO/YAM.app --capture-quit` to check a normal quit during attachment. The test verifies that capture stopped before process exit and the borrowed window returned to its original bounds. Use `--measure` to check video delivery in both the pane and the observer. On the updated signed debug build, all 32 attachments displayed live video. The 24 marker changes took 35 ms at the median and 55 ms at p95. The service had zero pipe descriptors before and after the run.

For diagnosis, set `YAM_TRACE_CAPTURE=1` when launching a test build. Look for `YAM_CAPTURE` lines on standard output. They identify each capture by a random ID and distinguish `started` from `live` and `snapshot`. The first live frame can precede the start completion. A static window alone does not establish a stall. Check a changing test window and the service log before drawing conclusions.

## Mobile preview traffic

I measured one active Claude Code terminal and one local WebKit page in the same test workspace, connected to a Simulator over loopback. I requested each image, kept the SHA-256 digest, and requested that pane five more times without changing its contents. Each row counts the encoded JSON reply, including the two-panel list and activity metadata.

| Panel | First reply | Each of five unchanged replies |
| --- | ---: | ---: |
| Terminal | 93,039 bytes | 706 bytes |
| Web page | 64,678 bytes | 769 bytes |

Across those five unchanged pairs, payload size fell from 788,585 bytes to 7,375 bytes. The measurement excludes requests, framing and TLS overhead. Moving content can still require a complete JPEG. The Mac still renders and encodes a frame to check for changes. The client discards cached frames and digests when access, selection or connection state changes. Run `bash scripts/check.sh` to exercise the deterministic frame case and the encrypted client’s eviction and reconnect paths.

## Mobile input during idle refresh

The phone used to check for pending input every 100 ms between frames. It now cancels the wait when you type or switch panels. Decoding a new preview also runs off the UI thread.

To isolate the scheduling delay, I built the Swift client and Mac listener with `swiftc -O` on one Mac. I compared the client in `abf7bb0` with build 8 using a single terminal and an encrypted loopback connection. Each of 30 refreshes returned a new sequence number. After the client received number `i` (1 through 30), I waited `5 + (37 × i) % 90` ms, sent Up, and measured until the listener handled it. The listener acknowledged every input exactly once.

| Version | Median | 95th percentile |
| --- | ---: | ---: |
| Periodic checks | 43.50 ms | 87.79 ms |
| Interruptible wait | 1.07 ms | 2.74 ms |

These figures exclude Wi-Fi, terminal processing and screen redraw. If a refresh is already in flight, input still waits for its reply.
