# Downloads Fix — Code Review TODO

> Reviewed on `downloads-fix` at commit `255aa72` (covers `18f8499..255aa72`) against `docs/DOWNLOADS.md` and `background_downloader-9.6.6`.

---

## Critical

- [x] **1. Stop `DownloadsJanitor` from deleting user-renamed or prior-install videos in public folders** *(fixed 2026-11-22: only a failed row's leftover video and subtitles are removed; tests for renamed, unclaimed, size-mismatch and no-rows cases)*
  - **Where:** `lib/data/repositories/downloads_janitor.dart` (`sweep`, lines 152–183)
  - **Problem:** `sweep()` recursively scans `downloadRoots` (`Movies/Cinemakom` on Android, `~/Videos/Cinemakom` on desktop) and deletes any video file not in `completeVideos`/`inProgressVideos`, plus any `complete` video whose size differs from `d.totalBytes`.
    - Renaming a finished file inside `Movies/Cinemakom` (allowed by Rule 8 / §5.8) causes the janitor to permanently delete it on the next reconcile.
    - Clearing app data on Android (same UID) or reinstalling on desktop / Android 7–10 wipes all previously downloaded videos in `Movies/Cinemakom` / `~/Videos/Cinemakom`.
  - **Fix:** Never sweep unknown video files inside public user-owned folders (`Movies/Cinemakom`, `~/Videos/Cinemakom`). Only delete files explicitly owned by failed/cancelled/incomplete rows (or inside app-private legacy `Android/data/<pkg>/files/Downloads`), and do not delete a `complete` row's file on size mismatch.
  - **Test:** Add janitor unit tests verifying renamed/untracked videos in a public root are never deleted and a `complete` row's file is preserved.

- [x] **2. Stop `DownloadsJanitor._sweepTempFiles` from deleting active and `waitingToRetry` `.partial` files** *(fixed 2026-11-22: every running or queued row has a slot, a recent file stays while one runs or waits, a restart sweeps with its row excluded; janitor and repository tests)*
  - **Where:** `lib/data/repositories/downloads_janitor.dart` (`_sweepTempFiles`, lines 247–319), `lib/core/downloads/background_file_downloader.dart` (line 126)
  - **Problem:** `_sweepTempFiles()` only counts `status == running` for `runningCount` and only checks `canResume` on `paused`/`failed`:
    - `TaskStatus.waitingToRetry` maps to `DownloadStatus.queued`; while waiting up to 512 s to retry from its partial file (`retries: 10`), any sweep deletes its `.partial` file.
    - When Episode 1 finishes (`_complete()` → `_sweep()`), Android's native holding queue starts Episode 3 and creates its `.partial` file before Dart processes Episode 3's `running` event; `runningCount` undercounts by 1 and deletes a live episode's temp file.
  - **Fix:** Account for `queued` rows (including `waitingToRetry` and holding-queue handoff): keep recent temp files while any `running` or `queued` row exists, and keep temp slots for tasks waiting to retry.
  - **Test:** Add janitor & repository tests covering `queued`/`waitingToRetry` temp files and holding-queue handoff during `_complete()`.

- [x] **3. Fix `BackgroundFileDownloader.known()` overwriting `paused` tasks as `queued`** *(fixed 2026-11-22: a paused record keeps its state; test: "Waiting for connection" survives reconcile and auto-resumes)*
  - **Where:** `lib/core/downloads/background_file_downloader.dart` (`known`, lines 253–265)
  - **Problem:** `_fd.allTasks(allGroups: true)` in `background_downloader-9.6.6` (`base_downloader.dart:537`, `native_downloader.dart:308`) explicitly includes paused tasks (`getPausedTasks()`). Overwriting `existing.state == DownloaderState.paused` with `DownloaderState.queued`:
    - Flips *"Waiting for connection"* (`paused`, `pausedByUser: false`) rows back to `queued` on reconcile, breaking auto-resume when network returns.
    - Prevents `_onStallGuard()` (`downloads_repository.dart:309–314`) from ever firing on a stalled paused task because it sees `state == DownloaderState.queued`.
  - **Fix:** Only insert `DownloaderState.queued` from `allTasks()` when `existing == null`; never overwrite an existing `paused` record.
  - **Test:** Add tests verifying paused tasks stay `paused` through `known()` + `reconcile()`, *"Waiting for connection"* survives reconcile and auto-resumes, and the 60 s stall guard fires when the engine remains paused.

- [x] **4. Handle Android notification Pause, Resume, and Cancel actions properly** *(fixed 2026-11-22: an unasked `paused` settles as the user's pause after 8 s if the engine stays paused; progress past the saved bytes or `running` resumes a user-paused or failed row except within 3 s of the app's own pause; a `canceled` the app didn't cause in the last 30 s, with the engine no longer having the task, removes the row; tests for each)*
  - **Where:** `lib/data/repositories/downloads_repository.dart` (`_reconcile` lines 608–619, `_onEvent` lines 1214–1358)
  - **Problem:** `background_downloader`'s `NotificationReceiver` executes Pause/Resume/Cancel natively without going through `DownloadsRepository`:
    - **Notification Pause:** `_pendingUserPause` and `d.pausedByUser` are both false, so `_onEvent(DownloaderState.paused)` treats it as a WorkManager time-limit pause, keeps the row showing *"Downloading"*, arms the 60 s guard, and turns the user's paused download into *"Stopped: interrupted"*.
    - **Notification Resume (after in-app pause):** `d.pausedByUser` stays `true`, so `_onEvent(DownloaderProgress)`, `_onEvent(DownloaderState.running)`, and `_reconcile()` ignore all progress and running updates (reproducing Original Bug #1: stuck on *"Paused"* while downloading).
    - **Notification Cancel:** `_onEvent(DownloaderState.canceled)` leaves the DB row stuck in `running`/`queued` until the next `reconcile()` turns it into *"Stopped: interrupted"*.
  - **Fix:**
    - Track internal cancels (`_pendingInternalCancel`) so external `DownloaderState.canceled` events delete the row and clean up files.
    - Limit ignoring `DownloaderProgress` after an in-app `pause()` to a short grace window (e.g. 2–3 s) instead of forever while `pausedByUser == true`, and let explicit `DownloaderState.running` / sustained progress transition a notification-resumed task back to `running`.
    - Handle unexpected `DownloaderState.paused` cleanly: wait briefly (e.g. a few seconds) for an auto-resume if a timeout ever occurred, then settle to `paused` (user-resumable) rather than falsely marking a notification-paused download as `failed (interrupted)`.
  - **Test:** Add repository tests simulating native notification Pause, Resume (from `pausedByUser: true`), and Cancel events.

---

## High

- [x] **5. Harden `ConnectivityStreamHandler` and connectivity auto-resume** *(fixed 2026-11-22: `INTERNET` without `VALIDATED`, main-thread state and a nullable sink, 1.5 s debounce; a failed fresh URL keeps the row waiting and retries 5 s to 80 s; offline only pauses running rows and leaves one the engine can't pause, never cancels queued ones; the listener starts after the engine)*
  - **Where:** `android/app/src/main/kotlin/io/github/sharon_xa/cinemakom/MainActivity.kt` (lines 169–221), `lib/data/repositories/downloads_repository.dart` (`_onConnectivity`, lines 370–412)
  - **Problems:**
    1. Requiring `NET_CAPABILITY_VALIDATED` relies on Google's connectivity probe, which can false-offline users on Iraqi ISP / Shabakaty local routing, VPNs, or captive/local networks even when Cinemana CDN is reachable.
    2. `lastOnline` is mutated across binder threads and main thread without synchronization, and a queued `mainHandler.post { events.success(...) }` can fire after `onCancel()`.
    3. Reading `cm.activeNetwork` synchronously inside `onLost(network)` can still see the just-lost network; conversely, calling `_resume()` immediately on `onAvailable` before DNS is ready can fail `_media.streams()` and permanently convert *"Waiting for connection"* to `failed (network)`.
    4. In `_onConnectivity(false)`, if `_downloader.pause()` returns `false` on a `running` task, the DB switches to `paused` while the engine task keeps running uncanceled.
  - **Fix:**
    - Check `NET_CAPABILITY_INTERNET` (without requiring `NET_CAPABILITY_VALIDATED`), serialize state + sink checks on `mainHandler` with a nullable active sink cleared in `onCancel`, and debounce offline/online transitions briefly (e.g. 1–2 s).
    - On `onAvailable`, if `_media.streams()` fails transiently during automatic resume, keep the row in *"Waiting for connection"* and retry with short backoff instead of failing immediately.
    - If `pause()` returns `false` for a `running` task during offline transition, cancel or leave state accurate rather than desyncing DB from engine.
  - **Test:** Add repository tests for transient stream-fetch error on network return and failed `pause()` on offline drop.

- [x] **6. Check free space and pass file sizes for season downloads** *(fixed 2026-11-22: phone and TV check size × episodes still to queue; each episode gets its own `contentLength`)*
  - **Where:** `lib/features/downloads/download_actions.dart` (`startSeasonDownload`, lines 84–120), `lib/data/repositories/downloads_repository.dart` (`downloadEpisodes`, lines 785–808)
  - **Problem:** `startSeasonDownload` skips `downloadSpaceDeficit`, and `downloadEpisodes` calls `download()` without `bytes`, leaving `totalBytes: null` at enqueue time so season episode notifications omit file sizes (including on completion).
  - **Fix:** Check estimated free space (`picked.bytes * unqueuedCount`) before starting, and pass per-episode `bytes` (e.g., `contentLength` or `picked.bytes` for the first episode).
  - **Test:** Add widget/repository tests verifying season free-space check and `totalBytes` population.

- [x] **7. Guard and tighten `_reconcile` on-disk completion safety net** *(fixed 2026-11-22)*
  - **Where:** `lib/data/repositories/downloads_repository.dart` (`_reconcile`, lines 520–530)
  - **Problem:** When `row.totalBytes == null`, any non-empty file at `videoPath` (including a half-written copy) satisfies `size > 0 && row.totalBytes == null` and is marked `complete`. Also `videoFile.lengthSync()` is outside `try / on FileSystemException`, so a concurrent delete aborts the whole reconcile loop.
  - **Fix:** Wrap file stat calls in `try / on FileSystemException`, and only auto-complete from disk when `row.totalBytes != null && size == row.totalBytes`.
  - **Test:** Add reconcile test verifying an unknown-size partial file is not marked `complete`.

- [x] **8. Fix `redownload()`, quality-switch (`switchTo`), and `_resume()` restart edge cases** *(fixed 2026-11-22: `redownload` leaves the row alone until it can start, returns `ResumeQualityGone`, takes `switchTo`, re-saves lost subtitles, isn't "Started over"; UI helpers `redownloadMissing` / `tvRedownload` check space; a quality switch renames the file and subtitles and takes the new size; restarts sweep first)*
  - **Where:** `lib/data/repositories/downloads_repository.dart` (lines 991–1099), `lib/features/downloads/downloads_screen.dart` (line 352), `lib/features/downloads/download_actions.dart` (line 194), `lib/tv/screens/downloads/tv_downloads_screen.dart` (lines 323, 449), `lib/tv/widgets/tv_downloads.dart` (line 289)
  - **Problems:**
    1. `redownload()` overwrites `status = failed` before calling `_resume()`, and every UI caller ignores the returned `ResumeOutcome` — if the quality is gone (`ResumeQualityGone`), tapping **Download again** silently leaves a failed row with no prompt.
    2. `redownload()` passes `forceRestart: true`, setting `startedOver = true` (*"Started over"*) on a fresh re-download, doesn't re-fetch deleted subtitles until after completion, and skips the free-space check.
    3. `_resume(..., switchTo: fallback)` keeps the old `fileName` (e.g. `Movie 1080p.mp4` for `720p`) and old `totalBytes` (wrong progress bar and notification size).
    4. `_resume()` restart path (lines 1062–1076) does not call `_sweep()` before enqueueing, leaving orphaned temp files on disk until the next reconcile (Rule 1).
  - **Fix:**
    - Route `redownload()` through UI helpers (like `resumeDownload` / `tvResumeDownload`) that handle `ResumeQualityGone` and check free space, don't mark fresh redownloads as `startedOver`, re-save missing subtitles, and keep the row intact if quality-gone prompt is cancelled.
    - On `switchTo`, recompute `fileName` (with `uniqueFileStem`), update `totalBytes` (fetch `contentLength` or clear to `null` so it doesn't show the old size), and check free space.
    - Call `_sweep()` before re-enqueueing on restart fallback.
  - **Test:** Add unit + widget tests for `redownload()` with `ResumeQualityGone`, `switchTo` filename/size update, and restart cleanup.

---

## Medium

- [x] **9. Fix `StatFs` failing on fresh installs before `Movies/Cinemakom` exists** *(fixed 2026-11-22)*
  - **Where:** `android/app/src/main/kotlin/io/github/sharon_xa/cinemakom/MainActivity.kt` (`freeBytes`, lines 65–71)
  - **Problem:** `StatFs(path)` throws `IllegalArgumentException` if `/storage/emulated/0/Movies/Cinemakom` has not been created yet, returning `null` and disabling the pre-enqueue free-space check on the very first download.
  - **Fix:** Walk up `File(path)` to the first existing ancestor directory before calling `StatFs`.

- [x] **10. Close per-task notification gaps against `docs/DOWNLOADS.md §5.9`** *(2026-11-22: `resume` re-applies the per-task texts; the dead `waiting` text removed; the failed text can't carry the reason in background_downloader, documented in §5.9)*
  - **Where:** `lib/data/repositories/downloads_repository.dart` (`_taskNotice`, lines 829–859), `lib/core/downloads/background_file_downloader.dart` (lines 181–214)
  - **Problems:**
    - `DownloadTaskNotice.errorBody` is static at enqueue time (`"Download failed"`), so failed notifications never show the specific failure reason (e.g. *"Storage full: 12 GB more needed"*).
    - `DownloadNotices.waiting` (`noticeWaitingSlot` in both ARBs) is currently unused dead code.
    - `BackgroundFileDownloader.resume(taskId, url)` after a cold app restart does not re-apply `configureNotificationForTask`, so resumed tasks lose their per-task size/quality text and fall back to the global template.
  - **Fix:** Re-apply `configureNotificationForTask` in `resume()` (pass `DownloadTaskNotice?` or rebuild on resume), update/show failure notification text when a task fails (if supported by `background_downloader`), and either wire `waiting` or remove the dead field if `background_downloader` has no holding-queue notification hook.

- [x] **11. Finish Phase 6 legacy migration & janitor roots** *(fixed 2026-11-22: unfinished Phase 6 rows move to the new folder and start over; the legacy folder is swept as app-private; the iOS root is resolved)*
  - **Where:** `lib/data/repositories/downloads_repository.dart` (`start` lines 347–358, `_sweep` lines 416–429), `lib/data/repositories/download_paths.dart` (`migrateLegacyDownloads`, lines 188–269)
  - **Problems:**
    - Unfinished Phase 6 rows still point to `Android/data/<pkg>/files/Downloads` instead of restarting into `Movies/Cinemakom` (§5.6).
    - `_sweep()` doesn't include `legacyAndroidDownloadRoot()` (leaving old Phase 6 half-written files uncleaned) and passes empty `downloadRoots` on iOS (`applicationDocuments` instead of `root`).
  - **Fix:** Migrate/restart unfinished Phase 6 rows into the new root on first start, include `legacyAndroidDownloadRoot()` in `_sweep()` (where orphan cleanup is safe since it's app-private), and resolve iOS `applicationDocuments/Downloads` for subtitle/empty-dir cleanup.

- [x] **12. Request `WRITE_EXTERNAL_STORAGE` on Android 7–9 (API 24–28)** *(fixed 2026-11-22: `Downloader.askForStorage` before each download, through background_downloader's `androidSharedStorage` permission; untested on a device)*
  - **Where:** `android/app/src/main/kotlin/io/github/sharon_xa/cinemakom/MainActivity.kt` (lines 84–90), `lib/data/repositories/download_paths.dart` (line 138)
  - **Problem:** `hasLegacyStoragePermission()` checks the permission without ever requesting it, so API 24–28 devices always silently fall back to the private app folder instead of asking first (§5.6).
  - **Fix:** Request `WRITE_EXTERNAL_STORAGE` before the first download on API 24–28 (falling back to the app folder if denied).

- [x] **13. Fix UI, RTL, overflow, and missing-file display bugs (phone & TV)** *(2026-11-22: all done. The TV Downloads row's Details, the owner's call: a failed row reads Try again · Details · Cancel, and Details shows the reason, the engine's message and what's saved, with Try again focused; OK on the row still opens the title)*
  - **Where:**
    - `lib/features/downloads/download_actions.dart`:
      - Wrap `showDownloadDetails` `AlertDialog.content` `Column` (lines 270–299) in `SingleChildScrollView` to prevent RenderFlex overflow on long engine errors / paths.
      - Use `context.joinMeta` for mixed-script strings on lines 159–160 (`title · S1 E2`) and lines 399–400 (`Downloading · 42%`).
      - Update `DownloadPill` (lines 387–401) and `EpisodeDownloadButton` (lines 429–442) to reflect `isDownloadMissingProvider` (*"File removed"* instead of *"Downloaded"*).
    - `lib/features/downloads/downloads_screen.dart`:
      - Wrap formatted sizes in `context.isolate(...)` for `downloadsStorageLine` (lines 87–90).
      - Exclude missing (`File removed`) rows from `finishedBytes` / `"Downloads use X"` (line 80).
    - `lib/tv/screens/downloads/tv_downloads_screen.dart` & `lib/tv/widgets/tv_downloads.dart`:
      - Exclude missing rows from TV's `used` calculation and include `tempBytes` (matching phone).
      - Reflect `isDownloadMissingProvider` in `TvMovieDownloadButton` and `TvEpisodeDownloadButton`.
      - Provide a way on `TvDownloadsScreen` itself to open **Details** for active/failed rows (currently OK goes to title page with no Details button on the Downloads row).

---

## Low / Cleanup

- [x] **14. Minor hygiene** *(2026-11-22: cleared on fail and pause; `contentUri` kept for the MediaStore fallback, DOWNLOADS.md §12)*
  - Clear `_lastProgressSavedAt` on `_fail()` and `pause()` in `lib/data/repositories/downloads_repository.dart`.
  - Decide whether to keep `Download.contentUri` (schema 4) for future MediaStore fallback or document why it remains unused now that `Files.move` into `Movies/Cinemakom` succeeded on Android 15.

---

## Android, left from the phone session of 2026-12-11

> Commits `b5ce26f..6a618b1`, on `main` since PR #17 (`82f7676`; the `android-fixes` branch is gone, work goes on `main` of `sharon-xa/cinemakom`). What was found and fixed is in `docs/DOWNLOADS.md` §13.24–13.26; this is what's still open. The phone: OnePlus CPH2423 (Android 15, ColorOS), adb `S4Q8IVAULJTKGIDQ`, release APK signed with the release key (`android/key.properties`). The 4K test film: Oppenheimer 2160p (video 1065008, 29,901,349,360 bytes, ETag of 28 parts of 1 GiB); a quick one: Arthur Christmas 1080p (11812, 2.4 GB, 72 parts of 32 MiB).

### Not done

- [x] **15. The phone under load: the launcher's ANR and Cinemakom at 91% CPU** *(last night's #10; measured 2026-12-12, below)*
  - **Then:** the ranges were copied across mounts and joined, ~50 GB of writes after the last byte, with YouTube playing; the launcher froze and the phone ran at 48 °C.
  - **Now:** the copies and the join are gone (patch O), and the 4K run of 2026-12-11 logged no ANR and no skipped frame, but the phone was idle and CPU and temperature weren't recorded.
  - **To do:** repeat last night's case: a 4K download with YouTube (1440p) playing, the app in the background. Record `top -b -d 5 -n …` for the app's pid, `dumpsys thermalservice` (skin), and logcat (`ANR in`, `Choreographer … Skipped`). Must see: no ANR, the app's CPU low while it downloads (it only writes; the hashing is MD5 over each 1 MiB block), the phone usable.
  - **Weaker phones:** the per-block MD5 (patch P) costs CPU while downloading; measure it here, and if it shows, consider a lower-end device or a slower hash path.
  - **Measured 2026-12-12** (OnePlus CPH2423, release APK of `82f7676`, charging): Oppenheimer 4K (28 GB, 30 GB on disk) in 4 ranges, 01:49–02:32 (~11.6 MB/s), with YouTube playing 1440p in front and the phone in use (Brave, Google). Cinemakom's CPU, every 10 s: median 35%, p95 61%, max 81% of one core (8 cores). CPU 47 °C median, 63 °C p95, 72 °C max; skin 37.9 °C median, 44.2 °C max; battery at most 33.7 °C. **No `ANR in`.** 8 `Skipped N frames` lines, all in other apps (Google search, YouTube once, Brave starting), none in Cinemakom or the launcher. At 02:05 the ranges hit WorkManager's run-time limit and resumed from their bytes in 1.5 s. The rename at the end took 0.3 s, then the check (the ranges' part MD5s) and "Downloaded · 28 GB". The per-block MD5 doesn't show here; a weaker phone is still unmeasured.

- [x] **16. The stale speed during the finish** *(last night's #9, part; fixed 2026-12-12: at fraction 1 the row drops its speed and time left, DOWNLOADS.md §13.27)*
  - **Then:** the row kept its last speed and time left during the minutes-long join, while it still said downloading.
  - **Now:** the finish takes 0.2 s, so it's barely visible, but nothing in the code clears the speed when the last byte arrives: the row keeps its last `DownloadProgress` until `running -> checking`.
  - **To do:** when the engine reports the full size (fraction 1), drop `bytesPerSecond` and `timeLeft` from the row's progress (`_onEvent`, `DownloaderProgress`, `lib/data/repositories/downloads_repository.dart`), with a test.

### Partly done

- [x] **17. ColorOS's freezer stops work in the background** *(last night's #2; 2026-12-12, patch Q, DOWNLOADS.md §13.27: the engine hashes a single-part file and any part left out natively at the finish, and the run stays open until the app's verdict. On the phone, two single-part films in the background: hashed in ~2.9 s, the verdict 100 ms later, never frozen)*
  - **Done:** nothing heavy is left after the last byte. The rename takes 0.2 s and the check reads nothing (part MD5s made while downloading, patch P), so it ends long before the freeze (~20 s after the app's network goes quiet). Proven on the 4K film.
  - **Left:** a check that still has to read is frozen with the app and stands still until it's opened (seen: 9 minutes, then 260 s in the foreground). That happens for: a file whose ETag is a plain MD5 (a single part, up to 1 GiB: read whole); a download begun on a build before patch P; ranges not on part boundaries (fewer parts than ranges: the parts across a boundary are read). Also not handled: a download paused or waiting for the network while the app is frozen.
  - **To do:** decide whether a check that must read keeps the app alive. One option: finish the parent UIDT job only after the app's verdict, so the system counts it as working. Or hash single-part files while downloading too (one range, or MD5 state carried across ranges). Measure how long a 1 GiB read takes on a weaker phone (this one: ~115–140 MB/s).

- [x] **18. A Pause the engine hasn't taken** *(last night's #7; reproduced and fixed 2026-12-12: patch S, DOWNLOADS.md §13.27)*
  - **Done:** `Downloader.pauseUnconfirmed`; the row stays paused and the reconcile asks the engine to pause again (test: "a pause the engine has not taken yet stays a pause…").
  - **Left:** not seen on the phone. The case needs the system to have stopped the download's run (the freezer, or "Task was stopped by the system") and the user to press Pause then.
  - **To do:** reproduce: a download in the background until logcat shows the parent stopped (`stopped by the system`, or force a stop with `cmd jobscheduler timeout io.github.sharon_xa.cinemakom` if that works on ColorOS), then Pause from the Downloads tab. Must see: the row stays Paused (the log: `reconcile: the pause not taken yet, asking again`), no download traffic, and Resume continues from the saved bytes.

- [x] **19. "Download paused" left beside the result** *(last night's #9, part; seen right on the phone 2026-12-12 after a user Pause and Resume, DOWNLOADS.md §13.27; a pause for the network near the end isn't run)*
  - **Done:** posting the app's verdict removes the engine's own notification for the task (`UpdateNotificationWorker`, patch H).
  - **Left:** not seen on the phone: the 4K run never paused before the verdict, so there was no "Download paused" to remove.
  - **To do:** a download that pauses for the network near its end (Wi-Fi off at ~95%, then on), or a user Pause then Resume, with the app in the background; at the verdict, `dumpsys notification --noredact` must list one notification for the film ("Downloaded"), not two.

- [x] **20. A resume that finds every range finished** *(last night's #3; 2026-12-12: JVM tests of the finish's decision, `InPlaceFinish.step` in `FinishTest`: renamed already, rename, not whole. The resume's control flow itself isn't run by them, DOWNLOADS.md §13.27)*
  - **Done:** the resume goes straight to the finish (`ParallelDownloadTaskRunner`, "every range done, finishing"), and there's no join left to hang.
  - **Left:** not run on the phone (the kill test resumed with ranges still running).
  - **To do:** kill the app (`am force-stop`) between the last range's "Successfully downloaded … in place" and "in place, renamed" (hard by hand: the gap is ~0.2 s), or test it in the engine's JVM tests by faking the chunk states.

- [x] **21. The in-place finish deletes a file that isn't whole** *(last night's #4, part; 2026-12-12, the owner's choice, patch R, DOWNLOADS.md §13.27: ranges whose markers fall short are continued from their bytes, the file kept; deleted only when every marker is full. JVM tests; not reproducible on the phone)*
  - **Done:** the join, its blocking copy and its deletion of every range file are gone.
  - **Left:** `finishInPlace` deletes the shared file and the markers and fails when the file's length isn't the full size. With every range reporting done that shouldn't happen, but if it does (a range's bookkeeping wrong), the saved bytes go with it.
  - **To do:** decide whether that case should keep the file and fall back to resuming the ranges from their markers instead of deleting.

- [x] **22. A deleted film's space comes back late** *(found 2026-12-11; not the app's fault. 2026-12-12, the owner: left as it is)*
  - Deleting the finished 28 GB film freed its space ~2 minutes later: the system's media indexing (`media.extractor`, `com.oplus.dmp`) had it open after the app added it to the media library. The Downloads tab's "free" figure is wrong until then.
  - **To do (maybe):** nothing in the app, or re-read the free space a little later after a big delete.

- [x] **23. A system stop that isn't about the network, in the background** *(found 2026-12-12; fixed the same day, DOWNLOADS.md §13.28: the continue goes through the engine when the app has no network, and the row says "Stopped by Android". Seen on the phone)*
  - **Seen:** after `cmd jobscheduler timeout`, the row said "Stopped: no connection" while Wi-Fi was fine, and the app's continue 5 s later failed in the background (`Failed host lookup`: a background app without a job has no network), so the download waited ~80 s until the app was opened. Real stops are mostly the job's network constraint (then a network change continues it); a timeout or quota stop in the background would wait for the app.
  - **To do:** decide whether a system stop should re-enqueue through the engine (a new job has network) rather than the app's own fetch, and give it its own label ("Waiting", not "no connection").

- [x] **24. A Pause in a download's last instant leaves a whole file "Paused"** *(found 2026-12-12, Friends S01E11, 6 ranges; not about their number. Fixed the same day, patch W, DOWNLOADS.md §13.32)*
  - **Seen:** a Pause tapped as the last range ended: `in place, renamed to … .mp4`, every part hashed, then the engine said paused. The row said "Paused · 660 of 670 MB" and the notification "Download paused · 100%" with the whole file on disk.
  - **Harmless but wrong:** when the app next came to the front it went `paused -> checking -> complete`, verified, nothing downloaded again.
  - **Cause:** in `ParallelDownloadTaskRunner` the pause loop and `stitchChunks` raced for the same completer. A Pause that finds every chunk complete now leaves the run to its finish.

- [x] **25. Pausing a waiting download takes 15 s to show** *(found 2026-12-12, Friends S01E09, waiting behind a film after the app was force-stopped and opened. Fixed the same day, patch W, DOWNLOADS.md §13.32)*
  - **Seen:** `no paused from the engine after 15 s`, then `queued -> paused (user)`. `BackgroundFileDownloader.pause` waits (`_pauseWait`) for a `paused` event that didn't come for a task in the holding queue.
  - **Cause:** nothing to do with the restart: on Android the engine said yes to pausing a task that hadn't started, every time.

- [x] **26. A download resumed behind another one got stuck** *(found 2026-12-12 while fixing 25, seen on the phone; fixed the same day, patch W, DOWNLOADS.md §13.32)*
  - **Seen:** S01E08 paused, E09 and E10 started, E08 resumed: its ranges ran at once beside E09's (8 connections), and when its turn came it stayed "running" at 164 of 670 MB with every byte on disk, E10 waiting behind it, until the app was opened again.

- [x] **27. A Pause just after a Resume or a start could break the download** *(found 2026-12-12 on the phone; fixed the same day, patch X, DOWNLOADS.md §13.33)*
  - **Seen:** S01E11, Pause ~0.1 s after Resume: the saved list of ranges was empty, every later Resume failed ("List is empty"), and the row went back to "Paused" with no way on. On desktop the same Pause ended as a "damaged" file.

- [x] **28. A title without subtitles couldn't download on Android** *(found 2026-12-12 on the phone; fixed the same day, patch Y, DOWNLOADS.md §13.34)*
  - **Seen:** every range failed with a file error: nothing had made the title's folder. Never in a release.

### Housekeeping

- [ ] `test/data/downloads_repository_test.dart` "progress, then complete: playable …" failed once (2026-12-12) while a phone test and a release build ran beside the suite, then passed 4 times out of 4: probably a wait that's too short on a busy machine. Look at it if it fails again.
- [ ] The empty `.partial/md5` folder left on the phone by the build before `6f050b2` goes with the next download's check; nothing to do unless it stays.
- [x] ~~Push `android-fixes` to origin~~: merged into `main` with PR #17 (2026-12-12).

