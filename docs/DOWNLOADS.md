# Downloads

> **Status (2026-12-13):** everything is built. Phase 1 (reliability, D0–D6) and Phase 2 (faster and verified, F0–F5) are done; what's left is **F6, the proof on every platform**, in `docs/DOWNLOADS_TEST_PLAN.md`: Linux waits for the owner's reboot check and sign-off, the phone for one download over 6 hours and the sign-off, the TV for the new release and its sign-off, Windows hasn't started. What is still open is in §12.
>
> **Read this before touching `lib/core/downloads`, `downloads_repository.dart`, `downloads_janitor.dart`, `download_store.dart`, the Downloads screens or our copy of background_downloader.**
>
> **Never renumber** the sections, rules, decisions, points or faults here: about 200 comments in the code and `third_party/README.md` cite them. Condensed 2026-12-12; the full measurements and test logs are in git (`git show ed42bfa:docs/DOWNLOADS.md`, and `…:docs/DOWNLOADS_TODO.md`, since deleted).

The goal: **a download the user starts always finishes**, whether the app is open, in the background or killed, and whatever happens to the network. When it can't finish, the app says why, shows how much is saved, and continues from there. A file is called finished only when it's proven right. The app never leaves stray files behind, and the finished video is the user's: they can see it in their file manager and do what they like with it.

**How a download runs, in short:**
1. The app gets a fresh signed URL and asks the CDN for one byte (`ApiClient.probeStream`): the node that serves the file, its size and its ETag (§13.7).
2. background_downloader, our patched copy, fetches it in 4 ranges (2 or 6 if the user picks), one download at a time (§13.10, §13.31). Every request carries `If-Match`.
3. On Android the ranges write into one file at their own offsets and hash the parts as they go (§13.24, §13.25); on desktop each range has its own file and they are joined by appending (§13.10).
4. The finished file is checked against the server's checksum (`checking`), and only then is it `complete` (§13.9).

## 1. What the owner saw (2026-11-21, OnePlus CPH2423, Android 15, release APK)

1. "Paused" while data was still arriving.
2. A notification with only the title and a bar.
3. "Stopped: no connection" on working Wi-Fi, and Retry couldn't continue it.
4. "Paused · 1 MB of 27 GB" after 3.6 GB had downloaded.
5. 11.5 GB of storage used by one 3.6 GB partial download: every failure left its file behind.
6. The wishes: a well-maintained library rather than our own engine, and videos the user can see in their file manager.

## 2. Decisions

| # | Decision | Why |
|---|---|---|
| 1 | **Keep background_downloader** and fix how we configure and wrap it. | The most complete Flutter download library (§11). The bugs of §1 were in our setup. |
| 2 | **Every Android download runs as a foreground service** (`Config.runInForeground: always`). | Removes the 9-minute and 2-minute background limits (§3.1). |
| 3 | **Finished files go to the public `Movies/Cinemakom` on Android.** | File managers, players and the gallery see them, and they stay after an uninstall. |
| 4 | **Progress is saved in the database**, not only in memory. | A stopped download always shows how much is saved. |
| 5 | **The app cleans up after the engine**: stray temp files, half-written videos, empty folders. | The library requires it with `useCacheDir: never` (§3.3). |
| 6 | **Retry continues from the partial file** whenever one exists, and says so when it must start over. | |
| 7 | **The state shown is the engine's real state**, checked again whenever the app comes to the front. | |
| 8 | Any network (no Wi-Fi-only setting), quality asked each time, subtitles saved beside the video. | |
| 9 | **At most 4 connections in total** *(2026-12-07)*, for one download at a time; the others wait. | One connection gets about 4 MB/s, four about 20 (API.md §3, *Speed*); 8 would load the user's line too much. Raised to 6 for who picks Fast (19). |
| 10 | **Split files by patching background_downloader's `ParallelDownloadTask`** *(2026-12-08)*. | One task, one notification and one progress per download, so §4 and §5 still hold (§13.3). |
| 11 | **A damaged file is never downloaded again by itself** *(2026-12-08)*: it shows "Damaged" with Download again. | The user decides about their data; a server fault can't use it up over and over. |
| 12 | **Every finished file is verified** against its checksum *(2026-12-08)*, whatever its size (§13.2 rule 12). | No file is called finished without proof. |
| 13 | **Downloads can be hidden from the gallery** on Android phones and tablets *(2026-12-08)*, shown by default (§5.6a). Not on the TV or computers. | A downloaded series fills the gallery and every picker; an update mustn't hide what people expect to find. |
| 14 | **On Android 11+, hiding asks for that one folder** through Android's folder screen *(2026-12-08)*, not for "All files access". | The smallest permission that works; the other is a scary prompt that Google Play restricts. |
| 15 | **Pausing never throws away saved bytes** *(2026-12-09)*, also between two of the engine's tries (§13.14). | With a 16 GB film that's too much to lose to one tap. |
| 16 | **One download at a time, in 4 ranges, on every platform** *(2026-12-09)*. `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=1` brings one connection back (two downloads at a time) for a test. | The owner wants it fast everywhere. A failure in ranges is a bug to fix, not a reason to go back to 1. |
| 17 | **"Downloaded" is said only for a verified file** *(2026-12-09)*: on Android the engine's own "complete" notification is held back, and the app posts "Downloaded" or "Damaged" after its check (§13.14). | The engine said "Downloaded" before the check, and kept saying it when the file then failed. |
| 18 | **A damaged row's button shows a download arrow** *(2026-12-09)*, not Retry's ↻ (the TV shows the words). | Download again fetches the file from 0. |
| 19 | **The user can pick the download speed** *(2026-12-12)*: Settings → Downloads → Download speed: Light (2), Standard (4, the default), Fast (6), on phones, tablets and desktop. | Internet plans differ a lot. Why never 1 and never over 6: §13.31. |
| 20 | **A Windows PC stays awake while a download runs** *(2026-12-12)*: it doesn't sleep by itself, the screen may still turn off (§13.51). Not while downloads are paused, waiting or finished. | Left alone, the PC slept after its idle time and the download stopped until someone woke it. |
| 21 | **Range files are hidden in Explorer on Windows** *(2026-12-12)*, as `.partial` is (§13.49). | A dot hides them on Linux only; beside the finished videos they looked like broken ones. |

## 3. What was wrong at the start (root causes)

Fixed, but they explain the rules of §4 and what the library does underneath.

### 3.1 Android stops long background downloads after a time limit

- `TransferHint.userInitiated` runs a task as a **UIDT job** (user-initiated data transfer, Android 14+), which has no time limit. Android may refuse it while the app is in the background, which is where the holding queue and every re-enqueue start tasks.
- Refused, the task runs under **WorkManager**: 2 minutes when expedited (priority 0), 9 minutes otherwise (`TaskRunner.kt`).
- On the timeout the engine saves the partial file, re-enqueues the task 1 s later and **reports `paused`** while the next run is already downloading. If the re-enqueue fails, the task fails with "Task timed out" and no HTTP code, which read as "no connection".

### 3.2 Our state handling made it worse

Progress was ignored while a row was `paused` or `failed`; it lived only in memory; the engine's state was read only at startup; any failure without an HTTP code was "network"; and a final `failed` **clears the library's resume data** (`processStatusUpdate` → `_clearPauseResumeInfo`, no opt-out), so Retry started from zero. A task waiting in the holding queue can't be paused: the engine's `pause` returns `false`.

### 3.3 Temp files are never deleted by the engine

With `useCacheDir: never` (right for multi-GB files) the library leaves cleaning up stray temp files to the app. After a final failure nothing refers to the partial file any more, and `cancelTaskWithId` deletes only the temp files of *paused* tasks with resume data.

### 3.4 Finishing copied the whole file

The app's internal storage and shared storage are different mounts, so `Files.move` fails with EXDEV and the library **copies**: twice the space, minutes, and a half-written video if it's interrupted. §13.24 removes the last of these copies.

### 3.5 The notification

One global configuration with only the title; §5.9 replaced it.

### 3.6 Checked (2026-11-21, D0)

The Odyssey (2026, `3156005`) at 4K really is 28,611,233,360 bytes. The WorkManager fallback was confirmed with `dumpsys jobscheduler`. The notification's buttons are localized through the string resources `bg_downloader_pause` / `_resume` / `_cancel` (`values`, `values-ar`).

### 3.7 A failed finishing copy starts the whole file over *(2026-11-26, not fixed)*

On desktop, on one connection, the engine copies the temp file into place (`download_isolate.dart`, `copySync`). If that throws, the task fails **with resume data for a temp file that is already complete**; the retry asks past the end, is refused, and starts from 0, up to 10 times. It looks like `running -> queued` at 99%, and the error is only in the library's own log. A user could hit it when the destination stops being writable or the disk fills up near the end: rare, since the temp file sits in the destination's `.partial` folder. **Fixed in §13.56.**

## 4. The rules (what must always be true)

These are the contract, each with a test (§9). Rules 11–16 are in §13.2.

1. **One download = one row = at most one engine task = at most one partial file** (in ranges: one per range). A new attempt removes the old task, its resume data and its temp files first.
2. **The shown state follows the engine, except for what the user decided.** Progress arriving means *downloading*, unless the user pressed Pause. Only the user, or a final failure, makes a download stop.
3. **Saved progress is never lost**, and every state shows it ("Paused · 3.6 of 27 GB").
4. **A `paused` the app didn't ask for is not a pause yet.** It's shown as *downloading*, and a guard asks the engine again after 8 s: still paused means the notification's Pause (the user's, resumable); unknown to the engine means *interrupted*. **The last percent is watched the same way:** from 99% on, 8 quiet seconds make the guard ask for status updates the engine couldn't hand over (`sync()`, the library's `resumeFromBackground`), then its state, every 8 s while it's still moving the file. *(On the TCL a movie stayed at 99%: its `complete` was kept on the native side.)*
5. **Retry continues from the partial file** if it's valid, with a fresh signed URL. Starting over only happens when the server refuses the range or the file changed, and the UI then says "Started over".
6. **Every failure has its real reason**: no connection, link expired, not available, storage full, can't write, interrupted, server error.
7. **Nothing is left behind.** After a delete, a cancel, a final failure, a quality change or a finish, the only files left are the finished video and its subtitles.
8. **The finished file belongs to the user.** If they move, rename or delete it outside the app, the app notices, offers *Download again* or *Remove*, and never crashes or plays nothing.
9. **The app re-checks** at startup, when it comes to the front, and when Downloads opens.
10. **Free space is checked for the whole job** before it starts, including a copy when finishing needs one.

## 5. Design

### 5.1 Engine configuration (`background_file_downloader.dart`)

| Setting | Value |
|---|---|
| `Config.runInForeground` | `always` (Android): a foreground service with no time limit, also when UIDT is refused |
| Manifest | `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `androidx.work.impl.foreground.SystemForegroundService` with `foregroundServiceType="dataSync"`, and `UIDTJobService` |
| `transferHints` | `userInitiated`, `largeFile` (allows pause) |
| `Config.holdingQueue` | 1 in ranges (the ranges themselves hold no slot), 2 on one connection |
| `retries` | 10, the maximum, 2 s to 512 s apart (about 17 minutes), each from the partial file, all given back after progress (§13.46); none for an answer a retry can't change (§13.7) |
| `useCacheDir` | `never` |
| `Config.tempFilePath` | `.partial` on the destination's storage (§5.6) |
| `checkAvailableSpace` | a 500 MB reserve, Android only; the app's own check runs on every platform (rule 10, §13.23 fault 2) |
| Notification | per task (`configureNotificationForTask`, §5.9) |

### 5.2 States and who may change them

`queued`, `running`, `paused`, `checking` (downloaded, its file being checked), `failed` and `complete`, plus the fields `pausedByUser` and `startedOver`.

| Event | From | To |
|---|---|---|
| User taps Download | none, `failed` | `queued` |
| Engine `enqueued` / `waitingToRetry` | `queued`, `running` | `queued` (keeps the saved bytes) |
| Engine `running`, or **any progress** | `queued`, `running`, `paused` with `pausedByUser = false` | `running` |
| Engine `running`, or progress **past the saved bytes** | `paused` by the user, `failed` | `running` (resumed from the notification, or rescheduled), except within 3 s of the app's own pause, while the engine stops |
| Engine `queued` (same 3 s exception) | `paused` by the user, `failed` | `queued` |
| Engine `paused`, and the user asked | any active | `paused`, `pausedByUser = true` |
| Engine `paused`, and the app didn't ask | `running` | stays `running`; starts the 8 s guard (rule 4) |
| Guard fires with no progress | `running` | asks the engine. Running or queued: stays. Paused: `paused`, `pausedByUser = true`. Unknown: `failed` (`interrupted`) |
| User taps Pause on a task the engine can't pause (holding queue, between retries) | `queued`, `running` | `Downloader.stop` keeps its resume data and cancels it: `paused`, `pausedByUser = true` (decision 15) |
| The engine hasn't taken the app's Pause yet (`pauseUnconfirmed`) | `paused` | stays `paused`; the reconcile asks the engine again (§13.26) |
| No network (§5.5) | `running` | engine pause, `paused`, `pausedByUser = false`, "Waiting for connection". `queued` rows are left to the engine |
| Network back, or Cinemana back (§13.47) | `paused` with `pausedByUser = false` | resumed with a fresh URL |
| Engine `complete` | any but `complete` | `checking`: the file is read on its own isolate, outside `_serial` |
| The check: verified, or nothing to check against | `checking` | `complete`, `checked` = `verified` or `unverifiable` |
| The check: damaged | `checking` | `failed` (`damaged`), the file deleted; nothing until the user's Download again, from 0 (decision 11) |
| Any engine event, Pause or Resume | `checking`, `complete` | ignored: the engine is done with the file |
| Reconcile (the app stopped mid-check) | `checking` | the check starts again |
| Engine `failed` (final) | any active | `failed` with a reason (§5.5), or "Waiting for connection" when the network went (§13.21) or Cinemana can't be reached on it (§13.47) |
| Engine `canceled`, within 30 s of the app's own cancel | | ignored |
| Any other `canceled` (the notification's Cancel), when the engine no longer has the task | any active | removed like an in-app cancel |
| User deletes | any | row and files removed, the engine's record dropped (§13.23 fault 5); its video open in another program (Windows): nothing changes (§13.52) |

Engine events, user actions, reconcile and cleanup run one at a time (`_serial`).

### 5.3 Saved progress (drift schema 4–6)

On `downloads`: `downloadedBytes` (written at most every 2 s, and on every pause or failure), `pausedByUser`, `startedOver` (shown once, cleared by the next progress), `problemDetail` (the engine's own words, for Details; never parsed), `updatedAt`, `contentUri` (unused, §12), and since Phase 2 `etag` (schema 5), `md5Checksum` (the `x-amz-meta-md5chksum` header) and `checked` (schema 6; `checked` is `null` for files finished before F2, which aren't checked again).

Speed and time left stay in memory (`watchProgress`). The bar and bytes come from the row when there are no live numbers. **The engine's 0% is no measure:** each run that isn't a resume reports 0% before a byte arrives, while the partial file is still there, so once bytes are saved that 0% is ignored.

### 5.4 Re-checking the engine (`_reconcile`)

At startup, on `AppLifecycleState.resumed` and when Downloads opens, through `_serial`, at most once every 5 s.
- It reads every task the engine knows (`database.allRecords()` and `allTasks()`, which includes the holding queue **and paused tasks**: an existing `paused` record is never overwritten as queued) and fixes each row by §5.2.
- **A row the engine doesn't know** waits 6 s first: the library reschedules killed tasks 5 s after the start. Still unknown, it's `failed` (`interrupted`), and Retry continues from a valid partial file.
- A file already whole on disk is completed only when its size is known and equal.
- **A finished row whose file is missing** is shown as "File removed": still `complete`, plus a failed file check.
- Then the sweep (§5.7).

### 5.5 Failures and Retry

| Engine says | Reason shown | Automatic action |
|---|---|---|
| `TaskConnectionException`, a socket error, a silent or cut connection | **No connection** | The library retries from its bytes. With no network, or one Cinemana doesn't answer on (§13.47): "Waiting for connection" |
| "Task timed out" | **Interrupted** | Retries once |
| Stopped by the system, the network up | **Stopped by Android** | Continues in 5 s (§13.21, §13.28) |
| HTTP 401/403 | **Link expired** | A fresh URL and resume, once |
| HTTP 404/410, no stream, or `503` from every node | **Not available** | none, never retried |
| HTTP 412 (the file changed), 416 | **Started over** | Deletes the partial file and starts from 0 with the new ETag; a second 412 in a row fails |
| HTTP 503 | **Server error** | Probes again and continues on another node (§13.7) |
| Other HTTP 5xx | **Server error** | Backoff, 3 times |
| `TaskFileSystemException` with "space" | **Storage full** | none; shows how much is needed |
| Other file errors | **Can't save the file** | none |
| Anything else | **Something went wrong** + Details | none |

**Nothing in the queue waits on the network or the user.** `_serial` carries every event and control, so anything slow happens outside it: a resume fetches in `_resumeNow` and only applies its result in the queue, if the row is still what it was for (a Pause or Delete in the meantime wins). Resumes of one download run one after another (`_oneAtATime`); automatic ones are never awaited inside the queue (`_resumeLater`). Subtitles join the row when they arrive, and permission dialogs are asked before the queue.

**Retry** (`_resumeNow` / `_applyResume`): a fresh URL and probe; if the saved quality is gone, ask the user before switching (it means starting over); if the engine has resume data (`taskCanResume`), resume; otherwise cancel the old task, delete its files (rule 1) and enqueue from 0, marked `startedOver`.

How saved bytes survive trouble:
1. **10 engine retries**, each from the partial file.
2. **No network means a pause, not a failure.** The repository pauses its running tasks (`pausedByUser = false`) and resumes them when the network returns; if a fresh URL can't be fetched yet it tries again after 5, 10, 20, 40 and 80 s, then (with the network up) every 2 minutes on desktop. "No network" on Android is `NET_CAPABILITY_INTERNET`, **not** `VALIDATED`: Google's probe fails on networks that reach the CDN fine (local ISP routing, VPNs). Changes are debounced 1.5 s (`MainActivity.kt`). On desktop: §13.23 fault 3.
3. **Only real failures become final:** storage, not available, link refused twice.
4. **A final failure no longer loses the partial file.** The engine clears its resume data just before it sends `failed`, so the app wraps the engine's storage (`PersistentStorage`) with an in-memory mirror, and `KeptResumeStore` (`kept_resume_store.dart`, a JSON file in app support) keeps it. Retry gives it back when the partial file is at least as long as the saved bytes. In ranges it keeps the list of ranges and each one's data (`keepRanges`, §13.12).
5. **Passing failures continue by themselves** (network, interrupted, server, link expired): after 2, 5, 10, 20, then every 30 minutes while the app runs (up to 12 times; progress resets the count), when the app comes to the front, and when the network returns; at most once a minute each. One that could only start over, with bytes saved, waits for the user.
6. **Every run gets a fresh URL.** Each task carries the library's `Auth` hook with a token that is always expired, so the native side calls `refreshSignedUrl` (a top-level entry point; on Android in a background isolate with its own `ApiClient`) before every run, on the task's own node (`download_url_refresh.dart`). Any problem keeps the old URL, and the 403 handling is the fallback. `Auth` is marked experimental in the library.
7. **The exception type isn't trusted alone.** On desktop a refused connection arrives as a `TaskFileSystemException` ("ClientException with SocketException …"), so network errors in the description count as connection errors (`BackgroundFileDownloader.statusFrom`).
8. **Android: a resume that fails before the server answers keeps its file** *(2026-12-07)*. The library's `prepResumeAfterFailure` decides from what only a response sets, so such a run deleted the partial file. Fixed in our copy: it posts back the resume data it started with (`third_party/README.md`).

### 5.6 Where files go, and finishing without a copy

| Platform | Partial files | Finished file |
|---|---|---|
| Android 11+ | `Android/data/<pkg>/files/.partial` (markers for downloads in ranges, whose bytes are already beside the destination, §13.24) | `/storage/emulated/0/Movies/Cinemakom/<Title>/…`, written by path (scoped storage lets an app create media files in `Movies/`), then indexed by MediaStore |
| Android 10 | same | same, with `requestLegacyExternalStorage` |
| Android 7–9 | same | same, after asking for `WRITE_EXTERNAL_STORAGE` (`Downloader.askForStorage`); refused: the app folder. Untested on a device |
| Linux, Windows | `<folder>/.partial` | `~/Videos/Cinemakom` (XDG) or the chosen folder |

- **Android 11+ refuses any file in `Movies/` whose extension isn't a video's** (EPERM), so a range file ends in the video's own extension (§13.16) and `.nomedia` needs a grant (§5.6a).
- `UriDownloadTask` (straight into MediaStore) isn't an option: Android can't resume it. The fallback if an OEM refuses writing by path is a MediaStore copy (`moveToSharedStorage`); never needed so far.
- **Names:** `<Title> (<Year>)/<Title> S01E02 1080p.mp4`, subtitles `….ar.srt` / `….en.srt` beside it. A name already taken, on disk or by another row (its file appears only at the end), gets ` (2)` (`uniqueFileStem`).
- **Phase 6 downloads** (`Android/data/<pkg>/files/Downloads`): finished ones move to `Movies/Cinemakom` at the first start, unfinished ones start over there.
- **After an uninstall** the files stay. A reinstall ignores them (no media permission) and writes `… (2).mp4`.

### 5.6a Hidden from the gallery (Android phones and tablets) *(2026-12-08, decisions 13 and 14)*

**Settings → Downloads → Gallery and video apps:** *Show downloads* (the default) or *Hide downloads*. Phones and tablets only (`isTouchMobile`).

**How:** an empty `.nomedia` in `Movies/Cinemakom` makes MediaStore give every file under it `media_type=0`, so galleries and pickers don't list them; a rescan right after (`NoMedia.rescan`) shows the change at once. File managers still list them, and so does a player set to ignore `.nomedia`.

**Who may write it:** Android 7–10: the app, by path. **Android 11+: not the app** (`Operation not permitted`), so it goes through the documents provider with the user's grant for the folder (`ACTION_OPEN_DOCUMENT_TREE`, kept with `takePersistableUriPermission`). A dialog first walks through Android's folder screen in three steps, with Android's own button words.

**Rules:**
- The setting is saved **only once the folder is as asked**. A refusal, another folder or a failure leaves it and says why, with Try again (`GalleryChange`, `gallery_flow.dart`).
- Hidden is checked again, without asking, at each start and before each finished download is indexed. Shown is applied only when the user changes the setting, so the app never deletes a `.nomedia` the user put there.
- On Android 11+ without the grant, Show asks for the folder too: the app may not see a `.nomedia` it didn't write. This is the reinstall case: Auto Backup brings the setting back (PLAN.md §8, item 6) but not the grant.
- One change at a time, in the order asked (`_galleryChain`); each is logged (`gallery hide: changed`, `… needs-access`, `… wrong-folder`).

**Checked on the phone** (release APK, Android 15): hide, show, a new download while hidden, play, Open with, the system picker, both languages. Not on a device: Android 7–10, a refused or wrong folder (tests cover both), a tablet.

### 5.7 Cleanup (`DownloadsJanitor`)

Runs after each reconcile, delete, cancel, final failure, quality change and before a restart (with its own row excluded).
1. **Temp files** (`com.bbflight.background_downloader*`, named after their task) in every folder the engine uses. One that the engine's resume data or the kept data names is kept **exactly**. The rest are matched by count and age: every running or queued row (it may be waiting to retry, or be the next one started natively), and every row the engine can resume, has as many slots as a download may have ranges (`Downloader.tempFilesPerDownload`, 6); the newest files fill them, and anything written in the last 2 minutes stays while a row is running or queued. Everything else is deleted.
2. **A failed download's leftover video**, at that row's own path, **only when its size is known and differs**; one of unknown size may be the whole film, so it stays. A row that can still continue keeps its subtitles, range files and folder.
3. **Subtitles** of a failed download whose video is gone, then its own folder if that left it empty.
4. **Range files** (`.chunk`) that no unfinished download that can continue owns, and the folder that leaves empty.

The posters saved with the downloads (§13.47) are cleaned in the same run (`SavedPosters.keepOnly`): only files in the app's own `posters` folder, and only those no row's poster names.

**Nothing else in a download folder is ever touched.** The folders are the user's (on desktop it can be `~/Videos` or the home folder): a video no row claims (renamed, from an earlier install), a finished video of any size, an unlisted subtitle and an empty folder no row owns always stay. Only the app-private Phase 6 folder is swept whole.

Each run logs what it removed. Deletes are asynchronous: removing a 28 GB file on the UI thread froze the app for 7 s.

**Storage line:** "Downloads use 27 GB · 120 GB free", counting partial files, not files the user removed.

### 5.8 Changes made outside the app

Checked at startup, on app resume, when Downloads opens and before playing (`playable()`). A missing video shows "File removed" with **Download again** (same quality and place) and **Remove**. Missing subtitles are fetched again when online. Deleting in the app deletes the user's file, and the dialog says so.

### 5.9 The notification (Android)

Per task, in the app's language (`DownloadNotices`, from the ARB files). A tap opens Downloads.

| State | Body | Buttons |
|---|---|---|
| Downloading | `4K · 27 GB · {progress} · {networkSpeed} · {timeRemaining} left` | Pause, Cancel (in ranges since patch U, §13.30) |
| Paused | `Download paused · {progress}` | Resume, Cancel |
| Failed | "Download stopped"; the reason is in the app | none |
| Finished | `Downloaded · 27 GB · Movies/Cinemakom`, posted by the app after its check (decision 17). A series' episodes are one group (§13.35) | none |
| Damaged | `The file came out damaged · Download it again in Downloads` | none |

- The library has only `{progress}` in percent, no placeholder for a failure's reason, and no notification for a task waiting in the holding queue.
- Per-task texts live in the library's memory: `resume` sets them again after a restart.
- Desktop has no notification.

### 5.10 The Downloads screens (phone, desktop and TV)

- Each row shows its state with the saved bytes ("Downloading · 3.6 of 27 GB · 9.8 MB/s · 26 min left", "Waiting for connection · …", "Checking · 45%", "File removed"); the bar shows the saved fraction in every state, dimmed when not running.
- **A stopped row's button** (`RetryKind`, `download_flow.dart`): **Continue** when its bytes can be used, **Start over** ("Can't continue · it starts over") when they can't, **Try again** when nothing was saved, **Download again** for a damaged or removed file.
- **Details** (long press, right-click, "…" or the TV's panel): the reason, the engine's words, the quality, the path, and the size (a finished file) or the progress (an unfinished one).
- A finished file: **Show in folder** on desktop, **Open with…** on phones (`openFile`; Android has no standard "show in folder"). The TV has neither.
- **Go to movie** / **Go to series**, once per title: in a movie's menu, on a finished series' screen and row menu, and in an unfinished episode's menu.
- Every string is in both ARB files; mixed captions use `context.joinMeta`.

## 6. Code map

```
lib/core/downloads/
  downloader.dart                  # the interface: pause, stop, resume, showVerdict, forgetRecord, pauseUnconfirmed…
  background_file_downloader.dart  # the only file importing background_downloader: config §5.1, notifications, the URL refresh
  kept_resume_store.dart           # resume data that outlives a final failure §5.5
  file_check.dart                  # the checksum check on its own isolate §13.9
  connectivity_monitor.dart        # the network: Android's callbacks, desktop's route table §13.23
lib/core/network/
  api_client.dart                  # probeStream, contentLength
  cdn.dart                         # node URLs and their order §13.2 rule 14
lib/data/repositories/
  downloads_repository.dart        # state rules §5.2, retry §5.5, reconcile §5.4, the check
  downloads_janitor.dart           # cleanup §5.7
  download_store.dart              # the rows §5.3
  download_paths.dart              # folders and names §5.6, moving Phase 6 downloads
  download_url_refresh.dart        # what refreshSignedUrl does §5.5 point 6
lib/core/network/reachability.dart       # whether Cinemana answers §13.47, docs/OFFLINE.md
lib/core/storage/saved_posters.dart      # the downloads' posters §13.47
lib/core/platform/storage_space.dart     # free space, NoMediaFolder §5.6a
lib/features/downloads/                  # phone and desktop screens; download_flow.dart is shared with the TV
lib/features/settings/gallery_flow.dart  # Gallery and video apps §5.6a
lib/tv/…/tv_downloads*.dart              # the same states on the TV
android/app/…/NoMedia.kt, MainActivity.kt  # .nomedia, the network callbacks, free space
third_party/background_downloader/       # the engine; our patches A–AL are listed in third_party/README.md
```

## 7. Logging

Every state change, engine event and cleanup is one line through `logEvent('downloads', …)`: task ID, from → to, reason, bytes; kept on the device (Settings → Help → Activity log). A release build's logcat has only the engine's own lines (`BackgroundDownloader`, `TaskRunner`). A failure's text can hold a signed URL, so it goes through `ApiClient.scrubForLog`; nodes are logged by host only.

The URL refresh runs in the engine's isolate (desktop) or a background isolate (Android), whose `logEvent` reaches nothing: a release build's log shows no refreshes.

## 8. Milestones

**Phase 1** (D0 causes, D1 no time limits, D2 states and saved progress, D3 Retry that continues, D4 cleanup, D5 files in `Movies/Cinemakom`, D6 the notification) is done (PR #4). D7, its device proof, is part of F6. **Phase 2** is in §13.4.

## 9. Tests

**Unit and widget:**
- `test/data/downloads_repository_test.dart` (with `fake_downloader.dart`, `fake_file_check.dart`): the state table, every failure reason, Retry, reconcile, the queue never blocked, the network, the gallery, *F1: nodes, If-Match and files that changed*, *F2: every finished file is checked*.
- `downloads_janitor_test.dart` (a real temp folder), `download_paths_test.dart`, `database_migration_test.dart`, `download_ranges_switch_test.dart`.
- `test/core/downloads/`: `file_check_test` (the ETag kinds, eight damages, checksums made by Python), `engine_status_test`, `kept_resume_store_test`, `connectivity_monitor_test`; `test/network/api_client_test.dart` (`probeStream`).
- `test/features/downloads_test.dart`, `test/tv/tv_tabs_test.dart`: every row state in both languages.
- JVM tests of the Kotlin patches: `third_party/background_downloader/android/src/test`.

**Integration** (the real repository and engine; commands in AGENTS.md; run each in 4 ranges and with `CINEMAKOM_DOWNLOAD_RANGES=1` after a downloads change; isolate `XDG_*` and `TMPDIR`):

| Test | What it proves |
|---|---|
| `downloads_test` | Live: pause, resume, offline play, a dead connection, two downloads with one name, delete, the bar at 100% before the join, no made-up speeds |
| `downloads_recovery_test` | Live: a final failure, then Retry from its bytes; an expiring URL replaced |
| `downloads_cdn_test` | 1–2 live (a node's `503`, a cut through `tool/cut_proxy.py`); 3–12 on `tool/cdn_stand_in.py`: a cut, a changed file, a node down, every node down, the front down, a silent connection, a Pause before the first answer, a Pause as the last range ends, a Pause and Resume on dead connections and on ones that never answer |
| `downloads_verify_test` | One file of each ETag kind verifies; a damaged copy shows "Damaged" and Download again fetches it whole |
| `downloads_ranges_test` | One connection against 4 ranges, three pairs; ranges start together with `If-Match`; the second download waits |
| `tool/killed_download_test.sh [4\|1] [resumed]` | `SIGKILL` at 40% (`resumed`: after a pause and a resume, §13.53), then continued from each range's bytes |
| `tool/api_contract_check.dart` | The CDN's download contract still holds (§13.13) |

The speed test asks for 3× only in pairs whose one connection ran at the usual rate (7 MB/s or less), and 0.8× otherwise: the CDN sometimes gives one connection a burst of 8–13 MB/s.

## 10. Phone checklist

Replaced by `docs/DOWNLOADS_TEST_PLAN.md` §4. One check isn't in it: the first start after updating from a Phase 6 build (strays removed, finished downloads moved to `Movies/Cinemakom` and still playing).

## 11. Libraries considered *(2026-11-21)*

| Option | Verdict |
|---|---|
| **background_downloader** | **Keep.** Maintained, every platform we ship, headers, resume with a new URL, a native queue, foreground mode, notifications. |
| flutter_downloader | Android and iOS only, weaker pause and resume. |
| Android's DownloadManager | Robust, but no pause, no new URL on resume, a fixed notification, Android only. |
| Our own engine | What the owner wants to avoid. |

The rule was never to fork it; where the engine itself loses bytes (§5.5 point 8) or can't split files on this CDN (§13.3), we patch our copy. It stays on 9.6.8 until F6 is done: 9.7.0 moved the queue, the retries and the resume data into a native store, the code many patches change (`third_party/README.md`).

## 12. Risks and open questions

**Platform limits:**
- **Android 15 allows `dataSync` foreground services 6 hours a day** when WorkManager runs the download; a UIDT job has no such limit. A stopped run continues from its bytes when the app comes to the front or on a slow retry. Not seen yet (test plan P-25).
- **ColorOS kills or freezes the app.** Swiped away with battery saver on, it killed the process and its job together: the download waited, its bytes kept, until the app was opened (P-17). It freezes a background app about 20 s after its network goes quiet (§13.24).
- **ColorOS: the network gone while the app is in the background, the download waits until the app is opened** (2026-12-13, the phone, airplane mode for 2 minutes, twice). It freezes the app 5 s after its network goes. The network back, the jobs are ready but not started for a frozen app; thawed for 3 s after 10 minutes, the ranges failed with "Unable to resolve host" (a background app has no network, and Android refuses the foreground service). No byte is lost, and opened, it continues in under a second (§13.41). Meanwhile its notification stands still on the last speed. With the app in front it continues by itself, 4 s after the network. **With ColorOS's "Allow background activity" on for the app** (App info → Battery usage, off by default; it also puts the app on Android's battery whitelist) it continued by itself, the app still behind: twice out of twice, 6 s after the network came back, both files verified. ColorOS still freezes the app, but thaws it when the network returns. Off, Downloads suggests it after the first download that had to wait for the app (the owner's choice, §13.44).
- **An Android TV asleep stops downloads**, at once or within 3 minutes (Low Power Standby, §13.37): they continue when the TV is on and the app open again. A long film needs the TV on; its screen saver doesn't matter.
- **After the process is gone** (a kill, an update) a download in ranges waits for the app to be opened. A restart of the phone goes the same way (P-16, 2026-12-13).
- **`useExternalStorage` can't be switched back** once used. Never toggle it.
- **A deleted big film's space comes back minutes later** when the system's media indexing has the file open (the owner: left as it is).

**Known, not fixed:**
- §3.7: a finishing copy that fails starts over (desktop, one connection).
- Desktop: a range in its retry wait when the download is paused may not run again on resume; a 90 s watch works around it (§13.23 fault 4). With the CDN unreachable and the network up, the row shows a stale speed for those 90 s.
- The `.partial` folder is chosen when the app starts: after a change of download folder, new downloads keep partial files on the old disk until a restart, and finishing then copies across disks.
- Range files deleted by hand during a pause: the engine restarts those ranges itself, and the bar goes back with no "Started over".
- `downloads_repository_test` "progress, then complete: playable …" failed once on a busy machine (2026-12-12), then passed 4 of 4: probably too short a wait. Look at it if it fails again. "the free space is read again once a deleted file is gone" did the same on 2026-12-13 (once, on a busy machine, then passed every time).

- **Updating from v2.0.0 to 3.0.0 on Android** (2026-12-14, the phone, the public APK, Friends S1E6 1080p): a paused download continued from its 162.7 MB; one that was running at the update started over by itself, and v2's partial file was cleaned up. v2 saved no ETag, so both finished as "unverifiable"; compared by hand, both were the server's file.

**For the owner's review:**
- A season's waiting rows show in a jumbled order (newest added first, within milliseconds), while the queue runs them in order.
- A download that finishes with no Flutter side running is checked at the next start, so until then its notification just goes away.
- The slowest range sets the time: splitting what's left of it when another finishes would close that gap. Not planned.

**Not measured or seen on a device:** a weaker phone than the OnePlus (the per-block MD5 and the check); a finish whose network goes quiet just before it; a multipart file with a part the ranges couldn't hash; whether the ~4 MB/s cap per connection depends on the hour (API.md §3).

**Unused:** `Download.contentUri`, kept for the MediaStore fallback (§5.6).

## 13. Phase 2: faster and verified downloads *(2026-12-08 to 2026-12-12)*

Built on what the CDN allows (API.md §3, *Downloading video files*). **Every step must be shown working in practice**, not only in unit tests.

### 13.1 What the deep dive gave us

| Finding (API.md §3) | What it means here |
|---|---|
| One connection gets about 4 MB/s, 4 about 20 | Split into ranges |
| The ETag is the file's MD5 or an S3 multipart ETag (32 MiB or 1 GiB parts) | Every file can be checked, and a good file never fails |
| `If-Match` gets `412` when the file changed | A resume never glues two files together |
| A node's `503`: the same URL works on another node | Fail over |
| `503` from all six nodes: the file is gone | Fail at once, never retry |
| A stalled reader is cut with a clean end of file, or goes silent | A short body is a failure; every read has a timeout |
| URLs can have seconds left, and expired ones work unpredictably | A fresh URL before every run |
| The library's `ParallelDownloadTask` needs `HEAD` and `Accept-Ranges` | It needs patches |

### 13.2 The new rules

These add to §4.

11. **At most 4 connections at once (6 if the user picks Fast), for one download at a time.** The rest wait in the queue.
12. **A file is finished only when it's verified**: the checksum that applies to it matches (API.md §3, *The ETag is a checksum*):
    - no `-N` in the ETag: the file's MD5 is the ETag;
    - `x-amz-meta-md5chksum` sent: the file's MD5 is that header (base64);
    - otherwise the multipart ETag, with the part size its `-N` fits (32 MiB or 1 GiB).

    A mismatch is never shown as done. A file whose ETag fits no rule can't be checked: it's kept and recorded as unverified, never "Damaged".
13. **Every request carries `If-Match` with the ETag** the probe saw. A `412` means the file changed: start over and say so.
14. **A `503` tries another node** before it counts as a failure: the same path and query on the other `cndwN`, in a fixed order. Only `lib/core/network` builds these URLs. `503` from every node: the file is gone, "not available" at once, no retries.
15. **A short body or a silent connection is a failure to resume, never a finished file.**
16. **A URL's lifetime is never trusted**: a fresh one before every run and on every `403`. `MediaRepository.minStreamValidity` (6 h) is how fresh the API's answer should be, not a promise.

### 13.3 How a file is split (decision 10: A)

| | How | Verdict |
|---|---|---|
| **A** | Patch `ParallelDownloadTask` in our copy, Kotlin and Dart | **Chosen:** one parent task per download keeps §4 and §5 as they are. The cost: patches to re-apply on every library update |
| B | Our own split over 4 ordinary tasks | The fallback: only public API, but the repository must treat 4 tasks as one |
| C | Our own engine | Months of work |

### 13.4 Milestones

| | What | State |
|---|---|---|
| F0 | Prove the unknowns (a spike) | ✅ §13.6 |
| F1 | Safer: `If-Match`, short bodies, node failover, URL rules | ✅ §13.7 |
| F2 | Verify every finished file | ✅ §13.9 |
| F3 | One at a time, 4 ranges | ✅ §13.10, §13.11 |
| F4 | Recovery with ranges | ✅ §13.12 |
| F5 | The screens, the contract check | ✅ §13.13 |
| **F6** | **Proof on every platform** (`docs/DOWNLOADS_TEST_PLAN.md`) | Under way; results in §13.36 |

### 13.5 The order of the nodes

The file's own node first (from `cdn`'s redirect), then cndw1, cndw3, cndw4, cndw5, cndw6, cndw2, skipping the one already asked. cndw1 and cndw3 served every failing file in the deep dive; cndw2 was the one failing. A `503` from `cdn` itself goes straight to the nodes.

### 13.6 F0: what the spike found *(2026-12-08)*

Run on Linux, the phone and the TV against a stand-in server; the spike's code is in commit `7e257f8`.

1. **Short bodies and silent connections.** A body cut short always fails, never `complete`: dart:io and Android's HTTP layer both compare it with `Content-Length` (`Connection closed while receiving data`; `unexpected end of stream`). A silent connection fails after the engine's 60 s read timeout, as `timedOut` on desktop and a connection error on Android; both are now `connection`.
2. **`If-Match`** survives the cross-origin `302` and goes out on every retry and resume. The engine retried a `412` with the same stale ETag, which can never succeed (fixed in F1).
3. **A node's `503`** was retried on the same node, for up to 17 minutes (fixed in F1).
4. **`ParallelDownloadTask` as the library ships it:**
   - it needs `HEAD` and `Accept-Ranges`, which the CDN refuses;
   - its ranges count in the holding queue, so one download got one range at a time and two deadlocked;
   - finished ranges were copied into a temporary folder (RAM on Linux, internal storage on Android), then copied again: twice the file's size;
   - killed, it started over; a range's final failure cancelled the others with no resume data;
   - on Android every message about a range goes through the app's Dart side and back, so with the app dead nothing moves;
   - the ranges run as ordinary WorkManager jobs; only the parent has a notification and a foreground service. The engine pauses a range at its time limit and resumes it from its bytes about 1 s later, which works: 9 minutes here, 2 in the app, whose ranges take the download's priority 0 (seen on the TV, 2026-12-12).

### 13.7 F1: the probe, the node and the ETag *(2026-12-08)*

- **A probe before every run** (a new download, Resume, Retry, restart, Download again, a quality switch): `ApiClient.probeStream` asks for byte 0 and gives the URL on the node that serves the file, its size and its ETag. The engine downloads from that node URL, so it never goes back to a node that refused. No node serves it: the row fails at once as `unavailable`. No probe (offline, a timeout, a `403`): the download goes ahead with the API's URL.
- **`If-Match`:** the ETag is saved with the row and sent on every request. A `412`, on the probe or mid-run, starts over once with the new file.
- **No engine retries for an answer a retry can't change:** a 4xx (but 408 and 429) or a `503` ends the task at once (our patch, Dart and Kotlin), and the repository acts.
- **The refresh stays on the task's node** (`onSameNode`), so it can't undo a failover.
- The log names the node and what refused: `node=cndw1.shabakaty.com (503 at cndw2.shabakaty.com)`.
- `event_log.dart` must not import Flutter, or `tool/api_contract_check.dart` stops running.

### 13.8 Waiting for a device

All of it is in `docs/DOWNLOADS_TEST_PLAN.md` now.

### 13.9 F2: every finished file is checked *(2026-12-08)*

- When the engine says complete, the row is `checking` until `file_check.dart` has read the file once, on its own isolate and outside the queue. Deleting the row kills the isolate; an app stopped mid-check starts it again.
- **The checksum decides, not the size:** a file whose checksum matches is the server's, so a wrong size on record can't delete a good file. The size decides only when there's nothing else.
- **Nothing to check against** (no ETag, an unknown form, a part count no part size fits): kept, complete, `unverifiable`. A CDN that starts using a new part size must never cost the user a file.
- `damaged` isn't a passing problem: only the user's tap downloads again, from 0, with a fresh probe.

### 13.10 F3: the design of the ranges

The four patches that make `ParallelDownloadTask` work on our CDN, Dart and Kotlin:

1. **The size by `GET` with `Range: bytes=0-0`** and the task's headers, not `HEAD`; a `206` with `Content-Range` counts as range support.
2. **Ranges hold no slot in the holding queue:** `maxConcurrent` counts parents only.
3. **Range files beside the destination**, hidden (`.<file name>.<n>.chunk<.ext>`), never the temporary folder. On desktop the join appends ranges 2–4 to the first, deleting each, then renames it: the file's size plus one range, never twice the file. Android writes in place since §13.24.
4. **The URL refresh on ranges:** a range gets the parent's `options` and its metadata (the quality), and keeps its own node and `Range`.

### 13.11 F3: one download at a time, in 4 ranges *(2026-12-09)*

`downloadRanges` (`--dart-define=CINEMAKOM_DOWNLOAD_RANGES=N`, default 4) sets the number; with 1 the app is back to one connection and two downloads at a time. Curl gets the same speed in 4 ranges, so the engine costs nothing of its own. Speeds: §13.36.

### 13.12 F4: recovery with ranges *(2026-12-09)*

Pause and resume worked from the start; everything else lost bytes. The patches (`third_party/README.md` has the details):
- **A.** F1's rule for ranges: no retries for an answer a retry can't change.
- **B.** A range's final failure pauses the others and gives the parent its list of ranges as resume data.
- **C.** On resume, an unfinished range is enqueued again (a saved `failed` would fail the parent on the first update).
- **D.** A resumed range takes the parent's URL, the node the app chose, keeping its own `Range`.
- **E.** A range's retry resumes from its bytes; not once the download has stopped.
- **F.** (desktop) **The app killed:** a partial file is named after its task, the list of ranges is stored as soon as they're made, and at the next start `continueKilledTasks` (`killed_tasks.dart`) rebuilds each range's resume data from its file's length. Android's is patch N (§13.22).

In the app: `KeptResumeStore.keepRanges`, the janitor's slots and range files (§5.7), and Retry and `canResume` wait for a keep still being written (it ran in the background, so a Retry right after a failure started over).

### 13.13 F5: the screens and the contract check *(2026-12-09)*

`screenshots_test` (*phone: downloads*) and `tv_screenshots_test` (*TV downloads, every state*) show every row state in both languages. `tool/api_contract_check.dart`, section *video CDN (downloads)*, checks the `302` to a node, `206` with the total, no `Accept-Ranges`, the ETag kinds, `HEAD` → `403` and `If-Match` → `206` / `412`, so a change at the CDN shows before users see it.

### 13.14 Decisions 15–18 *(2026-12-09)*

- **15.** `Downloader.stop` keeps the resume data (`KeptResumeStore`), then cancels the task; it's used wherever the engine's `pause` returns false. In ranges the engine pauses the parent itself.
- **Patch G** (desktop): a resume whose connection died before the server answered posts its resume data back, as Android already did (§5.5 point 8); the engine drops that data when a run starts, so its own retry began from 0.
- **17. Patch H:** the task has no `complete` notification; after the check `Downloader.showVerdict` posts "Downloaded" or "Damaged" under an ID of its own (`verdict:<task>`), so the engine's late removal of its notification can't take it away. Enqueue, resume, cancel and delete remove it.

### 13.15 Ranges' retries ran twice on Android (patch I) *(2026-12-09, the TV)*

A range's retry, waiting 4–32 s after a failure, outlived a Pause and Resume and ran a second copy of the range beside the resumed one: one moved the partial file away, the other started over. A waiting retry is now dropped once its download's run has stopped. `Config.proxy` **is** read on Android, so tests can cut connections there.

### 13.16 Ranges in `Movies/` on Android (patch J) *(2026-12-09, the TV)*

**Android 11+ lets an app create a file in a shared media folder only if its extension is that folder's media type.** `.t.mp4.1.chunk` was refused (EPERM), so every download into `Movies/` failed with a `416`, while tests in the app's private folder passed. A range's file now ends in the video's extension: `.<file name>.<n>.chunk<.ext>`, on every platform. The janitor knows both names.

### 13.17 The bar reaches 100% before the finish (patch K) *(2026-12-09)*

The engine sends a range's progress at most every 500 ms and never its own 100%, so the bar stood at 97–99% during the join. A range that completes now counts as all its bytes at once.

### 13.18 Speeds of hundreds of MB/s *(2026-12-09)*

Patch K's updates come milliseconds apart, and bytes over a few ms read as 800 MB/s. A new speed is made only over at least 400 ms.

### 13.19 A resume right after a pause lost bytes on Android (patch L) *(2026-12-09, the phone)*

The parent said "paused" before its ranges had stopped and stored their resume data (50–200 ms later). It now says so only once none is running (up to 10 s; about 360 ms on the phone), and a range waiting to retry counts as stopped. `BackgroundFileDownloader.pause` returns once the engine's own `paused` (or a final state) has arrived, up to 15 s.

### 13.20 The cut proxy on Android: idle tunnels *(2026-12-09)*

Android keeps idle connections open for reuse, so `tool/cut_proxy.py` counted bytes of the wrong test. It logs only tunnels opened since `/_arm`, lists the open ones too, and `/_arm` closes every open one.

### 13.21 The network gone on Android: wait, keep the bytes, continue (patch M) *(2026-12-10, the TV)*

Android stops a download's job when the network goes, about 1.3 s *before* the app hears of it, and the parent cancelled its ranges on a stop: their bytes were lost.
- **Patch M:** a stop by the system keeps the ranges, paused, and their list; however the parent's run ends, no range's retry outlives it.
- **The app:** a network failure while offline, or within 30 s before the app hears the network is gone, becomes "Waiting for connection" (`_waitForConnection`). A stop with the network up continues in 5 s (`systemStopRetryDelay`).
- The buttons say what will happen: Continue, Start over, Try again, Download again (§5.10).

### 13.22 The app killed on Android (patch N) *(2026-12-10, the TV)*

After a force-stop, WorkManager restarted the ranges from 0 by itself with no parent, and 5 s later the engine enqueued the parent from 0 beside them: 8 writers on 4 files. Now partial files are named after their task, the parent stores its list when it makes the ranges, WorkManager's own re-runs are skipped (a range's unless its parent run is live in the process, a parent's always), and `continueKilledTasks` resumes every range from its bytes at the next start.

Also found there (T-11): a title's folder stayed behind when a download in ranges was cancelled, its range files going after the delete had looked. Delete and Cancel now take the range files first.

### 13.23 Linux's F6 run: six fixes *(2026-12-10)*

1. **A killed download failed once before it continued.** A saved task carries the URL refresh as a callback handle, and on desktop the process's callback cache starts empty. `BackgroundFileDownloader.start` asks for the handle before the engine starts. (The kill test can't see this: the stand-in's URLs aren't signed.)
2. **No free-space check on Linux and Windows:** the engine's is Android only. `freeBytes` now uses `statvfs` and `GetDiskFreeSpaceExW` through `dart:ffi`. Windows is untested (W-16).
3. **Nothing on desktop watched the network:** after 20 minutes offline the row still showed a speed, and the engine's long retry waits delayed the return by 5½ minutes. The monitor asks the system every 2 s for a way out (a default route in `/proc/net/route` and `/proc/net/ipv6_route`; Windows: `GetBestInterface`; nothing is sent). Windows is untested (W-11).
4. **A resume right after the network came back could leave a range never running again** (once in 20 cuts): an engine race between the pause and the range's retry wait, worked around. A running download with **no bytes for 90 s** and the network up is paused and resumed with a fresh URL (`quietLimit`, on desktop; on Android too since §13.37; past the engine's 60 s read timeout, and not during the join). If the CDN can't be reached the row says "Waiting for connection" and tries again every 2 minutes.
5. **A deleted download's engine record was taken for the next one of the same video:** a "not available" row became "damaged" after a restart. A delete drops the engine's record whatever the state (`Downloader.forgetRecord`), and a new download drops any left for its video. Every platform; the TV is checked (2026-12-12), the phone still to check (P-20).
6. **The quality picker showed no size when the file's node answers `503`.** `DownloadsRepository.sizeOf` asks the probe when the front gives none. The TV is checked (2026-12-12); the phone is with P-15.

Also: in Arabic, Details shows a path left to right.

### 13.24 Ranges written in place on Android (patch O) *(2026-12-11, the phone)*

**Why.** `Android/data/…` and `Movies/` are different mounts (the second goes through FUSE), so each finished range was copied, then joined: about 50 GB written after the last byte of a 28 GB film. The phone reached 48 °C and the launcher stopped responding. Then **ColorOS's freezer** (`OplusHansManager`) froze the app: without network traffic a user-initiated job doesn't keep it running.

**How it works now:**
- Every range writes into one file beside the destination (`.<file name>.0.chunk<.ext>`) at its own offset, in 1 MiB blocks (through FUSE each write is a trip to the system). Finishing is a rename: 0.2 s for 28 GB.
- A range's partial file is a **marker**: an empty, sparse file whose length is the bytes the range has written, moved every 8 MiB and on every stop, and never ahead of the data. So everything that reads a partial file's length (a resume, `continueKilled`, the kept data, the storage line) works unchanged.
- A resume that finds every range complete finishes at once, and a file already renamed by a run that died before saying so counts as finished.
- A download begun before this keeps the old way to its end (no `inPlaceFile` in its metadata).

### 13.25 The check made while downloading (patch P) *(2026-12-11, the phone)*

Reading 28 GB after the last byte took 260 s in the foreground and stood still when the app was frozen. Since most big files have a multipart ETag, each range hashes its parts as it writes them:
- The ranges start on part boundaries (`InPlaceTarget.partSizeOf`, from the ETag and the size). With fewer parts than ranges they stay even, and the parts across a boundary are left to the finish.
- `PartHasher` adds each part's MD5 to `.partial/md5/<download>/<range>`; a run that starts inside a part continues from the process's cache or reads that part back from the file.
- At the rename they are merged into `<download>.parts`, and the app's check (`checkFileNow`, `known:`) reads only the parts that aren't there.

What it no longer catches: bytes changed on the disk after they were written.

### 13.26 The phone's other faults of 2026-12-11

1. A late `complete` made a finished download check again: a complete row ignores the engine.
2. The cleanup deleted the subtitles of a download that was only stopped: a row that can continue keeps its files.
3. A Pause was undone when the engine hadn't confirmed it in 15 s: `Downloader.pauseUnconfirmed` keeps the row paused, and the reconcile asks again.
4. Checking had no percentage: it has one now ("Checking · 45%").
5. "Download paused" stayed beside the result: posting the verdict removes the engine's own last notification.
6. `activeNetwork` is null while the system blocks the app's network in the background, which read as "no network". The monitor follows the default network through its callbacks (`ConnectivityStreamHandler`).
7. Deleting a 28 GB file on the UI thread froze the app for 7 s: the deletes are asynchronous.

### 13.27 The last of the finish on Android (patches Q, R and S) *(2026-12-12)*

- **Patch Q, the engine hashes what the ranges couldn't**, natively, right after the rename: the whole file for a plain-MD5 ETag (a single-part file, up to 1 GiB), or the parts left out, up to 4 GiB; more is left to the app's check. Android's MD5 read a 649 MB file in 2.9 s, against 7–9 s for 1 GB in Dart. Anything wrong there never fails the finish; the app then reads the file itself. **The run stays open for the app's check** (`TaskRunner.afterComplete`): it says complete at once, then waits for the verdict, a cancel or a stop, at most 5 minutes, so the system has a reason not to freeze the app.
- **Patch R, a finish whose file isn't whole** continues the ranges whose markers fall short, the file kept (the owner's choice). Only when every marker is full but the file disagrees (changed outside the app) is it deleted. `InPlaceFinish.step` decides.
- **Patch S, a Pause in the instant the system stops the run** pauses the ranges. Before, it counted as a failure, which the engine retried under a row that said Paused.
- At fraction 1 the row drops its speed and time left.

### 13.28 A stop by Android in the background continues through the engine *(2026-12-12)*

A background app without a job has no network (`Failed host lookup` with Wi-Fi fine), so the app's own continue after a system stop failed and the download waited for the app to be opened. An automatic continue that can't get a fresh link while the device is online now hands the resume to the engine with the link the task has (`Downloader.resume(id, null)`, `_resumeInEngine`): its run refreshes the link itself, inside its job. The row says "Stopped by Android" (`Download.stoppedBySystem`), not "no connection". Reproduce with `cmd jobscheduler timeout io.github.sharon_xa.cinemakom`.

A new parent in ranges gets no engine retries (its ranges have their own), but a resumed one gets 10; harmless either way.

### 13.29 An app update mid-download started it over (patch T) *(2026-12-12)*

JobScheduler keeps a job across an update and ran the parent again with its first run's extras: new ranges from 0, silently. Every job now carries a token, and a run whose token already started is skipped; the app continues the download from its ranges when it's opened. A force-stop drops the jobs instead (§13.22).

### 13.30 The notification's Pause and Resume in ranges (patch U) *(2026-12-12)*

The notification had no Pause (the parent never said it can resume), and its Resume did nothing (the list of ranges is on the Dart side). The parent now says so once its ranges exist, and the notification's Resume is posted to the Dart side. With no Flutter side running it's only logged, and the app's Resume does it.

### 13.31 The download speed setting (patch V) *(2026-12-12, decision 19)*

Light 2, Standard 4, Fast 6 ranges.
- **Not 1:** another path in the engine (two downloads at a time, not written in place, nothing hashed while downloading).
- **Not over 6:** each range is an Android job, and Android runs 8 regular jobs an app (`pkg_concurrency_limit_regular=8`).
- **Not on the TV:** it topped out at 11–12 MB/s with 4 when this was decided (16.8 since, §13.36).

**The number belongs to the download** (`DownloadJob.ranges`), read from the setting as it starts; the engine's own state never changes. A download already there goes on with the ranges it was made with; only one that starts over gets the new number. `CINEMAKOM_DOWNLOAD_RANGES` wins over the setting. The cleanup allows for 6 a download, whatever the setting says.

**Patch V:** over 4 ranges, a file never gets more ranges than its parts, down to 4 (`InPlaceTarget.rangesFor`), or it would lose the hashing of §13.25.

On the phone Fast wasn't faster than Standard (§13.36): it helps only while the CDN caps each connection. The owner keeps all three.

### 13.32 Pausing a waiting or a finishing download, and a resume behind another (patch W) *(2026-12-12)*

1. **A Pause on a waiting download took 15 s:** Android's engine said yes for a task still in the holding queue. It answers no now, as desktop does, and the app stops the task itself.
2. **A resume behind another download didn't wait:** its ranges ran at once, against rule 11, and ended with no parent to hear it, so it and the queue stuck. Dart asks first (`rangesWait`), and the parent's run asks for its ranges when it starts (`resumeChunks`).
3. **A Pause as the last range ended** could leave a whole file "Paused": with every range done, the run ends as its finish says. `BackgroundFileDownloader.pause` listens before it asks, and doesn't wait for a run that has ended.

### 13.33 A Pause before the engine knows its ranges (patch X) *(2026-12-12)*

A Pause before the server's first answer saved an empty list of ranges: every later resume failed on Android, and desktop ended as "damaged". The Pause now waits for the list: the ranges are saved and none starts. With no answer at all, Resume starts the download; an empty list from an older build starts over.

### 13.34 A title without subtitles couldn't download on Android (patch Y) *(2026-12-12)*

Since §13.24 the ranges write straight into the title's folder, which existed only because the app saves subtitles there. A range that starts a download makes the folder; one that resumes doesn't (the folder gone means the bytes are gone). Never in a release.

### 13.35 A series' "Downloaded" notifications are one group (patch Z) *(2026-12-12)*

The finished episodes of one series are one Android group (`Downloader.showVerdict`'s `group`, `VerdictGroup`). Android draws a group only with a summary notification, posted with the first episode and removed with the last; Android still lists a notification for a moment after its removal, which the code allows for. A film, the running download and a damaged file stay on their own.

A tap on the card, or on a finished episode's own notification, opens that series' downloads, and Back goes to Downloads *(the owner, 2026-12-13: it opened Downloads)*. Every other notification opens Downloads, where its row is.

### 13.36 What F6 measured

**Speed**, Friends S1E1 1080p (709,533,626 bytes), every file verified:

| Where | One connection | 4 ranges | Gain |
|---|---|---|---|
| This PC, cable | 4.3–4.7 MB/s | 14.4–18.2 | 3.2–4.2× |
| The laptop, Wi-Fi | 3.1–4.2 | 13.8–17.7 | 4.2–4.7× |
| The phone, 5 GHz | 6.1–6.2 (a burst: 10.8) | 11.0–14.0 | 1.8–2.2× (1.3×) |
| The TV, 5 GHz | 3.6 (a burst: 11.3) | 10.1–12.4 | 3.0–3.5× (0.9×) |

- The TV's ceiling was 11–12 MB/s that day; with the ranges written in place (§13.24) it got 16.8 MB/s over 15.56 GB (2026-12-12; how much of that is patch O and how much the CDN that day, not measured). The phone's seemed to be about 14 that day; later runs (below) reached 28–30 in 4 ranges.
- The phone on 2.4 GHz gets 10–19 MB/s: check the band before judging a speed.

**The speed setting** on the phone (2026-12-12, about 04:30, 5 GHz), MB/s:

| | Light (2) | Standard (4) | Fast (6) |
|---|---|---|---|
| Arthur Christmas 1080p (2.4 GB) | 26.8, 26.1 | 29.5, 27.8 | 28.2, 28.8 |
| Friends S1E8 1080p (702 MB) | 27.9 | 29.2 | 30.0 |

That night the CDN gave a connection up to 14 MB/s, and something shared stopped at about 29.

**The check:** about 220 MB/s on this PC, 382 MB/s on the laptop (15.6 GB in 40.7 s), 127–162 MB/s on the phone and 45 MB/s on the TV when it has to read in Dart. On Android since patches P and Q it reads nothing: milliseconds for a 28 GB film, 2.9 s natively for a 649 MB single-part file. On the TV: 3 ms for 15.56 GB, and 10.9 s natively for a 1 GiB part that several ranges shared.

**The long runs:** Resident Evil 4K (15.56 GB): 17 min 31 s on the laptop (the last ~2 minutes the join), 18 min on the phone with the screen off, 15 min 24 s on the TV (2026-12-12), with no pause, stop or failure.

**The phone under load** (2026-12-12, Oppenheimer 4K, 28 GB, YouTube at 1440p in front): 11.6 MB/s; Cinemakom's CPU a median 35% and at most 81% of one core; skin 37.9 °C median, 44.2 °C at most; no ANR, no skipped frames in Cinemakom or the launcher.

### 13.37 A TV asleep cuts the network, and the download slept on after it woke *(2026-12-12, the TV)*

With Oppenheimer in 4K (29.9 GB) downloading, the TV's screen saver started after 10 minutes and changed nothing. The TV slept after 20, and the download went on for 3 minutes more, at full speed. Then Android TV's **Low Power Standby** blocked the network of almost every app (`dumpsys jobscheduler`: `blocked=REASON_LOW_POWER_STANDBY`), with the Wi-Fi still connected and the app, its job and its wake lock alive. An app can't opt out.

Every range then failed with "Unable to resolve host" and waited longer each time, up to 512 s. The network had never gone for Android, so nothing told the app when it came back: 12 minutes later, the TV awake and the app open, the film stood still for 6 minutes under the last speed, "19 MB/s · 3 min left", until the engine's next try. No byte was lost: it finished with the server's checksum.

**The fix:** when the app comes to the front (or Downloads opens), a running download that got no bytes for 20 s is paused and resumed from its bytes with a fresh URL (`quietOnReturn`, Android). The 90 s watch of §13.23 fault 4 (`quietLimit`) runs on Android too now, only while the app is in front: in the background the network may be blocked, and a resume would fail again.

**A sleep of 30 minutes found two more.** The ranges use up their tries after 17 minutes, then the engine fails the download and tries it again itself.
- *Seen:* awake, the film stayed **Paused** until Resume was pressed. The app paused it to continue it, and 54 ms later a last progress event of the stopped ranges came: that looked like a resume from outside the app, so the app dropped its own. The app's own pause now counts like the user's: late events are ignored for 3 s (`_appPausedAt`, `_stopping`).
- *The same cause, caught in a test:* a download the engine holds between two of its tries (up to 512 s) is `queued`, and the check looked only at `running` ones. It can't be paused there, so it's stopped, its bytes kept, and continued (`KnownTask.waitsToRetry`). One waiting its turn in the queue is left alone.
- *A run the system starts again on waking* gets its own 20 s before it counts as quiet: the check had paused one 3 s old.

**After a restart the TV cut the network at once** (`mStandbyTimeoutConfig` 0 in `dumpsys power`; 5000 before it, the TV's own choice). Android then stops the download's job itself and keeps it waiting for the network, so no tries are used up: woken after 16 minutes, the film ran again in 3 s, from its bytes. The 30-minute fault can't be brought about on the TV since: its proof is the test that replays the TV's events (`downloads_repository_test.dart`, "a late progress event…").

### 13.38 The bytes shown were more than the bytes saved (patch AA) *(2026-12-12, the TV)*

Seen in the log of §13.37: the row said 2.47 GB, the ranges held 2.37 GB. The engine's progress for a download in ranges is the plain average of its ranges', and since patch P they follow the file's parts, so they aren't the same size (Resident Evil in 4K: 4, 4, 4 and 2.5 GiB). The short one counted too much until the long ones ended. Each range now counts by its size, on Android and desktop.

### 13.39 A power cut damaged the file (patch AB, Android) *(2026-12-12, the TV)*

Resident Evil in 4K (15.6 GB), the TV switched off at the wall at 60%: it continued by itself with every byte its markers counted, and came out **damaged** in the end. The check caught it, and the file was deleted. The same film without a cut verified.

**Why:** on Android a range writes into the video's one file, and its position is the length of another file, its marker (patch O, §13.24). Nothing said which of the two reaches the disk first, and after a cut the marker was ahead. Seen on a second cut, before the app was opened: the markers counted 904, 664 and 376 MiB where the video held 900, 652 and 365 (its blocks compared with the CDN's up to there). The range went on from the marker, and the bytes between stayed empty for good. An app that's only killed loses nothing: the system still writes both.

**The fix:** the video's bytes are synced to the disk before the marker moves (`InPlaceOutputStream.mark`), each range at most every 3 s and 8 MB, and at every stop and end. A cut then costs the last seconds, downloaded again.

**Desktop** has no markers: each range's own file is its position, appended to. On Linux's file systems a file's length doesn't reach the disk before its bytes; on Windows (NTFS) it can, so a power cut there is still to be tested (W-20).

### 13.40 A range ran twice at once on Android (patch AC) *(2026-12-13, the phone)*

Seen twice on the TV on 2026-12-12, 13 to 20 minutes after a power cut: one range had two copies running, the same bytes into the same place. The file was right, but part of it was downloaded again, at about half the speed, and the bytes shown stood still until the quiet check (§13.37) restarted it.

**Why:** Android stops *one range's* job (its time or quota ran out), not the download's. WorkManager then starts that work again at once, with its first start byte:

| 2026-12-13, the phone | |
|---|---|
| 01:33:33.865 | JobScheduler stops the range's job |
| .901 | WorkManager runs it again; patch N's check lets it through (the parent is running, and the range has no other work) |
| .917, .922 | the stopped run says it failed, which cancels every work of the range: the re-run says it failed too |
| 34.031, .032 | the parent counts two failures: "waiting 2 seconds", "waiting 4 seconds" |
| 36.340, 38.325 | the range starts twice |

Each copy then queued itself again at its 2-minute limit, so both went on. Which limit stopped the job on the TV isn't known: its log began after it.

**The fix:** a range's work runs only if this process enqueued it, and only once (`ChunkRuns`): a stopped run always says it failed, and the parent retries the range from its bytes, so WorkManager's re-run is always one too many. The parent also ignores a second failure of a range that waits to retry already. A range whose wait is over counts as about to run, so a Pause at that moment waits for it.

**Checked on the phone:** `cmd jobscheduler timeout -n androidx.work.systemjobscheduler io.github.sharon_xa.cinemakom <job>` (the ids: `dumpsys jobscheduler io.github.sharon_xa.cinemakom`) brought the fault about the first time it was tried. With the fix, 19 stops, one range at a time and then several together, gave 19 retries and never a second copy; in one of them WorkManager's re-run came through and was skipped. The film with the doubled range verified, and a full read from the phone's storage gave the server's ETag.

### 13.41 A range that failed before its download ran was never retried (patch AD, Android) *(2026-12-13, the phone)*

A resume enqueues the download and its ranges at once, and the system starts them in any order. Seen after airplane mode in the background: a range ran and failed 0.5 s before the download's own run started, and its failure went to nobody. The download counted that range as about to run from then on: no retry, until the quiet check (§13.37, only with the app in front) restarted everything, after waiting 10 s for the range to stop.

**The fix:** what a range says before its download's run knows its ranges is held, and told to the run when it does (`EarlyChunkUpdates`). Only for ranges enqueued since the download's last run ended: a late failure of an older run, held, would retry a range that runs already, a second copy of it (§13.40).

**Seen on the phone:** after an app update mid-download and after airplane mode, ranges' updates came first, were held and then told, and every range ran once. The failure itself is proven by the JVM test only: the order can't be made on demand.

### 13.42 "19 GB free" after 28 GB was deleted *(2026-12-13, the phone)*

A delete removes the row first and the file after it. Free space was read when the row went, so it still counted the file, and nothing read it again: the line stayed wrong until the downloads changed. The TV's line had the same fault. Now `watchFilesDeleted` says when a deleted download's files are gone, and both lines read the space again.

### 13.43 Cancelling a paused download left its part hashes *(2026-12-13, the phone)*

The ranges' part MD5s (`.partial/md5/<task>/<range>`, §13.25) were removed only by the download's own run. A paused download has none, so cancelling it left them there for good: 178 bytes for **Film**. Never a danger to a later download of the same video, whose fresh start clears the folder first. `cancel` removes them now (`deletePartHashes`).

### 13.44 The hint to allow background activity *(2026-12-13, Android phones and tablets)*

ColorOS's freezer holds a download whose network went while the app was behind, until the app is opened (§12). The app can't prevent that: only the user can allow it, on the system's own page. So Downloads says it, under the storage line, with **Open App info** and **No thanks** (the owner's choice: only after it has happened).

- **When** (`DownloadsRepository.waitedBehind`): the network went with the app behind and a download unfinished, then either the network is heard back within 10 s of the app coming to the front (it was back before: the app was frozen), or the download hadn't moved when the app came back (`_checkQuiet`). Both happened in the failed runs of P-30 (b). A download that went on by itself behind, or a network that comes back with the app open, says nothing. The notification shade over the app doesn't count as behind.
- **Until** (`backgroundHintProvider`, saved as `backgroundHint`): Android says the app is allowed (`isIgnoringBatteryOptimizations`, which ColorOS's setting turns on; read again each time the app comes back), or **No thanks**, after which it never shows again.
- The button opens the app's page in Android's settings, in a task of its own, cleared first: on top of the app's, opening Cinemakom again showed the settings page, and an old page left open came back with the switch's old value. The app asks for no permission, and never shows Android's own battery dialog. The TV has no hint: its downloads stop for another reason (§13.37).

**Seen on the phone** (the release APK, airplane mode with the app behind): the setting off, twice, the download stood still until the app was opened, and the hint showed at once, in English and Arabic; allowed from its button, it was gone on the way back. With the setting on, the download continued by itself 5 s after the network and nothing showed. Every file verified.

### 13.45 "Open with…" gave players no subtitles *(2026-12-13, the phone)*

The engine's `openFile` hands over one link to the video. A player can't look beside it: VLC looked for subtitles in `/dev/fd/`. Android has no standard for this, only extras that players read, so `openVideo` (`lib/core/platform/open_video.dart`, `MainActivity.openVideo`) sends them with the video. What each player took, tried on the phone:

| Player | What it reads |
|---|---|
| Next Player 0.18 | `subs` and `subs.enable` as a **list** of links; an array, MX's own documented form, reads as none. Our provider's links, not files. |
| MX Player 3.7 | The same two, as a list or an array, but only **files** (`file://`, which it may read); a provider's link is skipped. |
| VLC 3.7 | `subtitles_location`, one file path. |

So one intent carries a list with each subtitle as a link and as a file, and VLC's path: the right line showed in all three. Next Player lists each subtitle twice, the cost of not knowing which player the user picks. A player without access to all files gets only what it reads as links.

The language chosen in Settings comes first and is the one switched on; off, or when that language isn't there, none is. The read grant covers the subtitles through the intent's clip, never through the extras.

A video with no subtitles, or an intent that fails, still goes through `openFile`.

### 13.46 The tries counted for the whole file, so a weak network ended a download *(2026-12-13, the phone)*

**Seen (P-14):** with a cut of 8 s every 3 minutes, a 4K download continued 12, 12, 11, 16, 32, then 64 s after each cut, though it moved on by 160 to 470 MB between them.

**Why:** a range's 10 tries (and a single download's) were only given back by a resume. Each cut used up at least one, the wait doubled with each (up to 512 s), and a failure with none left ends the download.

**Now** (patch AE, Android and desktop): a failure after progress gives every try back, so the wait starts at 2 s again. Without progress since the last failure, or after a start over, they count down as before, so a server that gives nothing still ends in **Stopped**. Once none is left none is given back: the run that failed has already told its last failure.

**Checked on the phone:** the same film from 0 at 3 MB/s with 12 cuts of 8 s, one every 90 s: it continued 11 to 15 s after every cut, the twelfth like the second, always from the same byte. `downloads_cdn_test` 10 of 10 on Linux.

### 13.47 Cinemana out of reach: wait, and go on when it's back *(2026-12-13, docs/OFFLINE.md N6)*

Away from Earthlink the network is up but Cinemana's servers never answer. A download failed there, red, and used up its 12 slow retries. Now the repository also listens to `Reachability` (`reach`, optional: without it nothing changes).

- **A network failure while Cinemana is away** becomes "Waiting for connection", its bytes kept (`_fail`, `_cinemanaAway`). One that failed up to 30 s before that was known (`_justFailed`) turns into waiting too, and a download that gets no answer makes the app look at once (`_suspectCinemana`: a network failure, no bytes for 90 s, a fresh link it can't have). Nothing else would: with the app idle, no request of its own fails.
- **Cinemana back** resumes what waits and continues what failed for a reason that may pass (`_continueAll`, the path "network back" takes). So does another network, once Cinemana has answered on it. The user's own pause stays.
- **A running download is never touched:** the engine's retries and the 90 s watch see to it.
- **In case its return is never noticed** (the app minimised, only the website down), a waiting download also tries by itself after 2, 5, 10, 20, then every 30 minutes (`_tryAgainAway`). These don't count as tries.
- **Only with the app in front.** Behind, Android may give the app no network while the engine's runs have it (§13.28), so what the app last knew doesn't count there.
- The user's **Resume** or **Retry** while it's away says why, and the download waits.

**The poster** is saved when a download starts (`savePosters`), in `posters` in the app's own data folder, named by the MD5 of its address; those from before get theirs when Cinemana is next reachable. The image cache looks there before the network (`savedImage`), so every screen shows it.

### 13.48 On the wrong network, with the app left and opened again *(2026-12-13, the TV)*

The TV moved to the phone's hotspot (mobile data: online, Cinemana silent) in the middle of a download, after Back had closed the app. Three faults, none of them N6's own:

1. **The app was killed: "required notification not provided".** Android 14 gives a job 10 s to show its notification. The engine first asked for a fresh URL, which takes its whole 10 s where Cinemana never answers: the notification came after 10.5 s. Now it comes first (patch AG).
2. **Every range ran twice.** What a range says while the app is closed is stored, and the next start gave it to the engine's general retries, not to its download: each range ran on its own 2 s later, beside the resumed download's copy of it. The markers went back and forth (84, 70, 80 MB); the file was never wrong, both write the same bytes in the same place. Now it goes to the download, which takes it, holds it or drops it as §13.40 and §13.41 say (patch AF).
3. **A waiting download went back to "Downloading".** The system had killed the run, the engine's database still said running, and the reconcile believed it. Only a task the engine really has counts now (`KnownTask.live`).

**Checked on the TV** (a profile build), 1080p films: the app left and the hotspot joined with 492 MB saved: "Waiting for connection" for 2½ minutes, home again, and it continued by itself within 1 s, the markers only growing. The app killed and opened on the hotspot: 10 s without a URL, no kill, 3.2 GB kept. That film (3.6 GB) verified at the end. Wi-Fi off for a minute: 147 MB kept, continued 1.4 s after it was back.

**Open:** while such a download waits, the row shows the bytes from when the app was left (37 MB, with 492 MB saved). It's only the number: the resume starts from every byte, and the row is right once it runs.

### 13.49 Range files hidden on Windows (patch AH) *(2026-12-12, decision 21)*

On desktop a range downloads in `.partial` and is copied beside the destination when it finishes, so `.<name>.<n>.chunk.mp4` showed in Explorer until the join. Windows copies a file's attributes with it, so the partial file is hidden just before the copy and the range's file is never seen.
- **The joined file is shown before its rename**, never after: an app killed between the two can't leave the user's video hidden.
- Windows refuses to start a hidden file over (`CREATE_ALWAYS`), so one left by a killed run is shown first.
- Paths over 260 characters go through the `\\?\` form: Dart's file calls cope with them, so the attribute calls must too.

### 13.50 A busy file on Windows lost the whole download (patch AI) *(2026-12-12)*

Windows refuses to rename or delete a file another program has open, and virus scanners, the search indexer and Explorer's thumbnails open each new video for a moment. Two places took that for a final failure:
- **The join** (`stitchChunks`): its failure path deletes every range, so a fully downloaded file was lost at its last step. It now waits up to 30 s (`whileBusy`). A range that stays open is left for the cleanup; a joined file that stays open is copied into place.
- **The kept resume data** (`KeptResumeStore`): the write was dropped silently, and the Retry it was for started over. Its rename is tried again for about 5 s.

Found by `kept_resume_store_test` failing once on a busy PC. Tests: `join_busy_test` holds a range open during the join (three of its cases failed before the fix).

### 13.51 A Windows PC stays awake while a download runs *(2026-12-12, decision 20)*

`DownloadsKeepAwake` (`lib/core/platform/keep_awake.dart`) holds a Windows power request (`PowerRequestSystemRequired`) while a row is `running` or `checking`, and for a minute after, so the gap between two downloads or a short retry doesn't let an idle PC sleep. `powercfg /requests` (as administrator) lists it as "Cinemakom is downloading a video". Not `SetThreadExecutionState`: that is one state a thread, and the player's wakelock clears it. The lid, the Sleep button and a closed app work as always; on battery, Windows itself may end the request some minutes after the screen turns off. Linux is unchanged.

### 13.52 Deleting a video that's open in another program (Windows) *(2026-12-12)*

Windows doesn't delete a file that a player has open. The delete took that for "already gone": the row went and the video stayed on the disk for good, since the cleanup never touches a video no row claims (§5.7). Now the video goes first. If another program still has it open after 2 s, **the download stays as it was** and the app says so ("Not deleted: the video is open in another program…"); `delete`, `deleteTitle` and `deleteEach` say what stayed, and the rest of a season is deleted. Only Windows' sharing and lock errors count as open: any other error removes the row as before, so a download can always be removed.

### 13.53 Killed after a resume, a download started over (patch AJ) *(2026-12-12)*

On desktop, starting a task takes its resume data out of the storage. A first start in ranges stores its list of ranges again at once (patch F), but a resume didn't. So an app killed after **any** resume (the user's, or the one that follows an earlier kill) had no list at the next start: the download began again at 0 without a word in the log, and the janitor later removed the ranges it had saved. A resume now stores the list as well. Windows and Linux; Android only reads the list, and one connection needs none (its partial file is enough).

Found by hand (W-12): 285 MB of 710 downloaded twice. The kill test never paused before its kill; `tool/killed_download_test.sh 4 resumed` does, and failed before the fix.

### 13.54 Windows never noticed a lost network *(2026-12-12)*

The desktop network watch (§13.23, fault 3) asked Windows for the best interface to a public address (`GetBestInterface`) and took its failure for "no network". With the cable out it doesn't fail: on the owner's PC the default route stays in the table, on an interface that is down. The row went on saying "28 MB/s" until the 90 s stall guard stepped in, and nothing was waiting for the network to come back.

Now a Windows PC is online while **a default route (IPv4 or IPv6) leads through an interface that is up** (`GetIpForwardTable2`, `GetIfEntry2`). Measured once a second through a real cut: the route stayed all along, the interface was down from the first second to the last. `connectivity_monitor_test` checks both readings against PowerShell's on any Windows machine.

### 13.55 A resume soon after a cut stood still (patch AK) *(2026-12-12)*

Found with the real cable (W-11): out for 40 s, back in, and the row said it was downloading while no byte came for 105 s, until the 90 s stall guard (§13.23) ran it again. With the cable out for 2 or 24 minutes it continued within 4 s.

On desktop a range looked at "pause" only when its next bytes arrived. On a dead connection none do, so after the pause it lived on until its 60 s read timeout, its bytes not yet given as resume data. A resume within that minute started the same range a second time beside it. This is very likely §13.23's fault 4 too, the race seen once in 20 cuts on Linux.

Now (desktop only):
1. **A download ends the moment it's told to pause or cancel**, also while it waits for bytes or for an answer, and gives its bytes back (`untilStopped`, `answerOrStop`).
2. **A range never runs twice at once:** a resume waits for its last run to end, and a retry is dropped if the range runs again already.
3. **A pause that reaches a range still starting is kept**; before, it was lost, and the range ran on without its parent.

`downloads_cdn_test` 11 (every connection silent, then Pause and Resume) took 59 s before and under 1 s now; 12 does it with answers that never come (the stand-in's `/_mute`). The stall guard stays.

### 13.56 A disk that fills up lost the download (patch AL) *(2026-12-13)*

Found by hand on Windows (W-16), on a USB stick that filled up during a 1.8 GB film. Linux runs the same code. The app never said "Not enough space": the engine tried again, its ranges were whole already, so they asked past their end (416), and the download started over from 0, or stopped as "The download stopped".

Most of it came from one step: a finished range was **copied** from `.partial` to beside the video, though both are on one drive. That took room for the ranges twice, and on a slow disk minutes without a byte, which the 90 s stall guard (§13.23) took for a dead connection.

Now (desktop):
1. **A finished file is renamed into place** (`moveIntoPlace`), and copied only between two drives. The partial files follow the download folder when it's changed (`usePartialDir`), not from the next start on, so both are on one drive.
2. **A full disk isn't tried again** (`diskIsFull`, by the error's number: Windows says it in its own language). The download stops at once with "Not enough space on this device".
3. **Nothing saved is lost:** a partial file counts as long as it is, not as many bytes as came; one that couldn't be moved gives back its last byte, so a Retry has something to ask for; a join that fails deletes no range, and the next one goes on from where it stopped. A range whose file is gone is downloaded again, alone.
4. **The space check counts the join**, which holds one range twice (`downloadJoinBytes`): a quarter of the film in 4 ranges. Without it a film could pass the check and stop at its last step.

Also fixed: "… free" is read again when the download folder changes, and "Downloads use …" counts a film being checked whole, not only as far as the check has read.

`downloads_full_disk_test` fills a small spare drive as the bytes come, as parts come from another drive, and as the ranges are joined. Each stops as `noSpace` within seconds, twice, and finishes after the disk has room, with no byte that was saved fetched again.

### 13.57 The cleanup took the ranges of a download that had just stopped *(2026-12-14)*

`downloads_full_disk_test` (§13.56), run on Linux for the first time, fetched 6 MB again that had been saved. When one range fails, the engine tells the others to stop, and each reports its saved bytes as it ends. The cleanup runs at the failure: with one range's resume data in, it took the download's other partial files for strays (§5.7) and deleted them. In a long film that could be several ranges of it. It was there since §13.12; a stop at the first refused write (§13.56) made it show.

Now a download that stopped in the last 2 minutes and can continue keeps its recent partial files, as a running one does. One that can't continue still gives its space back at once. Tests in `downloads_janitor_test`; `downloads_full_disk_test` on a 300 MB tmpfs, in 4 ranges (3 of 3) and in 1.
