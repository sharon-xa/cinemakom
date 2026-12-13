/// The download engine behind the downloads service, so tests can swap it
/// (like `PlayerEngine`). `background_file_downloader.dart` is the only file
/// that imports background_downloader.
library;

import 'file_check.dart';

/// Where a file goes: a base directory as background_downloader names it
/// (`root` for an absolute [directory]), a folder in it, and a file name.
class FileSpot {
  const FileSpot(this.baseDirectory, this.directory, this.fileName);

  /// `BaseDirectory.name`: "root", "applicationSupport", …
  final String baseDirectory;
  final String directory;
  final String fileName;

  @override
  String toString() => 'FileSpot($baseDirectory, $directory, $fileName)';
}

/// Per-task system notification texts (docs/DOWNLOADS.md §5.9).
class DownloadTaskNotice {
  const DownloadTaskNotice({
    required this.runningTitle,
    required this.runningBody,
    required this.pausedTitle,
    required this.pausedBody,
    required this.completeTitle,
    required this.completeBody,
    required this.errorTitle,
    required this.errorBody,
  });

  final String runningTitle;
  final String runningBody;
  final String pausedTitle;
  final String pausedBody;
  final String completeTitle;
  final String completeBody;
  final String errorTitle;
  final String errorBody;
}

/// A file to fetch in the background.
class DownloadJob {
  /// The most [ranges] a download may have (docs/DOWNLOADS.md §13.31).
  static const maxRanges = 6;

  const DownloadJob({
    required this.taskId,
    required this.url,
    required this.headers,
    required this.spot,
    required this.displayName,
    this.quality,
    this.notice,
    this.ranges,
  });

  /// The movie's or episode's ID.
  final String taskId;
  final String url;
  final Map<String, String> headers;
  final FileSpot spot;

  /// Shown in the system notification.
  final String displayName;

  /// The stream's quality label ("1080p"), so the engine can fetch a fresh
  /// URL in the same quality when this one is about to expire.
  final String? quality;

  /// Per-task notification configuration (Android, §5.9).
  final DownloadTaskNotice? notice;

  /// The ranges this download is split into, kept for its whole life; null
  /// is the engine's own number. An engine on one connection ignores it.
  final int? ranges;
}

enum DownloaderState {
  queued,
  running,
  paused,
  complete,

  /// Failed; [DownloaderStatus.httpCode] or [DownloaderStatus.noSpace] say
  /// why when known.
  failed,
  canceled,
}

sealed class DownloaderEvent {
  const DownloaderEvent(this.taskId);

  final String taskId;
}

class DownloaderStatus extends DownloaderEvent {
  const DownloaderStatus(
    super.taskId,
    this.state, {
    this.httpCode,
    this.noSpace = false,
    this.fileError = false,
    this.connectionError = false,
    this.resumeError = false,
    this.timedOut = false,
    this.canResume = false,
    this.detail,
  });

  final DownloaderState state;
  final int? httpCode;

  /// Failed because the disk would be too full.
  final bool noSpace;

  /// Failed writing the file.
  final bool fileError;

  /// Failed due to a connection / socket exception.
  final bool connectionError;

  /// Failed resuming (ETag mismatch or missing temp file).
  final bool resumeError;

  /// Failed because the OS/engine timed out the task ("Task timed out").
  final bool timedOut;

  /// A failed task kept its partial file, so [Downloader.resume] works.
  final bool canResume;

  /// The engine's raw error description, for logs and Details. Never parsed.
  final String? detail;

  @override
  String toString() =>
      'DownloaderStatus($taskId, ${state.name}'
      '${httpCode == null ? '' : ', HTTP $httpCode'})';
}

/// Snapshot of a task the engine knows about (database + native/holding queue).
class KnownTask {
  const KnownTask(
    this.state, {
    this.fraction,
    this.expectedBytes,
    this.failure,
    this.waitsToRetry = false,
    this.live = true,
  });

  final DownloaderState state;
  final double? fraction;
  final int? expectedBytes;
  final DownloaderStatus? failure;

  /// [DownloaderState.queued] because its last run failed and the engine
  /// waits before the next (2 s to 512 s), not because it waits its turn.
  final bool waitsToRetry;

  /// The engine has the task, not only its database's record of it: one the
  /// system killed can say running for good.
  final bool live;
}

class DownloaderProgress extends DownloaderEvent {
  const DownloaderProgress(
    super.taskId, {
    required this.fraction,
    this.expectedBytes,
    this.bytesPerSecond,
    this.timeLeft,
  });

  final double fraction;
  final int? expectedBytes;
  final double? bytesPerSecond;
  final Duration? timeLeft;
}

/// The texts of the system notifications, in the UI language.
class DownloadNotices {
  const DownloadNotices({
    required this.running,
    required this.complete,
    required this.failed,
    required this.paused,
    this.damaged,
    this.formatSize,
    this.downloadedFolder,
    this.downloadedSize,
  });

  final String running;
  final String complete;
  final String failed;
  final String paused;

  /// A finished file that failed its check (decision 17); [failed] without.
  final String? damaged;
  final String Function(int bytes)? formatSize;
  final String Function(String size)? downloadedFolder;
  final String Function(String size)? downloadedSize;
}

/// The free space a download never takes, in MB: the engine refuses to go
/// below it, and the TV's download panel offers only qualities that leave it.
const downloadSpaceReserveMb = 500;

/// A subtitle file beside a finished video, and what players call it.
typedef SubtitleFile = ({String path, String name});

abstract interface class Downloader {
  /// Status and progress of every task, also those started before a
  /// restart (after [start]).
  Stream<DownloaderEvent> get events;

  /// Task IDs whose system notification was tapped (docs/DOWNLOADS.md §5.9).
  Stream<String> get notificationTaps;

  /// Starts the engine: at most [maxRunning] at once, partial files under
  /// [partialDir] (desktop; null keeps the default), and a free-space
  /// reserve.
  Future<void> start({String? partialDir, int maxRunning = 2});

  /// New downloads keep their partial files in [dir] from now on (desktop:
  /// the download folder was changed), on the drive they finish on, so
  /// finishing stays a rename (docs/DOWNLOADS.md §13.56).
  Future<void> usePartialDir(String dir);

  Future<void> setNotices(DownloadNotices notices);

  /// Asks for the notification permission where one is needed.
  Future<void> askToNotify();

  /// Asks for permission to write to shared storage where one is needed
  /// (`WRITE_EXTERNAL_STORAGE` on Android 7–9, docs/DOWNLOADS.md §5.6).
  /// Elsewhere it does nothing.
  Future<void> askForStorage();

  Future<bool> enqueue(DownloadJob job);

  Future<bool> pause(String taskId);

  /// Whether [taskId]'s last [pause] is still waiting for the engine to say
  /// paused (docs/DOWNLOADS.md §13.26): a download in ranges whose run the
  /// system had stopped pauses only when its run starts again. Until then
  /// the engine running it isn't a resume.
  bool pauseUnconfirmed(String taskId);

  /// Continues [taskId] from its partial file with [url] (a fresh signed
  /// URL), showing [notice] in its notification (the per-task texts are
  /// lost when the app restarts). `false` when there's nothing to continue
  /// from. A `null` [url] keeps the link the task has: the engine's run
  /// refreshes it before it starts (`refreshSignedUrl`), so the app needs
  /// no network of its own (docs/DOWNLOADS.md §13.28).
  Future<bool> resume(String taskId, String? url, {DownloadTaskNotice? notice});

  Future<void> cancel(String taskId);

  /// Drops the engine's record of [taskId], finished or failed, and nothing
  /// else (no event). A record left after its download was deleted was
  /// taken, at the next start, for a new download of the same video
  /// (docs/DOWNLOADS.md §13.23, fault 5).
  Future<void> forgetRecord(String taskId);

  /// Tells the user what the check of [taskId]'s finished file found
  /// ([ok]: "Downloaded"; not: damaged), as the system notification on
  /// Android (docs/DOWNLOADS.md §2, decision 17). The engine's own
  /// "complete" notification is held back, so this is the only one. Nothing
  /// elsewhere. Never throws.
  ///
  /// Those with the same [group] (a series' episodes) show as one
  /// notification under its title, which opens to them.
  Future<void> showVerdict(
    String taskId, {
    required String title,
    required String body,
    required bool ok,
    ({String id, String title})? group,
  });

  /// Takes [showVerdict]'s notification away (the download is deleted).
  /// [enqueue], [resume] and [cancel] take it away themselves.
  Future<void> clearVerdict(String taskId);

  /// Stops [taskId] when [pause] couldn't (it waits in the holding queue,
  /// or between two tries), keeping what it saved so [resume] continues
  /// from it (docs/DOWNLOADS.md §2, decision 15). [cancel] drops it.
  Future<void> stop(String taskId);

  /// Whether [taskId] can continue from its partial file: the engine has
  /// resume data for it, or kept it from a failure that cleared it.
  Future<bool> canResume(String taskId);

  /// Delivers any status/progress updates accumulated while backgrounded.
  Future<void> sync();

  /// The tasks the engine still knows, by ID, from both its database and
  /// active/holding queues.
  Future<Map<String, KnownTask>> known();

  /// Directories where the engine stores temporary partial download files
  /// (`com.bbflight.background_downloader*`), used by [DownloadsJanitor].
  Future<List<String>> tempDirs();

  /// The partial files each task in [taskIds] can still continue from, by
  /// task ID (one, or a download in ranges' chunks'): the janitor never
  /// deletes them. Kept data of any other task is
  /// forgotten.
  Future<Map<String, List<String>>> protectedTempFiles(Set<String> taskIds);

  /// How many partial files one unfinished download may own: 1, or the most
  /// ranges it can have (docs/DOWNLOADS.md §13.12, §13.31).
  int get tempFilesPerDownload;

  /// The absolute path of [spot].
  Future<String> pathOf(FileSpot spot);

  /// Hands the finished video at [filePath] to another app (Android's "Open
  /// with" list, or the app the user chose as "Always"), with its
  /// [subtitles], the one to show first (docs/DOWNLOADS.md §13.45). Returns
  /// whether an app was opened.
  Future<bool> openWith(
    String filePath, {
    String? title,
    List<SubtitleFile> subtitles = const [],
    bool showSubtitles = true,
  });

  /// The part MD5s the engine made while downloading [taskId] in ranges
  /// (Android, patch P, docs/DOWNLOADS.md §13.25), or null: the check reads
  /// only the parts that aren't in them.
  Future<KnownParts?> knownParts(String taskId);

  /// Drops [taskId]'s part MD5s, once its check has used them.
  Future<void> forgetKnownParts(String taskId);

  /// Android: moves the image at [filePath] into the gallery, in
  /// Pictures/Cinemakom (a title's poster, DESIGN.md §8 Details). Returns
  /// where it went, or null if it couldn't.
  Future<String?> moveToGallery(String filePath, {required String mimeType});
}
