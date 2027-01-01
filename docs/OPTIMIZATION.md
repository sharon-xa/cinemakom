# Faster, smaller and cleaner: the plan

> **Status (2027-01-02):** **3.2.0, released 2027-01-01, has all of this.** Z1 is done but for the player's own numbers on Windows (§2.1 has the baseline). What it found on the phone, the tablet and the laptop is fixed and measured: the start (Z5), Home's rows, Home behind a title, long seeks (Z6), and `cnativeapi` off Android (Z3). The tablet's 90 Hz can't be changed. **Z2 is done**, the website included. **Z3 and Z4 are done**, and seen on Windows (2027-01-01). **On the TCL TV** *(2026-12-29)* Z5 and Z6 are done: release builds draw with Skia again (4K stopped hitching), lists glide, and Home shows content after about 0.73 s instead of 1.04. **Z7 is done** but for running the split downloads on Windows and the phone. **Z8 is done** but for what its boxes say. Milestones Z0–Z8 are checkboxes: tick each as it's done, with the date and the numbers.

**The goal:** the app starts faster, runs smoother and is easier to work on, and each platform's build holds only what that platform uses. Android 7 is no longer supported: **3.1.1 is its last version** (the owner, 2026-12-28).

**What it isn't:** three separate apps. It stays one codebase; "separate versions" means separate contents. mpv in the Android app was the clearest case and is already gone (2026-12-27: the 64-bit APK went from 41.4 to 28.6 MB, the 32-bit from 38.4 to 26.4 MB, CRASHES.md §8).

## 1. Rules

1. **Measure, change, measure again.** A change stays only if its number gets better, or holds where the aim was cleaner code. Before and after run on the same device, in the same session.
2. **No saving is worth a slower app** (MEMORY.md §2.1).
3. **One change, one commit**, so a regression has one suspect. A refactor never travels with a change in behaviour.
4. **Judge start-up, size and memory on release builds.** Profile builds are for finding the cause, never for the verdict.
5. **Each area's own proof still applies:** PLAYER_PERF.md §4 for video on Linux, DOWNLOADS.md §9 for downloads, CRASHES.md §7 for the start, TV.md §9 for the TV.
6. Never run the tests and an APK build at the same time: both rewrite the plugin registrant.

## 2. What we know today

**Size** (arm64 APK, 29.9 MB, a crash-test build of 2026-12-28; sizes unpacked unless noted):

| Part | Size | Needed on Android? |
|---|---|---|
| `libflutter.so` | 11.35 MB | yes |
| `libapp.so` (our Dart code) | 11.01 MB | yes |
| `classes.dex` | 3.5 MB | yes |
| `libsqlite3.so` | 1.73 MB | yes |
| **`libcnativeapi.so`** | **1.48 MB** | **no: the desktop window library** |
| `libsentry.so` | 0.89 MB | yes |
| fonts | ~0.8 MB zipped | yes |
| media_kit's `hls1.4.10.js` | 0.37 MB (0.11 zipped) | no, nor on any platform |
| `app_icon_256.png` | small | no: Linux's window icon |

The Linux bundle is 36 MB (AppImage 26 MB). It holds the whole TV interface (`lib/tv`, 12,979 lines), because `useTvUi` reads `isTv`, which is only known at run time. Windows: 114 MB zip, 80 MB installer.

**Start-up**, from the process to the first screen: Linux 332 ms, the phone 314–354 ms, the tablet about 395 ms. A TV was never measured, and neither was the time from the first frame until Home shows content, on any device.

**Smoothness:** the phone and desktop are within their frame budgets, but for 1–2% of frames on the phone (Home scrolling, opening a title). The known slow spots:
- **The TV player:** 4K takes 4.7–7.2 s to start and far seeks 3.4–4.8 s, even from a server on the LAN, so it's the device and not the network (PLAYER.md §14).
- **TV genre pages:** close to the 16.7 ms budget (UI p90 about 15 ms).
- **4K on weak Windows PCs:** reported as possible, never reproduced (PACKAGING.md §4).
- **Linux's 60 fps limit** is Flutter's own timer. It needs our own engine build and stays a separate decision (DESKTOP.md §8.11).

### 2.1 The baseline (Z1, 2026-12-28)

Everything is on `3257c3d` plus Z1's own additions. The builds and raw numbers are in `build/baseline/` on the laptop (not in git; `flutter clean` deletes them).

**Size of the release APKs:** arm64 29.70 MB, 32-bit 27.21 MB, x86_64 30.95 MB. In the arm64 APK `libcnativeapi.so` takes 1.48 MB, uncompressed, so leaving it out makes the download that much smaller. The Linux bundle is 36.84 MB.

**Start-up** (cold, release builds, the median in ms after the process began, `tool/start_times.py`):

| | Laptop (20 starts) | Desktop PC (20) | Phone (14) | Tablet (14) | TV, the TCL (14) |
|---|---|---|---|---|---|
| Before the process | 83 | 61 | 102 | 136 | 151 |
| Android's part or the runner, until Dart | 172 | 199 | 86 | 126 | 225 |
| `run` (the app is built) | 224 | 246 | 125 | 178 | 377 |
| First frame | 284 | 303 | 156 | 190 | 428 |
| Home is built, its requests leave | 236 | 254 | 141 | 212 | 483 |
| **Home shows content** | **532** | **478** | **369** | **438** | **1,039** |
| First picture | 536 | 494 | 389 | 458 | 1,184 |

- **The biggest part is the wait for Home's first answer:** 295 ms on the laptop, 224 on the PC, 228 on the phone, 226 on the tablet. That's 47–62% of the time to content.
- **Much of it is opening the connection.** From the laptop the banner request takes 156–336 ms (74 KB), and 54–217 ms of that passes before the request can even leave (DNS, TCP, TLS). Opening it on `main`'s first line, beside the rest of the start, would overlap up to 55 ms (phone), 64 ms (laptop) or 86 ms (tablet). The request itself could leave then too, once the language is known.
- **On Android and TVs the first frame can be the splash**, because the settings open after `runApp`. So the first frame alone says little: judge by `content`.
- **On Linux, 105 ms pass between the engine and the plugins, and they aren't ours** (`perf`): GTK and Flutter load the graphics drivers and fonts there. On the desktop PC (RTX 3060 Ti) the same part takes 158 ms, most of it inside NVIDIA's driver. The laptop also had NVIDIA's driver package, without such a card, and every app tried it first: about 14 ms (14 starts each way, in turns). *It was removed on 2026-12-28, after this table's laptop column and before Z5's: the laptop again, without it, is below.*
- **On Linux, `package_info_plus` runs the program `stat` at every start** only to read our own version, and the start waits for it (about 15 of the 47 ms between `dirs` and `run`; the PC does it too). The build knows its version already.
- `videoGroups` is 516 KB of JSON and takes 505–674 ms from the laptop: the rows come well after the hero.

**Frame times** (profile builds; over budget, UI / raster):

| | Phone, 120 Hz | Tablet, 60 Hz in this test | Laptop and desktop PC, 60 Hz |
|---|---|---|---|
| Home scrolled | 1.0% / 0.9% | 2.8% / 0% | 0 / 0 |
| A long grid flung | 0.7% / 1.6% | 0.5% / 0% | 0 / 0 |
| A title opened and closed | 1.2% / 0.1% | 2.4% / 0% | not measured |
| 4K playing, controls, scrubbing, menu | 0–0.5% / 0.2–2.1% | within 16.7 ms | not measured |

- **The tablet gives our app 90 Hz, not 120.** Its refresh rate is set to 120 (the owner), and under a real finger's scroll its launcher and Settings run at 120, but Cinemakom at 90, though the window asks for the 120 Hz mode. Untouched, everything there drops to 60. **It's the tablet's own limit, and the app can't lift it** (Z6).
- **The scrolling test has no finger**, so the tablet runs it at 60 Hz. The test now reports the rate it ran at; judged against 8.3 ms the tablet looked four times worse than it is. With real swipes (`adb shell input swipe`), none of its 169 Home frames took 9 ms or more.
- **What the slow frames do** (the phone, `tool/ui_trace.py`): the worst, 13–14 ms, lays out a whole new Home row (`RenderSliverList`, then a list with all its posters) in one frame.
- **Opening or closing a title rebuilds all of Home behind it** (the tablet: 13 of the 21 ms of the slowest frame). `HomeScreen.didChangeDependencies` reads `TickerMode.valuesOf(context)`, so the whole page depends on being shown or hidden, only to reset `_wasOffline`. The TV's Home does the same (`tv_home_screen.dart`). The title page's own episodes and rows come after that (10–14 ms).
- The desktop PC had one frame over (19.8 ms, raster) in about 2,470. Both it (Ryzen 5 5500, RTX 3060 Ti) and the laptop (Lenovo 83EM, Intel graphics only) ran on an invisible 60 Hz sway screen, so real monitors still count as measured in DESKTOP.md.

**The player's start and seeks** (4K Endgame, H.264, the median of 3 rounds in ms, profile builds, **the film on the device itself**, so no network at all):

| | Start | −10 s | −30 s | +10 s | +5 min |
|---|---|---|---|---|---|
| Phone | 949 | 362 | 1,497 | 2,686 | 2,887 |
| Tablet | 1,027 | 359 | 1,498 | 2,896 | 3,302 |
| TV (TCL) | 1,346 | 258 | 1,842 | 3,695 | 256 (nearest keyframe) |

- **The slow seeks are the decoder's.** A seek is exact: ExoPlayer decodes from the keyframe before it up to the wanted frame. This film's keyframes are 2.7 s apart at the median and up to 10.4 s, which is up to 250 frames of 4K. Each seek took nearly the same time in every round.
- **A start takes about 1 s without the network** (1.3 s on the TV), 1.2–2.2 s the first time (3.8 s on the TV). What's more than that is the connection.
- No stalls, and closing the player brought its page back in 101 ms.
- **Wi-Fi can spoil this test.** With the film served from the laptop through `adb reverse` over Wi-Fi, the tablet's start took 4,110 ms and +10 s 2,212–5,379: the link carried 3–5 MB/s, hardly more than the film needs. So the film goes on the device (docs/MEMORY.md §4.4a). The TV's old numbers came over a faster link (~200 Mbit/s), but are worth measuring again this way.
- Highest memory (RSS) in the test: 635 MB on the phone, 490 MB on the tablet.

**The laptop again, without NVIDIA's driver** *(2026-12-29, on power, performance profile; raw numbers in `build/laptop-1229/`)*. On its real screen: Hyprland, native Wayland, 60 Hz (`tool/start_times.py linux --here`). Cold starts, the median in ms:

| | Baseline build, with the driver (sway, 20) | The same build, without (sway, 21) | The same build, without (Hyprland, 15) | `e9b3689` (Hyprland, 15) |
|---|---|---|---|---|
| Until Dart | 172 | 158 | 163 | 160 |
| First frame | 284 | 269 | 281 | **231** |
| Home shows content | 532 | 468 | 473 | **420** |
| First picture | 536 | 470 | 481 | **422** |

- **The driver cost about 15 ms a start**, all between the engine and the plugins (106 → 90 ms). The rest of the 64 ms on the same build is mostly Cinemana answering faster that day (294 → 248 ms).
- **The invisible sway screen is a fair stand-in** for starts and Flutter's frame times: `e9b3689` got 233 and 424 ms there. Not for memory after closing a video (454–528 MB there, 315–329 on Hyprland; not looked into).
- **Frame times** (`desktop_perf_test`): no frame over 16.7 ms with or without the driver, on sway or Hyprland. The slowest on Hyprland: 10.7 ms, the long poster grid.
- **The 4K player** (the film from the laptop itself, 3 rounds, with sound): start 116–158 ms, −10 s 154–155, −30 s 414–415, +10 s 363–364, +5 min 206–212. No dropped frames, no stalls. Hitches on screen come with the four seeks (3–4 a round); in ordinary playback only round 1 had any: 1 in the first 10 s and 2 later. On sway, without sound, two of six rounds had a slow seek (+10 s 827 and 932 ms, +5 min 3,414 once, with 14 dropped frames), cause unknown; none on Hyprland.

## 3. The profiling tools

No single tool replaces Flutter DevTools, because only it understands widgets and Dart code. The others show what it can't.

| Tool | For | State |
|---|---|---|
| [Flutter DevTools](https://docs.flutter.dev/tools/devtools/performance) | slow frames, rebuilds, Dart CPU and memory, app size | comes with our Flutter (2.61) |
| `tool/ui_trace.py` | the same data from a script: slow frames and what ran in them | in the repo |
| **Perfetto** | Android as a whole: start-up, threads, video decoding, dropped frames | on the phone and tablet; read traces here with `uv run --no-project --with perfetto python` |
| simpleperf | native and Java CPU on Android | in the NDK |
| `tool/start_times.py` | cold starts step by step, until Home shows content | in the repo (Z1) |
| `tool/build_sizes.py` | what a build is made of, and what changed between two | in the repo (Z1) |
| **perf + Hotspot** | native CPU on Linux (engine, mpv, our C++) | both installed; before use: `sudo sysctl kernel.perf_event_paranoid=1` (until the next reboot) |
| heaptrack | native memory on Linux | installed |

The finished app is still judged by the tests we have: `scroll_perf_test`, `tv_perf_test`, `desktop_perf_test`, `player_perf_test`, `memory_test` and `tool/tv_cadence.sh`.

## 4. Milestones

### Z0: Before starting
- **No release first** (the owner, 2026-12-28). What's waiting on `main` goes out together with this work, in the next release.
- [x] The commit this work starts from: **`5f5810e`** (2026-12-28). A later problem is either before it (what was already on `main`) or after it.
- [x] AGENTS.md points to this file. *(2026-12-28)*

### Z1: The baseline
- [x] The tools of §3 installed. *(2026-12-28)*
- [x] A script that writes one release build's sizes by part: `tool/build_sizes.py`, for an APK, the Linux bundle or the Windows folder. *(2026-12-28)*
- [x] Start-up by step on release builds, cold, the median of at least 14 starts. The app now also notes when **Home shows content** and its first picture, and writes all the times in one line of the activity log (`start`), which can be read on a release build of any device. They aren't steps of the start record: a crash report's last step stays the part that was running. *(2026-12-28)*
- [ ] The same on every device: the laptop, the desktop PC, the phone and the tablet are done *(2026-12-28)*, and the TCL *(2026-12-29)*. *Windows 2027-01-01, a fast PC (docs/DESKTOP.md §8.15): content 501 ms, first picture 544 (its times count from `main`; `start_times.py` itself doesn't start the app there).*
- [ ] The frame-time, memory and player tests once on each device, as the "before" row. *Frame times: the laptop, the desktop PC, the phone and the tablet done (2026-12-28). The player's frame times, start and seeks: the phone, the tablet and the TCL done (2026-12-29). Windows: the lists' frame times 2027-01-01 (DESKTOP.md §8.15); left: the player's. The long memory tests (MEMORY.md §4) run before and after a change that could move memory, not here.*
- [x] A trace of each slow spot, with its cause written here (§2.1). Z5 and Z6 are adjusted to what it shows. *Done: the start, a new Home row, opening a title, seeks (2026-12-28), TV genre pages, 4K on the TV (2026-12-29).*

### Z2: Android 8 and newer
- [x] `minSdk = 26` in `android/app/build.gradle.kts`, with the template's leftover TODO comments removed *(2026-12-28)*.
- [x] The old launcher icons (`mipmap-*dpi`) dropped through `tool/brand/generate.py`, and `drawable-v21`, a copy of `drawable`'s launch background *(2026-12-28)*. Android 8 and newer already took the adaptive icon at every density (`aapt2 dump badging`), and an Android 8 TV shows the same banner and icon with and without them.
- [x] The website keeps a link to 3.1.1 for Android 7, and says that newer versions need Android 8. 3.1.1 will still tell those users about new versions, which won't install: it reads only the version number, and an installed app can't be changed. *2026-12-28: live on cinemakom.com.*
- [x] README, CRASHES.md, DOWNLOADS.md §5.6 and the code comments say Android 8 *(2026-12-28)*. The release notes are written with the release: the sentences are in Z8.
- [x] A start on an Android 8 emulator, and `tool/recovery_test.py` there *(2026-12-28, Android 8.0)*: Home came with its content; recovery 12 checks, `start_record_test.py` as root 94, `crash_reports_test.py` 14, none failed. Downloads too, with the storage permission given and refused (DOWNLOADS.md §5.6).
- `WRITE_EXTERNAL_STORAGE` stays: Android 8 and 9 need it. `third_party/background_downloader` keeps its own `minSdk`, to stay close to upstream.
- Little speed or size came from this, as expected: about 0.03 MB. The gain is one Android version less to support and test.

### Z3: Only what each platform needs
**Android**
- [x] `cnativeapi` left out with the package's own setting in `pubspec.yaml` (`hooks: user_defines: cnativeapi: skip_platforms: [android]`). Only `full_screen.dart` uses it, on desktop. *2026-12-28: the arm64 APK went from 31.43 to 29.94 MB (−1.49); Linux keeps it.*
- [x] `app_icon_256.png` only on Linux (`platforms:` on the asset). *2026-12-28*
- [x] `file_selector` through its Linux and Windows packages (`lib/core/platform/file_dialogs.dart`). *2026-12-28: Android never opened it: all three places are behind `isDesktop`. The owner saved a poster and confirmed a download folder with the Linux build.*
- [x] ExoPlayer's HLS, DASH, RTSP and SmoothStreaming parts left out of `third_party/video_player_android`, which is our own copy now: Cinemana only serves MP4 (API.md §3). *2026-12-28: with the three items around it, the arm64 APK went from 28.17 to 27.90 MB. Checked on the tablet: a film plays, and so do the brightness and volume swipes.*

**Windows and Linux**
- [x] `isTv` is a constant `false` off Android, so the TV interface is left out. *2026-12-28: `libapp.so` on Linux went from 12.09 to 11.42 MB. The `CINEMAKOM_TV` define, which showed it in a Linux window, is gone too (the owner: desktop doesn't need it); `tv_screenshots_test` and the widget tests start `TvApp` themselves.*
- [x] `screen_brightness` through its Android package alone. *2026-12-28*
- [x] `volume_controller` and `share_plus` replaced by a few lines of our own Kotlin (`lib/core/platform/device_controls.dart`, `MainActivity.kt`). Both come as one package for all platforms, so they can't be left out of desktop any other way. Only the phone's gestures and the log's Share button use them. *2026-12-28: the whole Linux bundle went from 36.80 to 36.08 MB. The app that gets the log may read that one file and nothing else. Found on the way: the volume was read once, as the player opened, so a swipe after headphones connected or a volume key started from the wrong level; it's read as the finger lands now.*
- [x] Windows: ANGLE's `zlib.dll` left out (0.2 MB). *Built 2026-12-28: no other file of ANGLE imports or names it, and it can't even load on most PCs (it's a debug build that needs Visual Studio's debug runtime); PACKAGING.md §4 saw it never loaded. 2027-01-01: 4K and 1080p play without it on Windows 11, on the graphics card.*

**All**
- [x] A check in the release workflow and `tool/build_all.sh` that fails when one of these comes back: `tool/check_contents.py`. *2026-12-28: it names every one of them in the builds from before Z3, and nothing in the new ones. Its Windows part: 2027-01-01, on 3.2.0's release folder, nothing found.*
- The start is no faster or slower for it: 18 cold starts of each build in turn, medians before → after (ms): the first frame 246 → 246 on the tablet and 275 → 274 on the PC, Home's content 432 → 452 and 438 → 435 (the network is in that one). Z3 made the app smaller, not faster.
- Left alone: `hls1.4.10.js` (0.11 MB zipped: removing it means keeping our own copy of media_kit), and `jni` on desktop (it comes with `path_provider`).

### Z4: Dependencies
- [x] `mocktail` removed: nothing used it. Every other direct dependency is used. *2026-12-28*
- [x] The packages used in one place (`qr_flutter`, `package_info_plus`, `device_info_plus`, `http`, `file`) looked at one by one, and replaced only where our own code would be smaller and just as safe. *2026-12-28: `device_info_plus` is gone (one line of the activity log: `app_info.dart`; not yet seen on Windows). `qr_flutter` stays (the owner): drawing the codes ourselves was built and taken out again, as it makes every square of a code the same size on a 1080p TV and ours didn't. The others stay too: `flutter_cache_manager` needs `http` and `file` anyway, and `wakelock_plus` needs `package_info_plus`.*
- [x] Minor updates in small groups, the tests between them. *2026-12-28, two groups, 20 packages: the Flutter team's, the image cache and the code generator; then `sqflite`, `jni` and `native_toolchain_c`. The full suite passed after each. The smoke test passed on the tablet, and 14 cold starts of each build on the PC were the same (the first frame 268 → 276 ms, Home's content 443 → 436).*
  - *The same day, on the owner's word, the 11 held back for being new: `dio` 5.12.0; `sqlite3` 3.9.4, `archive`, `image`, `xml`, `petitparser` and `safe_local_storage`; then `nativeapi` 0.6.4 with its two parts. The full suite passed after each group, the live API check gave the same answers on both versions of `dio`, the smoke test passed on the tablet, and `player_test` on Linux. On the PC's Plasma the window opened, resized, went full screen and back, maximised, closed and came back as it was left, and 14 cold starts of each build were the same (the first frame 270 → 276 ms, content 440 → 436). The arm64 APK is 27.92 MB, the Linux bundle 36.09. Not run on Windows.*
  - `nativeapi` 0.6.4 would add 1.45 MB (a screen recorder, audio capture and more), so `include_modules` in `pubspec.yaml` builds only the window's parts. `tool/check_nativeapi.py` finds a function the app calls that isn't in the library: run it after updating `nativeapi` or window_manager.
- Not touched: `background_downloader` (9.8.1 is out; our patches A–AM sit on 9.6.8, so the update is a task of its own, `third_party/README.md`) and Flutter itself. `cross_file`, `material_color_utilities`, `qr` and `test_api` are held by the packages that use them.

### Z5: Start-up
Every part keeps its `StartRecord` step and stays inside `_attempt`.
- [x] **All:** Home's first request leaves on `main`'s first lines (`_askForHero`), and the rest of the start runs while Cinemana answers *(2026-12-28)*.
- [x] **All:** the start no longer waits for the log's header (the version and device details; on Linux `package_info_plus` starts another program for it). What's logged meanwhile goes in after it.
- [x] **Android:** the settings open before `runApp`, so the first frame is Home and not a splash that's thrown away. If they take over 2 s, the splash shows as before.
- [x] **Android:** `isTv` and `isLowRamDevice` asked side by side. They still wait 28 ms (phone) to 44 (tablet) for Android's main thread. Passing them in `main`'s arguments would save that for the first frame, not for the content, which waits for Cinemana.
- **mpv stays where it is:** loading it takes about 2 ms of the start on both PCs.

  Release builds, 18 cold starts of each, old and new in turns, the median in ms (`tool/start_times.py`):

  | | Phone | Tablet | Laptop |
  |---|---|---|---|
  | First frame | 156 → 177 | 224 → 255 | 268 → 240 |
  | **Home shows content** | **368 → 334** | **524 → 428** | **496 → 446** |
  | First picture | 402 → 378 | 549 → 508 | 502 → 454 |

  On Android the first frame is later because it's Home now; before, it was the splash. What's left is Cinemana's answer itself. Going under it would mean showing the last start's Home from the disk first, and that's the owner's decision.
- [x] **TV:** whatever Z1 shows *(2026-12-28)*. The phones' changes work there too. On the TCL, 14 cold starts of the old release and 14 of the new, in turns: Home shows content after **1,039 → 916 ms**, its first picture after 1,184 → 1,093. **Skia again took off more** *(2026-12-29, TV.md §9)*: the same code, 14 starts each, in turns, content after **945 ms on Impeller, 732 on Skia**. What's left is mostly the wait for Home's first answer and Android's part (225 ms).
- [x] `tool/start_record_test.py`, `tool/crash_reports_test.py`, `tool/recovery_test.py` and `tool/linux_crash_test.py` pass again *(2026-12-28: the phone and the tablet, without root, and the laptop)*. *And on an Android 8 emulator with root, where the first one also reads the records themselves (Z2).*

### Z6: Performance
- [x] **The TV player** *(the TCL, 2026-12-29)*. **Seeks:** jumps of 2–5 minutes, both ways in one install, the film on the TV itself, 8 of each: exact 2,430 ms on average (worst 5,134), to the nearest keyframe **286 ms** (worst 402). That's what the app does since the phone's change below. **The start buffer stays as it is:** Media3 1.9.2 already starts with 1 s of video (`DEFAULT_BUFFER_FOR_PLAYBACK_MS`; it was 2.5 s in older versions), so a smaller one could save only a fraction of a second, and would stall sooner on a slow connection. **4K hitched about once a second in release builds**, and never in the profile builds everything was measured with: R8 had switched the TV back to Impeller (TV.md §9). Fixed: 2 to 12 long frames in every 4 s before, none in 10 of 12 readings now. Hidden controls no longer redraw over the film either (123 → 98 frames in 4 s).
- [x] **The phone's and tablet's seeks** *(2026-12-28)*. The owner's choice: a jump of up to 60 s stays exact, a longer one lands on the nearest keyframe, at most about 5 s off (`PlayerController.exactSeekUpTo`). Skip intro and a jump to the very end stay exact too. Measured with the memory test's `seeks`, both ways in one install, the film on the device; the mean of 8 jumps of 2–5 minutes:

  | | Exact | Nearest keyframe |
  |---|---|---|
  | Phone | 1,452 ms (worst 3,712) | **283 ms** (worst 319) |
  | Tablet | 1,663 ms (worst 4,173) | **264 ms** (worst 316) |

  *Exact jumps can't be made faster by settings:* Media3's scrubbing mode (a higher codec rate, no flushes) and its decode-only flag were within 5% of plain exact seeks on both. The decoder already runs flat out. Desktop (mpv) stays exact everywhere: it decodes fast enough.
- [x] **Home isn't rebuilt when a page covers or uncovers it**, on phones, desktop and TV *(2026-12-28)*. There were three causes: Home and its hero read `TickerMode.valuesOf` (now `ShownListener`), the TV's `TvScreen` rebuilt every page's content when its route changed (now a small widget of its own listens), and opening a title or a list called `GoRouterState.of` with the page's context, which tied the page to its route from then on (now `tabRoot`). Measured with `tool/ui_trace.py`, one title opened and closed: Home was built twice, 14–23 ms on the tablet and 16 on the phone; now never. `test/features/home/home_covered_test.dart` counts the rebuilds.
- [x] **120 Hz on the tablet: not possible from the app** *(2026-12-28)*. While Cinemakom is in front, Honor's software narrows the display's allowed range to 60–90 Hz (`displayManagerPolicy` in `dumpsys SurfaceFlinger`; on the launcher it's 60–120). Nine ways of asking were tried in one build: the display mode, the window's rate, the surface's rate, the view's rate and its High category, the power-saving switch off, and mixes of them. All got 90, and so did a plain Android list without Flutter in the same app, so it isn't Flutter either. The tablet's Settings has a page that looks meant for this (`HighRefreshCustomActivity`), but only the system can open it, so what it offers isn't known. On the phone the display mode (what the app does today) or the window's rate gives 120, and everything else 60. Nothing changed.
- [x] **A new Home row spread over more than one frame** *(2026-12-28)*: a `MediaRow` that comes in, or gets its titles, while the page scrolls builds two cards a frame (`RowFill`), the rest standing as the loading row's placeholders for a few frames, mostly still below the screen. A page that stands still builds its rows whole. UI frames over budget while Home scrolls, 3 runs each way in turns (`scroll_perf_test.dart`):

  | | Before | After |
  |---|---|---|
  | Phone (8.3 ms) | 36 of 2,693 (1.3%), p99 8.6–8.9 ms | **10 of 2,740 (0.4%)**, p99 5.7–6.1 ms |
  | Tablet (16.7 ms) | 50 of 1,506 (3.3%), p99 17.9–18.6 ms | **3 of 1,508 (0.2%)**, p99 7.9–8.8 ms |

  **The TV's rows** (`TvPosterRow`) do the same *(2026-12-28)*. Down through Home on the TCL, 4 runs before and 2 after, in turns: UI frames over 16.7 ms **46 of 721 → 0 of 353**, p99 23.5–25.6 → 10.5–11.3 ms.
- [x] **The TV's lists glide** *(2026-12-28)*. The owner: the TV app doesn't feel good. A press started a new short animation and a held arrow jumped a card at a time, so lists stopped and started. Now one spring (`TvGlide`, TV.md R10). On the TCL, two runs each in turns (`tv_perf_test.dart`, `PERF_PART=feel`):

  | | Before | After |
  |---|---|---|
  | Six presses of Down on Home: frames that stood still | 55 of 96, 53 of 97 | **4 of 114, 2 of 118** |
  | Down held on Home: the biggest step | 610, 305 dp | **93 dp** |
  | Down held in a genre: frames that stood still | 59 of 86, 59 of 85 | **1 of 99, 0 of 94** |
  | From the key to the first movement, typical | 41–96 ms | **20–40 ms** |
- [x] **Posters download on an isolate of their own** (`BackgroundFetcher`), on every platform *(2026-12-28)*. With an arrow held on the TV's Home, the main thread, which answers the remote and builds every frame, spent 0.7 s on frames and over 2 s on everything else, mostly images arriving (decryption, parsing, a write for every chunk); most late frames began after that (`tool/tv_motion.py`). An image now arrives there once, whole. The real app on the TCL, fresh data each time, two runs each in turns:

  | | Before | After |
  |---|---|---|
  | Six presses of Down: other work on the main thread | 1,889, 2,061 ms | **767, 725 ms** |
  | Down held 2 s: the same | 2,355, 2,528 ms | **1,046, 1,035 ms** |
  | Down held 2 s: frames shown at 60 fps | 89, 90% | **95, 97%** |
  | Up held 2 s: other work | 2,186, 2,506 ms | **686, 532 ms** |
  | Up held 2 s: frames shown at 60 fps | 90, 85% | **92, 93%** |
- [x] **A TV grid that gets more titles while it moves** (genre pages, lists, Search) *(2026-12-28)*. A page of titles that started loading, and again when it came, rebuilt every card already there (24, about 30 ms; `tool/ui_trace.py`), and new rows were built whole. Now the grid keeps its cards' widgets, and a new card's picture and texts come in turns, two a frame (`TvCardTurns`); the card itself can be focused from the start. Down held 2.5 s in Action on the TCL, the real app: frames over 16.7 ms **6, 5 and 7 → 2 and 1**, the longest 32–40 → 21–29 ms. Keeping the cards alone wasn't enough (5 and 7). `test/tv/tv_grid_test.dart`.
- [ ] **Opening a title** (what's left of it: the page itself, one or two frames, 1% on the phone and 2% on the tablet; Home behind it is no longer built), by what its trace shows. *TV genre pages are done, above.*
- [ ] **4K on a weak Windows PC**, once there is one to measure on.

### Z7: Refactor
Moves only, in small commits. The same tests pass before and after each, and nothing a user sees changes.
- [x] `tv_player_screen.dart` (1,252 lines), `player_controller.dart` (1,194), `player_screen.dart` (1,114). *2026-12-28: 557, 457 and 651 lines. What both player screens do is in `player_session.dart`, once; the controller's loading, recovery, subtitles and Up next are parts of it in `controller/` (PLAYER.md §4).*
- [x] `download_actions.dart` (852), `downloads_screen.dart` (779), `details_screen.dart` (757). *2026-12-28: 366, 393 and 214 lines. A download's menu, its details, its buttons, a saved series' page and the details header are files of their own, and the note at the bottom of the screen is `say()` everywhere.*
- [x] Code that nothing uses any more, and comments that no longer match the code. *2026-12-28: what was left over, found by looking up every declared name: two page-size constants, `anchorBlockOf`, `pickClosestQuality` (`pickQuality` does it), `trailerYoutubeId` with its parser, and `usedBytes`. Every name and file the comments mention still exists. No unused strings, files or assets.*
- [x] `tool/api_contract_check.dart` runs again with `dart run`: since the crash reports (`489ebb1`) `ApiClient` imported Flutter through `crash_reports.dart`. *2026-12-28: `lib/core/network` leaves its notes through `report_notes.dart`, which has no Flutter, and `test/tool/dart_tools_test.dart` fails when a tool in `tool/` needs it again.*
- [ ] **Last:** `downloads_repository.dart` (3,307 lines), split by job (states, retries, the network, the check). Only after the sign-offs still open in DOWNLOADS_TEST_PLAN.md, and with the whole suite of DOWNLOADS.md §9 in 4 ranges and in 1, on every platform. *Split 2026-12-28, before those sign-offs (the owner: "complete the refactor fully"): 550 lines and eleven parts in `downloads/`. Only moves: the code's words before and after are the same but for `static`, `@override` and the shared declarations. On Linux the tests of §9 pass, in 4 ranges and in 1, but for one speed check: `downloads_ranges_test` wants 4 ranges 3× as fast as one connection and got 2.5× on the laptop's Wi-Fi, where plain curl gets 2.4× (3.9 and 9.2 MB/s). Its six downloads all verified. On the TCL a 158 MB film downloaded, verified and was deleted (2026-12-29). Left: Windows and the phone.*
- The section numbers in DOWNLOADS.md stay: the code cites them.

### Z8: The proof
- [ ] Analyze, every test, and Z1's measurements again, as before and after in one table here. *The laptop, the phone and the tablet: done 2027-01-01 on `7af4e73`, all tests passed, nothing slower. The TV: done the same day, below. Windows: done the same day but for memory (docs/DESKTOP.md §8.15).*

  | | Phone | Tablet | Laptop |
  |---|---|---|---|
  | Home shows content, 14 cold starts, ms (before: Z5's "after") | 334 → 326 | 428 → 416 | 424 → 420 (sway) |
  | Home scrolled, UI frames over 8.3 ms | 1.0% → 0.1–0.5% (3 runs) | 3.1.1: 10.5–11.9% → 0.4–1.6% (in turns) | none over 16.7 ms |
  | 4K start, then +5 min, ms (the film on the device) | 949 → 942, 2,887 → 312 | 1,027 → 888, 3,302 → 311 | not run |
  | Highest memory in that test | 635 → 635 MB | 490 → 453 MB | not run |
  | 4 videos opened and closed (release build, 4K) | not run | not run | T1 −2 MB, T2 +3 MB |

  - **The tablet's long grid sometimes waits for the graphics chip.** In 5 of 14 runs of this build (0 of 12 of 3.1.1, in turns) the raster time went from ~5 to ~8–11 ms for a few seconds. A system trace of one shows the same work as 3.1.1 (~5.5 ms of CPU, ~10 ms of GPU a frame, at the GPU's lowest clock, 259 MHz) and 5 ms asleep in each frame, and still 60 frames every second. Why only this build does it isn't known. With real swipes through Comedy on the release build, where the tablet runs at 90 Hz, it never happened: 2 × 30 s, about 2,530 frames each, no waiting, and 30 and 34 frames late (1.2–1.3%; 3.1.1 wasn't measured this way).
  - The phone's 4K player had one run of three with 26% of its raster frames over 8.3 ms while playing with the controls up. Its median raster time over a minute of 4K is what it was (7.4 → 7.5 ms), and two runs each of 3.1.1 and this build in turns gave 0.8–3.6% and 0–0.4%.
  - **The TCL, release build, 2027-01-01.** Home shows content in 778 ms (14 cold starts; 3.1.1: 1,039). Home with its two whole rows: six presses of Down left 1 of 133 frames standing still, a held Down 8 of 145; a held Down in a genre 7 of 158. Jumps of 4–6 minutes in the 4K stream land in 1.0–1.4 s.
  - **4K on the TCL holds about a dozen frames a minute, and did on 2026-12-29 too.** Ten minutes of Focker-In-Law: 122 of 13,473 frames held too long (4× or more), 0.9%, with no buffering. The same minute of it from a fresh install, in turns, 12 readings of 4 s: 1ad06e5 8 and 24, this build 9 and 9. So that day's "none in 10 of 12" was an easier scene, not a better build. With the subtitles off 9, and with them Large in a box 15 (one run each).
  - **A quality the CDN refuses is slow to give up** (Friends S7E7, whose 4K answered `403` to the TV and to the laptop): the probe knew after 0.5 s, and the player went to 1080p after 28 s. Not new in 3.2.0.
  - **Seen and not fixed:** English text shown inside the Arabic UI has its full stop on the wrong side.
- [ ] `tool/update_test.py` and `tool/android_smoke.py`: an update from 3.1.1 keeps the library, settings and downloads. *2027-01-01: passed on Linux and on Android 8 and 14 emulators; the smoke test on the phone, the tablet and both emulators. The TV: from the public 3.1.1, by hand, 2027-01-01, with a 2.2 GB download running: it went on from its bytes and verified. Windows: passed from the public 3.1.1 and from 2.0.0, 2027-01-01.*
- [ ] The checks that were already waiting for the next release: the TV ones on the TCL *(passed 2027-01-01)*, a trial of the release workflow *(passed 2027-01-01, the second run)*, and Windows crash reports (CRASHES.md C10), which aren't built: 3.2.0 came out without them.
- [ ] The owner's check on the phone, the TV, the desktop PC, the laptop and Windows.
- [x] The release notes say, at the top *(3.2.0, 2027-01-01)*:
  - *Cinemakom now needs Android 8 or newer. On Android 7, stay on [3.1.1](https://github.com/sharon-xa/cinemakom/releases/tag/v3.1.1): it's the last version that works there. It may still tell you about newer versions, but they won't install.*
  - *يحتاج سينماكم الآن أندرويد 8 أو أحدث. على أندرويد 7 ابقَ على [3.1.1](https://github.com/sharon-xa/cinemakom/releases/tag/v3.1.1)، فهو آخر إصدار يعمل عليه. قد يخبرك بإصدارات أحدث، لكنها لن تُثبَّت.*

## 5. The owner's decisions

Open, with what happens if nothing else is said:
1. **Home at start-up:** loaded fresh each time, as today. Showing the last saved Home at once would feel faster, but OFFLINE.md's decision 1 ruled out a saved Home for offline, so it isn't assumed here. Asked again on 2026-12-28, now that the rest of the start is done (Z5); no answer yet.
2. **The x86_64 APK:** kept, for emulators and Chromebooks.
3. **The downloads refactor:** only the file is split. The download engine isn't touched.

Decided:
- **The TV app stays in the same app as the phone's** (2026-12-29). Its interface is already separate (`lib/tv`), and it shares the API, player, downloads and library; two apps would mean every fix and release twice.

## 6. Risks

| Risk | Plan |
|---|---|
| A refactor breaks something no test covers | Moves only, small commits, the player and downloads also checked by hand |
| A faster start skips a crash record | The four crash test tools run after Z5 |
| A video opened before mpv is ready | Opening waits for it; tested by opening one straight after the start |
| The TV interface can't be tested on Linux any more | `tv_screenshots_test` and the widget tests start it themselves, on Linux too |
| Android 7 users are offered versions they can't install | 3.1.1 stays downloadable, and the website says so (Z2) |
| The next release holds a lot at once: `main`'s waiting changes and all of this | Z0's marked commit, small commits, and a pre-release (`-rc.1`) before the final one |
| The patched video player falls behind upstream | Listed in `third_party/README.md` like the others, and kept only if the gain is clear |
