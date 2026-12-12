# Downloads: the reliability plan

> **Status (2026-12-12):** Phase 1 (D0–D6, PR #4) is merged; its device checks (D7, §10) are folded into F6. **Phase 2 (§13): faster and verified downloads.** F0–F5 done: every finished file is checked against its ETag (F2), and every platform downloads one video at a time in 4 ranges (F3, F4, decision 16). **F6, the proof on every platform, is under way in `docs/DOWNLOADS_TEST_PLAN.md`:** the TV is mostly done, the phone's automatic checks have passed, its 2026-12-11 session (patches O and P, §13.24–§13.26) is merged into `main` (PR #17), its by-hand checks are under way (2026-12-12: patches Q–Y, the download speed setting, §13.27–§13.34; what's left is at the top of the test plan's §4), **Linux is done but for the owner's reboot check and sign-off** (L-13, L-19; its six fixes, §13.23, need the phone and TV rechecked where they touch Android: faults 5 and 6), and Windows hasn't started. What the devices found, and the patches that fixed it, are in §13.15–§13.34. **Read it before touching `lib/core/downloads`, `downloads_repository.dart`, `download_store.dart` or the Downloads screens.**

The goal: **a download the user starts always finishes**, whether the app is open, in the background or killed, and whatever happens to the network. When it can't finish, the app says why, shows how much is saved, and continues from there. The app never leaves stray files behind, and the finished video is the user's: they can see it in their file manager and do what they like with it.

## 1. What the owner saw (2026-11-21, OnePlus CPH2423, Android 15, release APK)

1. **"Paused" while data is still arriving.** A movie downloading while the app was in the background showed "Paused", while the status bar showed about 10 MB/s coming in. A second try worked, so the bug is intermittent.
2. **The notification has too little information and feels unreliable.** It shows only the title and a bar.
3. **"Stopped: no connection" on working Wi-Fi.** The download stopped by itself, and **Retry couldn't continue it**. The progress bar was empty.
4. **"Paused · 1 MB of 27 GB" after 3.6 GB had downloaded.**
5. **The app uses 11.5 GB of storage ("Data"; cache 2.4 MB)** for one 3.6 GB partial download. Space is lost every time a download fails.
6. The owner's wishes: use a well-maintained, battle-tested library rather than reinventing the wheel, and **let the user see the downloaded videos in their file manager**.

## 2. Decisions *(2026-11-21)*

| # | Decision | Why |
|---|---|---|
| 1 | **Keep background_downloader** (9.6.x, actively maintained: 9.6.4–9.6.6 fixed issues up to #733). Fix how we configure and wrap it. | It's the most complete Flutter download library: Android, iOS, Linux and Windows, custom headers, pause and resume, resume with a new URL, notifications, a native holding queue. The bugs in §3 are in our setup and our wrapper, apart from one documented duty (temp files, §3.3) we never did. Alternatives in §11. |
| 2 | **Every Android download runs as a foreground service** (`Config.runInForeground: always`). | It removes the 9-minute and 2-minute background limits that cause problems 1 and 3 (§3.1). A foreground service needs a notification, and we always show one. |
| 3 | **Finished files go to the public `Movies/Cinemakom` folder on Android** (the owner's choice). | File managers, video players and the gallery see them. They stay if the app is uninstalled. |
| 4 | **Progress is saved in the database**, not only kept in memory. | A paused or failed download always shows how much is saved (problem 4). |
| 5 | **The app cleans up after the engine**: stray temp files, half-written videos, empty folders. | The library's docs require it with `useCacheDir: never` (§3.3). |
| 6 | **Retry continues from the partial file** whenever one exists, and only starts over when the server or the file makes that impossible. The UI says when it starts over. | Problem 3. |
| 7 | **The state shown is the engine's real state**, checked again whenever the app returns to the foreground. | Problem 1. |
| 8 | Unchanged from Phase 6: at most 2 at once, any network (no Wi-Fi-only setting), quality asked each time, subtitles saved beside the video. *Superseded by 9 for "2 at once" (2026-12-07).* | |
| 9 | **At most 4 connections on the user's line in total** *(2026-12-07)*: one download runs at a time, split into up to 4 parallel ranges; the others wait in the queue. | One connection to the CDN gets about 4 MB/s, and 4 get about 20 MB/s (API.md §3, Speed). 8 would load the user's line too much. One download at a time with 4 connections finishes the first download about twice as fast as two downloads sharing the line. Not built yet: background_downloader's `ParallelDownloadTask` can't split files on this CDN as it is (it starts with a `HEAD`, which the nodes refuse, and requires `Accept-Ranges`, which they never send; API.md §3, Speed). |
| 10 | **Split files by patching background_downloader's `ParallelDownloadTask`** in our copy (§13.3 A) *(2026-12-08; confirmed after F0 the same day)*. F0 showed it works on the phone and the TV (§13.6); 4 ordinary tasks (§13.3 B) stay the fallback. | It keeps one task, one notification and one progress per download, so everything in §4 and §5 still holds. |
| 11 | **A damaged file is never downloaded again by itself** *(2026-12-08)*: it shows "Damaged" with a Download again button, and nothing more is downloaded without a tap. | The user decides about their data. A fault on the server can't use it up over and over. |
| 12 | **Every finished file is verified** against its checksum (§13.2 rule 12) *(2026-12-08)*, whatever its size and however it was downloaded. | No file is ever called finished without proof. |
| 13 | **Downloads can be hidden from the gallery on Android phones and tablets** *(2026-12-08)*: Settings → Downloads → Gallery and video apps, **shown by default**. Hiding puts a `.nomedia` file in `Movies/Cinemakom`; the files stay where they are (§5.6a). Not on Linux and Windows (no gallery scans the folder), and not offered on the TV. | A downloaded series fills the gallery and every photo or video picker. Shown by default so an update hides nothing people expect to find. |
| 14 | **On Android 11 and later, hiding asks for the folder once** through Android's own folder screen *(2026-12-08)*, not for "All files access". | Android refuses the app's own `.nomedia` in `Movies/` (§5.6a). A grant for one folder is the smallest permission that works; "All files access" is a scary prompt, and Google Play restricts it. |
| 15 | **Pausing never throws away saved bytes** *(2026-12-09)*: a Pause while the engine waits between two tries keeps the download's resume data, so Resume continues from it. | Pausing then lost everything on one connection and in ranges (§13.12); with a 16 GB film that's too much to lose to one tap. |
| 16 | **One download at a time, in 4 ranges, on every platform** *(2026-12-09, the owner)*: Linux, Windows, Android phones and the TV. `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=1` brings one connection back (two downloads at a time) for a test. | The owner wants it fast everywhere. Linux has passed every download test in ranges (§13.12); on Android and Windows the range code hasn't run yet, so the §13.8 checks (items 8–13) now check the default, and a failure there is a bug to fix, not a reason to go back to 1. |
| 17 | **"Downloaded" is said only for a verified file** *(2026-12-09)*: on Android the engine's own "complete" notification is held back, and the app posts "Downloaded" or "Damaged" after the check. | The engine said "Downloaded" before the check, and kept saying it when the file then failed (§13.8 item 7). |
| 18 | **A damaged row's button shows a download arrow** *(2026-12-09)*, not Retry's ↻ (phone and desktop; the TV shows the words). | Download again fetches the file from 0, which isn't a retry. |
| 19 | **The user can pick the download speed** *(2026-12-12, the owner)*: Settings → Downloads → Download speed: Light (2 connections), Standard (4, the default), Fast (6), on phones, tablets and desktop. It raises decision 9's limit to 6 for who picks Fast; one download at a time stays. | Internet plans differ a lot. See §13.31 for why never 1 and never over 6. |

## 3. What is wrong today (root causes)

Found by reading our code and the library's source (`~/.pub-cache/hosted/pub.dev/background_downloader-9.6.6`). D0 (§8) confirms them on the phone with `adb logcat` before anything changes.

### 3.1 Android stops long background downloads after a time limit

- We give tasks `TransferHint.userInitiated` (priority 0) and `largeFile` (`background_file_downloader.dart:134`). On Android 14+ this runs the task as a **UIDT job** (user-initiated data transfer), which has no time limit, but **only if Android allows it**. The library's docs warn that Android 14+ may refuse to schedule UIDT jobs while the app is in the background. That happens to every task the holding queue starts after another one finishes, and to every re-enqueue.
- When UIDT is refused, the task runs under **WorkManager**. Priority 0 counts as *expedited*, which has a **2-minute** limit (9 minutes otherwise) (`TaskRunner.kt`: `expeditedTaskTimeoutMillis`).
- On timeout, `DownloadTaskRunner.timeoutResult` saves the partial file, re-enqueues the task to resume in 1 s, and **reports `paused`**. Our code then shows "Paused", and the notification switches to its paused form, while the new run is already downloading. **That's problem 1.**
- If the re-enqueue fails, the task **fails with "Task timed out"** (an `ExceptionType.connection`, no HTTP code), which we show as **"no connection"** (`downloads_repository.dart:600`). **That's problem 3.**
- Every timeout also restarts the notification (problem 2).

### 3.2 Our state handling makes it worse

- **Progress is ignored while a row is `paused` or `failed`** (`downloads_repository.dart:515`). The `paused` from a timeout can arrive after the next run has started, and then the row stays "Paused" while data flows. Nothing ever corrects it.
- **Progress lives only in memory** and is dropped on every pause, failure or cancel (`_setProgress(..., null)`, lines 551–565). The screen then computes `total × 0`, which `formatBytes` rounds up to "1 MB" (`downloads_screen.dart:172–178`). **That's problem 4**, and the empty bar in problem 3.
- **The real state is only read at startup** (`_reconcile`, line 149). Coming back from the background never re-checks.
- **Failure labels are guesses**: any failure without an HTTP code is "network", and a task the engine no longer knows is "network" too (line 155).
- **Retry can't continue.** A final `failed` clears the library's resume data (`base_downloader.dart`, `processStatusUpdate` → `_clearPauseResumeInfo`, because `failed` is a final state). Our `resume()` then gets `false`, so we `enqueue` from zero (`_resume`), and `enqueue` deletes the old record first (`background_file_downloader.dart:143`). **That's problem 3**, and it feeds problem 5.
- **A download still waiting in the holding queue can't be paused**: the engine's `pause` returns `false` for it, so the Pause button does nothing.

### 3.3 Temp files are never deleted (problem 5)

- Android partial files are `com.bbflight.background_downloader<random>` in the app's private `files` folder, because we set `useCacheDir: never` (`background_file_downloader.dart:38`). That's the right choice for multi-GB files, but **the library's CONFIG.md says the app must then clean up stray temp files itself**. We never do.
- A failure that could resume keeps its temp file (`prepResumeAfterFailure`). When the failure is final, the resume data is cleared (§3.2), so **nothing refers to the file any more and it stays forever**. Each Retry starts a new file from zero. Three tries of a 27 GB movie can fill the phone.
- Cancelling or deleting a failed download doesn't remove its temp file either: `cancelTaskWithId` only deletes temp files of *paused* tasks that still have resume data.

### 3.4 Finishing copies the whole file

The temp file is on internal storage (`/data/user/0/…/files`) and the destination is on shared storage (`/storage/emulated/0/Android/data/…/files/Downloads`), which is a different mount. `Files.move` fails across mounts, so the library falls back to **copying the whole file** (`DownloadTaskRunner.kt`, "Cross-device link"). For 27 GB that needs twice the space, takes minutes, and an interrupted copy leaves a half-written video behind. The free-space check (`checkAvailableSpace`, 500 MB reserve) doesn't count the copy.

### 3.5 The notification

One global configuration (`configureNotification`, `background_file_downloader.dart:103`) whose running text is only `{displayName}`. It has no size, percent, speed or time left, no clear Pause or Cancel buttons, and a tap does nothing useful. Its "paused" form appears on every timeout (§3.1).

### 3.6 Checked (2026-11-21, D0)

- **"27 GB" for The Odyssey (2026) (`id=3156005`, 2h 52m 35s):** confirmed against the live CDN (`Content-Range: bytes 0-0/28611233360` = 26.65 GiB, rounded to 27 GB by `formatBytes`; 1080p is 3.20 GiB). `ApiClient.contentLength` is accurate, and the free-space check handles 25–30+ GB files.
- **WorkManager fallback:** `dumpsys jobscheduler` on the OnePlus CPH2423 (Android 15) confirmed past WorkManager Expedited Job (`Timer<EJ>`) sessions (up to 146.9 s) for `io.github.sharon_xa.cinemakom`, matching §3.1.
- **Resume data after final `failed` (D3 check):** verified in `background_downloader-9.6.6/lib/src/base_downloader.dart` (`processStatusUpdate`): `_clearPauseResumeInfo` is called unconditionally on `update.status.isFinalState` before emitting the update, with no opt-out flag. Keeping network trouble from becoming final (`retries: 10` + connectivity pause on offline) plus honest `startedOver` restart is the intended design (§5.5).
- **Android notification buttons (D6 check):** `background_downloader` localizes Pause/Resume/Cancel via `bg_downloader_pause` / `bg_downloader_resume` / `bg_downloader_cancel` string resources (`values/strings.xml` and `values-ar/strings.xml`), and supports `{progress}`, `{networkSpeed}`, `{timeRemaining}` in `Notifications.kt`.

### 3.7 A failed finishing copy starts the whole file over *(2026-11-26, found by the memory test)*

On desktop, once the bytes are in, background_downloader copies the temp file into place (`download_isolate.dart`, `File(temp).copySync(filePath)`). If that copy throws, the task counts as failed **with resume data for a temp file that is already complete**. The library's retry then asks for the range past the end, which the server refuses, and the download **starts over from 0**: up to 10 times (`retries: 10`), each a full download. Seen with a 3.3 GB 1080p file and a destination the app couldn't create (the memory test's mistake: a relative folder, which the downloader reads from `/`); each failure looked like `running -> queued` at 99%, and the error is only in the library's own log (debug builds: `PathAccessException … Permission denied`). Nothing in the app reports it: the retry's status update carries no exception.

How a user could hit it: the destination stops being writable, or the disk fills up between the start's free-space check (which counts the copy, `needsCopy`) and the finish. Both are rare on desktop, where the temp file sits in the destination's `.partial` folder. Not fixed yet. A fix would stop retrying a task whose temp file is already its full size (finish it from the temp file, or fail it as *can't write* with **Retry**), and test it on Linux with a destination made read-only near the end.

## 4. The rules (what must always be true)

These are the contract. Each one gets a test (§9).

1. **One download = one row = at most one engine task = at most one partial file.** A new attempt removes the old task, its resume data and its temp file first.
2. **The shown state follows the engine, except for what the user decided.** Progress arriving means *downloading*, unless the user pressed Pause. Only the user, or a final failure, makes a download stop.
3. **Saved progress is never lost.** Downloaded bytes and the total are stored, and every state shows them ("Paused · 3.6 of 27 GB").
4. **A `paused` the app didn't ask for is not a pause yet.** It's shown as *downloading* (after the engine's time limit the next run follows within seconds), and a guard asks the engine again after 8 s: still paused means the notification's Pause (the user's pause, resumable); unknown to the engine means *interrupted*. *(Changed 2026-11-22: was 60 s and always "interrupted", which turned every notification Pause into a failure; PR #4 review, critical 4.)* **The last percent is watched the same way:** from 99% on, if the engine goes quiet for 8 s, the same guard first asks it for status updates it couldn't hand over (`sync()`, background_downloader's `resumeFromBackground`), then checks its state, and keeps checking every 8 s while it's still moving the file. *(Added 2026-11-22: on the TCL a 3.4 GB movie stayed at 99% until the Downloads tab's re-check fetched its `complete`, which had been kept on the native side.)*
5. **Retry continues from the partial file** if one is valid, with a fresh signed URL. Starting over only happens when the server refuses the range or the ETag changed, and the UI then says "Started over".
6. **Every failure has its real reason**: no connection, link expired, not available, storage full, can't write, interrupted, server error.
7. **Nothing is left behind.** After a delete, a cancel, a final failure, a quality change or a finish, the only files left are the finished video and its subtitles. Startup and app resume sweep away anything stray.
8. **The finished file belongs to the user.** It's in a public folder. If they move, rename or delete it outside the app, the app notices and offers *Download again* or *Remove*, and never crashes or plays nothing.
9. **The app re-checks** at startup, when it returns to the foreground, and when Downloads opens.
10. **Free space is checked for the whole job**, including a copy when finishing needs one, before it starts.

## 5. Design

### 5.1 Engine configuration (`background_file_downloader.dart`)

| Setting | Today | New |
|---|---|---|
| `Config.runInForeground` | not set | **`Config.always`** (Android). The task runs as a foreground service with no time limit, also when UIDT is refused. |
| Manifest | `UIDTJobService` only | Add `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, and `androidx.work.impl.foreground.SystemForegroundService` with `foregroundServiceType="dataSync"` (CONFIG.md, "run task in foreground"). |
| `transferHints` | `userInitiated`, `largeFile` | Keep `largeFile` (it allows pause). Keep `userInitiated` if D0 shows UIDT works in the foreground, since foreground mode covers the refusals. D1 decides from logcat. |
| Notification | global, title only | **Per task** (`configureNotificationForTask`), so the body can carry the size (§5.9). |
| `retries` | 3 | **10**, the maximum (exponential, 2 s to 512 s). Retries resume from the partial file (parameters.md). See §5.5 for why. |
| `useCacheDir` | `never` | unchanged (multi-GB files) |
| Temp folder | internal `files` | **On the same storage as the destination**, so finishing is a rename, not a copy (§5.6). Spike in D5. |
| `checkAvailableSpace` | 500 MB | Kept, plus our own check before enqueue: total − downloaded + reserve, plus the total again if finishing must copy. |

### 5.2 States and who may change them

Statuses stay `queued`, `running`, `paused`, `failed` and `complete`, plus **`checking`** since F2 (§13.9): downloaded, its file being checked against the server's checksum. Two fields are added (§5.3): **`pausedByUser`** and **`startedOver`**.

| Event | From | To |
|---|---|---|
| User taps Download | none, `failed` | `queued` |
| Engine `enqueued` / `waitingToRetry` | `queued`, `running` | `queued` (keeps the saved bytes) |
| Engine `running`, or **any progress** | `queued`, `running`, `paused` with `pausedByUser = false` | `running` |
| Engine `running`, or progress **past the saved bytes**, while `paused` with `pausedByUser = true` or `failed` | | `running` (resumed from the notification, or rescheduled), except within 3 s of the app's own pause, while the engine stops |
| Engine `queued` while `paused` by the user or `failed` (same 3 s exception) | | `queued` |
| Engine `paused`, and the user asked | any active | `paused`, `pausedByUser = true` |
| Engine `paused`, and the app didn't ask (time limit or the notification's Pause) | `running` | stays `running`; starts the 8 s guard (rule 4) |
| Guard fires with no progress | `running` | ask the engine. Running or queued: stays. Paused: `paused`, `pausedByUser = true`. Unknown: `failed` (`interrupted`) |
| User taps Pause on a task the engine can't pause (holding queue, or between retries) | `queued` | cancel it in the engine, `paused`, `pausedByUser = true`. Resume enqueues it; one that was between retries loses its partial file and says "Started over" |
| Connectivity: no network (§5.5) | `running` | engine pause, `paused`, `pausedByUser = false`, shown as "Waiting for connection". If the engine can't pause it, it stays as it is. `queued` rows are left to the engine: cancelling one waiting to retry would throw its resume data away |
| Connectivity: network back | `paused` with `pausedByUser = false` | Retry with a fresh URL (resume) |
| Engine `complete` | any | `checking` (F2, §13.9): the file is read on its own isolate, outside `_serial` |
| The check's answer: verified, or nothing to check against | `checking` | `complete`, `checked` = `verified` or `unverifiable` (after the file checks in §5.6) |
| The check's answer: damaged | `checking` | `failed` (`damaged`), the file deleted; nothing downloads again until the user's Download again, which starts from 0 (decision 11) |
| Any engine event, Pause or Resume | `checking` | ignored: the engine is done with the file |
| Reconcile (the app stopped mid-check) | `checking` | the check starts again |
| Engine `failed` (final) | any active | `failed` with a reason (§5.5) |
| Engine `canceled`, within 30 s of the app's own cancel (rule 1, holding-queue pause, restart) | | ignored |
| Any other engine `canceled` (the notification's Cancel), when the engine no longer has the task | any active | removed like an in-app cancel (§5.7) |
| User deletes | any | row and files removed (§5.7) |

Engine events, user actions, reconcile and cleanup still run one at a time (`_serial`), as today.

### 5.3 Saved progress (drift schema 4)

New columns on `downloads`:
- `downloadedBytes`: written at most every 2 s while running, and on every pause or failure.
- `pausedByUser`.
- `startedOver`: shown once as "Started over" and cleared by the next progress event.
- `problemDetail`: the engine's own description, for logs and a long-press "Details". Never parsed.
- `updatedAt`: when the row last changed. The 60 s guard and the stale checks use it.
- `contentUri` (Android, nullable): the MediaStore entry of the finished file, if §5.6 needs one.

The live speed and time left stay in memory (`watchProgress`). The bar and the bytes come from the row when there are no live numbers, so they never fall back to 0. **The engine's 0% is no measure** *(2026-11-24)*: each run that isn't a resume (its own retries after a dropped connection) reports 0% before a byte arrives, while the partial file is still there. Once bytes are saved, that 0% is ignored; it had set the row to 0, so an automatic restart thought nothing was lost (found by the live test, §9).

### 5.4 Re-checking the engine (`_reconcile`)

Runs at startup, on `AppLifecycleState.resumed`, and when Downloads opens, through `_serial`, at most once every 5 s.
- It reads every task the engine knows (`database.allRecords()` and `allTasks()`, which includes the holding queue) and fixes each row by the table above.
- **A row the engine doesn't know** is not a failure straight away. The library reschedules killed tasks 5 s after start (`rescheduleKilledTasks`), so the check waits for that first. If it's still unknown, a valid partial file means Retry can continue, and the row becomes `failed` (`interrupted`). Otherwise it's `failed` (`interrupted`) with `startedOver`.
- **A finished row whose file is missing** (§5.8) becomes `missing` in the UI. It isn't a new status: it's `complete` plus a failed file check.
- After the rows, it runs the sweep (§5.7).

### 5.5 Failures and Retry

| Engine says | Reason shown | Automatic action |
|---|---|---|
| `TaskConnectionException` / no HTTP code / socket error | **No connection** | Library retries (10, resuming each time). If connectivity reports no network, we pause instead ("Waiting for connection") and resume when it returns (below) |
| "Task timed out" | **Interrupted** | Shouldn't happen with foreground mode. Retry by itself once |
| HTTP 401/403 | **Link expired** | Fetch a fresh signed URL and resume, once (as today) |
| HTTP 404/410, or the title has no stream | **Not available** | none |
| HTTP 416, or an ETag mismatch on resume | **Started over** | Delete the temp file and enqueue from 0 with a fresh URL |
| HTTP 5xx | **Server error** | Retry with backoff, 3 times |
| `TaskFileSystemException` with "space" | **Storage full** | none. Shows how much is needed |
| Other file errors | **Can't save the file** | none |
| Anything else | **Something went wrong** + Details | none |

**Nothing in the queue waits on the network or the user** *(2026-11-24)*. Engine events and every control go through one queue (`_serial`), so a step that waited there for a fresh URL, a file size, subtitles or a permission dialog held up Pause and Delete of every other download (up to minutes on a weak connection). Now a resume fetches outside the queue (`_resumeNow`) and only applies the result in it, if the row is still what it was for (a Pause or Delete in the meantime wins). Resumes of one download run one after another (`_oneAtATime`), so two at once start it once. Automatic resumes from inside the queue are never awaited there (`_resumeLater`). A new download starts its video first, and its subtitles join the row when they arrive (deleted again if the row is gone). Both permission dialogs are asked before the queue.

**Retry** (`_resumeNow` / `_applyResume`):
1. Fetch a fresh URL (`streams(fresh: true)`). If the stored quality is gone, ask the user before switching quality: it means starting over, and today that happens silently.
2. If the engine still has resume data (`taskCanResume`), `resume` with the new URL.
3. Otherwise cancel the old task, delete its resume data and temp file (rule 1), and enqueue from 0, marked `startedOver`.

**The hard part: a final failure loses the resume data.** The library clears it in `processStatusUpdate` before our listener sees the `failed` (§3.2), so after a final failure there's nothing to continue from. The partial file is still on disk, but nothing refers to it. The plan is therefore to **keep network trouble from becoming a final failure**:
1. `retries: 10`, the library's maximum. Each retry resumes from the partial file, with backoff growing from 2 s to 512 s, which covers about 17 minutes without a connection.
2. **No network means a pause, not a failure.** When connectivity reports no network, the repository pauses its running tasks itself (`pausedByUser = false`, shown as "Waiting for connection · X of Y"). A paused task keeps its resume data indefinitely. When the network returns, it resumes them with a fresh URL; if that URL can't be fetched yet (DNS not ready, API down), the row keeps waiting and asks again 5 s, 10 s, 20 s, 40 s and 80 s later, then waits for the next network change or the user. "No network" is Android's `NET_CAPABILITY_INTERNET`, **not** `VALIDATED`: Google's validation probe fails on networks that reach the Cinemana CDN fine (local ISP routing without international access, VPNs), and a wrong "offline" would pause everything. Changes are debounced 1.5 s on the main thread (`MainActivity.kt`).
3. **Only real failures become final**: storage, not available, link refused twice. Those have no useful partial file anyway, or their partial file is deleted (rule 7).
4. **A final failure no longer loses the partial file** *(2026-11-22)*. The app gives background_downloader its own storage (`PersistentStorage`, public API) wrapped with an in-memory mirror of the resume data. The engine clears that data synchronously just before it sends a final `failed`, so the mirror still has it when the update arrives, and `KeptResumeStore` (`lib/core/downloads/kept_resume_store.dart`, a JSON file in app support) keeps it. Retry gives it back when the partial file is still at least as long as the saved bytes, then resumes with a fresh URL and every retry again. Checked on Linux against the live CDN (`integration_test/downloads_recovery_test.dart`): paused at 11.8%, a final failure cleared the engine's data, and Retry continued from 12.6% and finished at the exact size. Only a missing or short partial file still starts over ("Started over").
5. **Passing failures continue by themselves** (network, interrupted, server, link expired), from their partial file: 2, 5, 10, 20, then every 30 minutes while the app runs (up to 12 times, about 5 h; progress resets the count), when the app comes to the front (Android also lets background work run again then, see §12), and when the network returns. At most once a minute each. One that could only start over with bytes saved waits for the user's Retry.
6. **Engine retries get fresh URLs.** A fresh URL doesn't have a guaranteed lifetime: the server reuses each file's URL until it expires, so even a cache-bypassed answer can have under 5 hours left, or seconds just before its batch renewal (*corrected 2026-12-07*; docs/API.md §3, Signed URLs; the code's comments still assume 6 hours). On a slow connection a 27 GB file takes longer than that (7.5 h at 1 MB/s), and the engine's own retries, the tasks it reschedules after the app was killed, and the run after a system stop all reuse the URL they started with. Each task carries background_downloader's `Auth` hook with the "token" expiry set 1 hour before the URL's `Expires`. Before every run the native side compares it and, only when it's due, calls `refreshSignedUrl` (a top-level entry point; on Android in a background isolate, so it builds its own `ApiClient`), which fetches the same quality again (`download_url_refresh.dart`). Any problem keeps the old URL, and the 403 handling above is the fallback. A run that has started keeps going past the expiry: the signature is checked when the request arrives. Checked on Linux: a URL due to expire, pointing at an address nothing answers, was replaced and downloaded.
7. **The exception type isn't trusted alone.** On desktop a refused connection arrives as a `TaskFileSystemException` ("ClientException with SocketException …"), which would have read "Couldn't save the file" and never continued, so network errors in the description count as connection errors (`BackgroundFileDownloader.statusFrom`).

8. **Android: a resume that fails before the server answers keeps its file** *(2026-12-07)*. `downloads_recovery_test` failed on the phone (it had only been run on Linux and Windows): background_downloader's Kotlin `prepResumeAfterFailure` decides from `serverAcceptsRanges` and the bytes read, which only a response sets, so a resumed run that failed before one (DNS not ready, refused, a timeout) **deleted the partial file**, and the next Retry or engine retry started from 0. The same in 9.6.6 and in 9.7.1. The CDN isn't the cause: checked live on 240p to 4K files, `bytes=N-` gets a `206` from exactly N, a closed range and the last byte work, past the end is `416`, and six fresh signed URLs a file all reach the same `cndwN` node with the same strong `ETag` and `Last-Modified` (no `Accept-Ranges` ever, hence `bytes=0-` from the start, API.md §3). Fixed in our copy of the plugin (`third_party/background_downloader`, the owner's choice): such a run posts back the resume data it started with. Checked: the phone's recovery test, paused at 14.8 %, a failure on a dead address, Retry continued at 17.5 % and finished; `downloads_test` passes on the phone and the recovery test on Linux.

D3 tests all of this against the real plugin on Linux (cut the network mid-download) and on the phone (airplane mode, §10).

### 5.6 Where files go, and finishing without a copy

| Platform | Partial file | Finished file | Visible to the user |
|---|---|---|---|
| Android 11+ (API 30+) | Spike (D5): the external app folder `Android/data/<pkg>/files/.partial`, on the same volume as `Movies` | **`/storage/emulated/0/Movies/Cinemakom/<Title>/<file>.mp4`** and its subtitles, written by path (scoped storage allows apps to create media files in `Movies/`). Indexed by MediaStore when the file closes | File managers, video players, gallery (unless hidden, §5.6a) |
| Android 10 (API 29) | same | same, with `requestLegacyExternalStorage` | same |
| Android 7–9 (API 24–28) | same | same, after asking for `WRITE_EXTERNAL_STORAGE` (`maxSdkVersion="28"`). If refused, the app folder, as today | same |
| Android TV | same as the phone | `Movies/Cinemakom` | TV file managers |
| Linux / Windows | `<folder>/.partial` (as today) | `~/Videos/Cinemakom` or the chosen folder (as today) | yes, already. Add **Show in folder** on desktop |

**The D5 spike decides how finishing works on Android.** The question is whether the library's `Files.move` from the partial folder to `Movies/` succeeds as a rename on the phone.
- **If it does:** set the partial folder with `useExternalStorage` or the temp path, and finishing is instant.
- **If it doesn't:** finish with a MediaStore copy (`moveToSharedStorage(SharedStorage.video, directory: 'Cinemakom/<Title>')`), which marks the file as pending until it's complete. The space check (rule 10) then counts the copy, and the UI shows "Saving…" while it runs.
- `UriDownloadTask` (writing straight into MediaStore) is **not** an option: Android can't resume URI downloads (`prepareInterruptedResume` requires a temp file), and resume is the whole point.

**Names:** `<Title> (<Year>)/<Title> S01E02 1080p.mp4` and subtitles `….ar.srt` / `….en.srt` beside it, so players pick them up. If a file with that name already exists and isn't ours, add ` (2)` and so on. **Names other rows hold count too** *(2026-11-24)*: a download's file only appears when it finishes, so two at once with one name (a dubbed and a subtitled release of one series, both `Friends`) got one path, and one overwrote the other and deleting either deleted both. `uniqueFileStem` takes every other row's path (`taken`, compared without case).

**Existing downloads** (from Phase 6, in `Android/data/<pkg>/files/Downloads`): on the first start after the update, move the finished ones to `Movies/Cinemakom` (a rename on the same volume). The row keeps whichever path worked, so nothing breaks if the move fails. Unfinished ones are restarted (they're broken anyway, §3).

**Uninstall:** files in `Movies/Cinemakom` stay. That's intended, the owner wants the files to belong to the user. After a reinstall the old files aren't in the new database and aren't owned by the new install. The app ignores them (no media permission requested). Re-downloading the same title writes `… (2).mp4`.

### 5.6a Hidden from the gallery (Android phones and tablets) *(2026-12-08, decisions 13 and 14)*

**Settings → Downloads → Gallery and video apps:** *Show downloads* (the default) or *Hide downloads*, with a note under it: hidden downloads stay in `Movies/Cinemakom` and play in the app as before; the gallery, video apps and photo pickers stop listing them; file managers still show them. Phones and tablets only (`isTouchMobile`); the TV and computers don't have the row.

**How:** an empty `.nomedia` file in `Movies/Cinemakom`. MediaStore then gives every file under it `media_type=0`, so nothing that lists media from MediaStore (Google Photos, the OnePlus gallery, the system photo and video picker, apps' attachment pickers) sees them. The app asks MediaScanner to look at the folder and every file in it right after (`NoMedia.rescan`), so the change shows at once, not at the next full scan. Showing deletes the file and rescans the same way.

**Who may write `.nomedia`:**
- **Android 7–10:** the app, by path (Android 10 through `requestLegacyExternalStorage`, 7–9 with the storage permission downloads already need).
- **Android 11 and later:** not the app. Scoped storage refuses an app's non-media file in `Movies/`: `createNewFile` failed with `IOException: Operation not permitted` (2026-12-08, OnePlus CPH2423, Android 15, release APK). It goes through the documents provider instead, with the user's grant for the folder (`ACTION_OPEN_DOCUMENT_TREE`, opened at `Movies/Cinemakom`, kept with `takePersistableUriPermission`). Before Android's folder screen, a dialog walks through it for someone who has never seen it (the owner asked for instructions a confused user can follow, 2026-12-08): one line on why, then three numbered steps: *Don't open any folder*, *Tap this button at the bottom:* and *Then tap:*, each with Android's button drawn under it with Android's own words (**USE THIS FOLDER**, **ALLOW**; in Arabic **استخدام هذا المجلد**, **السماح**, read off the OnePlus's folder screen with only that app switched to Arabic), and "You only do this once". The grant lasts, so it's asked once. If the user backs out or picks another folder, the app says so, changes nothing, and the message has **Try again**, which shows the steps again.

**Rules:**
- The setting is saved **only once the folder is as asked**. A refusal, another folder or a failure leaves it as it was and says why, with Try again (`GalleryChange`, `gallery_flow.dart`).
- Hidden is checked again, without asking, at each start and before each finished download is indexed: a `Movies/Cinemakom` the user deleted comes back without its `.nomedia`. Shown is only applied when the user changes the setting, so the app never deletes a `.nomedia` the user put there.
- On Android 11+ without the grant, Show asks for the folder too: Android may not let the app see a `.nomedia` it didn't write, so it can't tell the folder is already shown. This is the reinstall case: Auto Backup brings the setting back (PLAN.md §8, item 6) but not the grant.
- One change at a time, in the order asked (`_galleryChain`); each applies the value it was asked with.
- Every change is logged (`gallery hide: changed`, `gallery show: same`, `… needs-access`, `… cancelled`, `… wrong-folder`, `… failed: …`).

**Checked on the phone** (release APK, OnePlus CPH2423, Android 15, 2026-12-08):
- A `.nomedia` put there by adb, then a rescan: the episode went from `media_type=3` to `0` and left the video collection. Removed: back to `3`. So Android 15 honours `.nomedia` in `Movies/`.
- In the app: Hide → the dialog → Android's folder screen opened at `Movies › Cinemakom` → *Use this folder* → *Allow*. `.nomedia` was created, the episode and its subtitles went to `media_type=0`, the video collection had 0 Cinemakom entries, and the setting said Hide.
- The system video picker (Google Photos' picker): with Hide, the newest video listed was one of the owner's; with Show, the 1:15:14 Cinemakom episode was first.
- While hidden: the episode plays in the app from disk; *Open with → MX Player* plays it; a new download (Friends S01E09, 44 MB) finished hidden (`media_type=0`); deleting it removed the file and its folder and kept `.nomedia`; a cold start asked nothing and kept Hide.
- Show removed `.nomedia` through the grant and the episode was back (`media_type=3`). Hide and Show again from the Arabic UI, without the dialog (the grant was kept): both worked.
- The release smoke test (`tool/android_smoke.py`) passed on the same APK.

**Not checked on a device:** Android 7–10 (the direct path); leaving Android's folder screen without allowing, or allowing another folder (the widget and repository tests cover both; once allowed, the grant can't be taken back from adb without wiping the app's data); a tablet (the same code and Settings row as the phone). The step-by-step dialog itself was checked with real fonts at phone size on Linux, in English and Arabic at 1× and 2× text (the phone keeps its grant, so it doesn't show the dialog again); other Android versions and makers may word their buttons a little differently.

**Limits:** file managers still list the files, and so does a video player set to ignore `.nomedia` (VLC and MX Player have such a setting). That's the user's choice in that app.

### 5.7 Cleanup (`DownloadsJanitor`, a small class beside the repository)

Runs after each reconcile, after delete, cancel and final failures, and after a quality change.
1. **Temp files.** List `com.bbflight.background_downloader*` in every folder the engine uses: internal `files`, external `files` and its `.partial`, desktop `.partial`. Since the library doesn't say which temp file is whose, we match by count and age: every **running or queued** row has a slot (a queued one may be waiting to retry from its partial file, up to 512 s between tries, or be the holding queue's next task, started natively before Dart hears of it), and so does a paused or failed row the engine can still resume. The newest files fill the slots, and any file written in the last 2 minutes stays while a row is running or queued. A partial file the engine's resume data (or the kept data, §5.5) names is kept **exactly**, and its row needs no slot; kept data of a download that's gone is forgotten. **Everything else is deleted.** A restart sweeps with its own row excluded, so its old file goes at once. If there are no unfinished tasks at all, every temp file goes. *(Changed 2026-11-22: queued rows had no slot, so a sweep deleted the partial file of a download waiting to retry; PR #4 review, critical 2.)*
2. **A failed download's leftover video**, at that download's own path (an interrupted copy), is deleted, **only when it's known to be cut short**: its size is known and the file isn't that size *(2026-11-24)*. One of unknown size may be the whole film, finished while the app wasn't listening (the re-check can only complete a file of known size, §3.4), so it stays; the automatic continue, with its fresh URL, asks the CDN for the size and completes a whole file without downloading it again, or learns the size of a cut copy. In the app-private Phase 6 folder (`Android/data/<pkg>/files/Downloads`), which the user can't manage, a video or subtitle no row claims goes too. **Nothing else in a download folder is:** the folders are the user's (`Movies/Cinemakom`, `~/Videos/Cinemakom`), so a video no row claims (renamed, from an earlier install or before the app's data was cleared, put there by hand) and a finished download's video, whatever its size, always stay. *(Changed 2026-11-22: the first version deleted every unclaimed video and any size mismatch, which would have deleted renamed files and every earlier download; PR #4 review, critical 1.)*
3. **Subtitles** of a failed download whose video is gone are deleted; a finished download's subtitles stay even if its video was renamed, and a subtitle no row lists is never touched. Then the failed download's own folder, if that left it empty. *(2026-11-24: a download folder the user can see is never listed or swept as a whole, since on desktop it can be `~/Videos` or the home folder; only the failed rows' exact paths are touched. An empty folder no row owns is the user's. The app-private Phase 6 folder is still swept whole.)*
4. Each run logs what it removed and how many bytes (`logEvent`), so a phone check can see it in the activity log.

**Downloads screen storage line:** "Downloads use 27 GB · 120 GB free", counting the partial files too.

On the owner's phone, the first start of the fixed build removes the 11.5 GB of strays.

### 5.8 Changes made outside the app

The user may delete, move or rename a finished file in their file manager (rule 8).
- **Checked:** at startup, on app resume, when Downloads opens, and before playing (`playable()` already checks).
- **A missing video** shows "File removed" with **Download again** (same quality, same place) and **Remove**. It never shows as playable offline.
- **Missing subtitles** are fetched again in the background on the next check, if online.
- **Deleting in the app** deletes the user's file from `Movies/Cinemakom`. The confirm dialog says so: "Its file will be deleted too."

### 5.9 The notification (Android)

Configured **per task** (`configureNotificationForTask`), so the total size and quality are part of the text. It's in the app's language (the `DownloadNotices` texts, from the ARB files, as today).

| State | Title | Body | Buttons | Tap |
|---|---|---|---|---|
| Downloading | `The Odyssey` / `Friends · S01E02` | `4K · 27 GB · {progress} · {networkSpeed} · {timeRemaining} left` | Pause, Cancel | opens Downloads |
| Waiting (holding queue) | title | `Waiting for a slot · 4K · 27 GB` | Cancel | opens Downloads |
| Paused by the user | title | `Paused · {progress}` | Resume, Cancel | opens Downloads |
| Failed | title | the reason (§5.5), e.g. `Storage full: 12 GB more needed` | none | opens Downloads at that row |
| Finished | title | `Downloaded · 27 GB · Movies/Cinemakom`, posted by the app after its check (§2 decision 17, §13.14); the engine's own is held back. A series' finished episodes are one group that opens to them (§13.35) | none | opens Downloads (offline play is one tap from there) |
| Damaged (failed its check) | title | `The file came out damaged · Download it again in Downloads` (§13.14) | none | opens Downloads |

- The library can't show the downloaded bytes ("3.6 of 27 GB"), only `{progress}` in percent, so the body pairs the percent with the total.
- The failed text is fixed when the task is queued, and the library has no placeholder for the reason, so the notification says "Download failed" and the app shows the reason.
- The holding queue has no notification in the library, so "Waiting for a slot" isn't shown (the string was removed).
- Per-task texts live in the library's memory only: `resume` sets them again (after a restart they'd fall back to the global ones).
- Pause and Resume buttons come from the `paused` configuration (notifications.md). Their labels follow the system language on Android. D6 checks whether they can be localized and documents it if not.
- With foreground mode the notification stays up for the whole download (one per task). The time-limit `paused` (§3.1) no longer happens.
- Tap handling: `FileDownloader().registerCallbacks(taskNotificationTapCallback: …)` opens the Downloads tab through go_router.
- Desktop has no notification (as today).

### 5.10 The Downloads screens (phone and TV)

- Each row shows its state with the saved bytes: "Downloading · 3.6 of 27 GB · 9.8 MB/s · 26 min left", "Paused · 3.6 of 27 GB", "Waiting for connection · 3.6 of 27 GB", "Stopped: storage full · 3.6 of 27 GB", "File removed".
- The bar shows the saved fraction in every state (dimmed when not running).
- A long press (phone), a right-click or the "…" button (desktop), or the menu (TV) gives **Details**: the reason, the engine's description, the quality, the file path, and the size. A finished download shows its **Size** ("110 MB"); only an unfinished one shows **Progress** ("12 MB of 110 MB"). *(2026-12-08: a finished one showed "Progress · 110 MB of 110 MB".)*
- A finished download's file: **Show in folder** on desktop; **Open with…** on phones (2026-12-08, the owner's choice), which hands the video to another app through Android's "Open with" list (background_downloader's `openFile`, its FileProvider covers `Movies/Cinemakom`). Android has no standard "show this file in its folder", so there is none on phones. The TV has neither.
- **Go to movie** / **Go to series** (2026-12-08) opens the title's page inside the Downloads tab (phone and desktop), once per title:
  - a movie: in its menu;
  - a finished series: one **Go to series** button on its screen, beside **Delete all**, and in the series row's menu (long press, right-click). Its episodes' menus have none: they'd all lead to the same page;
  - an unfinished episode, which has its own row under Downloading: in its menu.

  The TV's Downloads screen already opens a title when its row is selected.
- Pause works on waiting items too (§5.2).
- The storage line from §5.7.
- TV: the same states through `tv_downloads_screen.dart` / `tv_downloads.dart`, labels from the shared layout-free files (AGENTS.md TV rules).
- Every new string goes in both ARB files. Mixed captions use `context.joinMeta`.

## 6. Code map (after the change)

```
lib/core/downloads/
  downloader.dart                  # interface: adds lifecycle re-check hooks, tempFiles(), canResume(id)
  background_file_downloader.dart  # the only file importing background_downloader: config §5.1, per-task notifications, tap callback
lib/data/repositories/
  downloads_repository.dart        # state rules §5.2, retry §5.5, reconcile §5.4
  downloads_janitor.dart           # cleanup §5.7 (pure file logic, unit-tested on a temp folder)
  download_store.dart              # schema 4 columns §5.3
  download_paths.dart              # where files go per platform §5.6, names, migration of old downloads
lib/core/platform/storage_space.dart  # NoMediaFolder: the .nomedia channel §5.6a
lib/features/downloads/            # rows with saved bytes, Details, storage line
lib/features/settings/gallery_flow.dart  # Gallery and video apps: the dialog, the grant, saving only on success §5.6a
android/app/src/main/kotlin/.../NoMedia.kt  # .nomedia by path or through the folder grant, the rescan §5.6a
lib/tv/...                         # same states on TV
android/app/src/main/AndroidManifest.xml  # foreground service, permissions (§5.1, §5.6)
```

## 7. Logging

Every state change, engine event and cleanup action is logged in one line through `logEvent('downloads', …)` (`lib/core/diagnostics/event_log.dart`): task ID, from → to, reason, bytes. The lines are kept on the device and shown in Settings → Help → Activity log, in every build. Only debug builds also print them (so a release build's logcat has the engine's own lines, `BackgroundDownloader` and `TaskRunner`, but not the app's). No telemetry is sent anywhere (AGENTS.md Don'ts). *(Was `debugPrint`, tagged `[downloads]`, until the activity log replaced it.)*

## 8. Milestones

Each milestone ends with `fvm flutter analyze` clean, `fvm flutter test` green, and its own tests. Phone steps need the phone on USB.

| | What | Done when |
|---|---|---|
| **D0** | **Confirm the causes.** Logcat during a background download of a big file on the phone. Look for `timed out`, `paused due to timeout`, `could not re-enqueue` and UIDT fallback lines. Check the CDN size of The Odyssey (§3.6). | The logcat lines match §3.1, or the plan is corrected here |
| **D1** | **No time limits.** Foreground mode, manifest, retries, hints. | Logcat shows no timeouts during a 30-minute download with the app in the background and the screen off |
| **D2** | **States and saved progress.** Schema 4, the §5.2 rules, the 60 s guard, re-check on resume, holding-queue pause, failure reasons, the Downloads rows. | The §9 state tests pass. "1 MB of 27 GB" can't happen |
| **D3** | **Retry that continues.** Rule 1, `retries: 10`, pause on no network and resume on return (§5.5), whether resume data can survive a final failure, started-over handling, the quality-change prompt. | A download failed by cutting the network, then retried, continues from its bytes (Linux integration test and the phone) |
| **D4** | **Cleanup.** The janitor, the storage line, logs. | After forced failures, retries and deletes, only finished files remain (unit test on a temp folder, Linux integration test). The owner's phone gets its 11.5 GB back |
| **D5** | **Files in Movies/Cinemakom.** The rename spike first (debug APK on the phone, a 50 MB file), then paths per API level, the move of existing downloads, the outside-change handling, Show in folder. | A finished download is in `Movies/Cinemakom` in the phone's file manager and plays in another video app. Deleting it in the file manager shows "File removed" in the app |
| **D6** | **The notification** (§5.9). | Checked on the phone in English and Arabic: every state from the table, the buttons work, a tap opens Downloads |
| **D7** | **Proof.** The full phone checklist (§10) on a release APK, the TV check (TCL), Windows if available. Docs: tick this plan, PLAN.md Phase 6, API.md if anything about ranges or sizes changed. *Windows (2026-12-02): `downloads_test` (download, pause, resume, play offline, delete) and `downloads_recovery_test` (Retry continues from the saved bytes; an expiring URL is replaced) pass on the live CDN.* | The owner signs off on the phone |

Order: D0 → D1 → D2 → D3 → D4 → D5 → D6 → D7. D2 to D4 don't need the phone and can start while waiting for it. D1 and D5 can't be finished without it.

## 9. Tests

**Unit (`test/data/downloads_repository_test.dart`, with `test/helpers/fake_downloader.dart` taught the new events):**
- Time-limit `paused` with no user pause, then progress: the row stays `running`, and the bar never resets.
- Progress after a user pause: ignored. After Resume: `running`.
- `paused` late, after `running` of the next run (the race in §3.2): stays `running`.
- No progress for 60 s after a time-limit pause: `failed` (`interrupted`).
- Pause while in the holding queue: `paused`, and Resume enqueues it.
- Each row of §5.5's table maps to its reason and action.
- Retry with resume data: `resume` with the fresh URL. Without it: old task cancelled, temp deleted, enqueue from 0, `startedOver`.
- Quality gone on Retry: asks, doesn't switch silently.
- Reconcile: an unknown task waits for the reschedule, then becomes `interrupted`. A `complete` engine task with a missing file shows "File removed".
- Saved bytes survive pause, failure, restart (a new repository on the same store) and reconcile.
- No network: running tasks pause as "Waiting for connection", resume by themselves when it's back, and a user pause stays paused.
- Rule 1: never two tasks or two temp files for one download.

**Janitor (`test/data/downloads_janitor_test.dart`, on a real temp folder):** keeps running and resumable temp files, deletes the rest; keeps every video and subtitle the user owns (renamed, unclaimed, a size mismatch, a folder with no rows at all) and deletes only a failed download's leftover, its subtitles and the folder that left empty (never another empty folder: the user's); reports the bytes.

**Paths (`test/data/download_paths_test.dart`):** names per platform and API level, ` (2)` for clashes, migration of Phase 6 rows.

**Widget:** Downloads rows in every state, in English and Arabic (saved bytes, reasons, "File removed", the storage line). The TV Downloads screen gets the same, plus `expectNoTraps`.

**Integration on Linux (`integration_test/downloads_test.dart`, live CDN, extended):** pause and resume (as today); a failure mid-download, then Retry continues from the same bytes; delete during a download leaves no `.partial` files; a finished file deleted by hand shows "File removed"; *(2026-11-24)* two downloads with one name at once get two files, and deleting one keeps the other; the connection dying under the engine keeps the saved bytes through its retries, and Pause then Retry finishes.

**The queue (unit, 2026-11-24):** a Resume, a new download's subtitles, a quality switch's size, a re-download and the permission dialog each hang while another download's Pause goes through at once; two Resumes at once start one; a Pause during an automatic retry's fetch wins; subtitles that arrive after a delete go with their folder.

**Hidden from the gallery (§5.6a):** the repository (`hidden from the gallery` group, `FakeNoMediaFolder`): shown by default never touches the folder; hidden at start makes `.nomedia` and makes it again before a finished file is indexed; a refusal, another folder or no grant changes nothing and a finished download doesn't try; changes asked one after another apply in order. Settings (`widget_test.dart`, `Gallery and video apps`): hide and show with the grant (no dialog); on Android 11+ the dialog shows the three steps with Android's buttons, Not now, a refusal and another folder each leave the setting as it was with their message, Try again shows the steps again, and allowing saves it; Show without the grant asks too (the reinstall case); the note and dialog fit in Arabic at 2× text; computers have no row. Preferences: the default, reading and saving.

**The CDN's failures on Linux (`integration_test/downloads_cdn_test.dart`, F1, §13.7):** the live CDN through `tool/cut_proxy.py` (a node's `503`, a cut transfer) and the local stand-in `tool/cdn_stand_in.py` (a cut, a changed file, a node going down, every node down, the front down, a silent connection), all byte-exact.

**Every finished file checked, on Linux (`integration_test/downloads_verify_test.dart`, F2, §13.9):** one real file of each ETag kind verifies after a real download; a copy damaged on the way (the stand-in's `/_corrupt`) shows "Damaged", and Download again fetches it whole. The checker itself: `test/core/downloads/file_check_test.dart` (the four kinds, the eight damages).

**Downloads in 4 ranges, on Linux (`integration_test/downloads_ranges_test.dart`, F3, §13.11):** on the live CDN, one connection then 4 ranges three times (at least 3× faster in each pair whose connection ran at the usual rate), every file verified, a fresh URL for every range's run; on the stand-in, 4 ranges at once with `If-Match`, the `.chunk` files beside the destination, the join by appending, and two downloads one at a time.

**Recovery on Linux (`integration_test/downloads_recovery_test.dart`, live CDN):** a final failure, then Retry continues from the saved bytes; a URL about to expire is replaced before the run starts. Needs `WAYLAND_DISPLAY`/`DISPLAY` set in a shell without them.

## 10. Phone checklist (release APK, OnePlus, Android 15)

Logcat runs during all of it (`adb logcat | grep -E 'BackgroundDownloader|TaskRunner'`, the engine's lines); the app's own are in Settings → Help → Activity log (§7).

1. Start a 4K movie, leave the app at once, screen off for 30 minutes. It never shows "Paused". The notification stays and updates, and logcat shows no timeouts.
2. Pause and Resume from the notification and from the app: the bytes continue.
3. Airplane mode for 2 minutes mid-download: "Waiting for connection · X of Y". Network back: it continues by itself from X. Then a slow or flaky network (a weak signal, or throttled in developer options) for 30 minutes: it never starts over, and continues by itself.
4. Force-stop mid-download, reopen: it continues, or shows "Interrupted · X of Y" and Retry continues from X.
5. Delete a running, a paused and a failed download. Settings → Apps → Cinemakom → Storage drops by the matching amount every time.
6. A finished download is in `Movies/Cinemakom` in the file manager, plays in another player with its subtitles, and plays offline in the app with subtitles.
7. Delete it in the file manager: the app shows "File removed". Download again works.
8. Download season (5 episodes): one at a time (decision 16; 2 at a time before it), the rest waiting, all finish with the app in the background.
9. Fill the storage until less than the file is free: "Storage full: N GB more needed", and nothing is left behind.
10. The notification in Arabic, every state.
11. The first start after updating from the Phase 6 build: the 11.5 GB of strays are removed, and finished downloads moved to `Movies/Cinemakom` still play.
12. TV (TCL): one movie download with the app in the background, then offline play.
13. One download longer than 6 hours with the app in the background (Android 15's limit, §12), or a 4K title on a throttled network: it finishes, or stops and continues from its bytes when the app is opened.
14. *(2026-12-08 ✅, §5.6a)* Settings → Downloads → Hide downloads: the folder screen once, then the gallery and the system video picker drop the downloads; they still play in the app and through Open with; a new download finishes hidden; Show brings them back. In English and Arabic.

## 11. Libraries considered *(2026-11-21)*

| Option | Verdict |
|---|---|
| **background_downloader** (current) | **Keep.** Maintained (9.6.x in 2026, issues in the 700s fixed), every platform we ship, headers, pause and resume with a new URL, native holding queue, foreground mode, notifications, shared storage. Its sharp edges are documented, and this plan handles them. |
| flutter_downloader | Older, Android and iOS only (no Linux or Windows), weaker pause and resume, slower maintenance. A step back. |
| Android's system DownloadManager (through a plugin or platform code) | Very robust on Android and writes to public folders. But it has no pause, can't resume with a new signed URL, its notification can't be changed, and it's Android only, so we'd keep a second engine for desktop and iOS. Not worth two engines. |
| Writing our own engine | No: that's the "reinvent the wheel" the owner wants to avoid. |

If D0–D3 show a bug inside the library itself (not in our setup), report it upstream with a small reproduction and work around it in `background_file_downloader.dart`. Don't fork. *Exception (the owner, 2026-12-07): §5.5 item 8, where the native side deletes the file before Dart hears of the failure, so no workaround in Dart can keep it; patched in `third_party/background_downloader` (third_party/README.md).*

## 12. Risks and open questions

- **The rename into `Movies/` may be refused** on some Android versions or OEM builds (D5 spike). The fallback is the MediaStore copy, with its space and time cost shown.
- **`useExternalStorage` can't be switched back** once used (CONFIG.md). Decide in the D5 spike and never toggle it later. Our downloads use absolute paths (`root`), so existing rows aren't affected.
- **OEM battery savers** (ColorOS) may still kill a foreground service. D1 checks on the OnePlus. If it happens, the reconcile and auto-retry rules (§5.4, §5.5) bring the download back, and Settings may need a hint to turn off battery optimisation for the app.
- **Temp-file matching is by count and age** (§5.7), because the library doesn't say which file is whose. A wrong guess would delete a paused task's partial file, so that task starts over. That costs time but never leaves junk. D4 checks whether the resume data path can be read safely instead.
- **Very large files (27 GB)** strain storage on phones and TVs. The space check is up front, and the quality picker already shows sizes.
- **Android 15 limits `dataSync` foreground services to 6 hours a day** (the app targets SDK 36, so it applies). A download longer than that (27 GB below ~1.3 MB/s, normal on a slow connection) is stopped by the system when WorkManager runs it; a UIDT job (used when Android allows it, `TransferHint.userInitiated`) has no such limit. A stopped run counts as a failure and is retried from its partial file; if Android won't start the service again, the retries run out and the failure is final. Since 2026-11-22 that no longer costs anything: the resume data is kept (§5.5 point 4), and the download continues as soon as the app comes to the front (Android resets the quota then) or on the next slow retry. Not yet seen on the phone: D7 should include one download of more than 6 hours with the app in the background.
- **Signed URLs expire during long downloads**: handled by the `Auth` refresh (§5.5 point 6). It's marked experimental in background_downloader; if a library update changes it, the 403 handling and kept resume data still continue the download.
- **`Download.contentUri`** (schema 4) is unused: the D5 rename into `Movies/Cinemakom` worked on Android 15, so no MediaStore copy is needed. It's kept for that fallback, should an OEM refuse the rename.

## 13. Phase 2: faster and verified downloads *(plan, 2026-12-08)*

**Why.** The downloads deep dive (2026-12-07, docs/API.md §3 "Downloading video files" and "Signed URLs over an expiry") found what the CDN allows and where it fails. The official app uses none of it and its downloads are bad, so it isn't a model (API.md §6). This phase uses what was proven: faster downloads, files checked before they're called finished, and fewer failures. **Every step must be shown working in practice** (the live CDN, the phone, Linux and Windows), not only in unit tests.

### 13.1 What the deep dive gives us

| Finding (API.md §3) | What it means here |
|---|---|
| One connection gets about 4 MB/s; 4 get about 20 MB/s, 8 about 26 MB/s. A 3 GB file over 8 ranges came out byte-exact | Splitting a file into ranges is about 5× faster on a fast line. Decision 9: at most 4 connections in total |
| The ETag is the file's MD5, or S3's multipart ETag (32 MiB or 1 GiB parts, told apart by the part count); some files also send `x-amz-meta-md5chksum`. 100 whole files (78.5 GB, every bucket and kind) all passed the checks that apply to them; damaged copies (one bit, zeros where bytes were never written, short, long) all failed (2026-12-08) | Every finished file can be checked, and a good file doesn't fail: every one of 3,615 files fits one rule |
| `If-Match: <ETag>` gets `412` and no bytes when the file changed | A resume can never glue two different files together |
| The newest bucket gets `503` from `cdn` (25% of tries) and from cndw2 (always), all evening. The same URL on another node works, and every node serves identical bytes | On a `503`, try the same path and query on another `cndwN` |
| 21 of 3,636 files (`vascin14-mp4`, the old `mp4-*` buckets) get `503` from all six nodes, still the next day; one movie (782) has no quality left | A `503` from every node means the file is gone: fail at once with "This quality isn't available", never retry it |
| A reader that stops for more than 60 s is cut with a clean end of file; after 10 minutes the connection went silent | A short body must count as a failure, and every read needs a timeout |
| A URL can come back from a cache-bypassed request with 39 s left; renewal comes in a batch with several valid URLs for 10–24 minutes; expired URLs are served or refused unpredictably | Never trust a URL's lifetime: refresh before every run and on a `403`; never compare URLs to decide anything |
| background_downloader's `ParallelDownloadTask` starts with `HEAD` (the nodes answer `403`) and needs `Accept-Ranges` (never sent). Its chunks go to the app's temporary folder, are copied into the final file at the end (on Android all chunks are kept until the copy ends: twice the file's size), and carry no `Auth` URL refresh | It can't be used as it is (read in its 9.6.8 code; not run yet) |
| The Android engine (`TaskRunner.transferBytes`) ends a download as `complete` when the stream ends, without comparing the bytes with `Content-Length` | Whether a cut becomes a "finished" short file depends on the HTTP layer underneath. **F0 on the phone: it doesn't**, the HTTP layer raises `ProtocolException: unexpected end of stream` first and the task fails (§13.6) |

### 13.2 The new rules

These add to §4.

11. **At most 4 connections at once (6 if the user picks Fast, decision 19), for one download at a time** (decision 9). The rest wait in the queue.
12. **A file is finished only when it's verified**: its size equals the server's, and the checksum that applies to it matches (API.md §3, *The ETag is a checksum*):
    - no `-N` in the ETag: the file's MD5 is the ETag;
    - `x-amz-meta-md5chksum` sent: the file's MD5 is that header (base64);
    - otherwise the multipart ETag, with the part size its `-N` fits (32 MiB or 1 GiB).

    A mismatch is never shown as done. A rule that doesn't apply (the other part size) is never counted against a file. An ETag of any other form (none seen in 3,615 files) means the file can't be checked: it's kept and marked unverified, never "Damaged".
13. **Every resumed request carries `If-Match` with the ETag** seen when the download started. A `412` means the file changed on the server: start over and say so ("Started over").
14. **A `503` tries another node** before it counts as a failure: the same path and query on the other `cndwN`, in a fixed order, skipping the one that failed. Only `lib/core/network` builds these URLs. When every node answers `503`, the file is gone (API.md §3, *Files no node serves*): the download fails at once with "This quality isn't available", without retries.
15. **A short body or a silent connection is a failure to resume, never a finished file.**
16. **A URL's lifetime is never trusted**: a fresh one before every run and on every `403`. `MediaRepository.minStreamValidity` and the comments in `download_url_refresh.dart` stop assuming 6 hours.

### 13.3 How to split a file into 4 (decision 10: A, confirmed by F0)

| | How | For | Against |
|---|---|---|---|
| **A** | **Patch `ParallelDownloadTask` in our copy** (`third_party/background_downloader`, Kotlin and Dart): size from `GET` with `Range: bytes=0-0` instead of `HEAD`; a `206` with `Content-Range` counts as range support; chunk files beside the destination, not in the temporary folder; joined by appending chunks 2–4 to chunk 1 and deleting each one after it's appended; the `Auth` refresh and our resume fix on chunks too | The engine keeps one parent task per download: one notification, one progress, pause and resume of the whole. §4 rule 1 and the §5.2 states keep working, almost unchanged | Five patches in two languages, to re-apply on every library update. Its resume data is a list of chunks, so `KeptResumeStore` (§5.5 point 4) needs a second format. The join still copies 3/4 of the file |
| **B** | **Our own split over 4 ordinary `DownloadTask`s**, each with `Range: bytes=a-b`, joined the same way when all four are done | Only the library's public API. Each part has the tested single-task behaviour: resume, the `Auth` refresh, retries | The repository must treat 4 tasks as one download: rule 1, the §5.2 table, reconcile and the janitor all change. 4 tasks could mean 4 notifications on Android |
| **C** | **Our own engine**: 4 ranges written straight into one file at their offsets (no join, no copy) | The fastest and simplest on disk | On Android it needs its own foreground service and everything background_downloader does today (D1–D7). Months of work |

**Decided: A** (§2 decision 10), **confirmed by the owner after F0 (2026-12-08)**: on the phone its pause, resume, one notification and foreground service work, chunks get past the 10-minute job limit, and the files are byte-exact (§13.6). It keeps the per-download design everything else is built on. B is the fallback. C isn't worth it.

**What A's patches must do, from F0** (F3 and F4):
1. The size from `GET` with `Range: bytes=0-0` (the `Content-Range` total), and a `206` with `Content-Range` as range support (the spike's two patches).
2. Room for the chunks: the holding queue (the app's 2) must not count them, or one download gets one chunk at a time and two deadlock.
3. Chunk files beside the destination, never the temporary folder (RAM on Linux, internal storage on Android), joined by appending chunks 2–4 to chunk 1 and deleting each one after it's appended, so finishing needs one file's size plus a chunk, not twice the file.
4. The `Auth` URL refresh and our resume fix on chunks.
5. Resume data that survives a chunk's final failure and the app being killed: a parallel download continues from its chunk files, never from 0. On Android, a killed app's parallel download waits until the app runs again (its chunks go through Dart): the app's start resumes it (§5.4 reconcile).
6. Leftover chunk files are the janitor's (F4).
7. Checked with the screen off and the app in the background on the phone (chunks are ordinary jobs, outside the foreground service): F3's first proof.

### 13.4 Milestones

Each ends with `fvm flutter analyze` clean, `fvm flutter test` green, and the live check in its "Done when".

| | What | Done when |
|---|---|---|
| **F0** ✅ | **Prove the unknowns** *(done 2026-12-08, §13.6)* (a spike, thrown away after). 1) A local server that sends a `206` and closes cleanly halfway, and one that goes silent: what the engine reports on Linux and on the phone, and after how long. 2) `If-Match` as a task header: kept through the `302` and on resume; what a `412` becomes. 3) `ParallelDownloadTask` with the two minimal patches (size by `GET`, no `Accept-Ranges`) on Linux and the phone: 4 chunks, pause, resume, app killed, notification count, the foreground service, where chunk files go. 4) The time and space the join takes for a 4K film on the phone and the TV. | The answers are written here, and §13.3 is decided |
| **F1** ✅ Linux, phone, TV | **Safer, still one connection.** *(done on Linux 2026-12-08, §13.7; `downloads_cdn_test` passed on the phone 2026-12-09, test plan P-3; the release APK's 503 check is P-15)* Rules 13–16: `If-Match`, short bodies and silent connections, node failover on a `503`, the URL rules. | On the live CDN, Linux and the phone: a newest-bucket file whose node answers `503` downloads through another node; a cut transfer resumes and finishes |
| **F2** ✅ Linux, phone, TV | **Verify every finished file** (rule 12): *(done on Linux 2026-12-08, §13.9; `downloads_verify_test` passed on the TV and the phone 2026-12-09/10, test plan T-2, P-5; a 4K film's check time on a device is still to measure, P-19, T-10)* the size, then the MD5, `x-amz-meta-md5chksum`, or the multipart ETag with the part size its `-N` fits, all in one read of the file. Every file, whatever its size (decision 12). A row shows "Checking" while it reads the file. A mismatch deletes the file and shows "Damaged" with Download again; nothing is downloaded again without a tap (decision 11). Unit tests use the real files' checksums from API.md §3 (the four kinds) and the same eight kinds of damage. | A real download of each ETag kind verifies on Linux and the phone; a file changed by one byte shows "Damaged", and Download again fetches it whole. How long checking a 4K film takes on the phone and the TV is measured and written here |
| **F3** ✅ Linux, phone, TV | **One at a time, 4 ranges** (rule 11), the way §13.3 decides. *(done on Linux 2026-12-09, §13.11; on by default everywhere since decision 16; `downloads_ranges_test` passed on the TV and the phone, test plan T-5, P-4, where each device's own ceiling, 11–14 MB/s, kept some pairs under 3×; Windows waits, §13.8 item 11)* | A 4K film downloads on the phone over Wi-Fi at least 3× faster than one connection, and verifies |
| **F4** ✅ Linux, phone, TV | **Recovery with ranges** *(done on Linux 2026-12-09, §13.12; on by default on every platform since decision 16; on Android after patches I, L, M and N, §13.15–§13.22; Windows waits)*: pause, resume, a final failure then Retry, the app killed, the network cut, a URL expiring, a `503` on one range. The janitor knows range files. | `downloads_test` and `downloads_recovery_test` pass with ranges, on Linux and the phone |
| **F5** ✅ | **The screens** *(done 2026-12-09, §13.13)*: speed, "Checking", "Damaged", "Started over" in English and Arabic, phone and TV. **The contract check**: `tool/api_contract_check.dart` checks no `Accept-Ranges`, `HEAD` → `403`, `If-Match` → `412`, the ETag kinds and the `302` to a node, so a CDN change shows up before users see it. | Screenshots in both languages; the contract check passes |
| **F6** | **Proof.** The §10 checklist on a release APK on the phone, the TV and Windows, plus: 4 connections at most, a newest-bucket file, a cut network, a verified 4K film. Worked through platform by platform in `docs/DOWNLOADS_TEST_PLAN.md` (deleted when done). | The owner signs off |

Order: F0 → F1 → F2 → F3 → F4 → F5 → F6. F1 and F2 help on their own and can ship before the split.

### 13.5 Decided, and still open

- Decided (2026-12-08, §2): A for the split (10), "Damaged" waits for the user (11), every file is verified (12).
- **Node order for failover** (rule 14), a technical default: cndw1, cndw3, cndw4, cndw5, cndw6, then cndw2, skipping the node that failed. cndw1 and cndw3 served every failing file in the deep dive; cndw2 is last because it was the one failing. Kept by F1 (§13.7): the file's own node first (from the redirect), then this order. A `503` from `cdn` itself goes straight to the nodes.
- **F0's answers** (§13.6) confirmed A (2026-12-08); what its patches must do is the list under §13.3. On a `412`, F1 stops the engine's retries and starts over (§13.6 point 2). A silent connection is `timedOut` on desktop and a connection error on Android: F1 maps both to one state.

### 13.6 F0: what the spike found *(2026-12-08)*

**How it was checked.** `tool/f0_server.py` stands in for the CDN: a front port answers `302` to a node port (a cross-origin redirect, like `cdn` → `cndwN`), and the node serves one 32 MiB file the way the nodes do (API.md §3: single ranges, a strong ETag that is the MD5, no `Accept-Ranges`, `HEAD` → `403`, `If-Match` → `412`, `416` past the end). Its modes cut a body in half and close cleanly, go silent after 1 MiB, change the ETag after the first request, or answer HAProxy's `503`. `integration_test/f0_spike_test.dart` drives the real background_downloader against it (and the live CDN) and prints one `F0RESULT` line a case. Both were spike code, removed after F0 with its two patches; they are in commit `7e257f8` (`git show 7e257f8:tool/f0_server.py`) for F1–F4 to reuse. Run on Linux (this PC), the phone (OnePlus CPH2423, Android 15, a debug build, the server through `adb reverse`) and the TV (TCL, Android 14, armeabi-v7a, `flutter drive --profile --no-dds` over network adb): every case passed on each.

**1. Short bodies and silent connections (Linux).**
- **A body cut short fails; it is never `complete`.** The node sent 16 of 32 MiB and closed cleanly: the engine reported `failed` with `ClientException: Connection closed while receiving data` after the last byte (dart:io compares the body with `Content-Length`). The app reads it as a connection error. The 16 MiB partial file stays on disk, and the engine posts its resume data before the failure (more than 1 MiB saved, `processOkDownloadResponse`), which is what the app's kept resume data (§5.5 point 4) continues from.
- **The engine's own retry continues it.** Cut once with one retry: the retry asked for `bytes=16777216-`, finished, and the file's MD5 matched.
- **A silent connection fails after 60 s**, the engine's read timeout (`Config.requestTimeout`, default 60 s; on Android too, read in the code): `TaskConnectionException: Connection timed out` at 60.2 s. The app reads it as `timedOut` ("Interrupted", retried once by the repository). The CDN itself cuts a stalled reader at 60–70 s (API.md §3), so this timeout is the right size.
- **On the phone, a cut body fails too**, so nothing on any platform turns a cut into a finished short file: `failed` with `TaskFileSystemException: java.net.ProtocolException: unexpected end of stream` (the HTTP layer checks `Content-Length` before `transferBytes` sees the end). The app reads it as a connection error (its description match). With one retry, the retry asked for `bytes=16777216-` and the MD5 matched.
- **On the phone, a silent connection fails after 60.2 s** too, as `TaskConnectionException: java.net.SocketTimeoutException: timeout`, which the app reads as a **connection error**, not `timedOut` as on desktop. F1 should map both to one state.

**2. `If-Match` (Linux).**
- **It survives the cross-origin `302`, on the first run and on resume.** Both engines filter headers on a cross-origin redirect but keep `Range` and `If-Match` (`redirectSafeHeaders`, Dart `utils.dart` and Kotlin `Helpers.kt`; `Referer` and `Origin` are dropped, which the CDN doesn't need). The node saw `If-Match` on the first request and on the resume (`bytes=10223616-`), and the file's MD5 matched. As a task header it is copied into every retry and resume, since the task carries it.
- **A `412` is an HTTP failure the engine retries from 0, with the same stale `If-Match`.** With the file changed during a pause: the resume got `412`; each of the engine's 2 retries then asked for `bytes=0-` (resume data dropped) and got `412` again; the task failed with `TaskHttpException: Precondition Failed`, HTTP 412. The 10 MB partial file stayed on disk with nothing referring to it. Today the repository has no case for 412 and shows "Something went wrong". **F1 must:** not let the engine retry a `412` (it can never succeed with that ETag), and treat it as "Started over": delete the partial file, take the new ETag from a fresh probe and start from 0.
- **A wrong `If-Match` from the start** is retried the same way (3 requests, 3 × `412`), then fails with HTTP 412.
- **Without `If-Match`, the engine already notices a changed ETag, after the request:** the resume got a `206` of the new file, read 64 KB, threw "Cannot resume: ETag is not identical", and the retry started from 0 and finished. It said nothing about starting over, and left a 10 MB stray partial file.
- **The phone, the same:** `If-Match` reached the node through the `302` and on the resume (`bytes=11010048-`). One difference on a `412`: our resume fix (§5.5 point 8) keeps the resume data, so each retry asks for `bytes=11010048-` again rather than `bytes=0-`; still 3 × `412`, then failed with HTTP 412, the partial file left. Without `If-Match` it started over from 0 and finished, as on Linux; a wrong `If-Match` got 3 × `412`.

**3. `503` (Linux and the phone).** A node's `503` fails the task with HTTP 503 and HAProxy's page as the description, after the engine's retries, **always from the same node** (the redirect is followed again). No failover, as expected (rule 14 is F1's).

**4. `ParallelDownloadTask` with the two minimal patches (Linux, the phone, the TV).** The patches, in our copy for the spike only: the size comes from a `GET` with `Range: bytes=0-0` (the total in `Content-Range`) instead of `HEAD`, and a `206` with `Content-Range` counts as range support (Dart `parallel_download_isolate.dart`, Kotlin `ParallelDownloadTaskRunner.kt`).
- **With them it works on Linux.** The probe and all 4 ranges carried `If-Match` (the chunks copy the parent's headers); pause stopped the 4, resume continued each from its offset (`bytes=3211264-8388607`, …), and the file's MD5 matched.
- **Speed, local server at 1 MB/s a connection:** 8.4 s in 4 ranges, 33.5 s on one connection: 4.0×.
- **Speed, live CDN** (Friends S1E1 1080p, 709,533,626 bytes, multipart ETag `-22`): **46.4 s in 4 ranges (15.3 MB/s), 178.9 s on one connection (4.0 MB/s): 3.9×.** Both files had the exact size and the MD5 in `x-amz-meta-md5chksum`.
- **Under the app's holding queue it gains nothing, and two of them deadlock.** The chunks are ordinary tasks in the same holding queue as their parent (`Config.holdingQueue`, the app's 2): one download got the parent and **one chunk at a time** (33.4 s, the same as one connection). **Two parallel downloads took both slots and never started a chunk**: 45 s at 0%, no range requested. A parallel download needs the queue to leave room for its chunks, or the app to run one parent at a time with no holding-queue limit on chunks.
- **Where the bytes go: three places, two copies.** Each chunk downloads into its own partial file (our `.partial`, `Config.tempFilePath`), is **copied** into the temporary folder when it finishes (`BaseDirectory.temporary`: `/tmp` on Linux, which is RAM (tmpfs) on this PC, and the app's documents folder on Android, read in the code), and the 4 are then **copied again** into the destination in the join. Seen on the live run (with `TMPDIR` on disk): 709 MB of finished chunks in the temporary folder, held for 17.6 s from the first finished chunk to the end; up to 559 MB of chunk partial files in `.partial` at once. So finishing needs about twice the file's size, and on Linux a 4K film's chunks would go through RAM. The patch must put the chunks beside the destination and append them (§13.3 A).
- **Killed mid-download, it starts over** (Linux). The test process was killed at 30%; on the next start the engine ran the parallel task and its single-task twin again **from 0**, each with new partial files, and the 5 old partial files (5 × 3.6 MB) stayed behind with nothing referring to them. (A single task does the same today on desktop.)
- **On the phone it works the same way**: 4 ranges with `If-Match`, pause and resume of the whole from each range's offset, the right MD5. Local server at 1 MB/s a connection: 8.85 s in 4 ranges, 33.4 s on one (3.8×). **Live CDN over the phone's Wi-Fi (the same Friends file): 43.9 s in 4 ranges (16.2 MB/s), 241.6 s on one connection (2.9 MB/s): 5.5×**, both MD5s right. The holding queue behaves as on Linux (34.0 s, one chunk at a time; two parents deadlock).
- **Notifications and the foreground service (the phone, `dumpsys` every 2 s):** **one notification per parallel download**, the parent's (two during the two-parent case). The parent runs in WorkManager's `SystemForegroundService` (a foreground service). The chunks run as **ordinary WorkManager jobs**, with no notification and no foreground service of their own. A single task runs as a user-initiated data transfer job (`UIDTJobService`), as today.
- **The 10-minute job limit doesn't break a chunk.** 4 × 1 GiB chunks at 1 MB/s each (about 18 min a chunk) on the phone: at 9 minutes the engine paused each chunk itself ("paused due to timeout, will resume in 1 second", `TaskRunner`) and resumed it from its bytes (`bytes=540016640-1073741823`, …), and the 4 GiB file came out with the right MD5 after 1,100 s.
- **Where Android puts the chunks: two copies, the second in internal storage.** Chunk partial files go in our `.partial` beside the destination (external app storage); each finished chunk is copied into `/data/user/0/io.github.sharon_xa.cinemakom/app_flutter` (the app's internal documents folder), and the join copies them into the destination. **At the peak a 4 GiB file took 8.6 GB** on the phone and on the TV (`mostBytesAtOnce` 8,578,256,896 and 8,581,922,816): twice its size, half of it in internal storage, which the Downloads screen's free-space check (§4 rule 10) doesn't look at today.
- **The join of a 4 GiB file: 16.2 s on the phone, 90.1 s on the TV** (from the destination first appearing to `complete`); the finished chunks sat in internal storage for 24.8 s and 144.5 s. **Reading the whole file for its MD5** (F2's check, done by the test in Dart): **57.9 s on the phone (74 MB/s), 88.6 s on the TV (48 MB/s).** So F2's "Checking" is about a minute for a 4K film on either.
- **Killed mid-download on the phone** (the app killed itself with `SIGKILL` at 30%, then was opened again by hand, no reinstall): the **single task carried on without the app**: Android restarted its job in a new process with no screen, which downloaded it **from 0** and finished (the old 14 MB partial file left behind). **The parallel download did nothing until the app was opened again**: its record stayed `running`, no range was asked for in that minute, because the parent can't start chunks without the app's Dart side. Once opened, it started over from 0 (each range asked for twice), finished with the right MD5, and left the 5 old chunk partials (27 MB). So a killed app loses all of a parallel download's bytes, and on Android it doesn't continue until the app runs again: worse than a single task, which at least finishes.
- **What the code shows (not run):** a chunk task has no notification config (`notificationConfigForTaskUsingConfigSet` returns none for the `chunk` group), so on Android it can't run as a foreground service; it has no `Auth` URL refresh (the chunk task is built without the parent's `options`); on Android, every chunk message (enqueue, status, progress, pause) goes through the app's Dart side and back (`postOnBackgroundChannel` → `NativeDownloader`), so with the app killed the parent may wait forever; and a chunk's final failure cancels the other chunks and fails the parent **with no resume data**, so everything downloaded is lost (resume data exists only after a pause). The phone confirmed the Dart round trip: after the kill, nothing ran until the app did.

**Not run:** Windows (Linux's engine is the same Dart code), and a chunk's final failure (read in the code, above).

### 13.7 F1: safer, still one connection *(done on Linux 2026-12-08; the phone is waiting, §13.8)*

**What changed.**
- **A probe before every run** (rules 13, 14): a new download, a Resume, a Retry, a restart, Download again and a quality switch each ask `ApiClient.probeStream` (API.md §3, *How the app reaches a file*) for byte 0 first. The probe gives the URL on the node that serves the file, its size and its ETag. The engine downloads from that node URL, so it never goes back to a node that refused.
  - **No node serves the file** (`503` from all six): the row fails at once as "This quality isn't available" (`unavailable`), with nothing queued. A `404`/`410` from the probe does the same.
  - **No probe** (offline, a timeout, a `403`): the download goes ahead with the API's URL as before, and the engine's own answer decides.
- **`If-Match`** (rule 13): the ETag the probe saw is saved with the download (`downloads.etag`, schema 5) and sent on every engine request. A Resume probes with it first: a `412` there starts over at once with the new file's ETag and size ("Started over"). A `412` from the engine (the file changed mid-run) does the same, once; a second `412` in a row fails the row (`passingProblems` doesn't include it).
- **No engine retries for answers a retry can't change**: a 4xx (but 408 and 429) or a `503` ends the task at once (our patch, third_party/README.md, Dart and Kotlin). F0 saw a `412` retried with the stale `If-Match` and a node's `503` retried on the same node, for up to 17 minutes. The repository acts instead: a `503` goes through its server-retry path, whose Resume probes again and so lands on another node.
- **Short bodies and silent connections** (rule 15): F0 found both fail on every platform (§13.6). The one difference, a silent connection being `timedOut` on desktop and a connection error on Android, is gone: both are `connection` now (`engine_status_test`), so both resume from their bytes.
- **The URL's lifetime is never trusted** (rule 16): the engine's `Auth` hook gets a fresh URL before every run (the token is always "expired", so `onAuth` runs each time), kept on the same node as the task's (`onSameNode`), so a failover isn't undone by the refresh. `downloadUrlRefreshMargin` is gone, and the comments that assumed 6 hours are corrected (`minStreamValidity` stays 6 h: it's how fresh the API's answer must be, not a promise).
- The log names the node and what refused: `node=cndw1.shabakaty.com (503 at cndw2.shabakaty.com)`, the front included (`503 at cdn.shabakaty.com`), hosts only, never the query.
- `event_log.dart` no longer imports Flutter, so `ApiClient` is pure Dart again and `tool/api_contract_check.dart` runs (it had been broken since `d61951a`).

**How it was checked.**
- **Unit:** `test/network/api_client_test.dart` (`probeStream`, 10 tests: the redirect's node, the order, the front's `503`, every node `503` → gone with each node asked once, `If-Match` and `412`, a `403` not asked elsewhere, a network error, a `200`, no query in the log; `cdn URLs`); `test/data/downloads_repository_test.dart` (group *F1: nodes, If-Match and files that changed*, 9 tests); `test/core/downloads/engine_status_test.dart` (the retry rule, silent connections and cut bodies on both platforms, the refresh before every run); the schema-4 → 5 migration (`database_migration_test`) and the store's round trip.
- **Linux, `integration_test/downloads_cdn_test.dart`:** the real `DownloadsRepository` and background_downloader, 8 cases, all passing (2026-12-08, 2 min 38 s, about 210 MB from the CDN):
  1. **Live, a node that answers `503`:** movie 3161351 at 240p (`vascinc2-27-mp4`, 155,710,174 bytes): `503` at cndw2, served by cndw1, downloaded in 19–42 s, the size and the MD5 equal to the ETag; through a proxy that saw every engine connection: all to cndw1, none to cndw2.
  2. **Live, a cut transfer:** Friends S1E1 at 240p (49,429,155 bytes) through `tool/cut_proxy.py`, which closed the first tunnel to the node after 15,000,000 bytes: it resumed from its bytes (34.5 MB came after the cut, the rest of the file and no more) and finished byte-exact (MD5 = ETag), in 12–16 s.
  3. –8. **A local stand-in** (`tool/cdn_stand_in.py`: a front that redirects and three nodes that behave like cndwN, each failure on demand): a cut resumes from 8 MiB with `If-Match` on every request; the file changing mid-download gets one `412` and starts over at once with the new file (the MD5 of the new one, never glued); a node going down mid-download continues from 8 MiB on the next node; every node `503` fails as `unavailable` in under 10 s with each node asked; the front's `503` is served by a node; a silent connection fails after 60 s and continues from 4 MiB (66 s in all).
- `integration_test/downloads_test.dart` and `downloads_recovery_test.dart` still pass (live CDN). The recovery test used to force a final failure by resuming with a URL nothing answers; rule 16's refresh now replaces that URL and the download just finishes, so it forces the failure with a proxy nothing answers instead.
- The Kotlin patch compiles (`flutter build apk --debug`); it hasn't run yet (§13.8).

### 13.8 Waiting for a device

Checks that need the phone, the TV or Windows, queued while the owner was away. Each says what to run and what must be seen.

**The phone (OnePlus, Android 15), F1:**
1. *(Done 2026-12-09, test plan P-3: all 8 cases pass, one `412` per run; `Config.proxy` is read on Android, §13.15, so the live cut runs there too.)* **The Kotlin retry patch:** `integration_test/downloads_cdn_test.dart` on the phone (debug build; the stand-in through `adb reverse tcp:8790..8793`; the live cases need the proxy: `adb reverse tcp:8799`). The test sets the proxy through `Config.proxy`, which only the desktop engine reads; on Android, case 2 needs another way to cut the connection (Wi-Fi off for a moment, or skip it there). Must see: cases 1 and 3–8 pass; in case 4 one `412` in the stand-in's log, never three (no retries); in case 6 the row fails in seconds.
2. *(Test plan P-15.)* **A release APK, by hand:** download a newest-bucket film at 240p (3161351, or any title whose node answers `503`): it must finish, and Settings → Help → Activity log must show `node=cndw… (503 at cndw2…)`. Turn Wi-Fi off mid-download for a minute, then on: it continues from its bytes.
3. *(Test plan P-15.)* **The notification after a final `412` or `503`:** with the patch the task fails at once instead of retrying; the notification must say "Stopped" (or go away as the row restarts), never stay on "Downloading".

**The phone and the TV, F2:**
4. *(Test plan P-19, T-10.)* **How long checking takes** (F2's "Done when"): on a release APK, download a 4K film (and, for the TV, the same film), then read Settings → Help → Activity log: the line `<id> checking -> complete … verified (…, N ms, M MB/s)` is the time. F0's Dart MD5 read ran at 74 MB/s on the phone and 48 MB/s on the TV (§13.6), so a 16 GB film may take 3.5–6 minutes; write the numbers in §13.9.
5. *(Done 2026-12-10, test plan P-5: all five pass; on the TV too, T-2.)* **One file of each ETag kind verifies on the phone:** `integration_test/downloads_verify_test.dart` (debug build; the stand-in through `adb reverse tcp:8790..8793` for case 5). Must see: all five pass.
6. *(The TV: test plan T-6; the phone: P-12, P-19.)* **The screen while it checks:** "Checking" on the row (phone and TV), no Pause, scrolling stays smooth (the check runs on its own isolate). A damaged file: "The file came out damaged" and Download again, in English and Arabic.
7. **The notification after a damaged check**: *decided 2026-12-09 (§2, decision 17), built in §13.14; its phone check is item 14.*

**The phone, F3** (the Kotlin patches, §13.10 1–4, are compiled but have never run; since decision 16 the app downloads in 4 ranges on Android too, so these check the default):
8. *(Done 2026-12-10, test plan P-4: cases 2 and 3 pass; case 1 reached 1.3–2.2×, the phone's own ceiling, ~14 MB/s, accepted by the owner.)* **Ranges on the phone:** `integration_test/downloads_ranges_test.dart` (debug build; the stand-in through `adb reverse tcp:8790..8793`). Cases 2 and 3 read the files in the test's folder and the system temp folder, which on Android is the app's cache: it may need a small change there. Must see: the four ranges start together with `If-Match`, the `.chunk` files sit beside the destination (in Movies/Cinemakom, not app storage), the join leaves only the file, it verifies, and the second download waits for the first. Case 1 (live, 2.9 GB): at least 3× faster in all.
9. *(Test plan P-10, P-11.)* **With the screen off** (§13.3 item 7, F3's first proof on the phone): a release build (4 ranges are the default since decision 16), a 4K film, the screen locked for its whole download. Must see: it finishes, verifies, and the activity log shows no `paused` or `failed`; the notification shows one download, not five (the chunks are tasks too; the library gives the `chunk` group no notification config, `base_downloader.dart` `notificationConfigForTaskUsingConfigSet`, and the phone must show that).
10. *(Test plan P-9.)* **The holding queue's recount** (Kotlin patch 2, `calculateState`): kill the app mid-download in ranges, reopen it: the chunks must not take the parent's slot (the next download in the queue must not wait forever). Since patch N (§13.22) the download itself must continue from its bytes.

**The phone, F4 part 1** (the Kotlin side of A–E, §13.12, compiled, never run):
12. *(Done 2026-12-09, test plan P-1, P-2, P-3, after patch L, §13.19; `Config.proxy` turned out to be read on Android, §13.15.)* **Recovery in ranges on the phone:** `downloads_test`, `downloads_recovery_test` and `downloads_cdn_test` in 4 ranges (debug builds; the stand-in through `adb reverse tcp:8790..8793`). Must see: as on Linux; in particular a chunk's final failure keeps every chunk's bytes (Retry continues), a chunk's retry continues from its bytes, and after a node's `503` the chunks move to the node the app chose. Whether a chunk's own resume data survives its final failure on Android isn't known (on desktop it does); `KeptResumeStore.keepRanges` keeps it either way.

13. *(Done on the TV, 2026-12-10, §13.22: patch N, Android's patch F; the phone's P-9 still to run.)* **The app killed on the phone, in ranges** (patch F was desktop only; patch N is Android's): a release build, a film, the app force-stopped at about 30%, then opened again. Must see what it does now (F0 saw it wait for the app, then start over, each range asked for twice): if it still starts over, Android needs its own patch F (partial files named after the task, the chunk list kept at the start).

**The phone, decisions 15 and 17** (§13.14; the Kotlin of patch H compiles into a release APK, it has never run):
14. *(Test plan P-12.)* **"Downloaded" only after the check** (decision 17, patch H): a release APK, a short episode (240p), the app in the background. Must see: while it downloads, the usual notification with Pause and Cancel; when the bytes are in, it goes away, and "Downloaded · <size> · Movies/Cinemakom" comes once the activity log says `checking -> complete`, never before; a tap opens Downloads. Then delete the download: the notification goes. A damaged file, with the stand-in through `adb reverse tcp:8790..8793` (`downloads_verify_test`'s damaged case on a debug build): "The file came out damaged · Download it again in Downloads", and tapping Download again takes it away. In Arabic too. Also on Android 14 or later (the job's notification, `UIDTJobService`): the verdict must stay after the job ends (it has its own ID, so the job's removal can't reach it).
15. *(Test plan P-14; on the TV, T-7.)* **Pause between two tries keeps the bytes** (decision 15): a release APK, a film, Wi-Fi off mid-download until the row says it waits for a connection, Pause, Wi-Fi on, Resume. Must see: it continues from its bytes (no "Started over"); the activity log has `stop: resume data kept` and `paused (user, engine stop)`. On Android the engine's retry after a dead connection already kept its bytes (the 2026-12-07 Kotlin change, `third_party/README.md`), so only the pause is new there.

**Windows, F3:**
11. *(Test plan W-4.)* **Ranges on Windows:** `integration_test/downloads_ranges_test.dart` with the stand-in. The join renames the first chunk over the destination (deleted first: Windows refuses a rename onto a file), and a leading dot doesn't hide a file there (a `.chunk` file shows in Explorer while it downloads: acceptable, for the owner's review). Must see: all three cases pass.

**Windows, F1 and F2:** nothing new (the same Dart engine and checker as Linux); CI runs the unit tests there.

### 13.9 F2: every finished file is checked *(done on Linux 2026-12-08; the phone and the TV are waiting, §13.8)*

**What changed.**
- **A new status, `checking`** (§5.2): when the engine says a file is complete, the row shows "Checking" (phone and TV, English and Arabic) until the file has been read once. Then it's `complete`, or `failed` with the new problem **`damaged`**: "The file came out damaged", the file deleted, and Download again instead of Retry. Nothing downloads again without that tap (decision 11; `damaged` isn't a passing problem). Download again starts from 0 with a fresh probe.
- **The checker** (`lib/core/downloads/file_check.dart`) applies rule 12 in one read, with one MD5 stream: the whole file's MD5 against a plain ETag or against `x-amz-meta-md5chksum` (now saved with the ETag, schema 6), else part MD5s at the part size the `-N` fits (32 MiB or 1 GiB) against the multipart ETag.
  - **The checksum decides, not the size field:** a file whose checksum matches is the server's, byte for byte, so a wrong size on record can never delete a good file. The size decides only when there's nothing else to check against.
  - **Nothing to check against** (no ETag, a form never seen, a part count no part size fits): the file is kept and complete, recorded as `unverifiable` (`downloads.checked`), never "Damaged". A part count that fits no part size can't be told from the CDN starting a new part size, so it never deletes a file.
  - It runs on **its own isolate**, outside the repository's queue: Pause, other downloads and the screens go on while a film is read. Deleting the row kills the isolate. The app stopping mid-check leaves the row `checking`, and the next start checks it again (reconcile). Engine events for a row being checked are ignored.
- Files finished before F2 have `checked` = `null` and aren't checked again.

**How it was checked.**
- **Unit** (`test/core/downloads/file_check_test.dart`, 51 tests, real files): the expected checksums come from another implementation (Python's `hashlib`) over the same bytes. Each of the four kinds passes. Each of the eight damages of API.md §3 (one bit at the start, middle or end; 1 MiB of zeros in the middle or at the end; 1 byte or 1 MiB short; 1 byte long) fails for every kind, with the size known and without it. Also: three real 32 MiB parts; a file ending on a part boundary; the other part size never counted; the unverifiable forms; a wrong size field never failing a good file; the isolate's answer and progress; cancel.
- **The repository** (group *F2: every finished file is checked*, 10 tests): "Checking" with the probe's size, ETag and md5chksum; verified, unverifiable and damaged; no automatic retry of a damaged file; Download again from 0 with a fresh probe and no `If-Match`; Pause, Resume and late engine events ignored; delete mid-check; the cleanup keeps the file; a restart mid-check checks again directly, with no probe and never "interrupted". A mutation run removed four of its guards one at a time; each made a test fail.
- **Screens:** phone (`test/features/downloads_test.dart`) and TV (`test/tv/tv_tabs_test.dart`): "Checking" with no Pause, then downloaded; damaged with Download again, which starts from 0; Arabic RTL; no TV traps with both new states, in English and Arabic.
- **Linux, `integration_test/downloads_verify_test.dart`** (the real repository, engine and isolate; 9 min 14 s, about 2.4 GB), all passing:

  | File | Size | ETag | Checked by | Check took |
  |---|---|---|---|---|
  | 16675 240p | 14,551,646 | plain MD5 | `md5` (and the test's own MD5) | 105 ms |
  | 18970 240p | 209,756,124 | `-7`, with md5chksum | `md5chksum` (and the test's own MD5) | 960 ms (218 MB/s) |
  | 15689 720p | 1,078,348,191 | `-33` | parts 32 MiB × 33 | 4.8 s (223 MB/s) |
  | 3161219 720p | 1,074,031,672 | `-2` | parts 1 GiB × 2 | 4.8 s (226 MB/s) |

  On the stand-in, a copy with one bit changed on the way (`/_corrupt`) was "Damaged" in 153 ms and deleted; nothing was asked of the server in the next 8 s; Download again fetched it whole (`bytes=0-` twice in all) and it verified.
- **Speed:** about 220 MB/s on this PC, so a 16.84 GB 4K film takes about 75 s. On the phone and the TV, see §13.8 item 4.

### 13.10 F3: the design *(2026-12-08, before the code)*

What A's patches (§13.3) become in our copy of background_downloader, from reading its 9.6.8 code (`lib/src/chunk.dart`, `lib/src/desktop/parallel_download_isolate.dart`, `desktop_downloader.dart`, Kotlin `ParallelDownloadTaskRunner.kt`, `HoldingQueue.kt`):

1. **The size by `GET` 0-0** (patch 1): the parent's first request is a `GET` with `Range: bytes=0-0` and the task's headers (so `If-Match` too: a changed file is a `412` before any chunk starts), not `HEAD` (`403` on the nodes). The size is the `Content-Range` total; a `206` with it counts as range support. The spike's two patches, in Dart and Kotlin.
2. **Chunks don't count in the holding queue** (patch 2): a `chunk`-group task always starts; `maxConcurrent` counts parents only. With rule 11 the app runs one download at a time (`maxRunning` 1) and its 4 chunks run beside it. Dart `_advanceQueue`, Kotlin `HoldingQueue`.
3. **Chunk files beside the destination** (patch 3): a chunk downloads into our `.partial` folder like any task and finishes as `.<file name>.<n>.chunk` in the destination's folder (hidden: a leading dot), never the temporary folder. The join appends chunks 2–4 to chunk 1 (each deleted once appended), then renames chunk 1 to the file: finishing needs the file's size plus one chunk, and the rename is in one folder.
4. **The URL refresh on chunks** (patch 4): a chunk task gets the parent's `options` (our `Auth` hook) and the parent's metadata (the quality) in its own metadata; `refreshSignedUrl` reads a chunk's parent ID and quality, and keeps the chunk's own node and `Range`.
5. **One switch, off until it's proven**: `BackgroundFileDownloader(chunks:)` and the repository's `ParallelDownloadTask` path. With `chunks: 1` (the default until F4 proves recovery with ranges) nothing changes: one task, two at a time, as today. With 4 it's one download at a time in 4 ranges. Android stays at 1 until the phone has run F3 and F4's checks (§13.8): Kotlin patches 1–4 are written and compiled, not run. *(Superseded: 4 on Linux after F4, §13.12, then 4 everywhere by decision 16, §13.14.)*
6. **Not in F3** (F4): a chunk's final failure keeping the others' bytes (today it cancels them and the parent fails with no resume data), the app killed mid-download (today it starts over), the janitor knowing chunk files, `KeptResumeStore`'s second format. F3 proves the straight path: start, finish, join, check, and the speed.

**Done when (F3):** on Linux, a real 1080p film downloads in 4 ranges through the real repository, at least 3× faster than one connection, joins by appending, and verifies (F2); the holding queue starts the 4 chunks with one parent; the URL refresh runs on chunks. On the phone: the same, with the screen off (§13.3 item 7), queued in §13.8.

### 13.11 F3: one download at a time, in 4 ranges *(done on Linux 2026-12-09; the phone and the TV since, test plan P-4, T-5; Windows is waiting, §13.8 item 11)*

What was built (§13.10's design, as planned, plus what the proof turned up):
- **Patches 1–4 in Dart and Kotlin** (`third_party/README.md`). Kotlin compiled (an arm64 debug APK) but hadn't run then; it first ran on the TV (§13.15).
- **The switch:** `BackgroundFileDownloader(chunks:)`, from `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=N` (`downloadRanges`, default 1: the app is unchanged until F4; since F4, 4 on Linux and 1 elsewhere, §13.12; since decision 16, 4 everywhere). `setChunks` changes it on a running engine; the holding queue's limit follows it (1 in ranges, 2 otherwise).
- **The URL refresh's trace:** `refreshSignedUrl` runs in the engine's isolate (desktop) or a background isolate (Android), whose `logEvent` reaches neither the activity log nor the console: a log line there is lost. So the engine logs each run's `onAuth` (`isolate.dart`, task ID, group and host only), which its isolates forward to the main isolate in debug builds. *For the owner's review:* the activity log of a release build still shows no refreshes; F5 could send them back with the task's updates.
- **The stand-in** gained `?slowFrom=&slowRate=`: an answer from that byte on is slower, so the last range finishes after the others and the waiting `.chunk` files can be seen.

**Linux, `integration_test/downloads_ranges_test.dart`** (the real repository and engine; 10 min 31 s, about 4.3 GB), all passing:
- **Speed, live CDN** (Friends S1E1 1080p, 709,533,626 bytes, node cndw5), one connection then 4 ranges, three times:

  | Pair | One connection | 4 ranges | |
  |---|---|---|---|
  | 1 | 210.5 s (3.4 MB/s) | 41.7 s (17.0 MB/s) | **5.0×** |
  | 2 | 174.8 s (4.1 MB/s) | 48.0 s (14.8 MB/s) | **3.6×** |
  | 3 | 87.3 s (8.1 MB/s) | 39 s | 2.2× (one connection above the usual rate) |

  Every file verified (`md5chksum`, 3.2 s each). Every run got a fresh URL on the same node: the parent's and each of the 4 ranges' (`onAuth … (chunk): a URL at cndw5.shabakaty.com`), one for a single connection.
- **Why the test judges 3× per pair, at the usual rate:** one connection usually gets 3.4–4.1 MB/s (F0: 4.0), but within minutes the same node gave it 8.1, 12.0 and 12.9 MB/s. 4 ranges get 13–17 MB/s, and curl gets the same in 4 ranges over the whole file (15.0 and 20.1 MB/s, timed to the last byte), so the engine costs nothing of its own. Against a 12 MB/s connection no split can be 3× faster on this line, and a total over the pairs is decided by one burst (two earlier runs: 1.4× and 2.6×). So the test asks: the ranges faster in every pair, at least 3× in every pair whose one connection ran at 7 MB/s or less, and at least one such pair (or it fails and asks for a rerun, never passing without judging).
- **The slowest range sets the time:** curl's 4 ranges of the same file took 26, 47, 28 and 35 s; the file was done at 47. *For the owner's review, after F4:* splitting what's left of a slow range when another finishes (or more, smaller ranges) would close that gap; not planned.
- **The stand-in:** one parent and 4 ranges start within the same second under a holding queue of 1, each with `If-Match`; the parts download into `.partial` (never the temporary folder), finish as `.<file>.0.chunk`…`.3.chunk` beside the destination, and the join leaves only the file, which verifies (MD5, 156 ms).
- **One at a time:** two downloads queued together: the second stays queued until the first is checked, then runs in its own 4 ranges (its first range 4.1 s after the first's last began); both verify.
- **Nothing else changed:** the unit suite (1572 passed), `downloads_test`, `downloads_recovery_test` and `downloads_cdn_test` on one connection, after the holding-queue patch.

### 13.12 F4: recovery with ranges *(done on Linux 2026-12-09)*

**Found by running the tests in ranges** (`--dart-define=CINEMAKOM_DOWNLOAD_RANGES=4` now reaches `downloads_test`, `downloads_recovery_test`, `downloads_cdn_test` and `downloads_verify_test`): pause and resume already worked; everything else lost bytes or stalled.
- A chunk's final failure canceled the other chunks (their bytes deleted) and failed the parent with no resume data, so Retry started over; and `KeptResumeStore` only knew one partial file a download, so it dropped the parent's resume data (a chunk list, `requiredStartByte` −1).
- A chunk's retry re-enqueued it: its range started over (the silent-connection case refetched `bytes=8388608-16777215` whole).
- Chunks' retries ignored F1's rule: a `503` or `412` on a range was retried for up to 17 minutes.
- A resumed chunk kept its old URL, so after a node's `503` the app's choice of another node never reached the chunks (the refresh keeps a chunk on its own node).
- The janitor gave a download one temp-file slot (a download in ranges has four), protected files by the download's ID (a chunk's resume data is under the chunk's), and never cleaned a `.chunk` file left beside a destination.

**What changed** (patches A–E, `third_party/README.md`, Dart and Kotlin):
- **A.** F1's rule for chunks: no retries for an answer a retry can't change.
- **B.** A chunk's final failure pauses the others and gives the parent its chunk list as resume data, then fails it: Retry continues every chunk from its bytes.
- **C.** On resume, an unfinished chunk is running again (a saved `failed` would fail the parent on the first update).
- **D.** A resumed chunk takes the parent's URL (the node the app chose), keeping its own `Range`.
- **E.** A chunk's retry resumes from its resume data (a `retryChild` message), never restarts its range; not once the download has stopped.
- **The app:** `KeptResumeStore.keepRanges` (the chunk list, and each unfinished chunk's resume data with its partial file), given back on Retry for any chunk the engine has none for; `protectedTempFiles` lists every chunk's partial file under its download; the janitor gives a download as many slots as it has ranges (`Downloader.tempFilesPerDownload`) and deletes a `.chunk` file only when no unfinished download that can continue owns it.
- **The tests**, so they judge one connection and ranges alike: the stand-in's cuts and silences at 4 MiB (inside a range); each case follows the answer that was cut and checks that the same range continued from the cut byte and was never fetched again from its start; the live cut by the total through all node tunnels (the file once, within 2 MiB). `tool/cut_proxy.py` now cuts the first tunnels that **reach** the threshold, so a download's one-byte probe doesn't take the cut. `downloads_test` kills its connections with a dead proxy instead of a refused URL (the refresh replaces a refused URL since rule 16).

**Proven on Linux, in ranges and on one connection:** `downloads_test` (pause, resume, offline play, a dead connection while the saved bytes hold), `downloads_recovery_test` (a final failure, then Retry from 31.8%; an expiring URL), all 8 of `downloads_cdn_test` (in ranges: the node's `503`, the live cut with 49 MB through 6 tunnels, the cut with `If-Match`, the changed file, the node down mid-download, every node down, the front's `503`, the silent connection in 63 s), and `downloads_ranges_test`'s stand-in cases. Mutation checks: without D, case 5 fails (the chunks never leave the dead node); without E, case 8 fails (the range starts over); the janitor's slot test fails with one slot. Unit tests: `kept_resume_store_test` (the second format), `downloads_janitor_test` (slots, protected chunks, `.chunk` files). The Kotlin side of A–E compiled; it first ran on the TV and the phone (§13.15, §13.19).

**Found, for the owner's review:** pausing while the engine waits to retry (a dead connection, between two tries) cancels the engine's task, since the engine can't pause it, and its resume data goes with it, so Resume starts over ("Started over", §5.2, on one connection as in ranges). With a 16 GB film that's a lot to lose to one tap. *Decided 2026-12-09 (§2, decision 15), built in §13.14.*

**The app killed** *(2026-12-09)*. On desktop the engine wrote resume data only on a pause or a failure, and gave a partial file a random name, so a run killed mid-download left bytes nobody could find: the next start's `rescheduleKilledTasks` enqueued it again from 0, and the old partial files waited for the janitor. In ranges it was worse: chunks never get records of their own on desktop (their updates go straight to the parent's isolate), so nothing knew which range was where. **Patch F** (desktop, `third_party/README.md`):
- A partial file is named after its task (`tempFilenameFor`, in the app's own `.partial` folder or the engine's private one, never a shared temp folder); a run that isn't a resume starts that file over.
- A download in ranges stores its chunk list as its resume data as soon as it makes the chunks (a pause or a failure replaces it, as before).
- At the next start, `rescheduleKilledTasks` asks `continueKilledTasks` (`desktop/killed_tasks.dart`) first: for a single download, resume data from its partial file (the bytes so far are the file's length: the engine only appends, and F2's check reads the whole file at the end; the ETag is the task's `If-Match`, so a file that changed is refused with a `412`, never mixed); for a download in ranges, the stored chunk list, a range whose file is whole beside the destination counted done, every other range continued from its partial file. Chunks are never enqueued on their own (the parent resumes them). What can't be continued starts over, as before. Android is unchanged (its partial files are named by the Kotlin side; §13.8 item 13).

**Proven on Linux** by `tool/killed_download_test.sh` (`integration_test/downloads_killed_test.dart`, two runs on the same isolated app data, the first killing itself with `SIGKILL` at 40% of the stand-in's 32 MiB at 1 MB/s a connection): in ranges, killed with 16.25 MB counted and 17.8 MB on disk, every range continued from its 4,456,448th byte and the nodes were asked for exactly the 15.7 MB left; on one connection, continued from byte 14,417,920 (all that was saved), 19.1 MB asked for. Both verify and leave no partial or range file. Mutation check: with the random name back, the test fails (it starts over).

**Found while proving it** *(2026-12-09)*:
- **Retry tapped right after a failure could start over.** The app keeps a failed download's resume data in a background step after the failure arrives (`_keep`); in ranges it first reads every chunk's resume data, and `canResume` and Retry ran before it finished, so they found nothing (`downloads_recovery_test` in ranges caught it). Retry and `canResume` now wait for a keep still being written.
- **A failure's text put the signed URL in the activity log.** Dart's `ClientException` names the URL it failed on, query included (`AWSAccessKeyId`, `Signature`), and the engine's status passed that text on as the failure's detail, which `_fail` logs and stores on the row. It's now scrubbed where it's made (`ApiClient.scrubForLog`; `engine_status_test`). This predates F4, so the owner's own log may hold such lines from earlier failures (it never leaves the device).
- `downloads_verify_test` in ranges: the four ETag kinds verify (the 1 GB files in 53 s each); its damaged-copy case now expects every range fetched whole twice rather than one `bytes=0-`.

**Ranges on by default** *(2026-12-09)*: §13.10 kept them off "until F4 proves recovery with ranges"; on Linux it had, so `downloadRanges` became 4 there, and later the same day 4 on every platform (decision 16, §13.14). `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=1` brings one connection back (two downloads at a time); the default is in `downloads_repository.dart` (`downloadRanges`).

### 13.13 F5: the screens and the contract check *(done 2026-12-09)*

**The screens.** Speed, "Checking", "Damaged" (Download again) and "Started over" were already on the rows from F1 and F2 (phone and desktop `downloads_screen.dart`, TV `tv_downloads_screen.dart`, both languages in the ARB files). F5 adds them to the screenshot runs, so a design review sees every state:
- `integration_test/screenshots_test.dart`, *phone: downloads* and *phone: downloads in Arabic* (`70-phone-downloads`, `74-phone-downloads-ar`): a download with its speed and time left, no space, Checking (a 4K film; the check held open by `FakeFileChecks.hold`, the file a sparse 16 GB stand-in), damaged with its Download again button (an arrow since decision 18), started over at 0 bytes, then the finished ones.
- `integration_test/tv_screenshots_test.dart`, *TV downloads, every state* (`tv-{en,ar}-20…22`), reached by remote keys from Home: the same rows plus downloaded; the ring on the row being checked (Details and Cancel, no Pause) and on the damaged row's Download again.

Looked at in both languages (2026-12-09): every state reads right, RTL included (`joinMeta` keeps the speed and the sizes in order). *For the owner's review:* on the phone the damaged row's button used the same ↻ icon as Retry (its tooltip and the menu said "Download again"); the TV shows the words. *Decided 2026-12-09 (decision 18): a download arrow.*

**The contract check** (`tool/api_contract_check.dart`, section *video CDN (downloads)*, one byte a request, hosts only in its output): `cdn` answers `302` to a `cndwN` node keeping the path and query; one byte from the node is a `206` with the total in `Content-Range`; no `Accept-Ranges`; the ETag is an MD5, or a multipart ETag a part size of `cdnPartSizes` fits (a one-part ETag fits both, as the checker allows); `x-amz-meta-md5chksum`, when sent, is a base64 MD5; `HEAD` at the node is `403`; `If-Match` with the ETag is `206`, with another `412`. **It passes against the live CDN (2026-12-09), with the rest of the contracts.**

**Left for F6** (and §13.8): the device checks (`docs/DOWNLOADS_TEST_PLAN.md`), and one thing for the owner's review carried from earlier: the URL refreshes missing from a release build's activity log (§13.11). The engine's "Downloaded" before the check (§13.8 item 7) became decision 17 (§13.14).

### 13.14 Before F6: decisions 15–18 *(2026-12-09)*

**15. Pausing never throws away saved bytes.** A Pause while the engine waits between two tries (a dead connection) can't pause the engine's task, so the app cancelled it, and the engine's cancel cleared its resume data: Resume said "Started over" (found in F4, §13.12). Now `Downloader.stop` keeps the resume data first, the way a final failure does (`KeptResumeStore`), then cancels the task; its `canceled` leaves the kept data alone, and the partial file stays. The repository's pause uses `stop` wherever `pause` returns false (the holding queue too, where there is nothing to keep and Resume enqueues it, as before).

**Found while proving it: the engine's own retry started the file over on desktop.** The desktop engine drops a task's resume data when a run starts; a resume whose connection died before the server answered then failed with nothing, so the retry 2 s later fetched the file from 0. **Patch G** (`third_party/README.md`) posts the resume data back on such a failure, as the Android side already did (2026-12-07).

**16. One download at a time, in 4 ranges, everywhere** (the owner, 2026-12-09): `downloadRanges` is 4 on every platform without the define (`test/data/download_ranges_switch_test.dart`). On Android and Windows the range code is still unproven on a device: §13.8 items 8–13 now check what users get, and a failure there must be fixed in ranges.

**17. "Downloaded" only for a verified file.** The task's notification has no `complete` kind any more (per task and global), so on Android the engine takes its notification away when the bytes are in. After the check the repository calls `Downloader.showVerdict`: "Downloaded · <size> · Movies/Cinemakom" (the old complete text), or "The file came out damaged · Download it again in Downloads" (`noticeDamaged`, English and Arabic). **Patch H** posts it through the library's `UpdateNotificationWorker` under an ID of its own (`"verdict:<task>"`), so the engine's late removal of its notification, on Android 14's jobs 200 ms after the job ends, can't take it away; a tap is the task's tap (opens Downloads). Enqueue, resume, cancel and deleting the download take it away. Nothing changes on Linux and Windows (no notifications). *For the owner's review:* a download that finishes while the app's Flutter side isn't running (the process kept only for the job) is checked at the next start, so its notification goes away with nothing in its place until then.

**18. A damaged row's button shows a download arrow** (phone and desktop; the TV shows the words): Download again fetches the file from 0, which isn't a retry.

**Proven on Linux** (2026-12-09): `fvm flutter analyze` clean, `fvm flutter test` green (1581, among them pause between two tries continuing without "Started over", the verdict only after the check and cleared on delete, and the damaged row's arrow). `downloads_test` live, in ranges and on one connection: resumed into a dead connection, the engine's retry continued from the saved bytes (lowest 14.8% after 13.6% saved; without patch G it fell to 0.0% after 19.0%), and a Pause between two tries kept them (`stop: resume data kept`; with the old cancel back, Resume said `startedOver=true`). In ranges the engine pauses the parent itself, so `stop` isn't needed there. And, with every change in, both ways: `downloads_recovery_test` (2 cases), `downloads_cdn_test` (8) and `tool/killed_download_test.sh` passed. The release APK builds with patch H's Kotlin; it runs on the phone in §13.8 items 14 and 15.

### 13.15 The TV's first run in ranges *(2026-12-09, `docs/DOWNLOADS_TEST_PLAN.md` T-1)*

The first time the Android range code ran (the TCL TV, Android 14, 32-bit), `downloads_test` in 4 ranges failed at its last step: after the dead connection, Pause and Retry, the row went back to paused and never finished (timed out at 5 min 46 s).

**Why:** while the connection was dead, each range's failure scheduled its own retry 4–32 s later (`ParallelDownloadTaskRunner.chunkStatusUpdate`), and nothing stopped it when the download was paused or resumed. Each waiting retry then ran a **second copy of its range** beside the one the resume had started: one copy moved the partial file into place, the other failed on it ("The source file doesn't exist") and fetched its range again from the start ("resume not possible"). The desktop engine already had this rule (patch E: "not once the download has stopped"); the Kotlin side didn't.

**Fixed (patch I, `third_party/README.md`):** after its wait, a range's retry is dropped when the run of the download it belongs to has stopped (paused, failed or done); a resume runs its ranges again itself.

**Proven on the TV:** `downloads_test` passes in 4 ranges twice (49 and 50 s, each with 4 retries dropped: `no retry, task 4328 has stopped`) and on one connection (58 s); no range started over or ran twice in any run. Also seen: `Config.proxy` *is* read on Android (the dead-proxy steps cut every connection there too), so §13.8 items 1 and 12 can use it.

**Also changed:** `downloads_test`'s timeouts print the last 40 lines of the activity log, which a profile build on a device doesn't print otherwise.

**`downloads_verify_test` on the TV** (T-2): all five pass; 1 GB checks in 24 s (45 MB/s, `file_check.dart` on its own isolate). Its first run found a **test-tool bug**: the stand-in's `/_corrupt` marked the next answer longer than a byte, which in ranges could be a range that doesn't hold the byte it changes, so nothing was damaged and the case failed (the file was rightly called complete). On Linux the range holding it had come first. Now it marks the next answer that holds that byte.

**Speed on the TV** (T-5, `downloads_ranges_test`, **Medium** 710 MB): one connection 3.6 MB/s, 4 ranges 10.9–12.4 MB/s (3.0× and 3.5×). The TV itself tops out at 11–12 MB/s (this PC: 22 MB/s in 4 ranges at the same time; its storage writes 177 MB/s), so a one-connection burst of 11.3 MB/s was as fast as the ranges (0.9×: the join). The test's rule for such a burst pair is now at least 0.8×, not "faster".

### 13.16 Ranges in `Movies/` on Android: patch J *(2026-12-09, the TV, test plan T-4)*

The first downloads on the TV's **release** build (720p Friends episodes, into `Movies/Cinemakom`) all failed: each started over once ("resume error (HTTP 416) -> restarting from 0"), then failed at 70–98% with `416 Requested Range Not Satisfiable`. The test runs had passed because their files went to the app's private folder.

**Why:** a finished range is moved from the engine's temporary file to its `.chunk` file beside the video, and Android refused that file: `open failed: EPERM (Operation not permitted)`. **Android 11+ lets an app create a file in a shared media folder only if its extension is that folder's media type.** Probed on the TV from inside the app (`dart:io`, the app's own rights): in `Movies/Cinemakom`, `.t.mp4.1.chunk`, `t.mp4.1.chunk` and `.t.mp4.part` are refused; `.t.1.chunk.mp4`, `.t.mp4`, `t.1.part.mp4` and `t.mp4` can be created, appended to and renamed (the same rule that refused the app's own `.nomedia` there, §5.6a). The range's retry then resumed with all its bytes, asking past its end: the CDN's `416`.

**Fixed (patch J, `third_party/README.md`):** a range's file is `.<file name>.<n>.chunk<.ext>`, e.g. `.Friends S01E01 720p.mp4.1.chunk.mp4`, on every platform; still hidden, still beside the video, still joined by appending and a rename. The janitor knows both names (`_chunkName`; an old `.chunk` left by an earlier version is still cleaned), and `downloads_ranges_test` checks the new ending.

**Proven on the TV (release APK):** Friends S01E01 720p (283 MB) in 17.3 s with the join, verified (md5chksum, 10.6 s); S01E02 (262 MB) in 14.9 s, verified in 8.1 s; one download at a time, each started when the last one's bytes were in. No `EPERM`, no `416`. The engine's move from its temporary file (`Android/data/…/.partial`) into `Movies` is a rename here (no `Files.move failed … copyTo` fallback in logcat).

**For the phone (P-22):** the range files now end in `.mp4` while they download. They are hidden (a leading dot), but whether the phone's gallery or the system video picker lists them for that time must be seen.

### 13.17 The bar reaches 100% before the join: patch K *(2026-12-09, the TV, the owner)*

**What the owner saw (T-4):** in ranges a download's bar stopped short of 100% at the end, stood there, showed 100% for a split second, then Checking.

**Why:** the engine sends a range's progress at most every 500 ms and only for a 2% step, and a range's own "100%" never reaches the parent. When the last range finished, the bar stood at the ranges' last progress (97–99%) while the engine joined the four files (seconds on the TV for a 280 MB episode); the 100% came with "complete", after the join, and the check followed at once.

**Fixed (patch K, `third_party/README.md`):** when a range completes it counts as all its bytes and the parent's progress goes out at once, on Android and desktop. When the last range finishes the bar is at 100% (a full bar, the notification too) for the join, then Checking.

**Proven:** `downloads_test` records when the bar first reaches 100% and whether the video's file exists yet (the join renames range 0 to it at its end). In ranges it now reaches 100% before the join (Linux, 240p: 45 ms before complete, the file not yet joined); with patch K taken out the test fails (100% 1 ms before complete, after the join). One connection is unchanged (its 100% is its last byte). On the TV: seen by the owner (test plan T-4).

### 13.18 Speeds of hundreds of MB/s: the speed over at least 400 ms *(2026-12-09, the TV, the owner)*

**What the owner saw:** on the TV, after patch K, the speed sometimes showed very large numbers, once 800 MB/s (the line gives ~12 MB/s).

**Why:** the engine's speed is the bytes since its last update over the time since it, smoothed (¾ the old speed, ¼ the new). Its updates are at least 500 ms apart, but patch K's (a range done) is sent at once: the four ranges finish within milliseconds of each other, each update's jump (the range's bytes since its last throttled progress, 1–2 MB) over a few ms is hundreds of MB/s, and the smoothing carries it for seconds.

**Fixed (with patch K, `third_party/README.md`):** a new speed only over at least 400 ms; an update sooner keeps the speed, and its bytes count towards the next (as updates in the same millisecond already did), on Android and desktop.

**Proven:** `downloads_test` compares the fastest speed the engine reports with the download's average (it fails at 3×). With patch K and without the fix: top 84 and 57 MB/s against 20 and 14 (failed); with patch K taken out, 10.6–10.7 against 13–15 (patch K is the cause); with the fix, 15.1/13.4 MB/s against 19.1/12.5 in 4 ranges, 7.8 against 5.4 on one connection (passed). On the TV: seen by the owner (test plan T-4).

### 13.19 A resume right after a pause lost bytes on Android: patch L *(2026-12-09, the phone, test plan P-1, P-2)*

**What failed:** the first Android run of `downloads_recovery_test` in 4 ranges (the OnePlus): paused at 18.7%, Retry started at 14.7%, so bytes were lost. The test after it failed too, on the first one's leftovers.

**Why (logcat):** on Pause, the parent asked the Dart side to pause its chunks and said "paused" at once. The chunks stopped and stored their resume data 50–200 ms later. A resume within that time (the test resumes at once; a user who taps twice does too) found no resume data for some chunks, and `resumeChunkTasks` enqueued them from 0 ("Starting task", not "Resuming"). The failure branch (a chunk failed, the others paused) did the same.

**Fixed:**
- **Patch L (`third_party/README.md`):** the parent says paused or failed only once no chunk is running or about to run (up to 10 s; ~360 ms on the phone). A chunk's resume data is stored before its paused status reaches the parent (the Dart side passes statuses on 100 ms later). A chunk waiting to retry is `waitingToRetry`: it has no runner to answer a pause, so the parent waited the full 10 s for it (the pause between tries in `downloads_test`; now 1 ms).
- **`BackgroundFileDownloader.pause`** returns once the engine's own `paused` (or a final state) has arrived, up to 15 s. The repository marked the row paused when the engine *accepted* the pause, so a Resume before the parent's resume data was stored started the download over (`downloads_test` on the phone with patch L alone: the first progress after Resume was 0).

**Proven on the phone:** `downloads_test` and `downloads_recovery_test`, 4 ranges and one connection, all pass. Retry continues from its bytes (paused 17.5%, Retry from 31.7–33.4%: the chunks run on until they stop). Pauses take 305–415 ms, and 1 ms between tries. On Linux: the whole unit suite, `downloads_test` both ways and `downloads_recovery_test` pass.

### 13.20 The cut proxy on Android: idle tunnels *(2026-12-09, the phone, test plan P-3)*

`downloads_cdn_test` case 2 failed on the phone in 4 ranges, though the file was complete and byte-exact: the proxy's count was 45 MB for a 49.4 MB file. **The download was right; the count was wrong.** Android's HTTP client keeps idle connections open for reuse. Case 1's last range's tunnel closed during case 2 (39 MB in its log), and case 2's own three tunnels (12.4 + 12.4 + 18.8 MB, about 49.5 MB with the 6 MB cut) closed after the test read the log. `tool/cut_proxy.py` now logs only tunnels opened since `/_arm`, lists the open ones too (`"open": true`, their bytes so far), and `/_arm` closes every tunnel still open (an idle one would be reused, its bytes not counted). Then the whole test passes on the phone, 4 ranges and one connection (case 2: 49 MB through 5 and 2 tunnels; the changed file's `412` once per run), and on Linux.

### 13.21 The network gone on Android: wait, keep the bytes, continue *(2026-12-10, the TV, test plan T-7)*

**What the owner saw (T-7, the TV's Wi-Fi off mid-download):** "Stopped: no connection" with Try again. Nothing continued when the Wi-Fi came back, and Try again started the download over from 0.

**Why (the app's log and a logcat kept on the TV, `logcat -f /data/local/tmp/…`, as adb drops with the Wi-Fi):**
1. Android stops a download's job when the network goes (its constraint). The stop reached the app ~1.3 s *before* the app heard the network was gone, so it was a failure ("stopped by the system", reason network, a slow retry in 2 min), not "Waiting for connection".
2. The parent of a download in ranges **canceled** its chunks on a stop. A cancel drops their resume data, so nothing could continue: the network's return found nothing to resume, and Try again's cleanup deleted the four range files (511 MB) and started over.
3. Kept (first try of the fix, below), the chunks' own retries, scheduled 2 s after their connections broke, weren't stopped: the stop ends the parent in `process`'s catch, and patch I's check looks at a completer only the other ways out complete. They ran when the network came back, beside the app's resume: two copies of each chunk on one file, a `416` and a start over.

**Fixed:**
- **Patch M (`third_party/README.md`):** a stop by the system keeps the chunks (paused, their list stored as resume data), from wherever it lands; however the parent's run ends, it marks itself stopped, so no chunk retry outlives it.
- **The app:** a network failure while offline, or within 30 s before the app hears the network is gone, becomes **Waiting for connection** when it can continue from its bytes (`_waitForConnection`), and continues by itself when the network is back. A stop by the system with the network still up continues in 5 s, not a slow retry's 2 min (`systemStopRetryDelay`).
- **What the button says** (the owner, 2026-12-10: "Try again" made the user start the download over): a stopped download that can continue from its bytes says **Continue**, with what it saved; one whose bytes can't be used says **"Can't continue · it starts over"** and its button is **Start over**; Try again only when nothing was saved; Download again for a damaged file (`RetryKind`, `retryKindProvider` in `download_flow.dart`, the phone, desktop and TV rows, menus and Details).

**Proven:**
- `cmd jobscheduler timeout` (Android's own stop, adb up): "keeping its chunks", the 4 paused in 406 ms, no file deleted; continued from 197 MB, verified (md5, 961 MB).
- **T-7 on the TV, the real Wi-Fi off and on:** at 255 MB of 1,011, "Waiting for connection"; the 4 range retries dropped ("no retry, task has stopped"); the network back, every range resumed once, from its bytes, and the file verified (md5). Unit tests: both orders of the stop and the network's going, the 5 s continue, Continue / Start over in English and Arabic, on phone and TV.

### 13.22 The app killed on Android: continue from each range's bytes (patch N) *(2026-12-10, the TV, test plan T-8)*

**What the owner saw (T-8, the app force-stopped at 30%):** opened again, the download started over from 0. It finished and verified, having fetched ~1.7 GB for a 1.06 GB file.

**Why (the app's log and a logcat kept on the TV):** patch F, which continues a killed download, was desktop only (§13.12). On Android:
1. A force-stop cancels the app's jobs. WorkManager, which runs the chunks, starts its interrupted works again by itself when the app's process starts (attempt 1): the 4 chunks ran **from 0**, into new partial files (named at random, so the old bytes couldn't be found), with no parent; the parent, a user-initiated job (JobScheduler), wasn't run again.
2. 5 s later the engine's `rescheduleKilledTasks` found the parent missing and enqueued it **from 0** (there was no resume data: the engine writes it only on a pause, a failure or a stop). It made 4 new chunks on the same 4 chunk files: 8 writers, a `416`, a start over.

**Fixed (patch N, `third_party/README.md`):**
- partial files are named after their task, as on desktop;
- a parent stores its chunk list as resume data when it makes them;
- WorkManager's own re-run of a chunk is skipped unless the parent run that knows it is running in the process; a parent's re-run is always skipped (the app continues it; in a process with no app its chunks can't even be enqueued);
- at the next start, `continueKilledTasks` rebuilds each range's resume data from its partial file (`killed_tasks.dart`, shared with desktop, in the app's temp folder) and resumes the parent with all four.

**Proven:**
- **T-8 on the TV:** force-stopped at 30% (335 MB of 823 in the four range files), opened again: the 4 re-runs skipped ("its parent isn't running it"); the download continued at 40% (299 MB the row's), the same 4 files growing; verified (md5).
- The desktop kill test (`tool/killed_download_test.sh` 4 and 1) passes with the shared code changed.

**Not checked:** the TV switched off at the wall (the owner skipped it for now). After a restart the parent's job is gone (not persisted) and the chunks' re-runs are skipped, so it should go the same way. A process killed without a force-stop (memory) may run the parent's job again by itself, from 0 (the chunk rule keeps the old chunks out of it); not seen yet.


### 13.23 Linux's F6 run: six fixes *(2026-12-10, this PC and the laptop, test plan L-1–L-18)*

The automatic gate (L-1–L-8) passed on this PC as it was. The by-hand checks on the AppImage, on the laptop (Wi-Fi, driven through its Hyprland session), found five faults: four on Linux and Windows only (rules of §4 and §5.5 that had only ever held on Android), and one on every platform (5). The owner's review of what was left added a sixth, on every platform (6).

**1. A download continued after the app was killed failed once before it continued** (L-13). After `kill -9` at 40% of a 1080p episode, the reopened app's engine failed the task at once (`failed reason=network … TaskException: type 'Null' is not a subtype of type '(Task) => Future<Task?>' in type cast`). The app's re-check continued it 5 s later from its 283 MB and it verified, so nothing was lost but a failure in the log and a moment of "Stopped". **Why:** a saved task carries the URL refresh (`refreshSignedUrl`, §5.5 point 6) as a callback handle, which the engine turns back into the function through the process's callback cache. On desktop that cache starts empty (Android keeps it on disk), so a task continued before the app had made one of its own found nothing. `tool/killed_download_test.sh` couldn't see it: the stand-in's URLs aren't signed, so its tasks have no refresh hook. **Fixed:** `BackgroundFileDownloader.start` asks for the hook's handle before the engine starts. **Proven** on the AppImage: killed at 42%, reopened: `running -> queued -> running` from 299 MB, verified (md5chksum), no failure.

**2. No free-space check on Linux and Windows** (L-16). With the download folder on a 1.6 GB tmpfs, a 1.85 GB film started downloading. `freeBytes` answered only on Android, and the engine's `Config.checkAvailableSpace` is Android only, so on desktop nothing checked (§4 rule 10 never held there). **Fixed:** `freeBytes` reads the disk's free bytes on Linux (`statvfs`) and Windows (`GetDiskFreeSpaceExW`), through `dart:ffi`; every check that already used it (a new download, a resume, a quality switch) and the Downloads screen's "… free" now work on desktop. **Proven** on the AppImage: "Storage full: 702 MB more needed" (1.85 GB + the 500 MB reserve against 1.65 GB free), nothing queued, nothing left on either disk; the Downloads screen says "Downloads use 3.6 GB · 1.5 GB free". Windows' half compiles in CI's Windows tests only; W-16 checks it on the machine.

**3. Nothing on desktop watched the network** (L-12). The laptop's Wi-Fi off for 20 minutes during **Medium** at 53%: the row kept saying "23 MB/s · 1 min left" the whole time, never "Waiting for connection", and when the Wi-Fi came back the download sat still for another **5½ minutes** before it continued (from its bytes, no start over, verified). **Why:** `PlatformConnectivityMonitor` answered only on Android, so on desktop the app never paused anything for the network (§5.5); the four ranges' connections went quiet and each range retried by itself inside the engine, 2 s, 4 s … 512 s apart (10 retries, about 25 minutes in all), none of which the app hears about. The Wi-Fi came back in the middle of one of the long waits; a cut past those 25 minutes would have failed the download. (The 2-minute cut looked right only because the connections outlived it.) **Fixed:** on Linux and Windows the monitor asks the system every 2 s whether there is a way out (a default route in `/proc/net/route` and `/proc/net/ipv6_route`; Windows: `GetBestInterface` to a public address, looked up in the table, nothing sent), so the network's going pauses the download as **Waiting for connection** with its bytes, and its return resumes it with a fresh URL, as on Android. **Proven** on the AppImage, **Medium** again: Wi-Fi off for 2 minutes at 20% and for 20 minutes at 48%: each time `network gone` 2–3 s later and `running -> paused (waiting for connection)` with its bytes (the row: "Waiting for connection · 136 MB of 677 MB", Resume); the Wi-Fi back: `network back -> auto-resuming`, running again from the same bytes 0.6 s later; no start over; verified (md5chksum).

**Pause between two tries with ranges** (decision 15) was checked with the network up and the CDN unreachable (a route for 46.151.64.0/24 to a gateway that isn't there, `nmcli device modify`, live only): after 90 s, Pause: `running -> paused (user)` at 517 MB; the CDN back, still paused; Resume: from 517 MB, verified. With ranges the parent keeps running while its ranges retry, so the engine's pause takes it (no `stop: resume data kept`, which is the one-connection path).

**4. A resume right after the network came back could leave a range never running again** (L-12, the flaky network). The Wi-Fi off 8 s in every 30 s for 10 minutes during a 1080p film (6.2 GB): 20 waits and 20 resumes, each from its bytes, no failure. But after the 20th, two of the four ranges never wrote again (their files last written the second the Wi-Fi went, 830 and 850 MB of 1.56 GB each), no connection was open, the app logged nothing, and the row said "3 MB/s · 8 min left" for 15 minutes. A Pause and Resume by hand ran both again from their bytes and the film verified (parts 1 GiB × 6, 14.8 s). **Why** (not traced to the line): a range whose connection broke a moment before the app paused was in its own retry wait inside the engine; the pause dropped that retry (rightly, §13.21), and the next resume didn't run it again. Once in 20. **Fixed at the app's level** (the engine's race is left): on desktop a running download that gets **no bytes for 90 s** with the network up is paused with its bytes and resumed with a fresh URL (`quietLimit`), which runs every range again; the 90 s is past the engine's 60 s read timeout, and the join's last percent is left alone. It also ends the stale speed when the CDN can't be reached: the resume's tries fail and the row says **Waiting for connection**; once its five tries (5 s to 80 s apart) have run out with the network up, it tries again every 2 minutes, so it still continues by itself when the CDN is back (before, the engine failed it after ~25 minutes and the slow retries went on). **Proven** on the AppImage: the flaky network again (a 4.7 GB film, 20 cuts): 20 waits, 20 resumes, the race didn't come back (the watch never fired), verified (parts 1 GiB × 5, 12.4 s). The CDN unreachable for 5 minutes at 34% of The Guilt Trip 1080p, the network up: 92 s later `paused (waiting for connection, no bytes for 90 s)`; five tries (5–80 s apart) failed, "still no fresh URL after 5 tries: waiting"; the CDN back, 2 minutes after the last try `waiting with the network up -> resuming`, from 621 MB, verified (parts 32 MiB × 55).

**5. A deleted download's engine record was taken for the next one of the same video** (L-17, every platform). The Guilt Trip 1080p, finished and deleted, then the same film at 240p (**Gone**: "Not available for download right now", failed at once, never given to the engine). At the next start the row said **"The file came out damaged"** with Download again: the engine still had the deleted 1080p download's record, *complete*, and the start's reconcile took it for this row's run, checked a file that wasn't there (`failed -> checking … damaged (no file)`). **Why:** deleting a finished or failed download cleared its verdict but left the engine's record (only an active one was cancelled, which drops it); a new download dropped old records only when it replaced a row. Records of three more deleted downloads were still on the laptop. **Fixed:** a delete drops the engine's record whatever the state (`Downloader.forgetRecord`, which sends no event), and a new download drops any record left for its video. **Proven** on the AppImage (in Arabic): the wrong row deleted, its record gone from `backgroundDownloaderTaskRecords`; 843 at 240p again, the app restarted: still "غير متاح للتنزيل حاليًا" (not available), nothing checked. The change is in shared code: on the phone and the TV, delete a finished download and download the same video again (another quality, or one that's **Gone**), then restart the app: the row must keep its own state.

**Also fixed** (L-17): in Arabic, Details showed a file's path with its leading `/` at the end; the path now reads left to right in either language.

**6. The quality picker showed no size for a quality whose node answers `503`** (seen in L-14, fixed at the owner's review on 2026-12-11; every platform). Last Call for Istanbul (3161351): the picker gave a size to 720p only, though each download moved node and finished. **Why:** the picker's size request (`ApiClient.contentLength`) follows the front's redirect to the file's node and stops at its `503`; only the download's probe (`probeStream`) tries the other nodes. **Fixed:** `DownloadsRepository.sizeOf` (the picker and Download season) asks the probe when the front gives no size, so the size comes from the node that serves the file; a quality whose front answers takes no extra request. The phone and the TV check it with P-15. **Proven** on an AppImage of the fix (the laptop, isolated app data): the picker showed all five, 1080p 1.6 GB, 720p 744 MB, 480p 408 MB, 360p 265 MB, 240p 148 MB; the log, `probe …: 503 at cndw2.shabakaty.com, served by cndw1.shabakaty.com` for the two qualities whose front failed that time.

**For the owner's review** (seen on the laptop, not changed):
- The Downloading list orders rows by when each was added, newest first, and a season's episodes are added within milliseconds in no set order: a season shows as 11, 9, 10, 7, 8, 4… while the queue runs them in order (4329, 4330, …). The running one can be in the middle.
- With the network up but the CDN unreachable, a download in ranges showed its last speed and time left ("15 MB/s · 1 min left" for the 90 s above) until fault 4's watch pauses it at 90 s. A minute and a half of a stale speed is still there.
- With a download's range files deleted by hand while it was paused, Resume made the engine restart those ranges itself: the bar went back (294 → 205 MB) with no "Started over", and the file verified. Only the app's own restarts say "Started over".
- Windows has faults 2 and 3's fixes in code only (`GetDiskFreeSpaceExW`, `GetBestInterface`): W-11 and W-16 check them.
- The race of fault 4 inside the engine (a range in its retry wait when the parent is paused) is worked around, not fixed: the watch costs up to 90 s each time it happens.
- The partial folder (`<download folder>/.partial`) is chosen when the app starts: after a change of download folder, new downloads keep their partial files on the old folder's disk until the app is restarted, so finishing then copies the ranges across disks.

### 13.24 Ranges written in place on Android: no copies, no join (patch O) *(2026-12-11, the phone, the owner)*

**What the owner saw** (the OnePlus, Android 15, ColorOS, two 4K films: The Gallerist 14 GB, Oppenheimer 28 GB): each download stood at "14 GB of 14 GB · 12 MB/s" for many minutes after its last byte, the notification said "Download paused", the check took long enough to look stuck, the phone was slow and hot while it lasted, the download stopped whenever the app left the screen and came back when it was opened again, and a Pause was refused at "24 GB of 28 GB".

**Measured again** (Oppenheimer 4K, 29,901,349,360 bytes, started 17:52, the owner on YouTube at 1440p from 18:02):
- The download itself was fine: 17–18 MB/s in the background, no network block, the skin at 36–42 °C.
- The last byte arrived at 18:18:50. Then each range's partial file was **copied**, not moved, from `Android/data/<pkg>/files/.partial` into `Movies/Cinemakom/…`: they're different mounts (the first is the f2fs volume, bind-mounted; `Movies` is through FUSE), so `Files.move` fails with EXDEV and the engine falls back to `copyTo`. Then the join appended ranges 2–4 to the first: about **50 GB written after the last byte** for a 28 GB film, at ~21 MB/s. The phone reached 48 °C, the launcher stopped responding (an ANR: Cinemakom at 91% CPU, 68% of it in the kernel), and the bar said 100% with the last speed for the whole time.
- At 18:31:51, 11 s after the owner left the app, ColorOS's freezer (`OplusHansManager`) froze it and closed its sockets: with no network traffic, a user-initiated job doesn't keep the app running. The engine said `Task was stopped by the system`. The join, a blocking copy, finished anyway and renamed the file, but its result was lost.
- At 18:34 the app's automatic continue resumed the download. The engine's resume found every range complete, so no range ran to say so, and the parent **waited forever**: "28 GB of 28 GB" with Pause, never Checking, with the whole file in place.

**Fixed (patch O, `third_party/README.md`), Android only:**
- Every range writes straight into one file beside the destination, at its own offset: the first range's file (`.<file name>.0.chunk<.ext>`), so the app's rules for range files hold as they are. Finishing is a rename in one folder. Writes go out in 1 MiB blocks (the engine hands over 8 KiB; through FUSE each write is a trip to the system; FUSE passthrough is on on the phone).
- Each range's partial file in the temp folder is now a **marker**: an empty, sparse file whose length is the bytes the range has written (moved every 8 MiB and on every stop). Everything that reads a partial file's length (a resume, `continueKilled`, the app's kept resume data, the Downloads screen's storage line) reads the range's progress, unchanged.
- A resume that finds every range complete finishes at once (desktop already did). A file already joined or renamed by a run stopped before it could say so counts as finished (`stitchChunks`, Kotlin and Dart). An app killed at that point continues from the whole file (`continueKilled`) instead of starting over.
- A download made before the update keeps the old way to its end: its ranges have no `inPlaceFile` in their metadata.

**Proven:**
- `InPlaceOutputStreamTest` (JVM): four ranges taking turns make the file byte for byte, a resume continues from the markers, a marker never says more than was written.
- On the phone (a release APK, Arthur Christmas 1080p, 2,414,553,511 bytes): one sparse file in `Movies` from the first second, its allocated size the four markers' sum, ~29 MB/s. Pause at 1.07 GB: the markers hold the exact bytes; Resume: the 4 ranges continued from them. Force-stopped at ~1.74 GB and opened again: the 4 WorkManager re-runs skipped, continued from 1.71 GB (the markers trail by up to 8 MiB a range). The last range finished at 19:00:50.236, the file was renamed at 19:00:50.421 (**0.2 s**, was a copy of every range and a join), markers gone; verified (parts 32 MiB × 72, 17.4 s).
- The 4K case (Oppenheimer 2160p, 29,901,349,360 bytes, the app in the background from the start): 30 min 20 s at ~16 MB/s, one sparse file all along. The last range finished at 19:33:49.713, the file was renamed at 19:33:49.931: **0.22 s from the last byte to the finished 28 GB file** (the night before: ~50 GB written after the last byte, the join stopped by the freezer). Without patch P the check then read all 28 GB: ColorOS froze the app 21 s after the last byte, mid-check, and it stood still (9 minutes, until the app was opened); in the foreground the same read took 259.6 s (115 MB/s) and passed. That read is what patch P removes (§13.25).

**Then** (the same session's findings): the check after the last byte, which read the whole file, is patch P (§13.25); the other faults are §13.26.

### 13.25 The check made while downloading (patch P) *(2026-12-11, the phone, the owner)*

**Why:** after patch O the last byte is followed by a rename (0.2 s), but the check still read the whole file: 2 minutes for 15 GB on this phone, idle and cool (P-19's number), more for a 28 GB film and on a slower phone, and ColorOS's freezer stops it like anything else when the app isn't on screen and has no network traffic (§13.24). The owner's rule: a 4K film must finish fast on weak phones too.

**How:** 90% of the CDN's files over 1 GiB have a multipart ETag (API.md §3): the MD5 of each part's MD5 (32 MiB or 1 GiB parts). A part's MD5 can be made by the range that writes it, as it writes it:
- The engine reads the part size from the probe's ETag and the file's size (`InPlaceTarget.partSizeOf`, the app's rule) and starts the 4 ranges on part boundaries (a range holds whole parts; with fewer parts than ranges the ranges stay even, and the parts across a boundary are left to the check).
- Each range hashes its parts as it writes them (`PartHasher`) and adds each finished part's MD5 to `.partial/md5/<download>/<range>`. A run that starts within a part goes on from the MD5 the last run left in the process, else reads the part's bytes so far back from the file (after the app was killed: up to one part a range).
- At the rename, the ranges' MD5s are merged into `.partial/md5/<download>.parts`. The app's check (`checkFileNow`, `known:`) takes each part's MD5 from it and reads only the parts that aren't there; with every part there, it reads nothing. A multipart file with `md5chksum` is then checked by its multipart ETag (both hold).
- Single-part files (up to 1 GiB) still get one read of the whole file, and so does a download made before this change.

**What it checks:** the bytes as each range wrote them into the file, at their places. A range's bytes that come from the network wrong, or are written at the wrong offset, or a part a resume continued wrongly, still fail. What it no longer catches: bytes changed on the disk after they were written.

**Proven:** `PartHasherTest` (JVM): ranges on part boundaries give every part's MD5; a resume within a part from the cache or from the file gives the same; ranges off the boundaries leave out only the parts across them; a fresh run drops a range's old MD5s; the part size from the ETag. `file_check_test.dart`: every part known reads nothing and passes; unknown parts are read; damage in a part read fails; a wrong known MD5 fails; with `md5chksum` the multipart ETag is used; MD5s for another size of file aren't used; on its own isolate the MD5s go in and the bytes read come back. On the phone (a release APK, Oppenheimer 2160p, 29,901,349,360 bytes, ETag of 28 parts of 1 GiB, the app in the background from the start): the 4 ranges started on parts 0, 7, 14 and 21, seven parts each; 30 min at ~16 MB/s. The last range finished at 20:22:42.010, the file was renamed at .205, the app said checking at .262 and **verified at .297** (`parts 1 GiB x 28, 28 hashed while downloading`, nothing read): **0.29 s from the last byte to Downloaded**, where the APK before needed 260 s of reading in the foreground and never finished in the background (§13.24). ColorOS froze the app 24 s later, with nothing left to do; the `.parts` file was gone, and one notification said Downloaded. A resume in the middle of parts, on the phone (Arthur Christmas 1080p, 72 parts of 32 MiB): paused at 665 MB (18 parts hashed, each range partway through one), resumed, force-stopped at 1.08 GB (31 parts) and opened again, so the parts begun before were read back from the file: verified from all 72 MD5s in 3 ms, 20 ms after the last byte.

### 13.26 The phone's other faults of 2026-12-11 *(the phone, the owner)*

Found in the app's log and a logcat of the same session (§13.24); each has a test that fails without its fix.

1. **A finished, verified download was checked again at the next start** (The Gallerist, 15 GB, `complete -> checking` at 16:31; the process was gone before the check ended, so the row said Checking until the app was opened). A late `complete` from the engine for a row already complete started a new check: only a checking row ignored the engine. **Fixed:** a complete row ignores the engine's events too (`_onEvent`).
2. **The cleanup deleted the subtitles of a download that was only stopped for a while** (`janitor removed … subs=2` three times: a download in ranges stopped by the system or waiting for the network is `failed` or `paused`, and its video isn't there until the end, so it looked cut short). **Fixed:** a failed row that can still continue keeps its subtitles, range files and folder, as a paused one does (`DownloadsJanitor.sweep`).
3. **Pause was refused** ("Waiting · 24 GB of 28 GB", 06:58): the engine didn't say paused within 15 s (the download's run had been stopped by the system; it takes a pause only when it runs again), the row said paused, and 9 s later the reconcile saw the engine's task queued and turned the row back. **Fixed:** the downloader remembers a pause the engine hasn't confirmed (`Downloader.pauseUnconfirmed`); until it does, the engine running the task is the run the pause waits for, not a resume: the row stays paused and the reconcile asks the engine to pause again. A pause the engine took, followed by the engine running, is still the notification's Resume.
4. **Checking had no percentage**, so a long check looked stuck. **Fixed:** the check's fraction is the row's progress: "Checking · 45%" on the phone, the TV and the details button (`checkingParts`), the bar with it. With patch P most checks read nothing. Seen on the phone: "Checking · 16%" during a 28 GB check of a download made before patch P.
5. **"Download paused" stayed beside the result** when the last thing the engine said was a pause (the download waited for the network, then the app found the file whole and checked it). **Fixed:** posting the app's verdict removes the engine's own last notification for the task (`UpdateNotificationWorker`, patch H's worker).
6. **The network monitor took the app's blocked network for no network.** `activeNetwork` is null while the system blocks the app's network (Android's background rules, ColorOS's freezer), so leaving the app could pause every download as "Waiting for connection" (the morning's many `network gone`/`network back` with the app's own pause and resume). **Fixed:** the monitor follows the default network through its callbacks, which still give it while it's blocked (`ConnectivityStreamHandler`, `MainActivity.kt`). On the phone: 30 minutes of a 4K download with the app in the background, no `network gone` at all.
7. **The app froze for 7 s** after a 28 GB download was cancelled (`freeze 7090 ms`, 07:00): the cleanup that follows a cancel deleted the range files with synchronous calls on the UI thread, and removing a file that size takes seconds on a phone. **Fixed:** the cleanup's deletes are dart:io's asynchronous ones, off the UI thread. On the phone: deleting the finished 28 GB film logged no freeze. Its space came back about 2 minutes later, not at once: the system's media indexing (the app adds a finished video to the media library) had it open, and Android frees a file's blocks only when the last reader closes it.

**Left** (to continue): `docs/DOWNLOADS_TODO.md`, *Android, left from the phone session of 2026-12-11* (items 15–22): the phone under load (YouTube with a 4K download: CPU, heat, ANRs), the stale speed at the finish, a check that still has to read in the background, and the fixes above not yet seen on the phone.

### 13.27 The last of the finish on Android: hashed by the engine, held open for the check, a short file continued (patches Q and R) *(2026-12-12)*

From `docs/DOWNLOADS_TODO.md` items 16, 17, 20 and 21; the owner's decisions of 2026-12-12: hash natively *and* try to keep the app alive (17), resume the short ranges (21).

**16. The speed at the finish.** When the engine reports the full size (fraction 1), the row's progress drops its speed and time left (`_onEvent`, `DownloaderProgress`): what follows is the rename and the check, and the last speed stood on the row until `checking`. Test: "every byte in: the row drops its speed and time left before the finish".

**17. A check that had to read.** After patch P a 4K film's check reads nothing, but a file whose ETag is a plain MD5 (single-part, up to 1 GiB: most 1080p episodes) was still read whole by the app after the last byte: 7–9 s in Dart on the phone, more on a weaker one, and ColorOS freezes the app ~20 s after its network goes quiet. A follower hashing the file's written front doesn't help (MD5 goes in order, and the 4 ranges finish together, so ~3/4 is left at the end). **Patch Q:**
- **The engine hashes what the ranges couldn't, at the finish, natively** (`FinishDigests`, `InPlaceChunk.kt`), right after the rename and before it says complete: a plain ETag's whole-file MD5 (written as one part of the file's size), or a multipart ETag's parts the ranges left out (across a range boundary, a run that couldn't hash in order, a download from before patch P). Up to 4 GiB to read; more is left to the app's check, which shows its percentage. The bytes were just written, and Android's MD5 is native: `md5sum` read 1 GiB in **2.3 s** on the phone (~465 MB/s), against Dart's 7–9 s. The app's check takes it from the `.parts` file (`checkFileNow`: a known part 0 of the file's size against a plain ETag) and reads nothing: `md5, hashed by the engine`. Anything wrong there never fails the finish; the app then reads.
- **The run stays open for the app's check** (`TaskRunner.afterComplete`): a download finished in place says complete at once (`sendCompleteNow`; the end of the run sends no second one) and waits for the app's verdict notification (`verdictNotification` marks the task in `BDPlugin.verdictTaskIds`), a cancel or a stop, at most 5 minutes; not when no Flutter side is attached (nothing would answer). While it waits, the job or foreground service is still running, which may keep the system from freezing the app mid-check; whether ColorOS honours it is for the phone to show. The next download in the queue waits for it (ms when the check reads nothing).

**20. A resume that finds every range finished.** Covered by JVM tests of the finish's file decision (`InPlaceFinish.step`): a whole shared file is renamed; the shared file gone and the destination whole (a run stopped after its rename) is "renamed already", never a start over; anything else isn't whole. The control flow (the resume going straight to the finish, §13.24) isn't run by them; on the phone the kill is hard to time (~0.2 s).

**21. A finish whose file isn't whole.** Before, the engine deleted the file and the markers and failed, so the app started over. **Patch R:** each range's marker is the count of bytes it wrote and never leads them, so a range whose marker falls short of its size (`InPlaceFinish.shortRanges`) is set back to failed with its marker as resume data, the chunk list is posted, and the run fails as a connection error, a passing failure: the app continues it (a parent that was resumed gets the engine's own retries first, 2 s later), and those ranges go on from their bytes, the file kept. Only when every marker is full but the file disagrees (changed or deleted outside the app) are the file and markers deleted, as before.

**Proven so far:** JVM (`FinishTest`, 11): a single-part file's whole MD5; a multipart file's missing part hashed and the ranges' kept; every part known reads nothing; no MD5 for an unknown ETag, a wrong size, past the limit, or a stop mid-read; the finish's three steps; which ranges continue. `file_check_test.dart`: the engine's whole MD5 verifies and reads nothing, a wrong one fails, one for another size isn't used. `fvm flutter analyze` clean, `fvm flutter test` 1664 passed. **On the phone (2026-12-12, OnePlus CPH2423, release APK):** "The Get Out" 720p (649 MB, a plain-MD5 ETag), downloaded in 4 ranges with the app in the background from the start: in 70 s, renamed, then `0 from the ranges, 1 hashed at the finish in 2862 ms` (~227 MB/s), `the app's verdict after 100 ms` (the app read nothing), and "Downloaded · 649 MB". ColorOS never froze the app (`cannot transition from R to M, importance=traffic` throughout). Left: the same with Wi-Fi going quiet before the finish, and a multipart file with a part left out (a range that couldn't hash in order).

**18. A Pause while the system stops the run (patch S).** Reproduced on the phone: `cmd jobscheduler timeout io.github.sharon_xa.cinemakom` stops the download's job (`stopped by the system: keeping its chunks`), and a Pause tapped in the same instant reached the engine, whose run, canceled by the stop, took the base `handlePause`: a failure ("paused but cannot resume", a parent has no file of its own). The engine's retry resumed it 2 s later; the app heard no paused for 15 s, set the row Paused anyway (`pauseUnconfirmed`), and the 4 ranges downloaded under it for 39 s until a reconcile (`the pause not taken yet, asking again`) paused them. With patch S the parent pauses its ranges and says paused: on the phone, `paused while the system stopped it` 0.4 s after the stop, the row Paused at once, nothing resumed, and Resume went on from exactly the paused bytes (1,202,827,649).

**19. "Download paused" beside the result.** On the phone: Clayface 720p (713 MB) paused at 18% ("Download paused · 18%"), resumed, the app put in the background; at the verdict the app had one notification, "Downloaded · 713 MB · Movies/Cinemakom" (and the check again read nothing: `md5, hashed by the engine`).

**Seen along the way, not fixed:** after a system stop the row says "Stopped: no connection" (the stop counts as a network failure), true when the job's network constraint stopped it but not after a timeout; and with the app in the background the app's own continue 5 s later fails (no network for a background app without a job: `Failed host lookup`), so a stop that isn't about the network waits for the app to be opened or for a network change.

### 13.28 A stop by Android in the background continues through the engine *(2026-12-12)*

From `docs/DOWNLOADS_TODO.md` item 23, found while reproducing item 18 (§13.27).

**What was wrong.** When Android stops a download's job (`Task was stopped by the system`) with the network up, the app continues it 5 s later (`_scheduleSystemStopRetry`, §13.21). Every continue first fetches a fresh link from the API and probes the CDN, from the app's own process. With the app in the background and no job of its own running, Android gives the app no network: on the phone the fetch failed (`Failed host lookup: 'cinemana.shabakaty.com'`) though Wi-Fi was fine, the row went to a slow retry, and the download waited ~80 s, until the app was opened. Most real stops are the job's network going (then a network change continues it), but a timeout, a quota or the battery saver in the background left the download stopped until the app came to the front. The row meanwhile said "Stopped: no connection".

**The fix.** An automatic continue whose fresh link can't be had while the device is online (`_online`) hands the resume to the engine with the link the task has (`Downloader.resume(id, null)`, `_resumeInEngine`): the engine's new run refreshes the link itself before it starts (`refreshSignedUrl`, the `onAuth` hook, on the same node), inside its job, which has network, and asks for the same file (`If-Match`, a 412 ends it as a changed file, as before). From the background Android refuses a user-initiated job, so the engine falls back to WorkManager (the 9-minute limit pauses and resumes it as usual). A download with no bytes or no resume data fails as before. A user's tap (the app in front, its network working) keeps the app's own fetch and probe. The row of a stop by Android says "Stopped by Android" (`Download.stoppedBySystem`, `downloadProblemText`), not "no connection"; a stop for the network still becomes "waiting for the connection" when the app hears the network go.

**Proven.** Tests: "a stop by the system in the background: no fresh link from the app, so the engine continues with the link it has" (resumed with no link, queued, its 400 bytes kept, not enqueued again) and "no fresh link and nothing to continue from: fails as before". On the phone (release APK): Get Out 1080p (1.4 GB, 32 MiB × 45 parts) in the background, `cmd jobscheduler timeout` at 229 MB: `stopped by the system -> continuing in 5 s`, the app's fetch failed (`Failed host lookup`), `failed -> queued (resume, no link from here: the engine refreshes it)`, running again 6 s after the stop (WorkManager, the link refreshed by `onAuth`), and at 03:03:27 verified (`45 hashed while downloading, read 0`) and "Downloaded · 1.4 GB", the app never opened.

**Seen, left as it is:** a new parallel parent gets no engine retries (`ParallelDownloadTask` sets `retriesRemaining = 0`: its ranges retry), but `BackgroundFileDownloader.resume` gives a resumed one 10. Since patch S a Pause during a stop no longer turns into one of those retries; the rest of the difference is harmless (the app handles a parent's passing failure either way).

### 13.29 An app update mid-download started it over (patch T) *(2026-12-12)*

Found by the test plan's P-18 on the phone. `adb install -r` 17 s into **Medium** (268 MB in its ranges): the update kills the app, and JobScheduler keeps a job across an update. On the next start it ran the parent's UIDT job again with the extras of its first run, which carry no resume data: `Starting task with taskId 4328`, four new ranges, the old ranges' WorkManager re-runs skipped (patch N). The download started over without a word (the row never said "Started over") and verified, but the saved bytes were lost. A force-stop doesn't do it (P-9): JobScheduler drops a force-stopped app's jobs.

**Patch T.** As patch N skips WorkManager's re-runs of a parent, a JobScheduler re-run of one is skipped: every UIDT job gets a new token in its extras when it's scheduled, the token of a task's run that started is kept, and a run whose token started already is the same job run again, never a new enqueue (a resume, a Retry, a new download each schedule a new job). The app continues it from its ranges on its next start, as after a kill. JVM tests in `UidtReRunTest`.

**On the phone:** S01E03 1080p, the install 18 s in (304 MiB in the ranges), the app opened: `Skipping JobScheduler re-run of taskId 4330: the app continues it from its chunks`, `running -> queued -> running bytes=288103136`, every range `Resuming`, verified 30 s later. As after a kill, the download waits for the app to be opened.

### 13.30 The notification's Pause and Resume of a download in ranges (patch U) *(2026-12-12)*

Found by the test plan's P-11. The running download's notification had only **Cancel**: the engine adds **Pause** when the run says it can resume (`taskCanResume`), which a download on one connection does once the server says it serves ranges, but a parent in ranges never did. And a notification's **Resume** (on "Download paused", after a Pause from the app) did nothing: it resumes from resume data the native side keeps (`localResumeData`), while a parent's resume data (its ranges' list) is the Dart side's, and only the Dart side resumes the ranges (`resumeChunkTasks`).

**Patch U.** The parent says it can resume once its ranges are made (the probe's 206) and on a resume, so its notification gets Pause. A notification's Resume of a `ParallelDownloadTask` is posted to the Dart side (`resumeFromNotification`), which resumes it as the app's own resume does; with no Flutter side to post to (the process started for the tap alone) it's logged, and the app's Resume does it.

**On the phone:** Friends S01E05 1080p in the background: Pause on the notification → "Download paused · 51%" and the row Paused 8 s later (`running -> paused (outside the app, engine paused)`, rule 4); Resume on it → `paused -> queued -> running` from the same bytes, every range `Resuming`, verified, and "Downloaded · 675 MB" replaced "Download paused".

### 13.31 The download speed setting (patch V) *(2026-12-12, the owner)*

The CDN gives a connection about 4 MB/s (API.md §3), so the number of ranges sets the speed on a fast line. The owner asked for the user to choose, without regressions (decision 19).

| Choice | Ranges | MB/s on the PC (API.md §3) |
|---|---|---|
| Light | 2 | 8–10 |
| Standard (default) | 4 | 19–21 |
| Fast | 6 | not measured (8 gave 26–28) |

- **Not 1:** one connection is another path in the engine: two downloads at a time, not written in place, nothing hashed while downloading.
- **Not over 6:** each range is an Android job, and the download itself can be one more. Android runs 8 regular jobs an app (`dumpsys jobscheduler` on the OnePlus: `pkg_concurrency_limit_regular=8`), so 8 ranges could wait for each other.
- **Not on the TV:** it tops out at 11–12 MB/s with 4 (T-5).

**How it stays safe.** The number belongs to the download (`DownloadJob.ranges`), read from the setting as the download starts (`DownloadsRepository._ranges`); the engine's own state never changes. A download already there (running, paused, queued, killed) goes on from the range list it was made with; only one that starts over from 0 gets the new number. `--dart-define=CINEMAKOM_DOWNLOAD_RANGES` wins over the setting. The cleanup of partial files allows for 6 a download (`tempFilesPerDownload`), not for the current choice: one started at 6 may be waiting while the setting says 2.

**Patch V.** Ranges hash while downloading only when the file has at least as many parts as ranges (§13.25). With 6, a file of 4 or 5 parts (4–5 GiB in 1 GiB parts) would have lost that, so over 4 ranges a file never gets more ranges than its parts, down to 4 (`InPlaceTarget.rangesFor`). 2 and 4 ranges split as before.

**Proven so far:** tests: the setting's default, saving and bad values; a download started at 6 keeps its ranges through a change to 2, a pause and a resume, and the next one gets 2; the engine's task gets the job's ranges and stays on one connection when the engine does; the cleanup's number; the Settings row; `PartHasherTest` for patch V. 

**On the phone** *(2026-12-12, 04:18–04:50, 5 GHz, test plan P-27)*: 12–25 s of each run at full speed.

| MB/s | Light (2) | Standard (4) | Fast (6) |
|---|---|---|---|
| Arthur Christmas 1080p (2.4 GB) | 26.8, 26.1 | 29.5, 27.8 | 28.2, 28.8 |
| Friends S1E8 1080p (702 MB) | 27.9 | 29.2 | 30.0 |

- **Fast wasn't faster than Standard**, and Light was only 5–10% slower: the CDN gave each connection up to 14 MB/s, not its usual ~4 (API.md §3), and something shared stopped at ~29. 6 can only help while the cap per connection is there; not measured on the phone.
- **The Wi-Fi band mattered more:** on 2.4 GHz (20 MHz wide, a 146–243 Mbps link) 4 ranges got 10–19 MB/s earlier the same night.
- **Recovery holds at 2 and 6:** a film at 6 kept its 6 ranges when the setting went to Light while it ran, and after a force-stop all 6 resumed from 1.25 GB; the episode queued behind it ran with 2. Light force-stopped 3 s in resumed its 2 ranges. A pause and resume at 2 and at 6 went on from the bytes. All verified, nothing read, no range file left, no crash.
- Found on the way, at any number of ranges: `docs/DOWNLOADS_TODO.md` items 24 and 25 (§13.32).
- The owner keeps all three choices. The row in Settings shows the name only ("Standard"); the choices say how many connections.

### 13.32 Pausing a waiting or a finishing download, and a resume behind another (patch W) *(2026-12-12)*

Three faults, all seen on the phone (`docs/DOWNLOADS_TODO.md` items 24–26):

1. **A Pause on a waiting download took 15 s.** Android's engine answered yes for a task still in the holding queue, so the app waited for a `paused` that never came, its other controls behind it. It answers no now, as desktop does, and the app stops the task itself (decision 15: its bytes stay).
2. **A resume behind another download didn't wait.** The parent waited in the holding queue, but Dart resumed its ranges at once (a range holds no slot, patch 2). They ran beside the other download, against rule 11, and ended with no parent to hear it: when its turn came the parent waited for good, and so did the queue. Dart now asks first (`rangesWait`), and the parent's run asks for its ranges when it starts (`resumeChunks`).
3. **A Pause as the last range ended** could win over the finish: "Paused" with the file whole. With every range done the run now ends as its finish says.

**On the phone** (Friends 1080p, 5 GHz): E08 paused at 248 MB, E09 and E10 started, E08 resumed: 4 ranges at a time, E08's untouched until E09 was done, then finished from its bytes. E10 and E08 paused and resumed while they waited: the row said so within 0.1 s. The stuck download that the old build left finished when the new one opened, nothing downloaded again. A Pause at 702,393,724 of 702,393,724 bytes went `paused -> checking -> complete` in 34 ms; there the finish had already answered.

**The exact instant** *(the same day)*: `integration_test/downloads_cdn_test.dart` 10 sweeps a Pause over a download's last 600 ms in 15 ms steps. On the phone (the Dev app, the stand-in through `adb reverse`): 41 pauses, 28 of them met by the new check ("finishing instead of pausing"), 35 ended Downloaded and 6 Paused and continued, every file's MD5 right; the old runner fails it at once ("Paused, the file whole"). It found one more: the finish could say "complete" while the app's `pause` was still looking the task up, so nothing was left to answer it and the Pause took 15 s. `BackgroundFileDownloader.pause` now listens before it asks, and doesn't wait for a run that has ended.

### 13.33 A Pause before the engine knows its ranges (patch X) *(2026-12-12)*

Found while trying for §13.32's last instant. A run learns its ranges from the server's first answer, or on a resume from the saved list. A Pause before that saved an empty list: on Android every later resume failed at once ("List is empty") and the row went back to Paused; on desktop the finish joined nothing and the check said **damaged**. On a weak connection that answer takes seconds, so a quick change of mind was enough.

**Now** the Pause waits for the list: the ranges are saved and none starts. With no answer at all (the request failed) the run says paused with nothing saved, and Resume starts it. An empty list left by an older build starts over (`BackgroundFileDownloader.resume`, `determineIfResume`).

**Proven:** `integration_test/downloads_cdn_test.dart` 9, on the stand-in answering 300 ms late (`?answerAfter=`): a Pause 0–500 ms after the start and again after the Resume, then to the end; it fails on the old engine. On the phone: 15 times Resume then Pause, 0.05–1 s apart, each kept its bytes, and the download finished verified. The same test passes on the phone, where 4 pauses came before a new download's ranges started.

### 13.34 A title without subtitles couldn't download on Android (patch Y) *(2026-12-12)*

Found by §13.33's test on the phone: every range failed with a file error, again and again. Since patch O the ranges write straight into the title's folder, and nothing in the engine made it: it was there only because the app saves the subtitles beside the video. So a title with no Arabic or English subtitles (or whose subtitles couldn't be fetched) never downloaded, and with subtitles the first try could fail when the ranges were quicker. Never released: v2.0.0 doesn't write in place.

**Now** a range that starts a download makes the folder; one that resumes doesn't (there it's gone with the bytes). JVM test `aFreshRangeMakesTheMissingFolder`; the stand-in's videos have no subtitles, so tests 3–10 on the phone cover it.

### 13.35 A series' "Downloaded" notifications are one group (patch Z) *(2026-12-12, the owner)*

A season left one card per episode in the shade: the app's notifications after the check (decision 17) had no group, so Android stacked nine cards that differed in one number.

**Now** the finished episodes of one series are one Android group, which shows as a single card and opens to its episodes (`Downloader.showVerdict`'s `group`, `VerdictGroup` in our engine copy). Android draws a group only with a summary notification: it's posted with the first episode and removed with the last (deleting a download takes its notification away). A film, the running download and a damaged file stay on their own: the last two have something to do.

**Proven:** `test/data/downloads_repository_test.dart` (which ones are grouped), JVM test `VerdictGroupTest` (when the group ends). On the phone (ColorOS, a throwaway Dev app posting them): four episodes are one card with a "4", a single episode looks as before, removing one leaves "3", and nine removed at once (Delete all) left nothing, five times over. The first version left an empty card there: Android still lists a notification for a moment after its removal, so each saw the others.

Found on the way: in debug and profile builds the removal of a verdict (patch H) failed on an assert, because it built a config with no notification. Release builds skip asserts, so there it worked.
