import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show PluginUtilities;

import 'package:background_downloader/background_downloader.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

// The one exception to core not reaching into data: the URL refresh runs in
// the engine's callback isolate and needs the streams endpoint and parser.
import '../../data/repositories/download_url_refresh.dart';
import '../diagnostics/event_log.dart';
import '../network/api_client.dart';
import '../network/cdn.dart';
import '../platform/open_video.dart';
import '../platform/platform_info.dart';
import 'downloader.dart';
import 'file_check.dart';
import 'kept_resume_store.dart';

/// [Downloader] on background_downloader: WorkManager / UIDT on Android,
/// an isolate on desktop. The only file that imports it.
///
/// Two additions for slow connections and huge files (docs/DOWNLOADS.md
/// §5.5): resume data survives a final failure ([KeptResumeStore]), and a
/// URL about to expire is replaced before each run ([refreshSignedUrl]).
class BackgroundFileDownloader implements Downloader {
  /// [retries]: how often a dropped connection is retried before the task
  /// fails (docs/DOWNLOADS.md §5.1, §5.5: the library's maximum, 10,
  /// exponential 2 s to 512 s). Tests lower it.
  ///
  /// [chunks]: ranges per download (docs/DOWNLOADS.md §13.10). 1, the
  /// default, is one task a download, two downloads at a time. More is one
  /// download at a time (rule 11) as a `ParallelDownloadTask` of that many
  /// ranges, through our patches to the library; off until F4 proves its
  /// recovery, and on Android until the phone has run it (§13.8).
  BackgroundFileDownloader({this.retries = 10, int chunks = 1})
    : assert(chunks >= 1),
      _chunks = chunks;

  final int retries;

  /// Ranges per download started from now on (see the constructor).
  int get chunks => _chunks;
  int _chunks;
  int _maxRunning = 2;

  /// Changes [chunks] for downloads started from now on, and the holding
  /// queue's limit with it (rule 11). One engine per process, so the tests
  /// that compare ranges with one connection switch it here.
  Future<void> setChunks(int n) async {
    assert(n >= 1);
    _chunks = n;
    if (_started) {
      await _fd.configure(globalConfig: [(Config.holdingQueue, _queueLimit)]);
    }
  }

  /// Rule 11: in ranges, one download at a time (its chunks don't count:
  /// our patch to the holding queue).
  (int, int?, int?) get _queueLimit =>
      (_chunks > 1 ? 1 : _maxRunning, null, null);

  // background_downloader is one engine per process, and it takes its
  // storage only on its first construction: every instance shares both.
  static final _storage = _MirroredStorage();
  static final _fd = FileDownloader(persistentStorage: _storage);
  final _kept = KeptResumeStore(
    () async => p.join(
      (await getApplicationSupportDirectory()).path,
      'cinemakom_kept_resume.json',
    ),
  );

  /// Keeps still being written after a final failure, by task: Retry and
  /// [canResume] wait for them, or a Retry tapped at once would start over
  /// (a download in ranges reads each chunk's resume data first).
  final _keeping = <String, Future<void>>{};

  /// Tasks [stop] is cancelling: their `canceled` leaves the kept resume
  /// data alone.
  final _stopping = <String>{};

  /// Tasks [pause] has asked to pause, until the engine says they have:
  /// completed by their `paused` (or a final state).
  final _pausing = <String, Completer<void>>{};

  /// Tasks whose last run has ended (complete or failed): a Pause that comes
  /// just after that gets no `paused`, so [pause] doesn't wait for one.
  final _ended = <String>{};

  /// Pauses the engine hasn't said it took yet ([pauseUnconfirmed]).
  final _unconfirmedPauses = <String>{};

  @override
  bool pauseUnconfirmed(String taskId) => _unconfirmedPauses.contains(taskId);

  /// How long [pause] waits for the engine's `paused`: longer than a
  /// download in ranges waits for its chunks (10 s, patch L).
  static const _pauseWait = Duration(seconds: 15);
  final _events = StreamController<DownloaderEvent>.broadcast();
  final _taps = StreamController<String>.broadcast();
  bool _started = false;
  String? _partialDir;

  /// Where this session's earlier partial files are ([usePartialDir]).
  final _oldPartialDirs = <String>{};

  /// Fail a download when less than this would be left free (MB).
  static const spaceReserveMb = downloadSpaceReserveMb;

  @override
  Stream<DownloaderEvent> get events => _events.stream;

  @override
  Stream<String> get notificationTaps => _taps.stream;

  @override
  Future<void> start({String? partialDir, int maxRunning = 2}) async {
    if (_started) return;
    _started = true;
    _partialDir = partialDir;
    _maxRunning = maxRunning;
    // A saved task carries the URL refresh ([refreshOptions]) as a callback
    // handle, which the engine turns back into the function through this
    // process's callback cache. On desktop that cache starts empty (nothing
    // is kept on disk), so a task the engine continued after the app was
    // killed, before the app had made a task of its own, found no function
    // and failed ("type 'Null' is not a subtype of type '(Task) =>
    // Future<Task?>'", docs/DOWNLOADS.md §13.23). Asking for the handle
    // puts the hook in the cache first.
    PluginUtilities.getCallbackHandle(refreshSignedUrl);
    await _storage.loadMirror();
    await _fd.configure(
      globalConfig: [
        (Config.holdingQueue, _queueLimit),
        (Config.checkAvailableSpace, spaceReserveMb),
      ],
      // Multi-GB files: keep partial files on the same external volume as
      // Movies/Cinemakom so finishing is a rename, and run every Android
      // download in a foreground service (docs/DOWNLOADS.md §5.1, §5.6).
      androidConfig: [
        (Config.useCacheDir, Config.never),
        (Config.runInForeground, Config.always),
        if (partialDir != null) (Config.tempFilePath, partialDir),
      ],
      // /tmp is often RAM (tmpfs); keep partial files on the target disk.
      desktopConfig: [
        if (partialDir != null) (Config.tempFilePath, partialDir),
      ],
    );
    _fd.registerCallbacks(
      taskNotificationTapCallback: (task, type) => _taps.add(task.taskId),
    );
    // Lives as long as the app (the service is never disposed).
    _fd.updates.listen(onUpdate);
    // Tracks tasks in its database, reconciles what finished while the app
    // was closed, and reschedules tasks the OS killed.
    await _fd.start();
  }

  @override
  Future<void> usePartialDir(String dir) async {
    if (!isDesktop || dir == _partialDir) return;
    if (_partialDir case final old?) _oldPartialDirs.add(old);
    _oldPartialDirs.remove(dir);
    _partialDir = dir;
    await _fd.configure(desktopConfig: [(Config.tempFilePath, dir)]);
  }

  /// The engine's status as the app's. The exception's type isn't always
  /// right: on desktop a refused or dropped connection arrives as a
  /// `TaskFileSystemException` ("ClientException with SocketException"),
  /// and on Android every `IOException` but a socket one does (an unknown
  /// host, a TLS error, a stream cut short). Those would read "Couldn't
  /// save the file" and never continue by themselves, so the description is
  /// checked for network errors too ([networkErrors]).
  @visibleForTesting
  static DownloaderStatus statusFrom(
    String id,
    TaskStatus status,
    TaskException? exception, {
    int? responseStatusCode,
  }) {
    final http = exception is TaskHttpException
        ? exception.httpResponseCode
        : responseStatusCode;
    final description = exception?.description.toLowerCase() ?? '';
    final isSpace =
        exception is TaskFileSystemException &&
        (diskIsFull(exception) || _spaceErrors.any(description.contains));
    // The OS or the engine stopped the task ("Task timed out", Android's
    // work limit). A connection that went silent is a network error, on
    // desktop ("Connection timed out", the 60 s read timeout) as on Android
    // (`SocketTimeoutException`), so both continue the same way
    // (docs/DOWNLOADS.md §13.6 point 1).
    final isTimedOut = description.contains('task timed out');
    final isNetwork =
        exception is TaskConnectionException ||
        networkErrors.any(description.contains);
    return DownloaderStatus(
      id,
      _state(status),
      httpCode: http != null && http > 0 ? http : null,
      noSpace: isSpace,
      fileError: exception is TaskFileSystemException && !isSpace && !isNetwork,
      connectionError: isNetwork && !isTimedOut,
      resumeError: exception is TaskResumeException,
      timedOut: isTimedOut,
      // Its text can hold the signed URL (Dart's ClientException names
      // it): never its query in the log or the row (AGENTS.md, Logging)
      detail: exception == null
          ? null
          : ApiClient.scrubForLog(exception.toString()),
    );
  }

  /// What a network error's description contains (lower case): Dart's
  /// (desktop) and Java's (Android, `e.toString()`).
  @visibleForTesting
  static const networkErrors = [
    'socketexception',
    'clientexception',
    'httpexception',
    'handshakeexception',
    'connection refused',
    'connection reset',
    'connection closed',
    'connection abort',
    'network is unreachable',
    'failed host lookup',
    'unknownhostexception',
    'sslexception',
    'eofexception',
    // Android: javax.net.ssl.SSLProtocolException, java.net.ProtocolException
    // ("unexpected end of stream"), HTTP/2's StreamResetException.
    'protocolexception',
    'unexpected end of stream',
    'streamresetexception',
    'connectexception',
    'noroutetohostexception',
  ];

  /// A full disk in words: the engine's own check and ENOSPC on Android.
  /// Desktop goes by the error's number ([diskIsFull]). Not just "space": a
  /// folder may be called that.
  static const _spaceErrors = [
    'insufficient space',
    'no space left',
    'enospc',
    'not enough space',
    'disk full',
    'disk is full',
  ];

  /// A progress update as the app's, or `null` for the negative values the
  /// engine uses as status signals (failed, paused, …), which come as
  /// status updates too. `networkSpeed` is in MB/s.
  @visibleForTesting
  static DownloaderProgress? progressFrom(TaskProgressUpdate update) {
    if (update.progress < 0) return null;
    return DownloaderProgress(
      update.task.taskId,
      fraction: update.progress.clamp(0, 1).toDouble(),
      expectedBytes: update.hasExpectedFileSize
          ? update.expectedFileSize
          : null,
      bytesPerSecond: update.hasNetworkSpeed
          ? update.networkSpeed * 1024 * 1024
          : null,
      timeLeft: update.hasTimeRemaining ? update.timeRemaining : null,
    );
  }

  @visibleForTesting
  void onUpdate(TaskUpdate update) {
    final id = update.task.taskId;
    switch (update) {
      case TaskStatusUpdate(:final status, :final exception):
        // Not a cancel: the same id may already be on its way again.
        if (status.isFinalState && status != TaskStatus.canceled) {
          _ended.add(id);
        } else {
          _ended.remove(id);
        }
        if (status == TaskStatus.paused || status.isFinalState) {
          _pausing.remove(id)?.complete();
          _unconfirmedPauses.remove(id);
        }
        // The engine has just cleared this task's resume data. A failure
        // keeps it for Retry; a finished or cancelled task needs none.
        if (status.isFinalState) {
          final cleared = _storage.takeCleared(id);
          if (status == TaskStatus.failed && cleared != null) {
            // Never throws: Retry waits for it
            final keep = _keep(cleared).onError((Object _, StackTrace _) {});
            _keeping[id] = keep;
            unawaited(
              keep.whenComplete(() {
                if (_keeping[id] == keep) _keeping.remove(id);
              }),
            );
          } else if (status == TaskStatus.canceled && _stopping.remove(id)) {
            // stop() kept it before cancelling
          } else if (status != TaskStatus.failed) {
            unawaited(_kept.remove(id));
          }
        }
        _events.add(
          statusFrom(
            id,
            status,
            exception,
            responseStatusCode: update.responseStatusCode,
          ),
        );
      case TaskProgressUpdate():
        if (progressFrom(update) case final progress?) _events.add(progress);
    }
  }

  static DownloaderState _state(TaskStatus s) => switch (s) {
    TaskStatus.enqueued || TaskStatus.waitingToRetry => DownloaderState.queued,
    TaskStatus.running => DownloaderState.running,
    TaskStatus.paused => DownloaderState.paused,
    TaskStatus.complete => DownloaderState.complete,
    TaskStatus.canceled => DownloaderState.canceled,
    TaskStatus.failed || TaskStatus.notFound => DownloaderState.failed,
  };

  @override
  Future<void> setNotices(DownloadNotices n) async {
    _fd.configureNotification(
      running: TaskNotification(
        '{displayName}',
        '${n.running} · {progress} · {networkSpeed} · {timeRemaining}',
      ),
      // No complete notification: the engine's would come before the
      // check, so the app posts its own after it (showVerdict, decision 17)
      error: TaskNotification('{displayName}', n.failed),
      paused: TaskNotification('{displayName}', '${n.paused} · {progress}'),
      progressBar: true,
    );
  }

  @override
  Future<void> askForStorage() async {
    if (!isAndroid) return;
    // Only Android 7–9 asks (WRITE_EXTERNAL_STORAGE); later versions answer
    // granted without a dialog.
    final permissions = _fd.permissions;
    const type = PermissionType.androidSharedStorage;
    try {
      if (await permissions.status(type) != PermissionStatus.granted) {
        await permissions.request(type);
      }
    } on Object {
      // Without it, downloads stay in the app's folder (§5.6).
    }
  }

  @override
  Future<void> askToNotify() async {
    if (!isTouchMobile) return;
    final permissions = _fd.permissions;
    if (await permissions.status(PermissionType.notifications) !=
        PermissionStatus.granted) {
      await permissions.request(PermissionType.notifications);
    }
  }

  @visibleForTesting
  DownloadTask taskFor(DownloadJob job) => _task(job);

  DownloadTask _task(DownloadJob job) => chunks > 1
      ? ParallelDownloadTask(
          taskId: job.taskId,
          url: job.url,
          chunks: job.ranges ?? chunks,
          headers: job.headers,
          baseDirectory: _base(job.spot.baseDirectory),
          directory: job.spot.directory,
          filename: job.spot.fileName,
          displayName: job.displayName,
          updates: Updates.statusAndProgress,
          retries: retries,
          metaData: job.quality ?? '',
          options: refreshOptions(job.url, job.quality),
          transferHints: {TransferHint.userInitiated, TransferHint.largeFile},
        )
      : DownloadTask(
          taskId: job.taskId,
          url: job.url,
          headers: job.headers,
          baseDirectory: _base(job.spot.baseDirectory),
          directory: job.spot.directory,
          filename: job.spot.fileName,
          displayName: job.displayName,
          updates: Updates.statusAndProgress,
          retries: retries,
          metaData: job.quality ?? '',
          options: refreshOptions(job.url, job.quality),
          // Pausable (also across Android's 9-minute work limit) and, with a
          // notification, a user-initiated transfer on Android 14+.
          transferHints: {TransferHint.userInitiated, TransferHint.largeFile},
        );

  /// The engine's `Auth` hook as a URL refresh before **every** run of a
  /// signed URL (its own retries, rescheduled tasks, resumes): the "token"
  /// always counts as expired, so the engine calls [refreshSignedUrl] each
  /// time. A URL's `Expires` can't be trusted (docs/DOWNLOADS.md §13.2 rule
  /// 16, API.md §3 *Signed URLs over an expiry*). No access parameters: the
  /// URL is left as is.
  @visibleForTesting
  static TaskOptions? refreshOptions(String url, String? quality) {
    if (signedUrlExpiry(url) == null || quality == null || quality.isEmpty) {
      return null;
    }
    return TaskOptions(
      auth: Auth(
        accessTokenExpiryTime: alwaysExpired,
        onAuth: refreshSignedUrl,
      ),
    );
  }

  /// What [refreshOptions] gives as the URL's "token" expiry: long past.
  @visibleForTesting
  static final alwaysExpired = DateTime.fromMillisecondsSinceEpoch(
    0,
    isUtc: true,
  );

  /// Keeps the resume data a final failure cleared (see [KeptResumeStore]).
  /// Only a partial file on disk can be continued.
  Future<void> _keep(ResumeData d) => d.task is ParallelDownloadTask
      ? _keepRanges(d)
      : _kept.keep(
          d.task.taskId,
          d.toJson(),
          tempPath: d.data,
          startByte: d.requiredStartByte,
        );

  /// A download in ranges (docs/DOWNLOADS.md §13.12): its data is the chunk
  /// list; each unfinished chunk's own resume data is kept with it, from
  /// the engine's storage or what it just cleared.
  Future<void> _keepRanges(ResumeData d) async {
    final List<Chunk> chunks;
    try {
      chunks = List<Chunk>.from(
        jsonDecode(d.data, reviver: Chunk.listReviver) as List,
      );
    } on Object {
      return;
    }
    final parts = <KeptPart>[];
    for (final chunk in chunks) {
      if (chunk.status == TaskStatus.complete) continue;
      final id = chunk.task.taskId;
      final r =
          await _storage.retrieveResumeData(id) ?? _storage.takeCleared(id);
      if (r == null) continue;
      parts.add((
        taskId: id,
        resume: r.toJson(),
        tempPath: r.data,
        startByte: r.requiredStartByte,
      ));
    }
    await _kept.keepRanges(d.task.taskId, d.toJson(), parts: parts);
  }

  /// Gives a failed task back its kept resume data, when the engine has
  /// none and the partial file is still whole. True when it can resume.
  Future<bool> _restoreKept(String taskId) async {
    await _keeping[taskId];
    if (await _storage.retrieveResumeData(taskId) != null) return true;
    final json = await _kept.usable(taskId);
    if (json == null) return false;
    try {
      await _storage.storeResumeData(ResumeData.fromJson(json));
      // A download in ranges: each chunk the engine has no resume data for
      // gets its kept one; the others start their ranges over.
      for (final part in (await _kept.usableParts(taskId)).entries) {
        if (await _storage.retrieveResumeData(part.key) == null) {
          await _storage.storeResumeData(ResumeData.fromJson(part.value));
        }
      }
      return true;
    } on Object {
      await _kept.remove(taskId);
      return false;
    }
  }

  static BaseDirectory _base(String name) =>
      BaseDirectory.values.asNameMap()[name] ?? BaseDirectory.root;

  @override
  Future<bool> enqueue(DownloadJob job) async {
    _unconfirmedPauses.remove(job.taskId);
    _ended.remove(job.taskId);
    // A task with this ID may linger from an earlier attempt.
    _stopping.remove(job.taskId);
    await _fd.database.deleteRecordWithId(job.taskId);
    final task = _task(job);
    unawaited(_verdict(task, null));
    _configureNotice(task, job.notice);
    return _fd.enqueue(task);
  }

  /// The per-task notification (§5.9). background_downloader keeps these in
  /// memory only, so a resume after a restart sets it again.
  void _configureNotice(Task task, DownloadTaskNotice? n) {
    if (n == null) return;
    _fd.configureNotificationForTask(
      task,
      running: TaskNotification(n.runningTitle, n.runningBody),
      paused: TaskNotification(n.pausedTitle, n.pausedBody),
      // complete: none, the app says it after its check (showVerdict)
      error: TaskNotification(n.errorTitle, n.errorBody),
      progressBar: true,
    );
  }

  Future<DownloadTask?> _known(String taskId) async {
    final task =
        await _fd.taskForId(taskId) ??
        (await _fd.database.recordForId(taskId))?.task ??
        (await _storage.retrieveResumeData(taskId))?.task;
    return task is DownloadTask ? task : null;
  }

  @override
  /// Returns once the engine says the task has paused, when its resume data
  /// is stored: a resume before that found none and started over. A
  /// download in ranges says so only when its chunks have stopped, which
  /// takes a moment on Android (patch L, docs/DOWNLOADS.md §13.19).
  Future<bool> pause(String taskId) async {
    if (_ended.contains(taskId)) return true;
    // Before anything is awaited: the run can end meanwhile, and says so once
    // (docs/DOWNLOADS.md §13.32).
    final paused = _pausing.putIfAbsent(taskId, Completer<void>.new);
    final task = await _known(taskId);
    if (paused.isCompleted) return true;
    if (task == null || !await _fd.pause(task)) {
      if (_pausing[taskId] == paused) _pausing.remove(taskId);
      return false;
    }
    final started = DateTime.now();
    try {
      await paused.future.timeout(_pauseWait);
    } on TimeoutException {
      _unconfirmedPauses.add(taskId);
      logEvent(
        'downloads',
        '$taskId: no paused from the engine after ${_pauseWait.inSeconds} s',
      );
    } finally {
      if (_pausing[taskId] == paused) _pausing.remove(taskId);
    }
    final ms = DateTime.now().difference(started).inMilliseconds;
    if (ms > 1000) {
      logEvent('downloads', '$taskId: the engine paused in $ms ms');
    }
    return true;
  }

  @override
  Future<bool> resume(
    String taskId,
    String? fresh, {
    DownloadTaskNotice? notice,
  }) async {
    _unconfirmedPauses.remove(taskId);
    _ended.remove(taskId);
    final restored = await _restoreKept(taskId);
    final task = await _known(taskId);
    if (task == null || !restored) return false;
    // An empty list of ranges, saved by a Pause that came too early
    // (§13.33): nothing to continue from, so the caller starts over.
    if ((await _storage.retrieveResumeData(taskId))?.data == '[]') {
      logEvent('downloads', '$taskId: no ranges in its resume data');
      return false;
    }
    unawaited(_verdict(task, null));
    _configureNotice(task, notice);
    // Resume sends the task it's given, so the partial file continues from
    // the fresh signed URL (docs/PLAN.md Phase 6), with every retry again
    // and the URL refresh set for the new URL.
    final url = fresh ?? task.url;
    final ok = await _fd.resume(
      task.copyWith(
        url: url,
        retriesRemaining: retries,
        options: refreshOptions(url, task.metaData),
      ),
    );
    if (ok) await _kept.remove(taskId);
    return ok;
  }

  /// Keeps the engine's resume data the way a final failure does, then
  /// cancels the task: the engine can't pause one waiting to retry, and its
  /// cancel clears that data. The partial file stays (a task between tries
  /// has no isolate to delete it), protected by the kept data.
  @override
  Future<void> stop(String taskId) async {
    _unconfirmedPauses.remove(taskId);
    await _keeping[taskId];
    final saved = await _storage.retrieveResumeData(taskId);
    if (saved != null) {
      final keep = _keep(saved).onError((Object _, StackTrace _) {});
      _keeping[taskId] = keep;
      await keep;
      if (_keeping[taskId] == keep) _keeping.remove(taskId);
    }
    logEvent(
      'downloads',
      '$taskId stop: ${saved == null
          ? 'the engine had no resume data'
          : await _kept.usable(taskId) != null
          ? 'resume data kept'
          : 'resume data not usable (start ${saved.requiredStartByte})'}',
    );
    _stopping.add(taskId);
    await _fd.cancelTaskWithId(taskId);
    await _fd.database.deleteRecordWithId(taskId);
  }

  @override
  Future<void> showVerdict(
    String taskId, {
    required String title,
    required String body,
    required bool ok,
    ({String id, String title})? group,
  }) async {
    if (!isAndroid) return;
    final task = await _known(taskId);
    if (task == null) {
      logEvent('downloads', '$taskId verdict: no task to notify for');
      return;
    }
    await _verdict(task, TaskNotification(title, body), ok: ok, group: group);
  }

  @override
  Future<void> clearVerdict(String taskId) async {
    if (!isAndroid) return;
    final task = await _known(taskId);
    if (task != null) await _verdict(task, null);
  }

  /// [FileDownloader.verdictNotification] (our patch H), which never
  /// throws here: a notification is never worth a failed download.
  Future<void> _verdict(
    Task task,
    TaskNotification? notification, {
    bool ok = true,
    ({String id, String title})? group,
  }) async {
    if (!isAndroid) return;
    try {
      await _fd.verdictNotification(task, notification, ok: ok, group: group);
    } on Object catch (e) {
      logEvent(
        'downloads',
        '${task.taskId} verdict notification failed: ${e.runtimeType}',
      );
    }
  }

  @override
  Future<void> cancel(String taskId) async {
    _stopping.remove(taskId);
    _unconfirmedPauses.remove(taskId);
    final known = await _known(taskId);
    if (known != null) unawaited(_verdict(known, null));
    await _kept.remove(taskId);
    await _fd.cancelTaskWithId(taskId);
    await _fd.database.deleteRecordWithId(taskId);
    final dir = _partialDir;
    if (dir != null) await deletePartHashes(dir, taskId);
  }

  /// Removes the part MD5s [taskId]'s ranges saved (patch P:
  /// `md5/<task>/<range>` in [partialDir]). The engine does it for a running
  /// download; a paused one has no run to do it (docs/DOWNLOADS.md §13.43).
  @visibleForTesting
  static Future<void> deletePartHashes(String partialDir, String taskId) async {
    final folder = Directory(
      p.join(partialDir, 'md5', tempFilenameFor(taskId)),
    );
    try {
      await folder.delete(recursive: true);
    } on FileSystemException {
      // Not there.
    }
    try {
      // Not while another download's are in it
      await folder.parent.delete();
    } on FileSystemException {
      // Not empty, or gone.
    }
  }

  @override
  Future<void> forgetRecord(String taskId) async {
    try {
      await _fd.database.deleteRecordWithId(taskId);
    } on Object catch (e) {
      logEvent('downloads', '$taskId record not dropped: $e');
    }
  }

  /// Read from the storage rather than `taskCanResume`, which waits for a
  /// task in the holding queue to start (it could hang forever).
  @override
  Future<bool> canResume(String taskId) async {
    await _keeping[taskId];
    return await _storage.retrieveResumeData(taskId) != null ||
        await _kept.usable(taskId) != null;
  }

  @override
  Future<Map<String, List<String>>> protectedTempFiles(
    Set<String> taskIds,
  ) async {
    final files = <String, List<String>>{};
    void add(String id, String path) {
      final paths = files[id] ??= [];
      if (!paths.contains(path)) paths.add(path);
    }

    for (final e in (await _kept.tempPaths(taskIds)).entries) {
      for (final path in e.value) {
        add(e.key, path);
      }
    }
    for (final d in await _storage.retrieveAllResumeData()) {
      // A download in ranges' own data is its chunk list, not a file; its
      // chunks' files count as its own.
      if (d.task is ParallelDownloadTask) continue;
      final (id, _) = d.task.group == chunkGroup
          ? refreshKey(d.task)
          : (d.task.taskId, null);
      if (id != null && taskIds.contains(id)) add(id, d.data);
    }
    return files;
  }

  /// The most a download can have, not the number new ones get: one started
  /// with more ranges may still be waiting (§13.31).
  @override
  int get tempFilesPerDownload =>
      _chunks > 1 ? math.max(_chunks, DownloadJob.maxRanges) : 1;

  /// The engine's merged part MD5s of [taskId] (patch P): `md5/<task>.parts`
  /// in the partial folder.
  File? _knownPartsFile(String taskId) {
    final dir = _partialDir;
    if (dir == null) return null;
    return File(p.join(dir, 'md5', '${tempFilenameFor(taskId)}.parts'));
  }

  @override
  Future<KnownParts?> knownParts(String taskId) async {
    final file = _knownPartsFile(taskId);
    if (file == null) return null;
    try {
      return KnownParts.parse(await file.readAsString());
    } on FileSystemException {
      return null;
    }
  }

  @override
  Future<void> forgetKnownParts(String taskId) async {
    final file = _knownPartsFile(taskId);
    if (file == null) return;
    try {
      await file.delete();
    } on FileSystemException {
      // Not there.
    }
    try {
      // Its folder, when no other download's parts are in it
      await file.parent.delete();
    } on FileSystemException {
      // Not empty, or gone.
    }
  }

  @override
  Future<void> sync() => _fd.resumeFromBackground();

  @override
  Future<Map<String, KnownTask>> known() async => knownFrom(
    await _fd.database.allRecords(),
    await _fd.allTasks(allGroups: true),
  );

  /// What the engine knows: its database [records], and the [live] tasks
  /// of its native and holding queues and those waiting to retry
  /// (docs/DOWNLOADS.md §5.4).
  @visibleForTesting
  static Map<String, KnownTask> knownFrom(
    List<TaskRecord> records,
    List<Task> live,
  ) {
    final out = <String, KnownTask>{};
    final liveIds = {for (final t in live) t.taskId};
    for (final r in records) {
      final state = _state(r.status);
      out[r.taskId] = KnownTask(
        state,
        fraction: r.progress >= 0 ? r.progress.clamp(0, 1).toDouble() : null,
        expectedBytes: r.expectedFileSize > 0 ? r.expectedFileSize : null,
        failure: state == DownloaderState.failed
            ? statusFrom(r.taskId, r.status, r.exception)
            : null,
        waitsToRetry: r.status == TaskStatus.waitingToRetry,
        live: liveIds.contains(r.taskId),
      );
    }
    // `allTasks` lists paused tasks too, so a paused (or finished) record
    // keeps its state: only a task without a live record counts as queued
    // (PR #4 review, critical 3).
    for (final t in live) {
      final existing = out[t.taskId];
      if (existing == null ||
          existing.state == DownloaderState.failed ||
          existing.state == DownloaderState.canceled) {
        out[t.taskId] = KnownTask(
          DownloaderState.queued,
          fraction: existing?.fraction,
          expectedBytes: existing?.expectedBytes,
        );
      }
    }
    return out;
  }

  @override
  Future<List<String>> tempDirs() async {
    final dirs = <String>{};
    if (_partialDir != null) dirs.add(_partialDir!);
    dirs.addAll(_oldPartialDirs);
    if (isMobile) {
      try {
        dirs.add((await getApplicationSupportDirectory()).path);
      } on Object {
        // Ignore if unavailable.
      }
    }
    if (isAndroid) {
      try {
        final ext = await getExternalStorageDirectory();
        if (ext != null) dirs.add(ext.path);
      } on Object {
        // Ignore if unavailable.
      }
    }
    return dirs.toList();
  }

  @override
  Future<String> pathOf(FileSpot spot) => DownloadTask(
    url: 'https://localhost',
    baseDirectory: _base(spot.baseDirectory),
    directory: spot.directory,
    filename: spot.fileName,
  ).filePath();

  @override
  Future<bool> openWith(
    String filePath, {
    String? title,
    List<SubtitleFile> subtitles = const [],
    bool showSubtitles = true,
  }) async {
    if (isAndroid && subtitles.isNotEmpty) {
      // The engine's openFile hands over the video alone
      // (docs/DOWNLOADS.md §13.45)
      final opened = await openVideo(
        filePath,
        title: title,
        subtitles: subtitles,
        showSubtitles: showSubtitles,
      );
      if (opened) return true;
    }
    try {
      // Android: ACTION_VIEW through the library's FileProvider, which covers
      // the public Movies folder (docs/DOWNLOADS.md §5.6).
      return await _fd.openFile(filePath: filePath, mimeType: 'video/mp4');
    } on Object catch (e) {
      logEvent('downloads', 'open with failed: ${e.runtimeType}');
      return false;
    }
  }

  @override
  Future<String?> moveToGallery(
    String filePath, {
    required String mimeType,
  }) async {
    if (!isAndroid) return null;
    try {
      // Android 7–9 needs the storage permission for it; later versions
      // add it through MediaStore without one.
      await askForStorage();
      return await _fd.moveFileToSharedStorage(
        filePath,
        SharedStorage.images,
        directory: 'Cinemakom',
        mimeType: mimeType,
      );
    } on Object catch (e) {
      logEvent('poster', 'to the gallery failed: ${e.runtimeType}');
      return null;
    }
  }
}

/// Before each run of a download, asks the API for a fresh URL in the same
/// quality (docs/DOWNLOADS.md §5.5, §13.2 rule 16), on the node the task
/// was downloading from ([onSameNode]). Called by background_downloader's
/// `Auth` hook from native code, in a background isolate on Android: top
/// level, an entry point, no app state. Any problem keeps the old URL; the
/// app's own 403 handling is the fallback.
///
/// A range of a download in ranges (a `chunk` task, §13.10 patch 4) is
/// asked for by its parent's ID and quality, from its own metadata, and
/// keeps its own `Range` and node.
///
/// It runs in the engine's isolate, so it can't write the activity log; in
/// debug builds the engine reports each run's refresh ("onAuth", our patch
/// in `isolate.dart`) through its own logger.
@pragma('vm:entry-point')
Future<Task?> refreshSignedUrl(Task task) async {
  if (task is! DownloadTask || task.metaData.isEmpty) return null;
  try {
    final (videoId, quality) = refreshKey(task);
    if (videoId == null || quality == null || quality.isEmpty) return null;
    final url = await freshDownloadUrl(
      videoId,
      quality,
    ).timeout(const Duration(seconds: 20));
    if (url == null) return null;
    final next = onSameNode(url, task.url);
    return task.copyWith(
      url: next,
      options: BackgroundFileDownloader.refreshOptions(next, quality),
    );
  } on Object {
    return null;
  }
}

/// background_downloader's group for the ranges of a `ParallelDownloadTask`
/// (`BaseDownloader.chunkGroup`, not exported; a test pins it).
const chunkGroup = 'chunk';

/// The download a task's URL belongs to: its ID and quality, or a chunk's
/// parent's (background_downloader writes the parent into a chunk's
/// metadata as JSON; our patch adds the parent's own metadata, the quality).
@visibleForTesting
(String?, String?) refreshKey(Task task) {
  if (task.group != chunkGroup) {
    return (task.taskId, task.metaData);
  }
  try {
    final meta = jsonDecode(task.metaData);
    if (meta is! Map) return (null, null);
    final parent = meta['parentTaskId'];
    final quality = meta['parentMetaData'];
    return (
      parent is String ? parent : null,
      quality is String ? quality : null,
    );
  } on FormatException {
    return (null, null);
  }
}

/// background_downloader's own storage, with an in-memory mirror of the
/// resume data, so what the engine clears on a final failure can still be
/// kept. The engine clears it synchronously before it sends the `failed`
/// update ([TaskStatus.isFinalState] in `processStatusUpdate`), so the
/// mirror always has it when the update arrives.
class _MirroredStorage implements PersistentStorage {
  final PersistentStorage _inner = LocalStorePersistentStorage();
  final _resume = <String, ResumeData>{};
  final _cleared = <String, ResumeData>{};
  bool _mirrored = false;

  Future<void> loadMirror() async {
    if (_mirrored) return;
    _mirrored = true;
    try {
      for (final d in await _inner.retrieveAllResumeData()) {
        _resume.putIfAbsent(d.task.taskId, () => d);
      }
    } on Object {
      // Nothing to mirror.
    }
  }

  /// The resume data the engine just cleared for [taskId], once.
  ResumeData? takeCleared(String taskId) => _cleared.remove(taskId);

  @override
  Future<void> initialize() async {
    await _inner.initialize();
    await loadMirror();
  }

  @override
  Future<void> storeResumeData(ResumeData resumeData) {
    _resume[resumeData.task.taskId] = resumeData;
    _cleared.remove(resumeData.task.taskId);
    return _inner.storeResumeData(resumeData);
  }

  @override
  Future<void> removeResumeData(String? taskId) {
    if (taskId == null) {
      _resume.clear();
    } else if (_resume.remove(taskId) case final d?) {
      _cleared[taskId] = d;
    }
    return _inner.removeResumeData(taskId);
  }

  @override
  Future<ResumeData?> retrieveResumeData(String taskId) =>
      _inner.retrieveResumeData(taskId);

  @override
  Future<List<ResumeData>> retrieveAllResumeData() =>
      _inner.retrieveAllResumeData();

  @override
  Future<void> storeTaskRecord(TaskRecord record) =>
      _inner.storeTaskRecord(record);

  @override
  Future<TaskRecord?> retrieveTaskRecord(String taskId) =>
      _inner.retrieveTaskRecord(taskId);

  @override
  Future<List<TaskRecord>> retrieveAllTaskRecords() =>
      _inner.retrieveAllTaskRecords();

  @override
  Future<void> removeTaskRecord(String? taskId) =>
      _inner.removeTaskRecord(taskId);

  @override
  Future<void> storePausedTask(Task task) => _inner.storePausedTask(task);

  @override
  Future<Task?> retrievePausedTask(String taskId) =>
      _inner.retrievePausedTask(taskId);

  @override
  Future<List<Task>> retrieveAllPausedTasks() =>
      _inner.retrieveAllPausedTasks();

  @override
  Future<void> removePausedTask(String? taskId) =>
      _inner.removePausedTask(taskId);

  @override
  (String, int) get currentDatabaseVersion => _inner.currentDatabaseVersion;

  @override
  Future<(String, int)> get storedDatabaseVersion =>
      _inner.storedDatabaseVersion;
}
