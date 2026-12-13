# Vendored packages

Packages we build from a copy here instead of pub.dev, through
`dependency_overrides` in `pubspec.yaml`. Each one says which upstream version
it is and what we changed, so it can be compared and updated.

## media_kit_video 2.0.1

From pub.dev ([media-kit/media-kit](https://github.com/media-kit/media-kit),
MIT, `LICENSE`), without its example app and its iOS and macOS code (Apple
platforms aren't supported, AGENTS.md).

**Changed: Linux only** (`linux/`). Windows, Android and the Dart code are
upstream's. Nothing else changed:

- **The render waits for a frame's display time only while the video is
  alone on screen** (2026-11-27, docs/PLAYER.md §14): `VideoOutput` keeps a
  `block_for_target_time` flag (atomic, 1 by default) that `texture_gl.cc`
  passes as `MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME`; the app sets it through
  a new channel method, `VideoOutputManager.SetBlockForTargetTime`
  (`handle`: string, `block`: bool), from `MediaKitEngine.setVideoAlone`.
  Files: `video_output.{h,cc}`, `video_output_manager.{h,cc}`,
  `media_kit_video_plugin.cc`, `texture_gl.cc`, each marked `Cinemakom`.

- **Flutter's EGL display without a current context** (2026-12-02,
  docs/PLAYER.md §13): Flutter 3.50's Linux embedder leaves no EGL context
  current on the platform thread, where `video_output_new` looked for it,
  so the video fell back to S/W rendering (every frame drawn on the CPU:
  4K lagged on every machine). Then `video_output.cc` gets the display the
  way Flutter does (`eglGetPlatformDisplayEXT` on GDK's Wayland or X11
  display) and chooses Flutter's config attributes; it and `texture_gl.cc`
  leave no context current where they found none; and `texture_gl.cc`
  deletes a disposed texture's Flutter-side name in the next populate, on
  the raster thread, where Flutter's context is current. Marked `Cinemakom`.

- **The video in its own Wayland subsurface** (2026-12-02, docs/PLAYER_PERF.md):
  made when the app asks (`VideoControllerConfiguration.linuxVideoLayer`,
  passed as `layer` in `VideoOutputManager.Create`'s configuration, read
  by the plugin into `VideoOutputConfiguration.layer`). New files
  `video_layer.cc` and `include/media_kit_video/video_layer.h`: a subsurface
  between the window and Flutter's, with a render thread of its own.
  `video_output.cc` makes it after mpv's renderer and stops it first on
  dispose; its update callback wakes the layer instead of the texture;
  `video_output_uses_layer` keeps `texture_gl.cc`'s populate from rendering.
  `CMakeLists.txt` adds the files, enables C for the protocol code, and
  links `wayland-client` and `wayland-egl`. Marked `Cinemakom`.
  - **VA-API on the render node (V3, 2026-12-07):** `video_output.cc` asks
    EGL for the render node of the GPU behind Flutter's display
    (`EGL_EXT_device_query`, `EGL_DRM_RENDER_NODE_FILE_EXT`), opens it and
    passes it to mpv's renderer as `MPV_RENDER_PARAM_DRM_DISPLAY_V2`, next
    to the Wayland display; it closes it after the renderer. mpv tries the
    Wayland display first, so a system mpv is unchanged; the AppImage's has
    no Wayland code and decodes without copies on the node. Skipped on
    NVIDIA's driver (CUDA already; nvidia-vaapi-driver crashed the app).
  - **Frame scheduling (V2, 2026-12-07):** the thread draws each frame as
    mpv hands it over (`BLOCK_FOR_TARGET_TIME=0`) and waits for the GPU,
    picks the refresh to show it on (`frame_schedule.h`, plain C++, tested
    by `test/frame_schedule_test.cc` through `tool/test_native.sh`), and
    commits it a lead before that refresh (swap interval 0), a whole
    number of refreshes later if frames keep coming too late (mpv on
    PulseAudio). Presentation feedback (`wp_presentation`) gives the refresh
    grid and moves the lead (half a refresh, on repeated evidence:
    2026-12-12). The prototype's audio and display sync are
    gone.
    `protocols/` holds the client code `wayland-scanner` 1.26 generated from
    wayland-protocols 1.45's `stable/presentation-time` (MIT): regenerate it
    rather than edit it. `CINEMAKOM_VIDEO_LAYER_TRACE=1` logs a line a frame;
    every 240 frames the layer logs what it saw (hitches, late, early,
    the lead, mpv's `hwdec-current`).
  - **The context's handover (2026-12-12):** `video_output.cc` starts the
    layer's thread (`video_layer_start`) only after it has released mpv's
    context: taking it mid-release crashed in Mesa (docs/PLAYER_PERF.md §6).
  - **Finished (V3, 2026-12-07):** two channel methods in the plugin,
    `VideoOutputManager.UsesLayer` and `VideoOutputManager.SetLayerVisible`
    (through `video_output_manager_uses_layer` / `_set_layer_visible` and
    `video_output_set_layer_visible`). The layer starts hidden; hidden, it
    takes the surface's buffer away and skips mpv's frames
    (`MPV_RENDER_PARAM_SKIP_RENDERING`). A new size is synchronized with
    the window's commit (the GTK thread waits up to 50 ms for the buffer,
    the frame clock's `after-paint` desynchronizes again), and the
    subsurface moves to a new window surface on `unmap` / `map`. It logs
    shown, hidden and each fallback.

**To update:** copy the new version over this one (keeping the exclusions
above), then re-apply the changes listed here and check them against
docs/PLAYER.md §14.

## background_downloader 9.6.8

From pub.dev ([781flyingdutchman/background_downloader](https://github.com/781flyingdutchman/background_downloader),
BSD-3-Clause, `LICENSE`), without its example app, tests, test server,
`doc/`, upstream's agent and test notes, and its iOS code (Apple platforms
aren't supported, AGENTS.md).

**Not updated to 9.8.0 (2026-12-12):** since 9.7.0 Android keeps its queue,
retries and resume data in a new native SQLite store, the code many of our
patches change. Re-apply them as a task of its own, after F6, and repeat the
phone checks (docs/DOWNLOADS_TEST_PLAN.md).

**Changed:** one Android function, the retries, downloads in ranges
(`ParallelDownloadTask`) on both platforms, and the app's own notification
after its check (H). Everything else is upstream's:

- **A resume that fails before reading anything keeps its partial file**
  (2026-12-07, docs/DOWNLOADS.md): in `DownloadTaskRunner.kt`,
  `prepResumeAfterFailure` decides from `serverAcceptsRanges` and
  `bytesTotal + startByte`, which only a response sets. A resumed run that
  failed before one (DNS not ready, connection refused, a timeout) or got
  an error status therefore deleted the temp file, and the next Retry or
  automatic retry started from 0 (`integration_test/downloads_recovery_test.dart`
  failed on the phone; desktop's Dart engine was right). Now such a run
  posts back the resume data it started with (the same file,
  `requiredStartByte`, `eTag`) when the file still has exactly those bytes,
  except after a 416. The next resume still checks the 206, the
  Content-Range and the ETag, and drops the file if they don't match.
  AC. (Android, 2026-12-13, docs/DOWNLOADS.md §13.40) A range's WorkManager
     work runs once, and only in the process that enqueued it (`ChunkRuns`).
     When the system stopped one, WorkManager ran it again beside the
     parent's retry: two failures, two retries, two copies of the range. The
     parent also ignores a failure of a chunk that waits to retry already.
     JVM test `ChunkRunsTest`.
  AD. (Android, 2026-12-13, docs/DOWNLOADS.md §13.41) A range's status that
     comes before its parent's run knows its ranges is held for it
     (`EarlyChunkUpdates`, `methodUpdateChunkStatus`). It was dropped, so a
     range that failed first was never retried. JVM test
     `EarlyChunkUpdatesTest`.
  AE. (2026-12-13, docs/DOWNLOADS.md §13.46) A failure after progress gives a
     download, or a range, all its retries back (`retriesAfterProgress`, in
     Kotlin and in Dart), so its waits start at 2 s again. They counted for
     the whole file. JVM test `RetriesAfterProgressTest`, Dart test
     `test/core/downloads/engine_retries_test.dart`.
  AF. (Android, 2026-12-13, docs/DOWNLOADS.md §13.48) A range's status and
     progress stored while the app was closed go to its download
     (`passChunkStatus`, `passChunkProgress`, from
     `retrieveLocallyStoredData`), as they do when it's open. The general
     retries took them, and ran each range on its own beside the resumed
     download's copy of it. Dart test
     `test/core/downloads/stored_range_status_test.dart`.
  AG. (Android 14+, 2026-12-13, docs/DOWNLOADS.md §13.48) A job shows its
     notification before it asks for a fresh URL (`TaskRunner.run`). Android
     gives it 10 s; where Cinemana never answers the request took them all,
     and Android killed the app ("required notification not provided").
  Marked `Cinemakom`. Upstream's 9.7.1 has the same condition.

- **No retries for an answer a retry can't change** (2026-12-08,
  docs/DOWNLOADS.md §13, F1): a final HTTP answer of 4xx (but 408 and 429)
  or 503 sets the task's `retriesRemaining` to 0, so it fails at once and
  the app acts on it: a fresh URL on a 403, starting over on a 412 (the
  file changed, `If-Match`), another CDN node on a 503. Before, a 412 was
  retried with the same stale `If-Match`, and a node's 503 on the same
  node, for up to 17 minutes (F0, §13.6). `retryCantChange` in
  `exceptions.dart` (exported), used by `base_downloader.dart`
  (`processStatusUpdate`) and `desktop/isolate.dart`
  (`processStatusUpdateInIsolate`); the same rule in Kotlin in
  `TaskRunner.kt`, before the final `processStatusUpdate`, so the
  notification shows the failure too. Marked `Cinemakom`.

- **Downloads in ranges that work on our CDN** (2026-12-08,
  docs/DOWNLOADS.md §13.10, F3), in Dart (`chunk.dart`,
  `desktop/parallel_download_isolate.dart`, `desktop/desktop_downloader.dart`,
  `desktop/isolate.dart`, `background_downloader.dart`) and Kotlin
  (`ParallelDownloadTaskRunner.kt`, `HoldingQueue.kt`):
  1. The size by `GET` with `Range: bytes=0-0` (and the task's headers),
     from the `Content-Range` total, which also counts as range support:
     the CDN answers `HEAD` with 403 and never sends `Accept-Ranges`.
  2. A chunk always starts and holds no slot in the holding queue:
     `maxConcurrent` counts parents only (before, a parent got one chunk at
     a time, and two parents filled every slot and waited forever).
  3. Chunks are `.<file name>.<n>.chunk` beside the destination, in the
     parent's `baseDirectory` and `directory` (not the temporary folder or
     app documents), and the join appends the others to the first and
     renames it: the file's size plus one chunk, never twice the file.
  4. A chunk gets the parent's `options` (the app's URL refresh) and the
     parent's `metaData` as `parentMetaData` in its own; on desktop each
     run's `onAuth` is logged (`log.finest`, the host only).
  `Chunk` is exported for the app's tests. Marked `Cinemakom`.

- **Recovery in ranges** (2026-12-09, docs/DOWNLOADS.md §13.12, F4), in
  Dart (`desktop/parallel_download_isolate.dart`, `desktop/desktop_downloader.dart`,
  `native_downloader.dart`, `chunk.dart`) and Kotlin
  (`ParallelDownloadTaskRunner.kt`):
  A. F1's rule for chunks (their retries are the parent's): no retries for
     a 4xx (but 408 and 429) or a 503.
  B. A chunk's final failure pauses the other chunks and posts the parent's
     chunk list as its resume data before the parent fails (before: every
     chunk canceled, its bytes deleted, no resume data).
  C. On resume, a chunk that isn't complete is `enqueued` again.
  D. A resumed chunk takes the parent's URL (`resumeChild` on desktop,
     `resumeChunkTasks` on Android), keeping its own `Range`.
  E. A chunk's retry resumes from its resume data when it has some: a new
     `retryChild` message (before: `enqueueChild`, its range from the
     start); on desktop not once the parent has stopped.
  F. (desktop) A killed download continues: a partial file is named after
     its task (`tempFilenameFor` in `utils.dart`, used by
     `desktop/download_isolate.dart`, which starts the file over on a run
     that isn't a resume); a download in ranges posts its chunk list as
     resume data when it makes the chunks; `rescheduleKilledTasks` asks
     `continueKilledTasks` (`base_downloader.dart`, desktop in the new
     `desktop/killed_tasks.dart`) to resume what it can find before
     enqueuing the rest, never a chunk by itself.
  G. (desktop, 2026-12-09, docs/DOWNLOADS.md §2 decision 15) A resume that
     fails before the server answers (a dead connection) posts back the
     resume data it started with (`desktop/download_isolate.dart`): the
     engine drops a task's resume data when a run starts, so its own retry
     started the file over (Android's `prepResumeAfterFailure` change above
     does the same there).
  H. (Android, 2026-12-09, docs/DOWNLOADS.md §2 decision 17) The app's own
     notification after its check of a finished file: a new channel method
     `verdictNotification` (`BDPlugin.kt`) runs `UpdateNotificationWorker`
     with a `verdict` flag, which posts the task's complete or error
     notification from the config it's given, or removes it, under an ID of
     its own (`verdictNotificationIdFor`, used by `Notifications.kt`'s
     `updateNotification`), so the engine's removal of its own notification
     can't take it away; a tap is the task's tap. In Dart,
     `FileDownloader.verdictNotification` (`file_downloader.dart`,
     `base_downloader.dart`, `native_downloader.dart`); a no-op off Android.
  I. (Android, 2026-12-09, docs/DOWNLOADS.md §13.15) A chunk's retry,
     waiting 4–32 s after a failure, is dropped once the download's run has
     stopped (`ParallelDownloadTaskRunner.chunkStatusUpdate`, the
     completer already completed): before, it ran a second copy of the
     chunk beside the one the resume started (E's rule on desktop).
  J. (2026-12-09, docs/DOWNLOADS.md §13.16) A chunk's file name ends in the
     destination's own extension: `.<file name>.<n>.chunk<.ext>`
     (`ParallelDownloadTaskRunner.kt`, `desktop/parallel_download_isolate.dart`).
     Android refuses any file in `Movies/` whose extension isn't a video's
     (EPERM), so every download in ranges there failed.
  K. (2026-12-09, docs/DOWNLOADS.md §13.17) A chunk that completes counts as
     all its bytes, and the parent's progress is sent at once
     (`chunkStatusUpdate` in `ParallelDownloadTaskRunner.kt` and
     `desktop/parallel_download_isolate.dart`). Before, a chunk's last
     progress was its last throttled one (below 1), so the bar stood short
     of 100% for the whole join and reached it only with "complete".
     With it, the speed is sampled over at least 400 ms (`updateProgressAndNotify`
     in `TaskRunner.kt`, `processProgressUpdateInIsolate` in
     `desktop/isolate.dart`; §13.18): K's update comes a few ms after the
     last, and its jump made speeds of hundreds of MB/s.
  L. (2026-12-09, docs/DOWNLOADS.md §13.19) Android: a download in ranges
     says paused (or failed) only once its chunks have stopped, up to 10 s
     (`awaitChunksStopped` in `ParallelDownloadTaskRunner.kt`), and a chunk
     waiting to retry is `waitingToRetry`, not running. Before, the parent
     said paused at once and a resume right after found no resume data for
     some chunks: they started from 0.
  M. (2026-12-10, docs/DOWNLOADS.md §13.21) Android: a download in ranges
     stopped by the system (the network gone: its job's constraint) keeps
     its chunks as a failure does: pauses them, stores their list as resume
     data and fails "stopped by the system" (`keepChunksAfterStop`, from the
     tester and from `process`'s catch, where the stop's cancel lands). Its
     `finally` completes the run's completer, so no chunk retry outlives it
     (patch I's check). `TaskRunner.isTaskCanceled` is protected for it.
     Before, the chunks were canceled, their resume data lost and their
     files deleted by the app's cleanup; then, with the keep, their retries
     ran when the network came back beside the app's resume: two copies of
     each chunk on one file, a 416 and a start over.
  N. (2026-12-10, docs/DOWNLOADS.md §13.22) Android's patch F: a download
     running when the app was killed continues from its bytes. Partial files
     are named after their task (`tempFilenameFor`, as Dart's); a parent
     stores its chunk list as resume data when it makes them; WorkManager's
     own re-runs are skipped for a chunk unless the parent run that knows it
     is live in the process (`ParallelDownloadTaskRunner.ownsChunk`), and
     always for a parent; `NativeDownloader.continueKilledTasks` runs
     `continueKilled` (killed_tasks.dart, which now takes the folder and
     accepts a chunk list stored with either start byte) in the configured
     temp folder. Before, WorkManager restarted the chunks from 0 with no
     parent, the app's start enqueued the parent from 0 beside them, and a
     416 started it over.
  O. (Android, 2026-12-11, docs/DOWNLOADS.md §13.24) Ranges written in
     place: each chunk writes into the first chunk's file beside the
     destination at its own offset (`InPlaceOutputStream` in the new
     `InPlaceChunk.kt`, used by `DownloadTaskRunner.kt` for a chunk whose
     `ChunkTaskMetaData.inPlaceFile` is set; `createChunks` sets it), and its
     partial file in the temp folder is a marker, a sparse file whose length
     is the bytes written; the join is a rename (`finishInPlace` in
     `ParallelDownloadTaskRunner.kt`), which deletes the markers. A resume
     with every chunk complete finishes at once, and a file already joined
     counts as finished (`stitchChunks` in Kotlin and in
     `desktop/parallel_download_isolate.dart`); `continueKilled`
     (`desktop/killed_tasks.dart`) continues from a whole file and judges an
     in-place chunk by its marker or its stored status. Before, every chunk
     was copied from the temp folder into `Movies/` (another mount: EXDEV)
     and the join copied three of four again. JVM tests in `android/src/test`
     (`InPlaceOutputStreamTest`, `build.gradle` adds the folder).
  P. (Android, 2026-12-11, docs/DOWNLOADS.md §13.25) Part MD5s while
     downloading: `createChunks` reads the multipart ETag's part size
     (`InPlaceTarget.partSizeOf`) and starts the ranges on part boundaries;
     `ChunkTaskMetaData` carries `partSize` and `fileSize`; an in-place chunk
     hashes the parts it holds as it writes them (`PartHasher` in
     `InPlaceChunk.kt`) into `<temp folder>/md5/<parent>/<chunk>`, and
     `finishInPlace` merges them into `<temp folder>/md5/<parent>.parts` for
     the app's check. `tempFilenameFor` is exported. JVM tests in
     `PartHasherTest`.
  Q. (Android, 2026-12-12, docs/DOWNLOADS.md §13.27) The finish hashes what
     the ranges couldn't, and waits for the app's check: after the rename,
     `finishInPlace` (`writeFinishDigests`) has `FinishDigests`
     (`InPlaceChunk.kt`) read the parts the ranges left out, or, for a
     plain-MD5 ETag (a single-part file), the whole file as one part of its
     size, up to 4 GiB, into the `.parts` file (the ETag is the task's
     `If-Match`). Then the run says complete early (`TaskRunner.afterComplete`
     and `sendCompleteNow`; the end of the run sends no second one) and stays
     open until the app posts its verdict (`verdictNotification` adds the
     task to `BDPlugin.verdictTaskIds`), a cancel or stop, or 5 minutes; not
     when no Flutter side is attached. JVM tests in `FinishTest`.
  R. (Android, 2026-12-12, docs/DOWNLOADS.md §13.27) A finish in place whose
     file isn't whole keeps it when a range's marker falls short of its size
     (`InPlaceFinish.shortRanges`): those ranges are set back to failed with
     their markers as resume data, the chunk list is posted, and the run
     fails as a connection error, so the app (or, for a parent that was
     resumed, the engine's own retry) resumes them. Only
     when every marker is full (the file was changed or deleted outside) do
     the file and markers go, as before. The finish's file decision is
     `InPlaceFinish.step`. JVM tests in `FinishTest`.
  S. (Android, 2026-12-12, docs/DOWNLOADS.md §13.27) A Pause that comes
     while the system stops a parallel run (its coroutine canceled before
     the tester sees the Pause) pauses: `ParallelDownloadTaskRunner` overrides
     `handlePause` to pause and stop the chunks, post their list as resume
     data and say paused. The base answer was a failure ("paused but cannot
     resume"), which the engine retried 2 s later, downloading under a row
     that said Paused.
  T. (Android, 2026-12-12, docs/DOWNLOADS.md §13.29) A JobScheduler re-run of
     a download in ranges is skipped, as patch N skips WorkManager's: every
     UIDT job carries a new run token (`UidtReRuns.keyRunToken`, set in
     `BDPlugin`), the token of a task's run that started is kept in the
     preferences, and `UIDTJobService.onStartJob` ends a run whose token
     started already (the same job run again after the app was updated or
     killed, with its first run's extras: it would start from 0). The app
     continues it from its ranges on its next start. JVM tests in
     `UidtReRunTest`.
  U. (Android, 2026-12-12, docs/DOWNLOADS.md §13.30) The notification of a
     download in ranges pauses and resumes it: the parent says it can resume
     once its ranges exist or on a resume (`canPauseFromNotification`, so the
     notification gets its Pause button), and the notification's Resume of a
     `ParallelDownloadTask` goes to the Dart side (`resumeFromNotification`
     in `NotificationReceiver`, handled in `native_downloader.dart` by
     `FileDownloader().resume`), which resumes its ranges; the native side
     has neither their list nor their resume.
  V. (Android, 2026-12-12, docs/DOWNLOADS.md §13.31) More than 4 ranges are
     never more than a multipart file's parts, down to 4
     (`InPlaceTarget.rangesFor`, used by `createChunks`), so each range
     still holds whole parts and hashes them (patch P). JVM test in
     `PartHasherTest`.
  W. (2026-12-12, docs/DOWNLOADS.md §13.32) Three parts. (1) Android:
     `pause` answers false for a task still in the holding queue, as on
     desktop (`methodPause`): the app stops it itself at once, instead of
     waiting 15 s for a `paused` that never came. (2) Android: a download in
     ranges resumed while another runs keeps its ranges waiting too: Dart
     asks `rangesWait` (`HoldingQueue.mustWait`) before the resume, and the
     parent's run posts `resumeChunks` when it starts. Before, its ranges ran
     at once, with no parent to hear them end: the download then stayed
     "running" for good, and the queue behind it waited. (3) Both: a Pause
     that finds every range complete leaves the run to its finish
     (`everyRangeDone`, `pauseParallelDownloadTask`). JVM test `MustWaitTest`.
  X. (2026-12-12, docs/DOWNLOADS.md §13.33) A Pause that comes before the run
     knows its ranges (just after a start, before the server's answer, or
     just after a resume) waits for them: they are saved and none starts.
     Before, the empty list was saved as the resume data, and the download
     could never continue. An empty list found on a resume starts from 0.
  Y. (Android, 2026-12-12, docs/DOWNLOADS.md §13.34) A range that starts a
     download in place makes the download's folder (`InPlaceOutputStream`,
     a fresh run only). Before, the folder was there only when the app had
     saved subtitles in it, and a title without any failed. JVM test in
     `InPlaceOutputStreamTest`.
  Z. (Android, 2026-12-12, docs/DOWNLOADS.md §13.35) The "Downloaded"
     notifications (patch H) of one series are one Android group
     (`verdictNotification`'s `group`, `VerdictGroup`): the group's summary
     is posted with its first episode and removed with its last. JVM test
     `VerdictGroupTest`.
  AA. (2026-12-12, docs/DOWNLOADS.md §13.38) A download in ranges counts each
     range by its size in its progress (`progressBySize`; desktop:
     `parentTaskProgress`). The library averages them as equals, but since
     patch P they follow the file's parts: 2.47 GB shown for 2.37 GB saved.
     JVM test `ProgressBySizeTest`.
  AB. (Android, 2026-12-12, docs/DOWNLOADS.md §13.39) A range's marker moves
     only after the video's bytes are synced to the disk
     (`InPlaceOutputStream.mark`, at most once in 3 s a range), so a power
     cut can't leave a marker past bytes that were never saved. JVM tests in
     `InPlaceOutputStreamTest`.
  AH. (Windows, 2026-12-12, docs/DOWNLOADS.md §13.49) A finished range's file
     is hidden in Explorer: `setHiddenOnWindows` (`desktop/hidden_file.dart`,
     `package:ffi`) hides the partial file just before it is copied beside
     the destination (the copy keeps the attribute), and `stitchChunks` shows
     the joined file before it gets its name. Tests in `hidden_file_test`.
  AI. (Windows, 2026-12-12, docs/DOWNLOADS.md §13.50) The join waits for a
     file another program has open (`whileBusy`, `desktop/busy_file.dart`):
     before, a refused rename or delete failed the join, which deletes every
     range. A range that stays open is removed later, and a joined file that
     stays open is copied into place. Tests in `join_busy_test`.
  AJ. (desktop, 2026-12-12, docs/DOWNLOADS.md §13.53) A resumed download in
     ranges stores its chunk list again (`doParallelDownloadTask`, the resume
     branch), as a first start does (patch F), so an app killed after a
     resume continues from its bytes.
  AK. (desktop, 2026-12-12, docs/DOWNLOADS.md §13.55) A download ends as soon
     as it's told to pause or cancel (`untilStopped`, `answerOrStop` in
     `desktop/isolate.dart`), not at its next bytes: on a dead connection none
     came, and it lived on for 60 s beside the resumed one. A range never runs
     twice at once (`_runs`, `_untilEnded`), and a pause that reaches a range
     still starting is kept (`_pauseOnStart`). `downloads_cdn_test` 11 and 12.
  AL. (desktop, 2026-12-13, docs/DOWNLOADS.md §13.56) A full disk loses
     nothing: a finished file is renamed into place, copied only between two
     drives (`moveIntoPlace`, `desktop/move_file.dart`); a full disk ends the
     retries (`diskIsFull` in `exceptions.dart`); a failed download's resume
     data goes by its file's length (`_resumableBytes`); a join that fails
     deletes no range and goes on where it stopped (`_joined`,
     `_recheckRanges`). `join_busy_test`, `downloads_full_disk_test`.
  Marked `Cinemakom`.
