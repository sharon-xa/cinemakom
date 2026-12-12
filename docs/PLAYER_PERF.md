# Player smoothness on Linux: the plan

How video reaches the screen on Linux desktop, what makes it hitch, how we
measure it exactly, and milestones V0–V5 as checkboxes. Started 2026-12-02.
Phones and TVs use ExoPlayer and aren't part of this (the owner: "on my
phone it's working perfectly fine"). Windows gets its own pass later (V5),
with the same measurement.

Related: docs/PLAYER.md §13 (the findings of 2026-12-02) and §14 (the Linux
render rows), docs/MEMORY.md (memory targets every change here must keep),
`third_party/README.md` (our media_kit_video changes).

> **Status (2026-12-07):** V0–V4 done (§6): the layer is on by default on
> Wayland, no hitches on the laptop, raster p90 under 1 ms on this PC,
> memory better; the owner watched a 4K film on the AppImage
> `v2.0.0-145-g8a98fda` on this PC and the laptop and checked speed, styled
> subtitles, Up next, the lock and Arabic over the video. **V5 (Windows,
> 2026-12-09):** picture and sound in sync as with plain mpv, every frame
> within one refresh at 300 and 240 Hz (§6); **left:** a 60 Hz screen.
> **2026-12-12:** hitches were back on the laptop, and the player crashed
> once: both fixed and measured there (§6, V6); **left:** KDE.

## 1. What the owner saw (2026-12-02)

1. After the move to Flutter 3.50.1: "the video player is lagging very hard
   on both machines". **Fixed the same day** (PLAYER.md §13): Flutter 3.50
   leaves no EGL context current on the platform thread, so media_kit_video
   fell back to S/W rendering, every frame drawn on the CPU. Laptop, local
   4K: ~1,780 frames in 55 s instead of ~2,640, seeks 2–3× slower. Our copy
   now finds Flutter's EGL display itself (`video_output.cc`).
2. Then: "it's better but still visible, on the laptop only". **Open**: the
   subject of this plan.

## 2. Why it hitches (what's known)

- **No dropped or late frames.** mpv's counters stay at 0, on The Odyssey's
  live 4K and on test clips, inside the AppImage. The player keeps up.
- **Frames land on the wrong refresh.** A 23.976 fps video on a 60 Hz screen
  should show each frame for 2 or 3 refreshes, in turn. About twice a second
  on the laptop, a frame stays 4 and the next 1 (a visible stutter), in
  clusters. The same on Flutter 3.47.9: not from the upgrade.
- **The cause:** media_kit_video draws the video as a texture inside
  Flutter's frame, and Flutter's Linux embedder presents frames on a 60 Hz
  timer of its own, not tied to the display's refresh (no vsync on Linux).
  A frame due near a refresh boundary sometimes misses it.
- **Laptop only, in practice:** at 60 Hz a missed refresh is 17 ms, which
  shows. This PC's screen (120 Hz now, 200 Hz VRR possible) misses by 8 ms
  or less.
- **Plain mpv is the target.** On the laptop it shows the same clip with no
  hitches at all: its Wayland output schedules each frame for a chosen
  refresh from the compositor's presentation times.

## 3. The owner's decisions

1. **2026-12-02:** fix it rather than accept it; not by reverting Flutter.
2. **2026-12-02:** option 1, mpv's display sync on the texture path, was
   tried and dropped (16 hitches instead of 24 on the laptop, 1 skipped
   frame, mpv mistimed 59; it times frames to Flutter's renders, which
   aren't the display's).
3. **2026-12-02:** option 2, **the video in its own Wayland subsurface**,
   under Flutter's, presented on the compositor's timing. A prototype first
   (done, §6), then finish it.
4. **2026-12-06:** only Wayland is supported on Linux. X11 isn't checked
   or fixed (its video renders on the CPU, PLAYER.md §13).
5. **2026-12-06:** the laptop is measured **on battery, in power-saver**
   (`powerprofilesctl get` says `power-saver`, the charger out): the worst
   case, and how the owner watches. Every target in §4 holds there.
6. **2026-12-07:** the AppImage's mpv gets **both** fixes (§6, V2): VA-API
   decoding without copying frames back, and PipeWire sound. Together they
   are what the system's mpv has: ~0 hitches, the picture in step with the
   sound (no delay), faster seeks, less power. Then the same day: the
   AppImage supports Ubuntu 24.04 and newer (and the other distros from
   then on), built on 24.04, whose libpipewire is new enough, so mpv uses
   the system's PipeWire and we ship none (docs/PACKAGING.md §3).
7. **2026-12-07:** V3 starts with those AppImage fixes, before finishing
   the layer: the AppImage is what the owner watches with, and every later
   measurement then uses the final playback path.
8. **2026-12-07:** no power-state check in `tool/cadence_appimage.sh`
   (V0): the owner doesn't need it. Decision 5 still holds for the
   laptop's runs; whoever measures notes the power state.

## 4. How we measure (exactly)

The test that catches what the owner sees: a clip whose every frame shows
its own number, played by the app, the screen recorded at the display's
rate, each recorded frame's number read back.

```
tool/cadence_clip.sh build/cadence/numbered4k24.mp4     # once, ~4 min, 38 MB
                                    # (other rates: <out> 1680 <fps>, ~10 min)
tool/serve_video.py build/cadence/numbered4k24.mp4      # serves it on :8765
tool/build_appimage.sh -o <dir> --label cadence -- \
  -t integration_test/memory_test.dart --dart-define=MEMORY_SCENARIO=perf \
  --dart-define=MEMORY_STREAM=http://127.0.0.1:8765/clip.mp4 \
  --dart-define=PERF_ROUNDS=1                            # a perf-test AppImage
tool/cadence_appimage.sh <AppImage> <out dir> <name> [Hz]  # plays it, records 22 s
CINEMAKOM_VIDEO_LAYER=0 tool/cadence_appimage.sh ...           # the same on the texture
tool/cadence_appimage.sh --plain-mpv <clip> <out dir> <name> [Hz]  # plain mpv, recorded the same way
tool/screen_cadence.py <out dir>/<name>.mp4 --numbered --rate <Hz> [--fps <fps>]
tool/test_native.sh                 # the scheduler's tests (frame_schedule.h)
```

- **The clip** (`tool/cadence_clip.sh`): 4K, 23.976 fps, 28 minutes (the
  perf test opens at 20:00 and seeks 5 minutes on), each frame 18 bars: a
  white marker at each end around its number in 16 bits (mid grey 0,
  white 1).
- **The recording:** `gpu-screen-recorder -w screen -f <Hz> -fm cfr`, on the
  laptop (Hyprland) and this PC (KDE; installed 2026-12-02). The app's
  window must be in front: on KDE `tool/cadence_appimage.sh` raises it
  (the app's, or plain mpv's by its pid) with a KWin script just before
  recording, and prints `KDE: window raised: <title>` or `not found`.
- **The reader** (`tool/screen_cadence.py --numbered`): finds the bars on
  three rows (two must agree, so another window on the same row isn't
  misread), learns the two grey levels from each frame (recorders map them
  differently: 128/235 come out 41/154 on this PC), and reports how many
  refreshes each frame stayed, skipped and out-of-order frames, and the
  **hitches**: frames held any other count than the rate's (2 or 3 at
  60 Hz, 5 at 120 Hz), per minute.
- **mpv's side** comes in the same run: the perf test's `perf #1` line has
  dropped, decoder-dropped, late and mistimed frames, Flutter's raster
  times, stalls, start and seek times.
- **Always against plain mpv** on the same machine and clip
  (`tool/cadence_appimage.sh --plain-mpv`: `mpv --hwdec=auto --start=1200
  <clip>`, windowed, recorded the same way; its `plain mpv` line has
  mpv's dropped, decoder-dropped and late frames and `hwdec-current`, from
  mpv's IPC).
- The A/B comes from one build: the layer is the default on Wayland, and
  `CINEMAKOM_VIDEO_LAYER=0` switches to the texture at run time.
- **The layer on screen** (V3): the memory test's `layer` scenario
  (`MEMORY_SCENARIO=layer`, with `MEMORY_STREAM`) opens the player and
  steps through the three fits, paused, full screen and back, a pause for
  resizing the window from outside, the window hidden and shown, close,
  open again, close; it prints `LAYER_STEP <name>` at each step. A watcher
  script reads the app's output, takes a screenshot at each step (`grim`
  on Hyprland, `spectacle -b -n -f` on KDE), resizes the window at
  `resize` (`hyprctl dispatch 'hl.dsp.window.resize(...)'`, a KWin script
  setting `frameGeometry`) and records the screen at 60 fps for the
  transitions, read frame by frame.
- **The layer's own log** (V2): every 240 frames it prints what the
  compositor's presentation feedback said: how many refreshes each frame
  stayed, hitches, frames shown a refresh late or early (the lead was
  wrong), pushed (ready too late for their refresh), the refresh period,
  the lead, the delay, the targets' jitter, the longest draw and mpv's
  `hwdec-current`. It agrees with the recordings, and needs no recorder.
  `CINEMAKOM_VIDEO_LAYER_TRACE=1` adds two lines a frame: its plan, and
  when it was shown (how long the commit took, how far off the plan).
- **Plain mpv by the same feedback, without a recorder** (2026-12-12):
  `WAYLAND_DEBUG=client mpv --no-config --hwdec=vaapi <file> 2> log`, then
  the differences between the sequence numbers (the fifth and sixth
  arguments, high and low) of its `wp_presentation_feedback.presented` lines: 2 and 3 at
  24 fps on 60 Hz. Drop repeats of the same number (two reports a refresh).
- **Nobody touches the laptop during a run:** on another workspace the video
  isn't shown, so the run is void. Several runs each: a collision with
  something that redraws once a second depends on when playback started.
- **Recording at 240 fps** tells recorder jitter (a 7 next to a 9) from a
  hitch on a 60 Hz screen (4 = 1 refresh, 16 = 4), but it loads the laptop:
  with the AppImage's `vaapi-copy` the video itself crawled while it
  recorded. Plain mpv's window also reads unevenly at 240 (9/10/11). So:
  60 fps for plain mpv and the AppImage, 240 for the layer with zero-copy
  decoding, and the layer's log for everything.
- **Pitfalls met:** a locally built plugin dropped into an extracted
  AppImage loads a second libmpv and crashes (issue #15, fixed for local
  builds); build the test AppImage in Docker instead. The laptop's test app
  can open on another workspace: check a frame of the recording.

**On Windows, and picture against sound** (2026-12-09, V5):

```
tool/cadence_clip.sh build/cadence/numbered4k24-beeps.mp4 1680 24000/1001 beeps
                  # the same clip, with silence and a 30 ms 1 kHz beep starting
                  # exactly when frames 0, 24, 48, ... are due (~5 min, 25 MB)
python -I tool/serve_video.py build/cadence/numbered4k24-beeps.mp4
fvm flutter build windows --release -t integration_test/memory_test.dart \
  --dart-define=MEMORY_SCENARIO=perf \
  --dart-define=MEMORY_STREAM=http://127.0.0.1:8765/clip.mp4 \
  --dart-define=PERF_ROUNDS=1   # copy build/windows/x64/runner/Release aside, run
                                # its cinemakom.exe from the repo (stdout to a file)
tool/av_sync.py --monitor 0 --rate 300 --seconds 20   # ~16 s after the start,
                                # the pointer off the window; --monitor 1 --rate 240
mpv --no-config --hwdec=auto --start=1200 <url>   # plain mpv: the same build as
                                # the app's libmpv (shinchiro 20261111, mpv-x86_64-…7z)
```

- **`tool/av_sync.py`** (Windows; `pip install dxcam soundcard numpy`, in a
  venv): watches the screen through Desktop Duplication (each update
  Windows composes, timed as it arrives; only three rows across the bars
  are kept and decoded afterwards, so the loop keeps up with the app's 300
  updates a second) and records what the default output is sent (WASAPI
  loopback), both on `time.perf_counter`. It reports the cadence as
  `screen_cadence.py` does, and **sound after picture**: each beep's start
  minus the moment its frame came on screen. Loopback is what Windows hands
  the device, before the device's own latency, so compare with plain mpv
  measured the same way, never with zero.
- At 240 Hz Desktop Duplication reports the app's updates at Flutter's
  300 Hz (Flutter's frame clock is the main monitor's, docs/DESKTOP.md
  §8.12), so a frame's time there can be off by one refresh either way;
  plain mpv reads 9/10/11 there too.
- A first version decoded the rows inside the capture loop: it fell behind
  the app's updates and doubled its off-by-one counts (24–56 at 300 Hz,
  against 12 decoded afterwards).

**Targets** (the laptop on battery, power-saver: §3 decision 5): 0 dropped
and 0 skipped frames, and no stalls; hitches no more than plain mpv's on
the same machine and power state (laptop on battery, power-saver: 0 in
21 s, twice, 2026-12-06); Flutter's raster p90 under
the frame budget with the controls up; start, seeks and memory no worse
than today's (docs/MEMORY.md T1–T4).

## 5. The design (option 2)

```
 Flutter's subsurface: controls, seek bar,   ← cleared to transparent
 menus, subtitles (Flutter 3.50 draws a        each frame by Flutter
 Wayland window into one)
 Our subsurface: the video (mpv)             ← placed above the window,
                                               below Flutter's
 The window (GTK), Flutter's background colour
```

- `third_party/media_kit_video/linux/video_layer.cc`: the subsurface on the
  window's `wl_surface` (`place_above` the parent puts it below Flutter's,
  which needs no access to Flutter's internals), desync, an empty input
  region; an EGL window surface on it with mpv's context; a render thread
  that renders, sets alpha opaque (mpv leaves it at 0), and presents each
  frame on the refresh it picks (V2, below), then reports the swap to mpv.
- The player paints nothing behind the video (`PlayerEngine.videoUnderApp`:
  a transparent `Scaffold`, no texture in the tree). The texture's populate
  never renders mpv while a layer exists (two threads mustn't).
- **Who decides (V3):** `MediaKitEngine` asks for the layer on Wayland
  unless `CINEMAKOM_VIDEO_LAYER=0` (`VideoControllerConfiguration
  .linuxVideoLayer`), then asks media_kit_video whether it got one
  (`VideoOutputManager.UsesLayer`). Without one (no `wl_subcompositor`, no
  EGL surface, not a Wayland window: each logged) it draws the texture,
  over the same black window. The screenshot tests turn the layer off
  (`MediaKitEngine.videoLayerAllowed`): Flutter's screenshots can't see it.
- **Shown while its page is on screen (V3):** the layer starts hidden;
  the engine's video widget shows it (`SetLayerVisible`) while its route
  isn't gone and no page covers it completely, so closing cross-fades the
  video into the page under it, as the texture did. Hidden, the surface
  has no buffer and mpv's frames are taken without drawing
  (`MPV_RENDER_PARAM_SKIP_RENDERING`), so playback goes on.
- **Fits in mpv (V3):** the layer has the whole window, so the player's fit
  is mpv's: fit `keepaspect=yes`, fill `panscan=1`, stretch
  `keepaspect=no`. mpv applies a change at once, playing or paused.
- **Resizes land with the window's (V3):** on a new size the subsurface is
  synchronized, the GTK thread waits (at most 50 ms) until the render
  thread has committed a buffer of that size, and GTK's own commit of the
  window then applies both in one compositor frame; after it the
  subsurface is desynchronized again. A frame waiting for its refresh at
  the old size is dropped and the current one drawn at once. Without
  this the video kept its old size for 1–2 frames after the window's
  (§6).
- **A new window surface (V3):** GTK destroys the window's `wl_surface`
  when the window is hidden and makes another when it's shown; the layer
  drops its subsurface on `unmap` and makes one on the new surface on
  `map`. The app never hides its window today.

## 6. Results so far (prototype, 2026-12-02)

Numbered clip, ~21 s each.

| Hitches | Texture (today) | Layer, display sync | Layer, audio sync | Plain mpv |
|---|---|---|---|---|
| This PC, 120 Hz | 28 | **4** (mistimed 2) | – | 36 (windowed) |
| Laptop, 60 Hz | 42 (24 in another run) | 20–34 (`4222` bursts, mistimed 53–81) | 20 (single `41`s) | **0** |

- Flutter's controls, seek bar and Arabic subtitles draw over the layer
  (screenshots); `player_perf_test` passes with it.
- Raster p90 0.5–0.9 ms with the layer, 28–30 ms on the texture (Flutter no
  longer waits for mpv's frame time).
- The layer's swaps on the laptop: every 16.67 ms, ~0 early or late. So the
  compositor side is right; the leftover hitches are which refresh mpv's
  frame goes to.

**Flutter 3.50.2 (2026-12-06).** Its Linux fix (PLAYER.md §13) doesn't
change when Flutter presents. The laptop, the same session, the 3.50.1
prototype AppImage and a 3.50.2 one (`cadence-3502`), the numbered clip
(`numbered2.mp4` there):

| Laptop hitches, ~21 s | 3.50.1 | 3.50.2 |
|---|---|---|
| Texture | 22, 27, (110) | 12, 19, (155) |
| Layer, audio sync | 17 | 22, 18, 17 |
| Plain mpv (0.42) | 0, 0 | |

- The laptop was **on battery, power-saver** (the rows above didn't note
  the power state). In brackets, a run where the texture **stalled**: frames
  held 7–8 refreshes (~7.5 shown a second) for a stretch, 208 and 311
  skipped, while mpv still counted 0 dropped and 0 late. One run in three
  on each version, never on the layer (four runs). Battery and
  power-saver is the case to fix (§3 decision 5), so this is a real
  problem.
- 3.50.2 is no worse; the texture may be a little better.

**V2, frame scheduling (2026-12-07).** The layer now draws each frame as
mpv hands it over (`BLOCK_FOR_TARGET_TIME=0`), picks the refresh to show it
on (`frame_schedule.h`: the targets smoothed by an alpha-beta filter, the
nearest refresh with hysteresis around the midpoint) and commits it a
*lead* before that refresh, with swap interval 0. `wp_presentation` feedback
gives the refresh grid and moves the lead (a frame shown a refresh late
adds an eighth of a refresh, one early takes it away; changed 2026-12-12,
below): 20.8 ms on the
laptop's Hyprland, 6.5–6.9 ms on this PC's KDE. The prototype's audio and
display sync are gone (17–34 hitches on the laptop, against 0 for this).
Unit tests: `tool/test_native.sh` (480 simulated display and frame-rate
pairs, clock steps, late frames, the lead).

The laptop at 60 Hz, power-saver, numbered clip. **Plugged in** for all of
these ("Charging", then "Full"), not on battery as §3 decision 5 asks:

| Laptop | Recorded, 21 s | The layer's log, per 240 frames |
|---|---|---|
| Plain mpv | 0 (six runs) | – |
| Layer, the system's libmpv (PipeWire, zero-copy `vaapi`) | 0 in 6 of 7 at 60 fps; 0 at 240 fps (4 runs) | 0 (the seek block 2–5) |
| The same on PulseAudio (`ao=pulse`), before the delay | 4–9 at 240 fps | 3–8, ~50 pushed |
| The same on PulseAudio, with the delay | 0–2 at 240 fps | 0–2, delay 33 ms |
| The AppImage (its mpv: PulseAudio, `vaapi-copy`), before the delay | (unreadable, below) | 8–14, 57–90 pushed |
| The AppImage, with the delay | (unreadable, below) | 1–4, delay 33 ms |

- **What PulseAudio does.** With PipeWire mpv hands each frame over one
  frame (41.4 ms) before its target, every time. On PulseAudio how early
  it comes slides about 1 ms a frame, from 41 ms down to 7, then jumps
  back, and the targets jitter up to 18 ms. A frame that comes later than
  the lead (20.8 ms) plus its draw misses its refresh and is *pushed* to
  the next: a hitch. Plain mpv on PulseAudio has 0 (it only needs the frame
  drawn by its target). Not the cause: `report_swap` (none at all changes
  nothing), `pulse-latency-hacks` (nothing), `video-timing-offset=0.1`
  (worse, ~40 a block). The AppImage's mpv has no PipeWire output: Ubuntu
  22.04's libpipewire (0.3.48) is older than mpv 0.42 needs (0.3.57).
- **The delay** (`frame_schedule.h`): two pushed frames within 24 add a
  refresh of delay to every frame, up to 40 ms (video that late behind the
  sound is below what people notice, ~45 ms; plain mpv on Hyprland already
  shows frames about a refresh late); 480 frames in a row that would all
  have fit a refresh earlier take one back. The lateness becomes a steady
  offset instead of hitches. On PipeWire it stays 0.
- **Which part of the AppImage hitches** (the system's libmpv, with copy-back
  and PulseAudio forced, the layer's log, nothing recording, two runs each,
  the seek block left out): copy + PulseAudio 0–4 a block (~1.6 on
  average); zero-copy + PulseAudio ~0.3; copy + PipeWire ~0.3; zero-copy +
  PipeWire ~0.06. So the AppImage's own mpv build is fine: the pair is the
  problem, and either fix alone brings it to ~0 (V3). Copy-back also makes
  seeks 2–4 times slower (0.6–1.4 s against 0.1–0.4 s).
- **Other frame rates** (the system's libmpv, PipeWire, before the delay):
  25 fps 0 and 0 (plain mpv 0); 30 fps 0 and 0 in the layer's log, the
  recordings 0, 0 and one aliased one (102); 50 fps the right 1/2 cadence,
  0 hitches; 60 fps every frame on its own refresh, 0 hitches. At 50 and
  60 fps frames come only a frame early, less than the lead, so many were
  pushed a refresh, all the same way (no hitch); the delay now does that on
  purpose. Plain mpv's 50 and 60 fps recordings at 240 fps can't be read.
- **This PC** (KDE, 200 Hz, NVIDIA `nvdec`): the layer's log 0–1 a block
  away from the start and the seeks (lead 6.5–6.9 ms), raster p90 0.4 ms,
  0 dropped. Its 200 fps recordings can't tell (plain mpv read 152).
- **Recordings disagree with the compositor sometimes:** at 60 fps on a
  60 Hz screen the recorder aliases when its clock sits near the page flip
  (a 3 read as 4 next to a 2 read as 1, like a hitch). Recordings of the
  same AppImage read 13 for the old build and 68–98 for the new one, while
  the compositor's feedback said 8–14 and 1–4 a block. At 240 fps the
  AppImage itself crawled (~7 frames a second, both builds). The layer's
  log is what V3 and V4 go by, with recordings to check it.
- **On battery** (power-saver, "Discharging", 100 % to 96 %, the same
  day): the same as plugged in. Plain mpv 0 and 0. The layer with the
  system's libmpv: the 240 fps recordings only recorder pairs (7/9,
  11/13), the log 0 a block outside the start (1) and the seeks, delay 0,
  0 dropped. The AppImage: the log 0–3 a block, delay 33 ms, seeks
  0.3–1.3 s (the system's libmpv 0.1–0.3 s); its 60 fps recordings read
  52 and 12 (aliasing, above).
- The player tests pass with the layer on (`player_test`,
  `player_engine_test`).

**V3, the AppImage decodes without copies (2026-12-07).** The plugin gives
mpv the GPU's render node (from EGL) and the AppImage's mpv is built with
VA-API on DRM and the GL dmabuf interop (`mpv-vaapi-drm.patch`). The
laptop, on battery, power-saver, the AppImage with the layer:

| Laptop AppImage | Hitches a block (log) | Recorded, 240 fps, 21 s | Start | Seeks |
|---|---|---|---|---|
| Copy-back (`vaapi-copy`), V2 | 0–3 | (the video crawled) | 0.94–0.98 s | 0.26–1.26 s |
| Zero-copy (`vaapi`) | 0–2, ~0.4 on average | 1, 2 | 0.59–0.63 s | 0.10–0.32 s |

- Four runs, 0 dropped; the seek block 1–2. Still PulseAudio, so the delay
  stays 33 ms until the PipeWire item.
- On NVIDIA (this PC) nothing changes: `nvdec`, the node skipped. With it
  not skipped, mpv started nvidia-vaapi-driver (installed here) through
  the node, and one run in three crashed in FFmpeg freeing a frame; with
  the skip, five runs and no crash.

**V3, the AppImage plays through PipeWire (2026-12-07).** Built on Ubuntu
24.04 (§3 decision 6) with mpv's PipeWire output, against 24.04's
libpipewire 1.0.5; the system's library at run time (1.6.12 on both
machines). The laptop, on battery, power-saver, the layer's log:

| Laptop AppImage | Hitches a block | Delay | Target jitter | Seeks |
|---|---|---|---|---|
| Zero-copy, PulseAudio | 0–2, ~0.4 on average | 33 ms | up to 19 ms | 0.10–0.32 s |
| Zero-copy, PipeWire | 0 (1 at the start, 2 once; the seek block 4) | **0** | 0 | 0.10–0.31 s |
| The same, PipeWire unreachable (`PIPEWIRE_REMOTE` wrong) | 0–1 | 33 ms (PulseAudio) | up to 19 ms | 0.11–0.26 s |

- Four runs with PipeWire (two on a 22.04 test build with its own
  libpipewire, two on 24.04), 0 dropped: what the system's mpv does.
- Without PipeWire mpv falls back to PulseAudio by itself and plays on.
- This PC: `nvdec`, delay 0, 0 dropped, start 0.27–0.35 s.

**V3, the layer finished (2026-12-07).** The `layer` scenario (§4) on the
laptop (Hyprland, 1896×1026 tiled, on battery, power-saver, the system's
mpv) and this PC (KDE, 125 %, NVIDIA), screenshots and 60 fps recordings:

- **Fits:** fit letterboxes, fill crops to the window, stretch fills it;
  paused too.
- **Full screen** in and out, **resizes** (floating at 1000×650, 1500×800
  and 640×800 and back to tiled on the laptop; 1000×650, 1700×950, 640×900
  and maximised here): the video and the window change in the same frame.
  Before the synchronized resize, growing from 640×800 back to tiled left
  the video at its old size in the window's corner for 2 frames; the
  trace showed GTK commits the window 4–12 ms after the new size and our
  buffer came 2–12 ms after that. Hyprland's and KWin's own animations
  stretch or cross-fade a snapshot meanwhile, as for any window.
- **125 %:** GTK's scale is 2 for Flutter and the layer alike; in the
  stretch screenshot the video fills exactly the content area between the
  window's border pixels (x 480–2079, y 288–1187), not a pixel over or
  short.
- **Closing:** hidden at once, the window showed 7 black frames before
  Home faded in; shown until the page is gone, none (the video fades under
  Home as it did with the texture). Nothing of the video is left on Home,
  and opening again makes a new layer.
- **Hidden and shown:** the layer moves to the window's new surface and
  plays on. On KDE Flutter itself draws nothing after that (the texture
  path too, so it isn't the layer); on Hyprland it comes back. The app
  never hides its window.
- **Smoothness unchanged:** the laptop's layer log in those runs: 0
  hitches a block, delay 0, as before.
- **The fallback** (the layer refused by a test hook): the engine logs it,
  the texture plays, fits, full screen and resizing work;
  `player_test` passes on it.
- `player_test`, `player_engine_test` and `media_kit_engine_test` pass
  with the layer on by default (84 layers made and freed in the last);
  the screenshot tests draw the texture.

**V4, the finished build measured (2026-12-07).** Commit `b31cec2`: the
layer on by default. Everything in one session, each machine in its own
shell. The laptop on battery in power-saver (100 % to 93 %), the
perf-test AppImage (zero-copy VA-API, PipeWire), the numbered clip:

| Laptop | Recorded | The layer's log, per 240 frames | mpv |
|---|---|---|---|
| Plain mpv | 0 and 0 (60 fps) | – | – |
| The AppImage, 3 runs | 10, 0, 4 at 60 fps (aliasing, below) | 0 outside the start (0–1) and the seek block (2–5); delay 0 | 0 dropped, 0 late; start 0.63–0.64 s, seeks 0.10–0.26 s |
| The AppImage, 2 runs at 240 fps | 0: only 8s and 12s, the recorder's 7/9 and 11/13 pairs, one 15 | the same | the same |
| The texture (`CINEMAKOM_VIDEO_LAYER=0`) | 0 (60 fps) | – | 0 dropped |
| 25, 30, 50, 60 fps | – | 0 outside the start and the seeks; delay 0 at 25 and 30, 33 ms at 50, 17 ms at 60 (V2's on-purpose push) | 0 dropped |

- The 60 fps readings of the layer (4 next to 1, where the compositor
  says 0) are the recorder aliasing of §6; the 240 fps recordings, which
  tell, read 0.
- **This PC** (KDE, 200 Hz, `nvdec`), the same AppImage, three runs: 0
  dropped, 0 late, start 0.33–0.41 s, seeks 0.10–0.26 s; the log 0–3 a
  block outside the start and the seeks in two runs, as in V2; in the
  other, three blocks in the middle had 7–12 frames a refresh off (5 ms)
  while the lead went from 6.9 to 9 ms, and it settled again (KWin; not
  seen again).
- **Frame times** (`player_perf_test`, this PC, profile): raster p90
  **0.7–0.8 ms**, p99 1.0–2.1, 0 over budget in all four scenes, against
  32.9–34.8 / 35.1–37.7 ms and 17–37 % over 8.3 ms before
  (`baseline-pc-player_perf.json`): mpv no longer renders on Flutter's
  raster thread. UI p99 0.4–1.5 ms. `build/memory/v4-pc-player_perf.json`.
- **The phone** (`player_perf_test`, ExoPlayer, unchanged by the layer):
  raster p90 3.5–4.9 ms (baseline 3.9–5.4), 0–0.4 % over budget, RSS 638
  MB. `v4-phone-player_perf.json`.
- **The desktop frame-time test** (this PC, no player in it): five scenes
  as in docs/DESKTOP.md §8.7 or better; the first, Home's wheel in the
  gutter, had one frame of 17.6 ms (raster p99 14.8 ms, against 10.5 ms
  before), most likely the cold start. `v4-pc-desktop_perf.json`.
- **Memory** (docs/MEMORY.md T1, T2: release builds, 4 cycles of 20 s,
  anonymous memory):

  | | T1, the first close over start | T2, the 4th close over the 1st | Playing 4K |
  |---|---|---|---|
  | This PC | **+1 MB** (before: +17) | +7 (before: +9) | 283–302 MB (before: 284–340) |
  | The laptop | **+6 MB** (before, profile: +75) | 0 (before: −4) | 252–266 MB (before: 325–349) |

  The video's buffers live in the layer's own surface now, not in a
  Flutter texture. `endeavouros-desktop-cycle4-release-v4.json`,
  `omarchy-desktop-cycle4-release-v4.json`.
- The player tests (`player_test`, `player_engine_test`) pass on this PC,
  the layer made in each.

**A crash and the laptop's hitches again (2026-12-12).** The AppImage
crashed once in 16 playbacks, and 4K had 0–26 hitches a block on the laptop
(Hyprland 0.57.2), differing run by run; plain mpv 0–2.

- **The crash:** the layer's thread took mpv's EGL context while the GTK
  thread was still releasing it. Mesa (26.3.1) marks a context free before
  it has let go of it, then clears the window's buffers from it, and the
  first draw read a null framebuffer (`_mesa_bind_framebuffers`). A small
  program with the same handover crashed at the same instruction within
  1,000 tries; with the release finished first, 5,000 were fine. Now
  `video_layer_start` starts the thread after the release.
- **The hidden clocks:** the seek bar's two times kept ticking under the
  faded controls, so Flutter presented the whole window twice a second, and
  a frame committed next to that missed its refresh. Whether they met
  depended on when playback started, hence good and bad runs.
  `PlayerClock.hidden` stops them.
- **The lead:** each late frame moved it an eighth of a refresh earlier for
  good, so rare late frames (a busy GPU) took it to the early edge, where it
  bounced. Now it moves half a refresh, only on three wrong frames close
  together, and a move that had to be undone needs more the next time. It
  settles at 18.75 ms here.
- **Measured** with all three, 7 runs (5 in power-saver, 2 in performance):
  0 hitches in every block after the first, 0–6 in the first. Not measured
  on KDE yet.

**V5, Windows (2026-12-09).** The owner's Windows PC (docs/DESKTOP.md
§8.12: RTX 5070, the main monitor 1920 × 1080 at 300 Hz, a second 2560 ×
1440 at 240 Hz), Flutter 3.50.2, the texture path as it ships (media_kit's
ANGLE/D3D11 texture, `d3d11va`, WASAPI sound to the monitor's speakers),
the beeps clip served locally, 20 s from 20:00 each:

| | App, 300 Hz | Plain mpv, 300 Hz | App, 240 Hz | Plain mpv, 240 Hz |
|---|---|---|---|---|
| Sound after picture, median | −26.0, −25.8, −25.7 ms | −24.4, −23.7 ms | −25.8, −26.7 ms | −24.6, −24.3 ms |
| Its spread (stdev), range | 1.0–1.6 ms, 7 ms at most | 1.0–1.2 ms | 1.6 ms | 1.5 ms |
| Frames held other than expected (of ~479) | 12 | 1, 1 | 114 | 87, 85 |
| Skipped, out of order | 0 | 0 | 0 | 0 |

- **Picture and sound are in sync, as with plain mpv:** the app's sound
  leaves 1–2 ms earlier relative to the picture than mpv's, steady over
  20 beeps (no drift). Both sit ~25 ms before the picture in the loopback:
  that's the output's own latency, which mpv accounts for and the loopback
  doesn't see. Nothing like the Linux problems of §1 and §6.
- **Cadence:** at 23.976 fps a frame should stay 12 or 13 refreshes at
  300 Hz and 10 at 240 Hz. Every frame the app showed is within one
  refresh of that (3.3 or 4.2 ms): no hitch of the Linux kind (a frame 4
  and the next 1 at 60 Hz, 17 ms). Plain mpv is a little more even at
  300 Hz (1 against 12 of 479). At 240 Hz both read 9/10/11, the app
  somewhat more often; part of that is the capture (above).
- **mpv's own counts** (the perf test's `perf #1`): 0 dropped, 0
  decoder-dropped, 0 late, no stalls; start 208 ms, seeks 102–156 ms;
  Flutter's raster p50/p90/p99 0.2/0.3/0.4 ms.
- **So no Windows video layer is needed on this PC** (the second V5 box
  stays open only for a 60 Hz screen: there one refresh is 17 ms, the size
  of the Linux hitch, and the app's texture is timed by Flutter's frame
  clock, the main monitor's: not measured, no 60 Hz screen here).
- Raw times: `build/cadence/win-*.json` (`tool/av_sync.py --json`).

## 7. Milestones

### V0: Measuring tools
- [x] `tool/cadence_clip.sh`, `tool/screen_cadence.py --numbered`, `tool/cadence_appimage.sh`, `MEMORY_VIDEO` for the memory test's title *(2026-12-02)*
- [x] Baselines: the laptop (texture 24–42 hitches, plain mpv 0) and this PC (texture 28, plain mpv 36) *(2026-12-02)*
- [x] `tool/cadence_appimage.sh` raises the window on KDE by itself, and a `--plain-mpv` mode, so one command measures all three (the texture: `CINEMAKOM_VIDEO_LAYER=0`). Checked on this PC at 60 fps: plain mpv and the V4 AppImage both raised, 0 hitches, 0 skipped *(2026-12-07)*
- [x] ~~The laptop's runs are on battery, power-saver (§3 decision 5): `tool/cadence_appimage.sh` prints the power state and refuses another unless asked~~ Dropped (§3 decision 8) *(2026-12-07)*
- [x] Plain mpv again on the laptop on battery, power-saver: 0 hitches, 0 skipped, twice *(2026-12-06)*

### V1: Prototype of the layer
- [x] Subsurface, render thread, transparent player, no texture; off unless `CINEMAKOM_VIDEO_LAYER=1` *(2026-12-02, `1ec24a7`)*
- [x] Measured on both machines (§6) *(2026-12-02)*

### V2: Frame scheduling
- [x] Audio sync without mpv's blocking wait (`BLOCK_FOR_TARGET_TIME=0`): each frame's target time (`MPV_RENDER_PARAM_NEXT_FRAME_INFO`, in ns since mpv 0.37), smoothed, shown on its nearest refresh (`frame_schedule.h`, tested by `tool/test_native.sh`) *(2026-12-07)*
- [x] The presentation-time protocol (`wp_presentation`) for the refresh grid and the lead; swap times alone don't say when a frame was shown *(2026-12-07)*
- [x] A delay of whole refreshes when frames keep coming too late (mpv on PulseAudio) *(2026-12-07)*
- [x] Measured: the laptop and this PC against plain mpv; 25, 30, 50 and 60 fps (§6) *(2026-12-07)*
- [x] The sync mode: scheduled, the only one; audio and display sync removed *(2026-12-07)*
- [x] The laptop again **on battery**, power-saver: the same as plugged in (§6) *(2026-12-07)*

### V3: Finish the layer
- [x] The AppImage's mpv, zero-copy VA-API: mpv built with VA-API on DRM (`linux/appimage/mpv-vaapi-drm.patch`), and media_kit_video giving the render API the GPU's render node (`MPV_RENDER_PARAM_DRM_DISPLAY_V2`), not NVIDIA's; copy-back stays the fallback (§6) *(2026-12-07)*
- [x] The AppImage's mpv, PipeWire output: built on Ubuntu 24.04 against its libpipewire, the system's at run time; PulseAudio is the fallback when PipeWire can't be reached (§6) *(2026-12-07)*
- [x] Then the laptop's AppImage against the system's mpv: 0 hitches a block and delay 0 in the layer's log, as the system's mpv (§6) *(2026-12-07)*
- [x] Resizing and maximising: the subsurface follows the view's size and position without a frame of the wrong size: synchronized resizes, the video and the window in the same frame (§5, §6) *(2026-12-07)*
- [x] Scale: integer scale and this PC's 125 %: the layer matches Flutter's content to the pixel (§6) *(2026-12-07)*
- [x] Full screen in and out *(2026-12-07)*
- [x] Fit modes in mpv instead of Flutter's `Video`: fit (`keepaspect`), fill (`panscan=1`), stretch (`keepaspect=no`), playing and paused *(2026-12-07)*
- [x] The page transition: shown while the player's page is on screen at all, hidden once it's gone or covered; nothing left on Home. Not hidden the moment the page starts to leave, as first planned: that flashed black for 7 frames (§6) *(2026-12-07)*
- [x] GTK recreates the window's `wl_surface` when the window is hidden and shown: the layer moves to the new surface (§6; Flutter itself draws nothing after it on KDE, layer or not) *(2026-12-07)*
- [x] Quality and episode switches, seeks, pause, speed, subtitles (plain and styled), Up next, the lock, Arabic: `player_test` (play, seek, quality, leave, resume, next episode) passes on the layer, and pause and the controls were seen over it; speed, styled subtitles, Up next, the lock and Arabic checked by the owner on the AppImage *(2026-12-07)*
- [x] Fallbacks: no `wl_subcompositor`, no EGL surface or not a Wayland window: the texture, logged by both sides; seen working with the layer refused (§6) *(2026-12-07)*
- [x] The screenshots tests keep the texture (`MediaKitEngine.videoLayerAllowed`) *(2026-12-07)*
- [x] On by default on Wayland; `CINEMAKOM_VIDEO_LAYER=0` keeps the texture *(2026-12-07)*

### V4: Check it
- [x] Every V2 measurement again with the finished build; the player tests, `player_perf_test`, the desktop frame-time test, a memory cycle (docs/MEMORY.md T1, T2): no hitches on the laptop, raster p90 under 1 ms, T1 +1 and +6 MB (§6) *(2026-12-07)*
- [x] The AppImage on the laptop and this PC; the owner watches a 4K film on each: done on `v2.0.0-145-g8a98fda` *(2026-12-07)*

### V5: Windows
- [x] The same measurement on the owner's Windows PC, and picture against sound (`tool/av_sync.py`: Desktop Duplication and WASAPI loopback on one clock, against plain mpv of the same build): in sync as plain mpv, every frame within one refresh at 300 and 240 Hz, 0 dropped (§6) *(2026-12-09)*
- [ ] A 60 Hz screen (a laptop, or the main monitor set to 60 Hz): the same measurement. If it hitches: the Windows version of the idea (a DirectComposition visual or a child window for the video, under Flutter's)

### V6: The laptop again (2026-12-12)
- [x] The crash as the video appears: the layer's thread starts after the context's release (§6) *(2026-12-12, `619b751`)*
- [x] The hitches: the hidden clocks stand still, and one late frame no longer moves the lead; 0 after the first block, as plain mpv (§6) *(2026-12-12, `619b751`)*
- [ ] This PC (KDE, NVIDIA): the layer's log over a 4K film with the new lead, before the next release
- [ ] The first 10 s still have 0–6 hitches a block while the film opens (plain mpv 2–3)
