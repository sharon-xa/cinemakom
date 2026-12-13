import 'dart:async';
import 'dart:io';

import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/downloads/file_check.dart';
import 'package:path/path.dart' as p;

/// A [Downloader] that records what it's asked and lets tests send the
/// engine's events. Paths resolve under [root] (a temporary folder).
class FakeDownloader implements Downloader {
  FakeDownloader({String? root})
    : root = root ?? Directory.systemTemp.createTempSync('dl').path;

  final String root;
  final _events = StreamController<DownloaderEvent>.broadcast();
  final _taps = StreamController<String>.broadcast();

  final enqueued = <DownloadJob>[];
  final paused = <String>[];
  final resumed = <(String, String?)>[];

  /// The notification each [resume] was given, by task ID.
  final resumeNotices = <String, DownloadTaskNotice?>{};
  int storageAsks = 0;
  final canceled = <String>[];
  final knownStates = <String, DownloaderState>{};
  final knownFailures = <String, DownloaderStatus>{};

  /// Queued tasks the engine holds between two tries.
  final waitingToRetry = <String>{};
  final knownProgress = <String, (double, int?)>{};
  final tempDirectories = <String>[];

  /// What [protectedTempFiles] reports, by task ID.
  final protectedFiles = <String, String>{};
  int syncCalls = 0;
  bool started = false;
  DownloadNotices? notices;

  /// What [pause] answers (`false` simulates a task in the holding queue).
  bool pauseReturns = true;

  /// Per-task override for [pause].
  final pauseable = <String, bool>{};

  /// Tasks the engine has a record of but runs no more.
  final recordsOnly = <String>{};

  /// What [resume] and [canResume] answer (whether a partial file exists).
  bool resumeAllowed = true;

  /// Per-task override for [resume] and [canResume].
  final resumable = <String, bool>{};

  /// Backwards-compatible setter for tests that toggle `canResume = false`.
  set canResumeValue(bool value) => resumeAllowed = value;

  /// Sends an engine event, as background_downloader would.
  void send(DownloaderEvent event) => _events.add(event);

  /// Writes [job]'s file with [bytes] bytes and reports it complete.
  Future<void> finish(DownloadJob job, {int bytes = 1000}) async {
    final file = File(await pathOf(job.spot));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 0));
    knownStates[job.taskId] = DownloaderState.complete;
    send(DownloaderStatus(job.taskId, DownloaderState.complete));
  }

  /// Simulates the user tapping a system download notification.
  void tapNotification(String taskId) => _taps.add(taskId);

  @override
  Stream<DownloaderEvent> get events => _events.stream;

  @override
  Stream<String> get notificationTaps => _taps.stream;

  @override
  Future<void> start({String? partialDir, int maxRunning = 2}) async =>
      started = true;

  final partialDirs = <String>[];

  @override
  Future<void> usePartialDir(String dir) async => partialDirs.add(dir);

  @override
  Future<void> setNotices(DownloadNotices notices) async =>
      this.notices = notices;

  @override
  Future<void> askToNotify() async => notifyDialog?.future;

  /// Set to hold [askToNotify] like the permission dialog does.
  Completer<void>? notifyDialog;

  @override
  Future<void> askForStorage() async => storageAsks++;

  @override
  Future<bool> enqueue(DownloadJob job) async {
    enqueued.add(job);
    knownStates[job.taskId] = DownloaderState.queued;
    return true;
  }

  @override
  Future<bool> pause(String taskId) async {
    paused.add(taskId);
    final ok = pauseable[taskId] ?? pauseReturns;
    if (ok) knownStates[taskId] = DownloaderState.paused;
    return ok;
  }

  @override
  Future<bool> resume(
    String taskId,
    String? url, {
    DownloadTaskNotice? notice,
  }) async {
    resumed.add((taskId, url));
    resumeNotices[taskId] = notice;
    final ok = resumable[taskId] ?? resumeAllowed;
    if (ok) knownStates[taskId] = DownloaderState.queued;
    return ok;
  }

  @override
  Future<void> cancel(String taskId) async {
    canceled.add(taskId);
    knownStates.remove(taskId);
    knownFailures.remove(taskId);
    knownProgress.remove(taskId);
  }

  /// [forgetRecord]'s task IDs: their records are gone.
  final forgotten = <String>[];

  @override
  Future<void> forgetRecord(String taskId) async {
    forgotten.add(taskId);
    knownStates.remove(taskId);
    knownFailures.remove(taskId);
    knownProgress.remove(taskId);
  }

  /// [showVerdict]'s notifications, and [clearVerdict]'s task IDs.
  final verdicts = <({String taskId, String title, String body, bool ok})>[];
  final clearedVerdicts = <String>[];

  /// The group each of [verdicts] was shown in.
  final verdictGroups = <({String id, String title})?>[];

  @override
  Future<void> showVerdict(
    String taskId, {
    required String title,
    required String body,
    required bool ok,
    ({String id, String title})? group,
  }) async {
    verdictGroups.add(group);
    verdicts.add((taskId: taskId, title: title, body: body, ok: ok));
  }

  @override
  Future<void> clearVerdict(String taskId) async {
    clearedVerdicts.add(taskId);
  }

  /// Tasks [stop]ped: unlike [cancel], their resume data stays.
  final stopped = <String>[];

  @override
  Future<void> stop(String taskId) async {
    stopped.add(taskId);
    knownStates.remove(taskId);
    knownProgress.remove(taskId);
  }

  @override
  Future<bool> canResume(String taskId) async =>
      resumable[taskId] ?? resumeAllowed;

  @override
  Future<void> sync() async => syncCalls++;

  @override
  Future<Map<String, KnownTask>> known() async => {
    for (final e in knownStates.entries)
      e.key: KnownTask(
        e.value,
        fraction: knownProgress[e.key]?.$1,
        expectedBytes: knownProgress[e.key]?.$2,
        failure: knownFailures[e.key],
        waitsToRetry: waitingToRetry.contains(e.key),
        live: !recordsOnly.contains(e.key),
      ),
  };

  @override
  Future<List<String>> tempDirs() async => List.of(tempDirectories);

  @override
  Future<Map<String, List<String>>> protectedTempFiles(
    Set<String> taskIds,
  ) async => {
    for (final e in protectedFiles.entries)
      if (taskIds.contains(e.key)) e.key: [e.value],
  };

  /// What [tempFilesPerDownload] reports (ranges: more than 1).
  int filesPerDownload = 1;

  @override
  int get tempFilesPerDownload => filesPerDownload;

  /// While set, [pathOf] waits for it: a delete has removed its row by then
  /// and not its file, as with a file of many GB.
  Future<void>? holdPaths;

  @override
  Future<String> pathOf(FileSpot spot) async {
    await holdPaths;
    return spot.baseDirectory == 'root'
        ? p.join(spot.directory, spot.fileName)
        : p.join(root, spot.baseDirectory, spot.directory, spot.fileName);
  }

  /// The paths [openWith] was asked to open.
  final opened = <String>[];

  /// The last [openWith]'s subtitles, and whether the first one shows.
  List<SubtitleFile> openedSubtitles = const [];
  bool openedShown = false;
  String? openedTitle;

  @override
  Future<bool> openWith(
    String filePath, {
    String? title,
    List<SubtitleFile> subtitles = const [],
    bool showSubtitles = true,
  }) async {
    opened.add(filePath);
    openedTitle = title;
    openedSubtitles = subtitles;
    openedShown = showSubtitles;
    return true;
  }

  /// The images [moveToGallery] was given.
  final gallery = <String>[];

  /// Task IDs whose pause the engine hasn't confirmed (§13.26).
  final unconfirmedPauses = <String>{};

  @override
  bool pauseUnconfirmed(String taskId) => unconfirmedPauses.contains(taskId);

  /// Part MD5s by task ID, as the engine would have made them (patch P).
  final parts = <String, KnownParts>{};

  /// Task IDs whose part MD5s were dropped.
  final forgottenParts = <String>[];

  @override
  Future<KnownParts?> knownParts(String taskId) async => parts[taskId];

  @override
  Future<void> forgetKnownParts(String taskId) async {
    parts.remove(taskId);
    forgottenParts.add(taskId);
  }

  @override
  Future<String?> moveToGallery(
    String filePath, {
    required String mimeType,
  }) async {
    gallery.add(filePath);
    return '/storage/emulated/0/Pictures/Cinemakom/${p.basename(filePath)}';
  }
}
