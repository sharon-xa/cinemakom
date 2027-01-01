# Downloads: the test plan

*(2026-12-09, condensed 2026-12-12. A working file: delete it when every box is ticked. What it finds goes into `docs/DOWNLOADS.md` first; the numbers so far are in its §13.36. The full record of the boxes already ticked: `git show ed42bfa:docs/DOWNLOADS_TEST_PLAN.md`.)*

**Goal:** prove on Linux, Windows, the Android phone and the Android TV that a started download always finishes, never loses its bytes, is never called finished unless it's right, and is faster than one connection. Each platform's part stands on its own.

**What's left:**
- **Linux:** a reboot mid-download (L-13) and the sign-off, both the owner's.
- **Windows:** by hand: a disk that fills up once more on a release build (W-16, fixed), W-20 (a power cut), a restart of Windows (W-12), a sleep mid-download (W-18), the sign-off.
- **Linux:** `tool/killed_download_test.sh 4 resumed` (patch AJ, DOWNLOADS.md §13.53), `downloads_cdn_test` with both range settings (patch AK, §13.55) and `downloads_full_disk_test` (patch AL, §13.56) once: the faults were there too.
- **The phone:** an agent alone, with the phone unlocked and plugged in: P-25, one download over 6 hours (how: under P-25; the owner hasn't said yet when, it needs the phone for a night). With the owner: P-26.
- **The TV:** T-16. The two copies of a range seen there are fixed (DOWNLOADS.md §13.40, 2026-12-13): the TV needs the new release. Build it from HEAD (patches up to AE), install it through adb (the owner gives the address), and try Clear progress on Details too (TV.md §7.3, not yet seen on the TV).

**Windows, where it stopped** *(2026-12-13; branch `windows-downloads-testing`, the owner had to leave the PC)*
1. Downloads, by hand, on a release build of this branch: a sleep and a restart of Windows mid-download, a power cut, and a disk that fills up (W-16: fixed, patch AL, and passed as a test on a virtual drive). The flaky network and the to-dos under W-14, W-15 and W-17 were done on 2026-12-13, after the rebase on main. After patch AK, W-1, W-2, W-3, W-5 and W-7 passed again; W-4 and W-6 weren't rerun.
2. What changed since Windows was last checked (2026-12-10): the poster viewer and its Save, the new Details, Library and Downloads pages, the dialogs, the continue card's menu, the updated packages; and the player's integration tests.
3. The release: an update from the public v2.0.0 (library schema 4 to 6), the installer, uninstaller and portable zip in Windows Sandbox (the owner turns it on), a truly empty first start, one CI run, the sign-off. The owner's decision (2026-12-12): **released unsigned**, with a short text in English and Arabic on the download page about the SmartScreen warning (still to be written).

*2027-01-01, 3.2.0 on another Windows 11 PC (docs/DESKTOP.md §8.15): the update from 2.0.0 (schema 4 to 7) and 3.1.1, the installer, the uninstaller, an empty first start and the release workflow's run passed, and so did the player's integration tests, `downloads_cdn_test`, and a download paused, closed midway and finished. Left of the lists above: W-12, W-16, W-18, W-20, the portable zip by hand, the sign-off.*

**How to use it**
- Tick a box only when what it says **must be seen** was seen, with the date and the numbers.
- A failure: write it under the box with `❌`, fix it, rerun the box and the boxes the fix could change. Never tick around a failure.
- **Automatic** boxes are test runs. **By hand** boxes are done on a release build, the way a user would, with the activity log open afterwards (Settings → Help → Activity log): it shows every state change (`queued -> running`, `checking -> complete … verified`) with times.
- Each platform ends with **Sign-off** (the owner).

---

## 0. Before any platform

### 0.1 The titles we use

Keep to these so results compare across platforms and runs:

| Name here | Title | Quality, size | Why |
|---|---|---|---|
| **Short** | Friends S01E01 (4328) | 240p, 49 MB | fast checks: pause, cut, delete |
| **Medium** | Friends S01E01 (4328) | 1080p, 710 MB | speed |
| **Big** | Resident Evil (3154586), cndw5, 15 parts of 1 GiB | 4K, 15.56 GB | long runs, screen off, the check's time |
| **Bigger** | Oppenheimer (1065008), 28 parts of 1 GiB | 4K, 29.9 GB | the phone under load |
| **Film** | Arthur Christmas (11812), 72 parts of 32 MiB | 1080p, 2.4 GB | a quick film |
| **503 file** | Last Call for Istanbul (3161351) | 240p, 156 MB | its own node (cndw2) answers `503`: the download must move to another node |
| **Gone** | movie 843 at 240p (or 782) | — | every node answers `503`: "Not available for download right now" at once, never retried |
| **Season** | a series season, 5+ episodes | 240p or 480p | the queue: one at a time, the rest waiting |

### 0.2 How speed is measured (every platform)

The **same title, quality and network**, back to back, three pairs:
1. A release build with **one connection**: `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=1` (how downloads worked before).
2. The normal release build (**4 ranges**, the default now).

Time = from `queued -> running` to `running -> checking` in the activity log (the bytes only, not the check). MB/s = size ÷ time. Also note the line's own speed once (any speed test), because 4 ranges can't beat the line: **on a line slower than about 4 MB/s, 4 ranges gain nothing**, and that isn't a failure.

**Pass:** in every pair the 4 ranges are faster, and **at least 3× faster** in each pair whose one connection ran at the CDN's usual rate (7 MB/s or less). The CDN sometimes gives one connection a burst (8–13 MB/s was seen); a pair like that only has to be faster.

### 0.3 The local stand-in

Some failures can't be made on the live CDN on demand (a file that changes, every node down, a damaged copy). `tool/cdn_stand_in.py` serves a fake CDN on ports 8790–8793 and `tool/cut_proxy.py` cuts the live CDN on 8799. On a phone or TV they're reached through `adb reverse tcp:8790 tcp:8790` (and 8791–8793, 8799).

### 0.4 Never touch the owner's real downloads

- Linux tests use isolated app data (`XDG_*` and `TMPDIR`, as the tests' headers say). Windows has no such variables: the tests run on the app's real folders there (docs/DESKTOP.md §8.12), except W-7, whose test moves them itself.
- **On Android, `flutter drive` and integration tests reinstall the app and wipe its data**, downloads included. Run the automatic tests first, then install the release APK for the by-hand part. Never run them with downloads worth keeping on the device.

---

## 1. The checklist every platform goes through

Each platform section points back to these by number (`C-3` …) and adds what's special to it.

**C-1 Start and queue**
- Start **Short**: Downloading, then the speed and time left on the row; it finishes, shows Checking, then is in Downloaded.
- Start **Season** (5 episodes): exactly **one** downloads, the others wait; they finish one after another without a tap.
- Start a download, then another title: the second waits for the first.

**C-2 Speed:** §0.2's three pairs with **Medium**. Write the table in the platform's section.

**C-3 Pause and resume**
- Pause **Medium** at about 30%, wait a minute, Resume: it continues from its bytes (the bar never goes back; the log says `paused -> queued (resume)`, never `startedOver`).
- Pause and resume five times quickly: it ends complete and verified.
- Pause, close the app, open it, Resume: it continues from its bytes.

**C-4 The network**
- Cut the network (Wi-Fi off / cable out) for 2 minutes during **Medium**: the row waits for the connection with its bytes; back on, it continues **by itself** from them.
- Cut it for 20 minutes: same, no "Started over".
- Cut it, and **Pause while it waits**, then network back and Resume: it continues from its bytes (decision 15; the log says `stop: resume data kept`).
- A weak, flaky network for 10 minutes (throttled or far from the router): it never starts over and finishes verified.

**C-5 The CDN's failures**
- **503 file**: it downloads, and the log says it moved node (`node=cndw… (503 at cndw2…)`).
- **Gone**: "Not available for download right now" at once; nothing retries it.
- The stand-in's failures (automatic, `downloads_cdn_test`): a cut, a changed file (`412`, starts over cleanly), a node down mid-download, every node down, the front down, a silent connection.
- A signed URL that expires (`downloads_recovery_test`): replaced before the run, no failure.

**C-6 The app killed, and restarts**
- Kill the app at about 40% of **Medium** (Task Manager / `kill -9` / force-stop), open it again: it continues from its bytes (in every range), finishes and verifies.
- Reboot the machine mid-download, open the app: it continues from its bytes.
- A final failure then **Retry** (`downloads_recovery_test`): Retry continues from its bytes.

**C-7 Every finished file is checked**
- Each finished download shows **Checking**, then complete; the log says `verified (md5 | parts … | md5chksum, N ms, M MB/s)`.
- One of each ETag kind verifies (automatic, `downloads_verify_test`).
- A damaged copy (stand-in): the row says "The file came out damaged" with **Download again** (an arrow, decision 18); the file is deleted; nothing downloads again without the tap; Download again fetches it whole and verifies.
- The time to check **Big**: write it (the log's `N ms`).

**C-8 Delete and cleanup**
- Delete a running, a paused, a failed and a finished download: each disappears with its files. No `.partial` file in the partial folder and no `.chunk` file beside the video is left behind (look in the folders).
- The app's storage use drops by the matching amount (Android: Settings → Apps → Cinemakom → Storage; desktop: the folders' size).
- Cancel during Checking: the row and the file go.

**C-9 The finished files**
- The video is in the download folder with its subtitles beside it, named after the title.
- It plays **offline** in the app (network off) with subtitles, and seeks.
- It plays in another player (VLC/mpv) with its subtitles.
- Delete it outside the app (file manager): the app says "File removed"; Download again works.
- Two downloads with the same name at once: two files (` (2)`), and deleting one keeps the other.

**C-10 Storage full:** with less free space than the file needs, starting it says "Not enough space on this device" or "Storage full: N GB more needed", and nothing is left behind.

**C-11 The screens, in English and Arabic**
- Every row state reads right in both languages (RTL in Arabic): Downloading with speed and time left, Waiting, Paused, Waiting for connection, Checking, Damaged ("The file came out damaged"), Started over, Stopped with its reason (no connection, link expired, server error…), File removed, Downloaded.
- Details (long press / right-click / menu) shows the reason, quality, path and size.

**C-12 The long run:** **Big** from start to finish, unattended (the machine left alone, screen off where it applies): it finishes and verifies; the log shows no `failed` and no `startedOver`.

---

## 2. Linux (this PC; the laptop)

Done 2026-12-10 and 11, except L-13's reboot and the sign-off. It found six faults, all fixed (DOWNLOADS.md §13.23).

- [x] L-1–L-8, automatic: analyze and the unit tests, `downloads_test`, `downloads_recovery_test`, `downloads_cdn_test`, `downloads_verify_test`, `downloads_ranges_test`, `tool/killed_download_test.sh` (4 ranges and one connection), the API contract check.
- [x] L-9–L-12, L-14–L-18, by hand on the AppImage (the laptop): start and queue, speed, pause and resume, the network (2 and 20 minutes off, a flaky 10 minutes, the CDN unreachable), delete and cleanup, the files, storage full, the screens in both languages, the long run. Not done: C-9's two downloads with one name (no live pair found; `uniqueFileStem` has unit tests).
- [ ] L-13 C-6 the app killed (✅ `kill -9` at 42%, continued from 299 MB) and **a reboot mid-download** (left for the owner: the laptop asks for its disk password at boot).
- [ ] L-19 **Sign-off** (the owner).

---

## 3. Windows

Started 2026-12-12 (Windows 11 Pro 25H2, cable, branch `windows-downloads-testing`). Three faults found on the way, all fixed: an app killed after any resume started its download over (§13.53, Linux too); a file another program has open failed the join and lost the whole download (DOWNLOADS.md §13.50), and a delete left an open video on the disk for good (§13.52). New there too: range files hidden in Explorer (§13.49) and the PC kept awake (§13.51).

W-3, W-5 and W-6 ran on the code before those fixes (`cb8e1b1`); W-2 and W-7, which the new join could change, ran on both.

**Automatic** (on the Windows machine; the stand-in and proxy need Python there, or run them on this PC and point the tests at it):
- [x] W-1 `fvm flutter test` green. *(2026-12-09: all 1584 pass after the Windows fix `d6c78e0`, docs/DESKTOP.md §8.12. 2026-12-12: all 1718 on `cb8e1b1`, all 1735 with the fixes)* *(2026-12-13, with patch AL: all 1883)*
- [x] W-2 `integration_test/downloads_test.dart -d windows`, 4 ranges and 1. *(2026-12-12: passed in both, before and after the fixes)*
- [x] W-3 `integration_test/downloads_recovery_test.dart -d windows`, 4 and 1. *(2026-12-12: passed in both)*
- [x] W-4 `integration_test/downloads_ranges_test.dart -d windows` with the stand-in: all three cases. *(2026-12-12: the 3× rule not met, the line's share that evening; accepted by the owner. Everything else passed, twice)*
  - ❌ 2026-12-12, 21:22 (`cb8e1b1`): the stand-in's two cases pass. Live, Friends S1E1 1080p: 4.1 → 11.9 MB/s (2.9×, under the 3× rule), 5.0 → 17.9 (3.6×), 5.3 → 16.4 (3.1×). Every file verified.
  - ❌ 2026-12-12, 21:39 (with the fixes): the stand-in's two cases pass. Live, no pair counts, one connection ran above the usual rate in all three: 7.5 → 18.7 MB/s, 12.7 → 19.7, 10.4 → 22.8. Plain `curl` in 4 ranges got 25.9 MB/s just before and 24.6 just after. Every file verified.
  - The line here is 30 MB/s, shared with the house's other machines, and 15 to 29 MB/s is usual (the owner, 2026-12-12): a pair whose one connection gets over 10 MB/s can't reach 3×, and a change in speed alone isn't a fault.
- [x] W-5 `integration_test/downloads_cdn_test.dart -d windows` with the stand-in and proxy. *(2026-12-12: all 10 cases, in 4 ranges and on one connection; the 503 file moved from cndw2 to cndw1; the silent connection continued after 63 and 66 s; 41 pauses as the last range ends, none left a whole file Paused)* *(2026-12-13, with patch AL: all 12 in both. Test 10 missed once on one connection while another build loaded the PC: none of its pauses fell on one side of the end; alone it passed, 40 paused and 1 finished)*
- [x] W-6 `integration_test/downloads_verify_test.dart -d windows` with the stand-in. *(2026-12-12, 4 ranges: all 5 cases; the check reads about 280 MB/s: 3.9 s for 1.08 GB)*
- [x] W-7 The app killed: `tool/killed_download_test.sh` in Git Bash, 4 ranges and 1. *(2026-12-12, after making it run on Windows: it was Linux only. Killed with 15.5 of 33.6 MB saved in 4 ranges, 15.7 MB asked for after; on one connection 15.3 saved, 18.1 asked for; both verified; the same again with the fixes)* *(2026-12-13, with patch AL: `4`, `4 resumed` and `1` pass)*

**By hand, on a release build** (`fvm flutter build windows --release`):
- [x] W-8 C-1 start and queue. *(2026-12-12: one short episode, then five queued: one at a time, each next by itself, all verified)*
- [x] W-9 C-2 speed, three pairs: *(2026-12-12, accepted by the owner)*

  | Pair | One connection | 4 ranges | × |
  |---|---|---|---|
  | 1 | 4.5 MB/s (159 s) | 9.5 MB/s (75 s) | 2.1 |
  | 2 | 7.5 MB/s (95 s) | 13.0 MB/s (54 s) | 1.7 |
  | 3 | 5.0 MB/s (143 s) | 14.2 MB/s (50 s) | 2.9 |

  2026-12-12, 22:25 to 22:38: 4 ranges faster in every pair, all six verified (the check 1.4 s). Under the 3× of §0.2 in pairs 1 and 3, on the shared line (W-4's note).

- [x] W-10 C-3 pause and resume. *(2026-12-12: a pause of 67 s, five quick ones, and the app closed while paused: each resume from the same byte the pause logged; the PC was let sleep after a minute paused)*
- [x] W-11 C-4 the network (Wi-Fi off / cable out). The row must say "Waiting for connection" a few seconds after the network goes, and continue by itself when it's back. Also the flaky network (off 8 s in every 30 s, for 10 minutes).
  - 2026-12-12, the cable pulled by hand, a 2.4 GB film: ❌ first, the app never noticed (93 s to "Waiting for connection", §13.54). ✅ with that fixed: the row says it 1 to 4 s after the cable is out, in all four cuts, and continued within 4 s of it being back after 2 and after 24 minutes, from its bytes; verified. ❌ after 30 to 40 s out, twice: "running" with no bytes, once for 105 s (§13.55); fixed (patch AK), on the stand-in under 1 s. To do: the flaky network, which repeats that short cut on the real one.
  - 2026-12-13, the flaky network: ✅ 20 cuts of 8 s in 10 minutes (`tool/flaky_network.ps1`), with **Film** (2.4 GB) and then **Big** (15.6 GB) downloading, so every cut hit one. Each cut noticed within 2 s, and continued by itself from its bytes; no failure, no start over, both verified. With two in the queue they take turns: the one cut off goes behind the one that waits.
- [ ] W-12 C-6 killed in Task Manager, and a restart of Windows mid-download.
  - 2026-12-12, the kill: ❌ first, 285 of 710 MB downloaded again after a pause, a resume and a kill (§13.53). ✅ with patch AJ: killed with 162 MB saved, continued from them, verified, nothing left behind. To do: the restart of Windows.
- [x] W-13 C-7: **Big**'s check time: 36.3 s (15 parts of 1 GiB, 429 MB/s). *(2026-12-12)*
- [x] W-14 C-8 delete and cleanup, including a video that's open in another player while it's deleted (Windows refuses: the download must stay in the list with the message "Not deleted: the video is open in another program…", and the delete must work once it's closed, DOWNLOADS.md §13.52; a player that lets Windows delete an open file, as mpv may, just loses it).
  - 2026-12-12: ✅ a running, a paused and a finished download, no file left. A video held open by another program stays with the message, alone and in "Delete all" (the others go), and is deleted once it's released. VLC lets Windows delete the file it plays, so there the delete just works. Range files beside the video were hidden from their first moment to their last. To do: a failed download.
  - 2026-12-13: ✅ a failed download (stopped at 1.6 of 1.8 GB): its row, its four partial files, its subtitles and its folder went.
- [x] W-15 C-9 the files: in Videos (Local AppData for app data), offline play, VLC with subtitles, "File removed".
  - 2026-12-12: ✅ names and places, VLC with its subtitles, playing and seeking from the disk in the app, "File removed" and Download again; played before the app noticed, a removed file streams instead. With the cable out, **Big** (4K) plays and seeks. To do: two downloads of the same name.
  - 2026-12-13: ✅ two downloads of the same name (Elio, 2025, is in the catalogue twice: 1299281 and 1299344): `Elio 240p.mp4` and `Elio 240p (2).mp4`. The first one deleted took its subtitles with it; the second stayed, with the folder.
- [ ] W-16 C-10 storage full (a small USB stick or VHD as the download folder). Since 2026-12-10 Windows reads free space through `GetDiskFreeSpaceExW` (DOWNLOADS.md §13.23, fault 2), untested on Windows: "Storage full: N more needed", and Downloads shows "… free".
  - 2026-12-13, a slow 7.5 GB stick as the download folder. ✅ a film too big to start: "Storage full: 8.2 GB more needed" (15 GB, 500 MB of it the reserve), nothing written; Retry on the full disk says it too. ❌ **the disk filled during a download of 1.8 GB**, twice:
    - Full during the join (1 MB left): no "Not enough space". The engine tried again, its whole ranges got a 416, and the download **started over from 0**, all 1.8 GB lost.
    - Full as the ranges were copied into place (300 MB left): the same 416, shown as "The download stopped", the engine's message an HTML page.
    - Why: `retryCantChange` (the engine's `exceptions.dart`) knows HTTP answers only, so a full disk is tried again, and a range that has all its bytes asks for none. Not Windows' own: Linux runs the same code.
  - ❌ **The slow copy taken for a dead connection:** while the ranges were copied to the stick no bytes came, so the quiet check (§13.23, fault 4) paused and resumed it after 100 s. The ranges were then copied again, and copies of the same range under two names were seen at once.
  - ❌ Small: "… free" under Downloads keeps the old drive's number after the download folder changes, until a download does; and while a film is checked, "Downloads use …" counts only the part checked so far (3.9 GB at 11% of a 14 GB film, with 2.2 GB of others).
  - Seen too: the partial files stay in the folder the app started with (here on `C:`), so Retry's "398 MB more needed" was short: the whole film still had to go to the stick.
  - 2026-12-13, **fixed** (patch AL, DOWNLOADS.md §13.56): ✅ `downloads_full_disk_test -d windows` on a virtual drive of 400 MB, 4 ranges and 1: full as the bytes come, as parts come from another drive, and at the join. "Not enough space" within 2 s each time (4.3 s for the copy on one connection), a Retry on the full disk loses nothing, and one with room asks only for what's missing: 20 of 32 MB, 0 and 0; all verified. Both small ones ("… free", "Downloads use …") and the partial files' folder are fixed, with unit tests. To do: once by hand on a release build, then tick.
- [x] W-17 C-11 the screens in English and Arabic.
  - 2026-12-12: ✅ in both languages: Downloading, Paused, Downloaded, File removed, the cancel and delete questions, "Not deleted…", Waiting for connection; in English also Waiting and Details. To do: Waiting in Arabic, Checking, and the rows that stopped with a reason.
  - 2026-12-13: ✅ in both languages: Waiting, Checking, "Not available for download right now" and "The download stopped", from real downloads; no connection, link expired, server error, interrupted, not enough space, couldn't save, and damaged, from rows written into the library by hand (how they look, not what brings them about).
- [x] W-18 C-12 the long run (sleep turned off, or what happens when Windows sleeps: it must continue from its bytes after).
  - 2026-12-12: ✅ **Big** in 13 min 0 s (19.9 MB/s), no pause, failure or start over; the app stayed at 183 to 204 MB of memory. Windows said the system was required (and the screen not) all through, and no longer a minute after the end. The PC's own sleep is at 45 min, so it was never due: a sleep in the middle of a download is still to be seen, with W-12's restart.
- [ ] W-20 **The power cut** mid-download (not a restart: the plug, or a forced power-off) and on again: the finished file verifies (DOWNLOADS.md §13.39).
- [ ] W-19 **Sign-off** (the owner).

---

## 4. The Android phone (OnePlus CPH2423, Android 15, ColorOS)

The release on the phone is `c839d58` of 2026-12-13 (patches up to AE). The test downloads are deleted; its settings are as the owner had them, "Allow background activity" on. adb serial `S4Q8IVAULJTKGIDQ`; the release APK is signed with the release key (`android/key.properties`).

**Driving the phone through adb** (learned 2026-12-11 and 12):
- It sleeps after 15 s by default: `adb shell svc power stayon true` while testing, `false` after, and put back any setting you change (timeout, rotation) to what it was.
- `adb exec-out uiautomator dump /dev/tty` gives each element's text and place. Tap by text, and only after checking that the app is in front: a tap at a remembered place has hit a system dialog, the tab bar and an episode's row (which plays it, and changes the owner's Continue watching).
- **Never tap in the notification shade, or within 450 px of the top**: on 2026-12-13 a message arrived, the card moved, and the tap opened the owner's private chat. Read our own notifications with `dumpsys notification --noredact`, filtered to our package. A banner can also land in a screenshot: `settings put global heads_up_notifications_enabled 0` while taking them, then back to 1. Check that the app has the focus in the same command as the tap.
- While a download's progress moves, a dump takes 5–10 s: at 30 MB/s an episode is done by then. For anything shorter than a few seconds run a loop on the phone (`adb push` a script with `input tap`), or use a test with the stand-in.
- The engine's lines are in logcat (`TaskRunner`, `BackgroundDownloader`); the app's own are in `Android/data/io.github.sharon_xa.cinemakom/files/logs/current.log`, written a moment late.
- `pm grant` is refused (ColorOS), so a freshly installed app can't be given its notification permission from here: the app asks and the owner taps Allow.
- To check something native without touching the owner's downloads: a throwaway `lib/zz_*_main.dart` that calls the engine, `fvm flutter build apk --debug --target-platform android-arm64 -t` that file, installed as Cinemakom Dev beside the release app. Delete the file and uninstall the app after. (`DOWNLOADS.md` §13.35 was found and checked this way.)
- Useful: `cmd jobscheduler timeout io.github.sharon_xa.cinemakom` (the system stops the download), `am force-stop` (a kill), `cmd battery unplug` (and `reset`), `dumpsys notification --noredact`, `dumpsys thermalservice`, `top -b -d 5`. adb over Wi-Fi drops with the Wi-Fi: keep a log on the device with `logcat -f /data/local/tmp/…`. On the laptop: `nmcli radio wifi off`, or a route for 46.151.64.0/24 to a gateway that isn't there, for "the CDN unreachable, the network up".
- A slow or weak network: `settings put global ingress_rate_limit_bytes_per_second 1500000` (all apps; put it back to `-1`), and cuts with `cmd connectivity airplane-mode enable` / `disable`. Don't turn the Wi-Fi off for a cut: mobile data takes over. Run both from a script on the phone that ends by putting them back.
- The helpers used on 2026-12-13 (tap by text only with our app in front, read our notifications, a full-read ETag) are in `build/phone/` on this PC, not in git: `flutter clean` deletes them.
- On 2.4 GHz Wi-Fi the phone gets 10–19 MB/s, on 5 GHz up to 30: check the band before judging a speed.

**Automatic** (debug builds; they wipe the app's data, §0.4; the stand-in through `adb reverse`; `flutter drive` prints "All tests passed" even when a test failed, so read the `+N -M` line):
- [x] P-1–P-6 *(2026-12-09 to 12)*: `downloads_test`, `downloads_recovery_test`, `downloads_cdn_test` (4 ranges and one connection), `downloads_ranges_test` (the 3× rule not met, the phone's ceiling that day; accepted by the owner), `downloads_verify_test`, `tool/android_smoke.py`. `downloads_cdn_test` can run one case: `fvm flutter test … --name '(9|10)\. '` or `'stand-in [3-8]\. '`.

**By hand, on the release APK** (`fvm flutter build apk --release --split-per-abi`, the arm64 one). Logcat during all of it: `adb logcat | grep -E 'BackgroundDownloader|TaskRunner'`.

Done 2026-12-12:
- [x] P-9 Force-stopped at 30%: continued from its bytes in every range, and the next in the queue started by itself.
- [x] P-10 **Big** with the screen off: 18 min, no pause or failure.
- [x] P-11 One notification, with Pause and Resume (❌ first: patch U, DOWNLOADS.md §13.30).
- [x] P-13 Pause and resume, from the app and the notification, also five times quickly and with the app closed.
- [x] P-17 Battery saver on and the app swiped away: ColorOS kills the process and its job; opened again, it continues from its bytes. Continuing on its own isn't possible there.
- [x] P-18 An app update mid-download continues from its bytes (❌ first: patch T, §13.29); finished downloads still play.
- [x] P-19 The check's time: nothing left to read (§13.25, §13.27).
- [x] P-27 The speed setting (§13.31, §13.36): recovery holds at 2 and 6; Fast wasn't faster; the owner keeps it.

Left:
- [x] P-7 C-1 start and queue; **Season** finishes with the app in the background.
  - *(2026-12-13)* **Friends** season 1 (24 episodes), then **Film** behind it: one at a time, each started by itself, the app in the background from the 12th episode on. All 25 verified, no pause or failure.
- [x] P-8 C-2 speed over Wi-Fi, three pairs *(2026-12-13; **Film**, 1080p, 2.4 GB, instead of **Medium**; 5 GHz)*. One connection ran far over the CDN's usual 7 MB/s, so a pair only has to be faster (§0.2): it was, in all three. All verified.

  | Pair | One connection | 4 ranges | × |
  |---|---|---|---|
  | 1 | 106.9 s, 22.6 MB/s | 92.1 s, 26.2 MB/s | 1.16 |
  | 2 | 106.7 s, 22.6 MB/s | 94.6 s, 25.5 MB/s | 1.13 |
  | 3 | 106.6 s, 22.7 MB/s | 91.8 s, 26.3 MB/s | 1.16 |

- [x] P-12 **The notification of a damaged file** (decision 17; the stand-in, a debug build): "The file came out damaged · Download it again in Downloads", and Download again takes it away. In Arabic too, with the "Downloaded" one. *(2026-12-12, seen on 6 downloads: "Downloaded · size · Movies/Cinemakom" comes only after `checking -> complete`; a tap opens Downloads and clears it; deleting the download takes it away.)*
  - *(2026-12-13, a profile build with the stand-in's videos)* A copy with one bit changed: file deleted, the notification says so in both languages, Download again took it away at once and ended with "Downloaded".
- [x] P-14 C-4 airplane mode for 2 and 20 minutes; Pause while it waits, then Resume continues from its bytes (decision 15); a weak signal or throttled network for 30 minutes.
  - *(2026-12-13)* ✅ **Resident Evil** 4K (15.6 GB). Airplane mode for 20 min: it went on by itself from 1,343,011,488 bytes, the same byte (2 min: P-30). Pause while it waited stayed paused when the network came back; Resume continued from its bytes. 30 min at 1.5 MB/s (`ingress_rate_limit_bytes_per_second`) with six cuts of 8 s: from 2.82 to 5.63 GB, never back, never from 0. At full speed again it finished, verified, and a full read gives the server's ETag.
  - Found there: each cut doubled the wait before the next try (16, 32, 64 s), though the download had moved on between them (DOWNLOADS.md §13.46, fixed). Again with the fix, 12 cuts: 11 to 15 s after each.
- [x] P-15 C-5 **503 file** on the release APK: it finishes, and the log shows the node change; its quality picker shows a size for every quality (DOWNLOADS.md §13.23, fault 6; the TV too). After a final failure the notification says "Stopped", never stays on "Downloading".
  - *(2026-12-13)* ✅ 240p and 1080p moved to cndw1 (`503 at cndw2`) and verified; all five qualities show a size; **Gone** is refused at once, with no notification. "Download stopped" ("توقف التنزيل") 2 s after the last node went (the stand-in), the row with its 6 MB and **Continue**.
- [x] P-16 A reboot mid-download: after opening the app, it continues from its bytes.
  - *(2026-12-13)* **Resident Evil** 4K (15.6 GB) restarted at 3.67 GB (`adb reboot`). Unlocked, it waited for the app; opened, it continued from those bytes 5 s later, never from 0. Android stopped its jobs once, 70 s on (the network constraint, as the phone settled after the boot): it went on 5 s later from the same byte. Verified, and a full read of the file gives the server's ETag.
- [x] P-20 C-8 delete and cleanup: Settings → Apps → Cinemakom → Storage drops; no `.chunk` left in `Movies/Cinemakom`. Also (DOWNLOADS.md §13.23, fault 5): delete a finished download, download the same video again (another quality, or **Gone**), restart the app: the row keeps its own state, never "damaged".
  - *(2026-12-13)* 28 and 14 GB given back, no `.chunk` and no folder left; **503 file** deleted at 240p, downloaded again at 1080p, the app killed at 579 MB and again after the end: its own state each time, verified. ❌ first: "19 GB free" stayed after the delete (DOWNLOADS.md §13.42, fixed). The app's own size in Settings doesn't count the videos: look at the free space.
- [x] P-21 C-9 the files: in `Movies/Cinemakom`, **Open with…** another player with subtitles, offline play in the app, "File removed" after deleting it in the file manager.
  - *(2026-12-13)* ✅ **Friends** S01E01 offline in the app, with subtitles and seeks; "File removed" after S01E02's file was deleted outside the app (through adb), and Download again brought it back. ❌ first: **Open with…** gave no player any subtitles (DOWNLOADS.md §13.45, fixed): with S01E01, subtitles show in VLC, MX Player and Next Player. Next Player showed Arabic, the Settings language, on S01E02, but English on S01E01, which had been opened in it before.
- [x] P-22 Settings → Downloads → Gallery and video apps: hidden, a new download finishes hidden; shown again, it's back (§5.6a). Also, with the downloads **shown**: while a download runs, its range files (`.<name>.<n>.chunk.mp4`, patch J) must not appear in the gallery or the system video picker.
  - *(2026-12-13)* seen in the media library the gallery reads (`content query`), not in the gallery app: hidden, none listed; shown, listed at once; **Film** downloading, its range file never listed, the finished film at once; hidden again.
- [x] P-23 C-10 storage full.
  - *(2026-12-13)* 2.4 GB free for **Film**'s 2.2 GB: "Storage full: 503 MB more needed", and nothing left behind. Not tried: the storage filling up while a download runs.
- [x] P-24 C-11 the screens in English and Arabic, portrait and landscape, and at 2× text size.
  - *(2026-12-13)* Upright and sideways, 1× and 2×, both languages: Downloading, Waiting, Paused, Waiting for connection, Not available, File removed, finished, Details. ❌ first: upright, a failed row's reason was cut ("Not available for downlo…"), and at 2× the sizes too: the state lines of an unfinished row wrap now. Damaged seen later, in both languages (P-12). Not seen on the phone: Checking (too short) and Started over.
- [ ] P-25 C-12 the long run: **Big** with the app in the background (and one download over 6 hours, or on a throttled network: Android 15's limit, DOWNLOADS.md §12).
  - *(2026-12-13)* ✅ **Bigger** then **Big**, queued, the app in the background for all 27 min: 27.1 and 27.3 MB/s, no pause or failure, the second started by itself 0.4 s after the first, both verified. Left: one over 6 hours.
  - To run it: a 15.6 GB film (**Resident Evil**, 4K) at 600,000 bytes/s takes about 7 hours. Plugged in, the app in the background. The whole phone is slow meanwhile. Must be seen: past 6 hours it's still running, or stopped and continued from its bytes; then verified. Afterwards put the limit back to `-1` and delete the film.
- [x] P-28 **A real title with no Arabic or English subtitles** (DOWNLOADS.md §13.34), in a folder that isn't there yet, on the release APK: it downloads, verifies and plays. (2026-12-12: proven only with the stand-in's videos, which have none.)
  - *(2026-12-13)* **503 file** has none: downloaded at 240p, verified, played.
- [x] P-29 **A series' notifications and its season page** (DOWNLOADS.md §13.35, DESIGN.md §8), on the release APK with real downloads: two or more episodes of one series finish as one card with a count, which opens to them; the download still running keeps its own notification with its buttons; a tap on the card opens the series' downloads (the owner, 2026-12-13; Downloads before). Then, on episodes downloaded for the test: **Delete season** asks, deletes that season only and takes its notifications away. (2026-12-12: the card, its count and its removal seen with made-up notifications; the season page seen with two seasons, nothing deleted.)
  - *(2026-12-13)* ✅ **Friends**, 7 real episodes: one card with the right count (5, then 6); S01E06 running kept its own notification with Pause and Cancel; **Delete season** asked, deleted season 1's six episodes and their notifications, and left season 2's. The owner tapped the card (24 episodes): it opened Downloads, and should open **Friends** there: changed; tapped again, it opened **Friends**, and Back went to Downloads.
- [x] P-30 **The TV's fixes of 2026-12-12 haven't run on the phone** (DOWNLOADS.md §13.37, §13.38; what was ticked above ran before them). On the new release APK: (a) a download with the screen off for 10 min and with the app in the background for 10 min: opening the app doesn't interrupt it (no `no bytes for` in the log while bytes came in); (b) airplane mode for 2 min, the app in front and behind: it continues by itself; (c) Pause and Resume in the app and from the notification, and Pause stays paused after leaving and opening the app; (d) the bytes shown match the files; (e) it verifies; (f) the speed is what it was before the ranges synced to the disk (§13.39). `downloads_cdn_test` too, with 4 ranges and 1.
  - *(2026-12-13)* `downloads_cdn_test` ✅ 10 of 10 with 4 ranges, and with 1.
  - *(2026-12-13)* (a) ✅ screen off 10 min, **Bigger**, 15 MB/s, no pause; opened, not interrupted. In the background 8.5 min, the same; later 27 min without a pause (P-25). (c) ✅. (d) ✅ 12.82 GiB in the markers, "13 GB" shown. (e) ✅ **Big** and **Bigger**: a full read of each file gives the server's ETag. (f) ✅ **Film**: 26.2, 25.5, 26.3 MB/s, and without the sync 27.1, 24.3, 24.6.
  - (b) In front ✅, by itself 4 s after the network. ❌ **Behind: not until the app is opened** (twice): ColorOS freezes the app (DOWNLOADS.md §12). Opened, it continues from its bytes. ✅ With "Allow background activity" on for the app (left on, the owner's choice): by itself 6 s after the network, twice. Off, Downloads now suggests it (DOWNLOADS.md §13.44): seen twice, gone once allowed. Ticked with that limit: without the setting, ColorOS holds the download until the app is opened.
- [ ] P-26 **Sign-off** (the owner).

---

## 5. The Android TV (TCL, Android 14, 32-bit)

The same Android engine as the phone; the TV adds the remote, its own Downloads screen, its storage and its sleep. Keep it awake for long runs: `tool/tv_keep_awake.sh on <tv-ip:port>` (and `off` after). Integration tests there need `flutter drive --profile --no-dds --driver=test_driver/perf_driver.dart --target=…` (`flutter test` hangs).

Done 2026-12-09 and 10 (what it found: DOWNLOADS.md §13.15–§13.22):
- [x] T-1–T-3, automatic: `downloads_test`, `downloads_verify_test`, the TV screenshots. *(T-3's other fault, the focus watchdog on Settings → Help → Activity log → Open it on your phone, is only in the Linux test window: on the TV, 2026-12-12, the panel opened with OK and Enter and closed with Back, OK and Escape, and the focus always came back.)*
- [x] T-4–T-7 start and queue, speed, pause and resume from the TV's screen, the Wi-Fi off and on.
- [x] T-11, T-13, T-14 delete and cleanup, storage full (what doesn't fit isn't offered), the screens in both languages, Back always leaves.

Done 2026-12-12, with patches O–Z, which the TV (32-bit) had never run:
- [x] T-1 and T-2 again, and `downloads_cdn_test` (no record of it there before): `downloads_test` (11.7 MB/s on average), all 10 CDN cases, all 5 verify cases. ❌ first in `downloads_verify_test`: it looked for Checking every 100 ms, and the check takes a few ms since patch P. The test reads the log now, and checks each file again by a full read from the disk.
- [x] T-10 **Big**'s check time: 3 ms, nothing read (15 of 15 parts hashed while downloading). Reading it all back from the TV's storage took 171 s and gave the server's checksum.
- [x] T-12 **Big** played offline in 4K, the Wi-Fi off: it opened in about 2 s, Arabic and English subtitles, seeks to 11:03, 33:45 and 1:23:04 continued in 0.5–1.9 s; seen by the owner.
- [x] T-15 **Big**, unattended: 15 min 24 s (16.8 MB/s), no failure, nothing started over.
- [x] T-8's force-stop again, at 1.55 of 2.41 GB (**Film**): every range continued from its bytes, the finished file has the server's checksum, nothing left behind.
- [x] T-8's fault 5: movie 843 downloaded at 480p, deleted, asked for at 240p (**Gone**): "Not available for download right now" at once, and the same after a force-stop.
- [x] P-15's part for the TV: the **503 file** shows a size for every quality, moved from cndw2 to cndw1 and verified.

**By hand, on the release APK, with the remote only.** Left:
- [x] T-8 C-6 **the TV switched off at the wall** mid-download and on again, **Big** (2026-12-12). ❌ *First cut, at 60%: it continued by itself, and the finished file came out **damaged** (the check caught it and deleted it): the markers counted bytes that never reached the disk (DOWNLOADS.md §13.39), seen on a second cut. Fixed (patch AB).* Third cut, at 21%: every marker backed by bytes equal to the CDN's, it continued by itself, verified, and the whole file read back from the disk has the server's checksum.
- [x] T-9 **The TV's own sleep:** the screen saver and sleep after a while with a download running: it finishes, or continues from its bytes when woken. *2026-12-12, **Bigger**, the TV's own timers (screen saver after 10 min, sleep after 20): the screen saver changes nothing. Asleep it went on for 3 min, then Android TV cut the app's network (Low Power Standby, DOWNLOADS.md §13.37) at 27.56 of 29.9 GB.* ❌ *awake and the app opened, it stood still for 6 min under "19 MB/s · 3 min left", until the engine's next try; then it finished, with the server's checksum (read back from the disk). Fixed: it continues when the app comes to the front. Then, on the fixed app: 5 min asleep (continued before the app was even opened), 16 min (running again 3 s after waking), and 45 s in a 2.4 GB film that verified.* ❌ *30 min asleep left it on "Paused" (§13.37); fixed, but proven only by the test that replays the TV's events: since its restart the TV cuts the network at once, and the fault can't be brought about there any more.*
- [ ] T-16 **Sign-off** (the owner).

---

## 6. When it's all ticked

- [ ] E-1 Every number found is in `docs/DOWNLOADS.md` (§13.36), its §12 says only what's still open, and F6 is ticked in §13.4.
- [ ] E-2 This file is deleted, in the same commit, with its mentions in AGENTS.md, DOWNLOADS.md, `third_party/README.md` and `android/app/src/debug/AndroidManifest.xml`.
