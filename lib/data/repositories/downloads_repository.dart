import 'dart:async';
import 'dart:io';

import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../../core/diagnostics/event_log.dart';
import '../../core/downloads/background_file_downloader.dart';
import '../../core/downloads/connectivity_monitor.dart';
import '../../core/downloads/downloader.dart';
import '../../core/downloads/file_check.dart';
import '../../core/network/api_client.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/api_providers.dart';
import '../../core/network/cdn.dart';
import '../../core/network/reachability.dart';
import '../../core/network/reachability_providers.dart'
    show reachabilityProvider;
import '../../core/platform/platform_info.dart';
import '../../core/platform/storage_space.dart';
import '../../core/storage/preferences.dart';
import '../../core/storage/saved_posters.dart';
import '../../features/player/quality.dart';
import '../models/download.dart';
import '../models/media_item.dart';
import '../models/playback_models.dart';
import 'download_paths.dart';
import 'download_store.dart';
import 'downloads_janitor.dart';
import 'library_repository.dart';
import 'media_repository.dart';

export 'download_paths.dart'
    show DownloadRoot, defaultDesktopFolder, platformDownloadRoot;

/// What happened when the user asked to resume or retry a download
/// (docs/DOWNLOADS.md §5.5).
sealed class ResumeOutcome {
  const ResumeOutcome();
}

/// Resumed from the partial file, or started over in the same quality.
class ResumeStarted extends ResumeOutcome {
  const ResumeStarted({required this.startedOver});

  final bool startedOver;
}

/// The stored quality is gone from the server: ask the user before switching
/// to [fallback] (which starts over from 0).
class ResumeQualityGone extends ResumeOutcome {
  const ResumeQualityGone({
    required this.previousQuality,
    required this.fallback,
    required this.available,
  });

  final String previousQuality;
  final VideoSource fallback;
  final List<VideoSource> available;
}

/// Could not resume (no stream, network error, or row missing/complete).
class ResumeFailed extends ResumeOutcome {
  const ResumeFailed([this.problem]);

  final DownloadProblem? problem;
}

/// A stream a title can be downloaded in, with its size when known.
class DownloadChoice {
  const DownloadChoice(this.source, this.bytes);

  final VideoSource source;
  final int? bytes;
}

/// A downloaded file, ready to play offline.
class LocalPlayback {
  const LocalPlayback({
    required this.path,
    required this.quality,
    required this.subtitles,
  });

  final String path;
  final String quality;

  /// Absolute paths, with their language and format.
  final List<SubtitleTrack> subtitles;
}

/// What came of hiding or showing the download folder in the gallery
/// (docs/DOWNLOADS.md §5.6a).
enum GalleryChange {
  done,

  /// The user closed Android's folder screen without allowing the folder.
  cancelled,

  /// The user allowed another folder than the download folder.
  wrongFolder,
  failed,
}

/// Downloads (PLAN.md Phase 6, docs/DOWNLOADS.md): the video with its plain
/// Arabic and English subtitles (and the styled one where the player can draw
/// it), saved progress, state rules, pause, resume, delete, and offline
/// playback.
///
/// Signed stream URLs expire, so a download is always started, resumed or
/// retried with a fresh one (`MediaRepository.streams(fresh: true)`).
class DownloadsRepository {
  DownloadsRepository({
    required this._store,
    required this._downloader,
    required this._media,
    required this._api,
    required this._root,
    ConnectivityMonitor? connectivity,
    DownloadsJanitor? janitor,
    StartFileCheck? fileCheck,
    this.styledSubtitles = true,
    this._hideFromGallery = false,
    this._noMedia = const NoMediaFolder(),
    this._ranges,
    this._reach,
    this._posters,
    DateTime Function()? clock,
    Duration Function()? elapsed,
    this.progressSaveInterval = const Duration(seconds: 2),
    this.stallGuardDuration = const Duration(seconds: 8),
    this.rescheduleGrace = const Duration(seconds: 6),
    this.reconcileCooldown = const Duration(seconds: 5),
    this.serverRetryBaseDelay = const Duration(seconds: 2),
    this.systemStopRetryDelay = const Duration(seconds: 5),
    this.userPauseGrace = const Duration(seconds: 3),
    this.quietLimit,
    this.quietOnReturn,
    bool Function()? inFront,
    this.internalCancelWindow = const Duration(seconds: 30),
    this.reconnectRetryBaseDelay = const Duration(seconds: 5),
    this.slowRetryDelays = const [
      Duration(minutes: 2),
      Duration(minutes: 5),
      Duration(minutes: 10),
      Duration(minutes: 20),
      Duration(minutes: 30),
    ],
  }) : _clock = clock ?? DateTime.now,
       _elapsed = elapsed ?? _stopwatch(),
       _connectivity = connectivity ?? const AlwaysOnlineConnectivity(),
       _janitor = janitor ?? DownloadsJanitor(clock: clock),
       _inFront = inFront ?? _always,
       _startCheck = fileCheck ?? FileCheck.start;

  static bool _always() => true;

  /// Checks a finished file (§13.2 rule 12); one at most per download.
  final StartFileCheck _startCheck;
  final _checks = <String, FileCheck>{};

  final DownloadStore _store;
  final Downloader _downloader;
  final MediaRepository _media;
  final ApiClient _api;
  final Future<DownloadRoot> Function() _root;
  final DateTime Function() _clock;

  /// Settings → Downloads → Gallery and video apps on Android phones and
  /// tablets (docs/DOWNLOADS.md §5.6a).
  bool _hideFromGallery;
  final NoMediaFolder _noMedia;

  /// Settings → Downloads → Download speed: the ranges of a download that
  /// starts now ([DownloadJob.ranges]); null leaves it to the engine.
  final int? Function()? _ranges;

  /// One `.nomedia` change at a time, in the order they were asked for.
  Future<GalleryChange> _galleryChain = Future.value(GalleryChange.done);

  /// A monotonic clock for the short in-memory windows ([userPauseGrace],
  /// [internalCancelWindow]); [_clock] dates the rows.
  final Duration Function() _elapsed;
  final ConnectivityMonitor _connectivity;

  /// Whether Cinemana can be reached: one more reason to wait, and to go on
  /// (docs/OFFLINE.md §4.8). `null`: only the network counts.
  final Reachability? _reach;
  Reach _reachSeen = const Reach(ReachState.unknown);

  /// Where the posters are kept; `null`: nowhere.
  final SavedPosters? _posters;
  final DownloadsJanitor _janitor;

  /// Minimum interval between persisting running progress to the database.
  final Duration progressSaveInterval;

  /// A running download that gets no bytes for this long while the network
  /// is up is paused (its bytes kept) and resumed with a fresh URL; `null`
  /// leaves it to the engine. On desktop the ranges retry inside the engine,
  /// unseen, and a resume right after the network came back could leave a
  /// range never running again: the download waited, "running", for good
  /// (docs/DOWNLOADS.md §13.23, fault 4).
  final Duration? quietLimit;

  /// The same for the moment the app comes back to the front (or Downloads
  /// opens): shorter, since the user is looking. An Android TV asleep cuts
  /// the app's network a few minutes in (Low Power Standby), while Android
  /// still calls it connected: the ranges' retries had grown to 512 s, so
  /// the row said "19 MB/s" over a download that stood still for minutes
  /// after the TV woke (docs/DOWNLOADS.md §13.37). `null`: no such check.
  final Duration? quietOnReturn;

  /// Whether the app is in front. [quietLimit]'s watch runs only then: in
  /// the background Android may be blocking its network, and a resume would
  /// only fail again.
  final bool Function() _inFront;

  /// The bytes each running download had when they last grew, and when.
  final _bytesSeen = <String, (int, Duration)>{};

  /// When [_retryReconnect]'s tries ran out, per download.
  final _gaveUpAt = <String, Duration>{};
  Timer? _quietTimer;

  /// How long an engine `paused` the app didn't ask for waits for the next
  /// run before the engine is asked again (rule 4). Foreground mode leaves
  /// no time limits, so such a pause is nearly always the notification's
  /// Pause button: still paused then means paused by the user; unknown to
  /// the engine means [DownloadProblem.interrupted].
  final Duration stallGuardDuration;

  /// How long startup reconcile waits for `background_downloader`'s 5 s
  /// `rescheduleKilledTasks` before marking unknown active tasks interrupted.
  final Duration rescheduleGrace;

  /// Minimum time between automatic lifecycle/screen reconciles.
  final Duration reconcileCooldown;

  /// Initial backoff for automatic HTTP 5xx retries (2 s, 4 s, 8 s).
  final Duration serverRetryBaseDelay;

  /// How long after Android stopped a download's job, the network still up,
  /// it continues ([_scheduleSystemStopRetry]).
  final Duration systemStopRetryDelay;

  /// After the app pauses a task, how long the engine's last progress and
  /// `running` events (sent while it stops) are ignored. Later ones mean
  /// the task runs again, e.g. resumed from the notification (rule 2).
  final Duration userPauseGrace;

  /// How long after the app cancels a task its `canceled` event is taken as
  /// the app's own. Any other `canceled` is the notification's Cancel.
  final Duration internalCancelWindow;

  /// First wait before asking again for a fresh URL when the network came
  /// back but the API isn't reachable yet (5 s, 10 s, 20 s, …).
  final Duration reconnectRetryBaseDelay;

  /// How often [reconnectRetryBaseDelay] backs off before the row is left
  /// "Waiting for connection" for the next network change or the user.
  static const reconnectRetries = 5;

  /// After a download fails for a reason that may pass (connection,
  /// interruption, server), how long until it continues by itself, then
  /// again, while the app runs. On a slow or flaky connection the engine's
  /// own 10 retries are spent in about 17 minutes; these keep a big file
  /// going from its partial file for hours more (docs/DOWNLOADS.md §5.5).
  final List<Duration> slowRetryDelays;

  /// The problems a download continues from by itself: on these delays,
  /// when the app comes to the front (Android also lets background work
  /// run again then), and when the network returns.
  static const passingProblems = {
    DownloadProblem.network,
    DownloadProblem.interrupted,
    DownloadProblem.server,
    DownloadProblem.linkExpired,
  };

  /// Two automatic continues of the same download are at least this apart.
  static const autoContinueGap = Duration(seconds: 60);

  /// Whether styled (ASS) subtitles are saved too: the player can draw them
  /// everywhere but on Android (PLAYER.md §2, decision 7).
  final bool styledSubtitles;

  /// Engine events, the user's actions and startup all read a row and
  /// write it back, so they run one at a time: a late progress event must
  /// never turn a finished download back into a running one.
  Future<void> _queue = Future.value();

  Future<T> _serial<T>(Future<T> Function() work) {
    final result = _queue.then((_) => work());
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  final _progress = <String, DownloadProgress>{};
  final _progressChanges = StreamController<void>.broadcast();
  final _missing = <String>{};
  final _missingChanges = StreamController<void>.broadcast();
  final _filesDeleted = StreamController<int>.broadcast();
  var _filesDeletedCount = 0;
  final _waitedBehind = StreamController<void>.broadcast();

  /// The network went while the app was behind, with a download unfinished,
  /// and nothing has said since that it went on by itself.
  var _cutBehind = false;

  /// When the app last came to the front ([cameToFront]).
  Duration? _frontAt;

  /// The network heard back this soon after the app came to the front was
  /// back before: the system had frozen the app, and the downloads with it.
  static const _heardOnReturn = Duration(seconds: 10);
  final _lastProgressSavedAt = <String, DateTime>{};
  DownloadNotices? _notices;

  /// Tasks currently being paused by the user or connectivity handler, so
  /// the engine's matching `paused` event is recognized as intentional.
  final _pendingUserPause = <String>{};
  final _pendingNetworkPause = <String>{};

  /// When the app last paused each task ([userPauseGrace]) and cancelled it
  /// ([internalCancelWindow]), on [_elapsed].
  final _appPausedAt = <String, Duration>{};
  final _internalCancelAt = <String, Duration>{};

  /// Fresh-URL attempts after the network came back, by task.
  final _reconnectAttempts = <String, int>{};

  /// Slow retries after a passing failure, by task, and when each download
  /// last continued by itself (on [_elapsed]).
  final _slowRetries = <String, int>{};
  final _autoContinuedAt = <String, Duration>{};

  /// What the connectivity monitor said last (online until it says not).
  bool _online = true;

  /// Cinemana can't be reached on this network, though there is one. Only
  /// while the app is in front: behind, Android may give it no network while
  /// the engine's runs have it (docs/DOWNLOADS.md §13.28), and nothing asks
  /// Cinemana again.
  bool get _cinemanaAway => _inFront() && (_reach?.value.isAway ?? false);

  /// A download got no answer: only this one, or Cinemana? Nothing else may
  /// ask while the app sits idle.
  void _suspectCinemana() {
    if (_online && _inFront()) _reach?.suspect();
  }

  /// Tries made while [_cinemanaAway], per download ([_tryAgainAway]).
  final _awayTries = <String, int>{};

  /// The Phase 6 download folder (app-private, Android), swept as private.
  String? _legacyRoot;

  /// Tasks already auto-retried once for expired link / timeout / restart.
  final _autoRetried = <String>{};
  final _timeoutRetried = <String>{};
  final _restartRetried = <String>{};
  final _changedRetried = <String>{};
  final _serverRetries = <String, int>{};

  /// Active timers (cancelled in [dispose] so tests never leak timers).
  final _stallTimers = <String, Timer>{};
  final _retryTimers = <String, Timer>{};
  Timer? _rescheduleTimer;
  StreamSubscription<DownloaderEvent>? _eventsSub;
  StreamSubscription<bool>? _connectivitySub;
  StreamSubscription<Reach>? _reachSub;

  bool _started = false;
  bool _disposed = false;
  DateTime? _startedAt;
  DateTime? _lastReconcileAt;

  void _log(String message) => logEvent('downloads', message);

  /// Whether hiding the download folder needs Android's folder screen
  /// first (Android 11 and later, until the user has allowed the folder).
  Future<bool> galleryNeedsAccess() async {
    try {
      final root = await _root();
      if (root.baseDirectory != 'root') return false;
      return await _noMedia.access(root.directory) == 'needed';
    } on Object {
      return false;
    }
  }

  /// Hides the download folder from the gallery, video apps and media
  /// pickers ([hide]), or shows it again (docs/DOWNLOADS.md §5.6a). The
  /// files stay where they are. With [ask], Android's folder screen opens
  /// when the app needs the user's grant. The setting the repository keeps
  /// changes only when this is [GalleryChange.done].
  Future<GalleryChange> setHideFromGallery(
    bool hide, {
    bool ask = false,
  }) async {
    final change = await _applyGallery(hide, ask: ask, logAlways: true);
    if (change == GalleryChange.done) _hideFromGallery = hide;
    return change;
  }

  /// Hidden is checked again, without asking, at each start and before
  /// each finished file is indexed: a folder the user deleted comes back
  /// without its `.nomedia`. Shown is only applied when the user changes
  /// the setting, so the app never removes a `.nomedia` the user put there.
  Future<void> _keepHidden() async {
    if (_hideFromGallery) await _applyGallery(true);
  }

  /// One change at a time, in the order asked.
  Future<GalleryChange> _applyGallery(
    bool hide, {
    bool ask = false,
    bool logAlways = false,
  }) {
    final next = _galleryChain.then((_) async {
      final what = hide ? 'hide' : 'show';
      try {
        final root = await _root();
        if (root.baseDirectory != 'root') return GalleryChange.done;
        final answer = await _noMedia.set(
          root.directory,
          hidden: hide,
          ask: ask,
        );
        if (logAlways || answer != 'same') _log('gallery $what: $answer');
        return switch (answer) {
          null || 'same' || 'changed' => GalleryChange.done,
          'cancelled' => GalleryChange.cancelled,
          'wrong-folder' => GalleryChange.wrongFolder,
          _ => GalleryChange.failed,
        };
      } on Object catch (e) {
        _log('gallery $what failed: ${e.runtimeType}');
        return GalleryChange.failed;
      }
    });
    _galleryChain = next;
    return next;
  }

  void dispose() {
    _disposed = true;
    for (final c in _checks.values) {
      unawaited(c.cancel());
    }
    _checks.clear();
    _eventsSub?.cancel();
    _connectivitySub?.cancel();
    _reachSub?.cancel();
    _quietTimer?.cancel();
    _rescheduleTimer?.cancel();
    _rescheduleTimer = null;
    for (final t in _stallTimers.values) {
      t.cancel();
    }
    _stallTimers.clear();
    for (final t in _retryTimers.values) {
      t.cancel();
    }
    _retryTimers.clear();
    _progressChanges.close();
    _missingChanges.close();
    _filesDeleted.close();
    _waitedBehind.close();
  }

  Stream<List<Download>> watchAll() => _store.watchAll();

  /// Task IDs tapped in system notifications (opens Downloads tab, §5.9).
  Stream<String> get notificationTaps => _downloader.notificationTaps;

  /// A new number each time a deleted download's files are gone. Its row goes
  /// before the last of them (a partial file, the subtitles), and free space
  /// read then still counts those.
  Stream<int> watchFilesDeleted() => _filesDeleted.stream;

  /// An event each time a download cut off while the app was behind had to
  /// wait for the app to be opened (docs/DOWNLOADS.md §13.44).
  Stream<void> get waitedBehind => _waitedBehind.stream;

  /// The app is on screen again after being behind. Called before
  /// [reconcile].
  void cameToFront() => _frontAt = _elapsed();

  void _sayWaitedBehind() {
    _cutBehind = false;
    _log('a download cut off behind waited for the app to be opened');
    _waitedBehind.add(null);
  }

  /// Video IDs of `complete` rows whose finished file was removed or moved
  /// outside the app (docs/DOWNLOADS.md §5.8).
  Stream<Set<String>> watchMissing() {
    StreamSubscription<void>? changes;
    late final StreamController<Set<String>> out;
    out = StreamController(
      onListen: () {
        out.add(Set.of(_missing));
        changes = _missingChanges.stream.listen(
          (_) => out.add(Set.of(_missing)),
        );
      },
      onCancel: () => changes?.cancel(),
    );
    return out.stream;
  }

  void _setMissing(Set<String> next) {
    if (_disposed) return;
    if (_missing.length == next.length && _missing.containsAll(next)) return;
    _missing
      ..clear()
      ..addAll(next);
    _missingChanges.add(null);
  }

  void _markMissing(String videoId) {
    if (_disposed) return;
    if (_missing.add(videoId)) _missingChanges.add(null);
  }

  void _clearMissing(String videoId) {
    if (_disposed) return;
    if (_missing.remove(videoId)) _missingChanges.add(null);
  }

  Future<Download?> get(String videoId) => _store.get(videoId);

  /// The absolute path where [d]'s video file lives (or will live).
  Future<String> filePath(Download d) => _downloader.pathOf(_spot(d));

  /// Hands [d]'s finished file to another app (Android's "Open with"), with
  /// the subtitles still beside it, [preferred]'s language first; null shows
  /// none. [nameOf] is what a player calls a language.
  Future<bool> openWith(
    Download d, {
    String? title,
    String? preferred,
    String Function(String language)? nameOf,
  }) async {
    final path = await filePath(d);
    final folder = p.dirname(path);
    final there = [
      for (final s in d.subtitles)
        if (File(p.join(folder, s.fileName)).existsSync()) s,
    ];
    return _downloader.openWith(
      path,
      title: title,
      // As in our player: a missing language means none, never another
      showSubtitles: there.any((s) => s.language == preferred),
      subtitles: [
        for (final first in [true, false])
          for (final s in there)
            if ((s.language == preferred) == first)
              (
                path: p.join(folder, s.fileName),
                name: nameOf?.call(s.language) ?? s.language,
              ),
      ],
    );
  }

  /// The running downloads' progress, by video ID.
  Stream<Map<String, DownloadProgress>> watchProgress() {
    StreamSubscription<void>? changes;
    late final StreamController<Map<String, DownloadProgress>> out;
    out = StreamController(
      onListen: () {
        out.add(Map.of(_progress));
        changes = _progressChanges.stream.listen(
          (_) => out.add(Map.of(_progress)),
        );
      },
      onCancel: () => changes?.cancel(),
    );
    return out.stream;
  }

  void _setProgress(String id, DownloadProgress? value) {
    if (_disposed) return;
    if (value == null) {
      if (_progress.remove(id) == null) return;
    } else {
      _progress[id] = value;
    }
    _progressChanges.add(null);
  }

  int _currentBytes(Download d) {
    final p = _progress[d.videoId];
    final total = p?.expectedBytes ?? d.totalBytes;
    if (p != null && total != null && total > 0) {
      return (total * p.fraction).round().clamp(0, total);
    }
    return d.downloadedBytes;
  }

  void _clearTimers(String id) {
    _stallTimers.remove(id)?.cancel();
    _retryTimers.remove(id)?.cancel();
  }

  void _clearRetryCounters(String id) {
    _autoRetried.remove(id);
    _timeoutRetried.remove(id);
    _restartRetried.remove(id);
    _changedRetried.remove(id);
    _serverRetries.remove(id);
    _reconnectAttempts.remove(id);
    _slowRetries.remove(id);
    _awayTries.remove(id);
  }

  /// Forgets what this session knew about [id] once its row is gone or done.
  void _forget(String id) {
    _clearTimers(id);
    _clearRetryCounters(id);
    _lastProgressSavedAt.remove(id);
    _appPausedAt.remove(id);
  }

  bool _within(Map<String, Duration> at, String id, Duration window) {
    final t = at[id];
    return t != null && _elapsed() - t < window;
  }

  static Duration Function() _stopwatch() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  /// The app paused [id] moments ago: the engine may still be stopping.
  bool _stopping(String id) => _within(_appPausedAt, id, userPauseGrace);

  /// [d] was paused by the user and the engine hasn't said it took the pause.
  bool _pauseNotTaken(Download d) =>
      d.status == DownloadStatus.paused &&
      d.pausedByUser &&
      _downloader.pauseUnconfirmed(d.videoId);

  /// Cancels [id] in the engine, remembering it was the app's own cancel so
  /// its `canceled` event doesn't delete the row (rule 1 still removes the
  /// engine's task, resume data and record).
  Future<void> _cancelTask(String id) async {
    await _stopCheck(id);
    _internalCancelAt[id] = _elapsed();
    await _downloader.cancel(id);
  }

  /// [_cancelTask], keeping the task's resume data ([Downloader.stop]).
  Future<void> _stopTask(String id) async {
    await _stopCheck(id);
    _internalCancelAt[id] = _elapsed();
    await _downloader.stop(id);
  }

  void _armStallGuard(String id) {
    if (_disposed) return;
    _stallTimers.remove(id)?.cancel();
    _stallTimers[id] = Timer(stallGuardDuration, () {
      _stallTimers.remove(id);
      if (!_disposed) unawaited(_serial(() => _onStallGuard(id)));
    });
  }

  /// A download this far along is finishing: the engine is moving the file
  /// into place and its last events are due.
  static const _endFraction = 0.99;

  Future<void> _onStallGuard(String id) async {
    final d = await _store.get(id);
    if (d == null || d.status != DownloadStatus.running) return;
    final ending = (_progress[id]?.fraction ?? 0) >= _endFraction;
    // Status updates the engine couldn't hand over (it keeps them natively):
    // they arrive as events, after this check.
    if (ending) await _downloader.sync();
    final info = (await _downloader.known())[id];
    final state = info?.state;
    final done = _currentBytes(d);
    switch (state) {
      case DownloaderState.running || DownloaderState.queued:
        _log('$id stall-guard check: engine still ${state!.name}');
        // Moving a big file can take a while: keep asking until it ends.
        if (ending) _armStallGuard(id);
      case DownloaderState.paused:
        // Nothing ran again: paused outside the app (the notification's
        // Pause). It keeps its resume data, so it's the user's pause.
        _setProgress(id, null);
        _log(
          '$id running -> paused (outside the app, engine paused) '
          'bytes=$done/${d.totalBytes ?? "?"}',
        );
        await _store.put(
          d.copyWith(
            status: DownloadStatus.paused,
            pausedByUser: true,
            downloadedBytes: done,
            updatedAt: _clock(),
          ),
        );
      case DownloaderState.complete:
        await _complete(d.copyWith(downloadedBytes: done));
      case DownloaderState.failed:
        _setProgress(id, null);
        await _failFromStatus(
          d.copyWith(downloadedBytes: done),
          info?.failure ?? DownloaderStatus(id, DownloaderState.failed),
        );
      case DownloaderState.canceled || null:
        _setProgress(id, null);
        _log(
          '$id running -> failed reason=interrupted (stall guard, '
          'engine=${state?.name ?? "none"}) bytes=$done/${d.totalBytes ?? "?"}',
        );
        await _fail(
          d.copyWith(downloadedBytes: done),
          DownloadProblem.interrupted,
        );
    }
  }

  // ---------------------------------------------------------------------------
  // Start & reconcile

  /// The download folder the engine's partial files go with (desktop).
  String? _partialRoot;

  /// Starts the engine and catches up with what happened while the app was
  /// closed. Called once, at startup.
  Future<void> start(DownloadNotices notices) async {
    if (_started) return;
    _started = true;
    _startedAt = _clock();
    _eventsSub = _downloader.events.listen(
      (e) => unawaited(_serial(() => _onEvent(e))),
    );
    _notices = notices;
    try {
      final root = await _root();
      final partial = await platformPartialDir(root);
      await _downloader.start(partialDir: partial);
      _partialRoot = root.directory;
      await _downloader.setNotices(notices);
      await _keepHidden();
      // Migrate Phase 6 downloads from app-private Downloads into public
      // Movies/Cinemakom on Android (docs/DOWNLOADS.md §5.6): finished ones
      // move, unfinished ones start over in the new folder.
      final legacy = _legacyRoot = await legacyAndroidDownloadRoot();
      if (legacy != null && root.baseDirectory == 'root') {
        await _serial(() async {
          final result = await migrateLegacyDownloads(
            store: _store,
            legacyRoot: legacy,
            targetRoot: root.directory,
            pathOf: (d) => _downloader.pathOf(_spot(d)),
            onMoved: scanMediaFile,
            cancelTask: _cancelTask,
          );
          for (final id in result.restarted) {
            _resumeLater(
              id,
              forceRestart: true,
              when: (d) => d.status == DownloadStatus.failed,
            );
          }
        });
      }
      _lastReconcileAt = _clock();
      await _serial(() => _reconcile(initial: true));
    } on Object catch (e, stack) {
      // Startup never fails because of downloads; they show as failed.
      _log('failed to start: $e\n$stack');
    }
    // Only once the engine runs: the first answer (online) may resume
    // downloads that waited for a connection while the app was closed.
    if (!_disposed) {
      _connectivitySub = _connectivity.onChanged.listen(
        (online) => unawaited(_serial(() => _onConnectivity(online))),
      );
      if (_reach case final reach?) {
        _reachSub = reach.changes.listen(_onReach);
        _onReach(reach.value);
      }
      if (quietLimit case final limit?) {
        _quietTimer = Timer.periodic(limit ~/ 6, (_) {
          if (_inFront()) unawaited(_serial(() => _checkQuiet(limit)));
        });
      }
    }
  }

  /// Pauses running downloads when the network drops (keeping their resume
  /// data indefinitely, "Waiting for connection") and resumes them with
  /// fresh URLs when it returns (docs/DOWNLOADS.md §5.5).
  ///
  /// Queued downloads are left to the engine: one in the holding queue has
  /// nothing to lose, and one waiting to retry can't be paused, and
  /// cancelling it would throw its resume data away. The engine retries it
  /// (10 times, 2 s to 512 s apart).
  Future<void> _onConnectivity(bool online) async {
    if (_disposed) return;
    if (online != _online) _log('network ${online ? 'back' : 'gone'}');
    _online = online;
    final rows = await _store.all();
    final unfinished = rows.any(
      (d) =>
          d.status == DownloadStatus.running ||
          d.status == DownloadStatus.queued ||
          d.isWaitingForConnection ||
          (d.status == DownloadStatus.failed &&
              d.problem == DownloadProblem.network),
    );
    if (!online && !_inFront()) _cutBehind = _cutBehind || unfinished;
    if (online && _cutBehind && _inFront()) {
      final frontAt = _frontAt;
      if (unfinished &&
          frontAt != null &&
          _elapsed() - frontAt < _heardOnReturn) {
        _sayWaitedBehind();
      }
      _cutBehind = false;
    }
    if (!online) {
      for (final d in rows) {
        if (d.status != DownloadStatus.running) continue;
        await _pauseToWait(d, 'offline');
      }
      // Android stops a download's job when the network goes (its
      // constraint), often before the app hears the network is gone: that
      // arrived as a network failure. It waits for the connection too
      // (docs/DOWNLOADS.md §13.21).
      await _waitInsteadOfFailed(rows);
    } else {
      await _continueAll('network back');
    }
  }

  /// What failed for lack of a connection moments ago waits for it.
  Future<void> _waitInsteadOfFailed(List<Download> rows) async {
    for (final d in rows) {
      if (d.status != DownloadStatus.failed ||
          d.problem != DownloadProblem.network ||
          _clock().difference(d.updatedAt ?? DateTime(0)) > _justFailed) {
        continue;
      }
      await _waitForConnection(d, 'failed (network) just before');
    }
  }

  /// Resumes what waits for a connection and what failed for a reason that
  /// may pass.
  Future<void> _continueAll(String why) async {
    if (_disposed) return;
    for (final d in await _store.all()) {
      if (!d.isWaitingForConnection) continue;
      _reconnectAttempts.remove(d.videoId);
      _awayTries.remove(d.videoId);
      _log('${d.videoId} $why -> auto-resuming');
      _resumeLater(d.videoId, when: (d) => d.isWaitingForConnection);
    }
    await _continueFailed(why);
  }

  /// Cinemana went or is back, or the device changed networks (docs/OFFLINE.md
  /// §4.8). A running download is never touched: the engine and [_checkQuiet]
  /// see to it.
  void _onReach(Reach reach) {
    final before = _reachSeen;
    _reachSeen = reach;
    if (_disposed) return;
    if (reach.isAway && !before.isAway) {
      unawaited(
        _serial(() async {
          if (_cinemanaAway) await _waitInsteadOfFailed(await _store.all());
        }),
      );
    } else if (reach.returns != before.returns) {
      unawaited(_serial(() => _continueAll('Cinemana is back')));
    } else if (reach.network != before.network && !reach.isAway) {
      // Once it's known whether Cinemana answers on this one
      unawaited(
        _reach!.checkNow().then((_) async {
          if (_disposed || _reach.value.isAway) return;
          await _serial(() => _continueAll('another network'));
        }),
      );
    }
    if (reach.state == ReachState.reachable &&
        before.state != ReachState.reachable) {
      unawaited(savePosters());
    }
  }

  /// Pauses running [d] as "Waiting for connection", keeping its bytes;
  /// false when the engine had nothing running to pause. [stop]: the engine
  /// holds it between two tries, where it can't be paused, only stopped.
  Future<bool> _pauseToWait(Download d, String why, {bool stop = false}) async {
    final done = _currentBytes(d);
    _pendingNetworkPause.add(d.videoId);
    try {
      if (stop) {
        await _stopTask(d.videoId);
      } else if (!await _downloader.pause(d.videoId)) {
        // Not running in the engine any more (finishing, failing or
        // between retries): its own events say what happened.
        _log('${d.videoId} $why: engine could not pause, left as is');
        return false;
      }
      // Its ranges' last progress can still arrive: no resume from outside
      // the app (§13.37: it dropped the app's own resume, and the download
      // stayed Paused)
      _appPausedAt[d.videoId] = _elapsed();
      _clearTimers(d.videoId);
      _setProgress(d.videoId, null);
      _bytesSeen.remove(d.videoId);
      _log(
        '${d.videoId} ${d.status.name} -> paused (waiting for connection'
        '${why == 'offline' ? '' : ', $why'}) '
        'bytes=$done/${d.totalBytes ?? "?"}',
      );
      await _store.put(
        d.copyWith(
          status: DownloadStatus.paused,
          pausedByUser: false,
          downloadedBytes: done,
          updatedAt: _clock(),
        ),
      );
      return true;
    } finally {
      _pendingNetworkPause.remove(d.videoId);
    }
  }

  /// [quietLimit]'s and [quietOnReturn]'s check: a running download whose
  /// bytes haven't grown for [limit], with the network up, is paused and
  /// resumed from its bytes, which runs every range again. Not in its last
  /// percent (the join). One the engine holds between two tries (up to
  /// 512 s) counts too, one waiting its turn doesn't.
  Future<void> _checkQuiet(Duration limit) async {
    if (_disposed || !_online) return;
    final now = _elapsed();
    final rows = await _store.all();
    final waits = {
      if (rows.any((d) => d.status == DownloadStatus.queued))
        for (final MapEntry(:key, :value)
            in (await _downloader.known()).entries)
          if (value.waitsToRetry) key,
    };
    final running = {
      for (final d in rows)
        if (d.status == DownloadStatus.running ||
            (d.status == DownloadStatus.queued && waits.contains(d.videoId)))
          d.videoId: d,
    };
    _bytesSeen.removeWhere((id, _) => !running.containsKey(id));
    // Waiting with the network up: the CDN or the API didn't answer its
    // resume and the tries ran out (the CDN down, not the network). Before
    // the watch, the engine failed it after ~25 min and the slow retries
    // went on; now it tries again every [slowRetryDelays]' first wait, so it
    // still continues by itself when they're back.
    for (final MapEntry(key: id, value: at) in [..._gaveUpAt.entries]) {
      if (now - at < slowRetryDelays.first) continue;
      _gaveUpAt.remove(id);
      final d = await _store.get(id);
      if (d == null || !d.isWaitingForConnection) continue;
      _reconnectAttempts.remove(id);
      _log('$id waiting with the network up -> resuming');
      _resumeLater(id, when: (d) => d.isWaitingForConnection);
    }
    for (final d in running.values) {
      final seen = _bytesSeen[d.videoId];
      if (seen == null) {
        _bytesSeen[d.videoId] = (_currentBytes(d), now);
        continue;
      }
      if (now - seen.$2 < limit) continue;
      if ((_progress[d.videoId]?.fraction ?? 0) >= _endFraction) continue;
      final stop = d.status == DownloadStatus.queued;
      // Nothing to continue from: the engine's own try stands
      if (stop && !await _downloader.canResume(d.videoId)) continue;
      _bytesSeen.remove(d.videoId);
      _suspectCinemana();
      final why = 'no bytes for ${(now - seen.$2).inSeconds} s';
      if (await _pauseToWait(d, why, stop: stop)) {
        _log('${d.videoId} $why -> resuming');
        if (_cutBehind) _sayWaitedBehind();
        _resumeLater(d.videoId, when: (d) => d.isWaitingForConnection);
      }
    }
  }

  /// Continues every download that failed for a passing reason, from its
  /// partial file (rule 5), at most once a minute each. One that could only
  /// start over with bytes saved is left to the user's Retry, so a lot of
  /// downloaded data is never thrown away without them seeing it.
  Future<void> _continueFailed(String why) async {
    if (_disposed || !_online) return;
    for (final d in await _store.all()) {
      if (d.status != DownloadStatus.failed ||
          !passingProblems.contains(d.problem)) {
        continue;
      }
      if (_within(_autoContinuedAt, d.videoId, autoContinueGap)) continue;
      if (d.downloadedBytes > 0 && !await _downloader.canResume(d.videoId)) {
        continue;
      }
      _autoContinuedAt[d.videoId] = _elapsed();
      _log('${d.videoId} failed (${d.problem!.name}) -> continuing ($why)');
      _resumeLater(d.videoId, when: _failedPassing);
    }
  }

  /// After a passing failure, continues [id] by itself later
  /// ([slowRetryDelays], the last one repeating up to 12 tries, about 5 h).
  void _scheduleSlowRetry(String id) {
    if (_disposed || slowRetryDelays.isEmpty) return;
    final attempt = (_slowRetries[id] ?? 0) + 1;
    if (attempt > 12) {
      _log('$id no more slow retries; Retry or a restart continues it');
      return;
    }
    _slowRetries[id] = attempt;
    final delay =
        slowRetryDelays[(attempt - 1).clamp(0, slowRetryDelays.length - 1)];
    _log('$id slow retry $attempt in ${delay.inMinutes} min');
    _retryTimers.remove(id)?.cancel();
    _retryTimers[id] = Timer(delay, () {
      _retryTimers.remove(id);
      if (_disposed) return;
      unawaited(
        _serial(() async {
          final d = await _store.get(id);
          if (d == null ||
              d.status != DownloadStatus.failed ||
              !passingProblems.contains(d.problem)) {
            return;
          }
          if (!_online) return; // The network's return continues it.
          if (d.downloadedBytes > 0 && !await _downloader.canResume(id)) {
            return;
          }
          _autoContinuedAt[id] = _elapsed();
          _log('$id failed (${d.problem!.name}) -> continuing (slow retry)');
          _resumeLater(id, when: _failedPassing);
        }),
      );
    });
  }

  /// The network is back but a fresh URL couldn't be fetched (DNS not ready,
  /// API down): stays "Waiting for connection" and asks again with backoff,
  /// rather than failing (PR #4 review, high 5).
  void _retryReconnect(String id) {
    if (_disposed) return;
    if (_cinemanaAway) return _tryAgainAway(id);
    final attempt = (_reconnectAttempts[id] ?? 0) + 1;
    if (attempt > reconnectRetries) {
      _log('$id still no fresh URL after $reconnectRetries tries: waiting');
      _gaveUpAt[id] = _elapsed();
      return;
    }
    _reconnectAttempts[id] = attempt;
    final delay = reconnectRetryBaseDelay * (1 << (attempt - 1));
    _log('$id fresh URL failed -> retry $attempt in ${delay.inSeconds}s');
    _retryTimers.remove(id)?.cancel();
    _retryTimers[id] = Timer(delay, () {
      _retryTimers.remove(id);
      if (_disposed) return;
      unawaited(
        _serial(() async {
          final d = await _store.get(id);
          if (d != null && d.isWaitingForConnection) {
            _resumeLater(id, when: (d) => d.isWaitingForConnection);
          }
        }),
      );
    });
  }

  /// [id] waits for Cinemana, whose return resumes it. In case that's never
  /// noticed (the app behind, or only its website down), it also tries again
  /// after [slowRetryDelays], the last one repeating.
  void _tryAgainAway(String id) {
    if (_disposed || slowRetryDelays.isEmpty) return;
    final tries = _awayTries[id] ?? 0;
    _awayTries[id] = tries + 1;
    final delay = slowRetryDelays[tries.clamp(0, slowRetryDelays.length - 1)];
    _retryTimers.remove(id)?.cancel();
    _retryTimers[id] = Timer(delay, () {
      _retryTimers.remove(id);
      if (_disposed || !_online) return;
      _resumeLater(id, when: (d) => d.isWaitingForConnection);
    });
  }

  /// Saves the posters of the downloads that have none yet, one at a time
  /// (docs/OFFLINE.md §4.8): after a download starts, and for those from
  /// before, when Cinemana can be reached.
  Future<void> savePosters() async {
    final posters = _posters;
    if (posters == null || _disposed) return;
    if (_savingPosters) {
      _morePosters = true;
      return;
    }
    _savingPosters = true;
    try {
      do {
        _morePosters = false;
        final urls = {
          for (final d in await _store.all())
            if (d.posterUrl case final url? when !_noPoster.contains(url)) url,
        };
        for (final url in urls) {
          if (_disposed) return;
          if (await posters.find(url) != null) continue;
          try {
            await posters.save(url, _api.downloadFile);
          } on ApiException catch (e) {
            // Tried again when Cinemana is back, or at the next download
            if (e.isConnection) return;
            _noPoster.add(url);
          }
        }
      } while (_morePosters);
    } on Object catch (e) {
      _log('posters not saved: ${e.runtimeType}');
    } finally {
      _savingPosters = false;
    }
  }

  var _savingPosters = false;
  var _morePosters = false;

  /// Posters the server refused: not asked for again until the next start.
  final _noPoster = <String>{};

  /// Runs [DownloadsJanitor] to remove stray temp files, half-written videos,
  /// orphan subtitles and empty folders (docs/DOWNLOADS.md §5.7).
  ///
  /// [exclude]: rows whose engine task was just cancelled for a restart, so
  /// their old temp file doesn't keep a slot.
  Future<JanitorReport> _sweep({Set<String> exclude = const {}}) async {
    try {
      final rows = await _store.all();
      final tempDirs = await _downloader.tempDirs();
      final root = await _root();
      // The root as an absolute folder (the fallback names it by base
      // directory).
      final rootDir = root.baseDirectory == 'root'
          ? root.directory
          : p.dirname(
              await _downloader.pathOf(
                FileSpot(root.baseDirectory, root.directory, 'x'),
              ),
            );
      try {
        await _posters?.keepOnly([for (final d in rows) ?d.posterUrl]);
      } on Object catch (e) {
        _log('posters not swept: ${e.runtimeType}');
      }
      final legacy = _legacyRoot;
      final protectedTemp = await _downloader.protectedTempFiles({
        for (final d in rows)
          if (d.status.isActive) d.videoId,
      });
      return await _janitor.sweep(
        rows: rows,
        tempDirs: tempDirs,
        downloadRoots: {rootDir},
        privateRoots: [?legacy],
        pathOf: (d) => _downloader.pathOf(_spot(d)),
        canResume: _downloader.canResume,
        exclude: exclude,
        protectedTemp: protectedTemp,
        tempFilesPerDownload: _downloader.tempFilesPerDownload,
      );
    } on Object catch (e) {
      _log('janitor error: $e');
      return const JanitorReport();
    }
  }

  /// Bytes currently occupied by engine temp files (for the storage line).
  Future<int> tempBytes() async {
    try {
      return await _janitor.tempBytes(await _downloader.tempDirs());
    } on Object {
      return 0;
    }
  }

  /// Re-checks every row against the engine (docs/DOWNLOADS.md §5.4). Called
  /// on `AppLifecycleState.resumed` and when Downloads opens; throttled to at
  /// most once every [reconcileCooldown] unless [force] is true.
  Future<void> reconcile({bool force = false}) async {
    if (!_started || _disposed) return;
    final now = _clock();
    if (!force &&
        _lastReconcileAt != null &&
        now.difference(_lastReconcileAt!) < reconcileCooldown) {
      return;
    }
    _lastReconcileAt = now;
    try {
      await _downloader.sync();
      await _serial(_reconcile);
      if (quietOnReturn case final limit?) {
        await _serial(() => _checkQuiet(limit));
      }
      // In front with the network up and nothing found standing still: what
      // was cut off behind went on by itself
      if (_online && _inFront()) _cutBehind = false;
    } on Object catch (e) {
      _log('reconcile error: $e');
    }
  }

  Future<void> setNotices(DownloadNotices notices) {
    _notices = notices;
    return _downloader.setNotices(notices);
  }

  Future<void> _reconcile({bool initial = false}) async {
    final known = await _downloader.known();
    final now = _clock();
    final inGrace =
        _startedAt != null &&
        rescheduleGrace > Duration.zero &&
        now.difference(_startedAt!) < rescheduleGrace;
    var hasPendingUnknown = false;
    final missingNow = <String>{};

    for (final d in await _store.all()) {
      if (!d.status.isActive) {
        final path = await _downloader.pathOf(_spot(d));
        if (!File(path).existsSync()) {
          missingNow.add(d.videoId);
        } else if (d.subtitles.isNotEmpty) {
          // Re-fetch any subtitle removed outside the app in the background (§5.8).
          final dir = p.dirname(path);
          final subMissing = d.subtitles.any(
            (s) => !File(p.join(dir, s.fileName)).existsSync(),
          );
          if (subMissing) {
            unawaited(_restoreMissingSubtitles(d, path));
          }
        }
        continue;
      }
      // Downloaded, and the app stopped while checking it: check it again
      // (the engine may have forgotten the task by now; the file is there).
      if (d.status == DownloadStatus.checking) {
        await _complete(d);
        continue;
      }
      final info = known[d.videoId];
      final state = info?.state;

      // Pick up any higher byte count reported by the engine record.
      var row = d;
      if (info != null) {
        final total = info.expectedBytes ?? d.totalBytes;
        final done = (info.fraction != null && total != null && total > 0)
            ? (total * info.fraction!).round().clamp(0, total)
            : d.downloadedBytes;
        if (done > d.downloadedBytes ||
            (d.totalBytes == null && total != null)) {
          row = d.copyWith(downloadedBytes: done, totalBytes: total);
        }
      }

      if (state == DownloaderState.complete) {
        // Checked already, and its file deleted: only Download again helps.
        // Before, every return to the app checked the missing file and said
        // "damaged" again
        if (row.status == DownloadStatus.failed &&
            row.problem == DownloadProblem.damaged) {
          continue;
        }
        await _complete(row);
        continue;
      }

      // Safety net if a task finished while backgrounded and its status event
      // wasn't delivered before reconcile: the destination file only appears
      // once the download completes. Only a file of exactly the expected size
      // counts: one of unknown size may be a half-written copy (§3.4).
      if (state != DownloaderState.running && row.totalBytes != null) {
        try {
          final videoFile = File(await _downloader.pathOf(_spot(row)));
          if (videoFile.existsSync() &&
              videoFile.lengthSync() == row.totalBytes) {
            await _complete(row);
            continue;
          }
        } on FileSystemException {
          // Gone while checking: not finished.
        }
      }

      // The engine's own state wins, except moments after the app paused it
      // (rule 2): a task resumed from the notification, or rescheduled after
      // a reconcile marked it interrupted, is downloading again.
      final engineActive =
          state == DownloaderState.running || state == DownloaderState.queued;
      if (engineActive && _pauseNotTaken(row)) {
        // Paused by the user, but the engine hasn't taken it (§13.26: a
        // download in ranges whose run the system had stopped pauses only
        // when it runs again). Before, this turned the row back to queued:
        // Pause was refused. Ask again; the row stays paused.
        _log('${row.videoId} reconcile: the pause not taken yet, asking again');
        unawaited(_downloader.pause(row.videoId));
        continue;
      }
      // Only its record says so (the system killed the run, §13.48): nothing
      // downloads, and this row goes on when it's resumed
      if (engineActive &&
          !info!.live &&
          (row.status == DownloadStatus.failed ||
              row.status == DownloadStatus.paused)) {
        continue;
      }
      if (engineActive &&
          (row.status == DownloadStatus.failed ||
              row.status == DownloadStatus.paused) &&
          !_stopping(row.videoId)) {
        final next = state == DownloaderState.running
            ? DownloadStatus.running
            : DownloadStatus.queued;
        _clearTimers(row.videoId);
        _log('${row.videoId} reconcile ${row.status.name} -> ${next.name}');
        await _store.put(
          row.copyWith(
            status: next,
            pausedByUser: false,
            clearProblem: true,
            updatedAt: now,
          ),
        );
        continue;
      }
      if (row.status == DownloadStatus.failed) continue;

      if (state == null || state == DownloaderState.canceled) {
        // User-paused holding-queue tasks and connectivity-paused tasks are
        // allowed to have no active engine task.
        if (row.status == DownloadStatus.paused) continue;
        if (inGrace) {
          hasPendingUnknown = true;
          continue;
        }
        final resumable = await _downloader.canResume(row.videoId);
        _setProgress(row.videoId, null);
        _clearTimers(row.videoId);
        _log(
          '${row.videoId} reconcile ${row.status.name} -> failed '
          'reason=interrupted (unknown to engine, resumable=$resumable) '
          'bytes=${row.downloadedBytes}/${row.totalBytes ?? "?"}',
        );
        await _store.put(
          row.copyWith(
            status: DownloadStatus.failed,
            problem: DownloadProblem.interrupted,
            startedOver: !resumable && row.downloadedBytes > 0,
            updatedAt: now,
          ),
        );
      } else if (state == DownloaderState.failed) {
        _setProgress(row.videoId, null);
        _clearTimers(row.videoId);
        final failure =
            info?.failure ??
            DownloaderStatus(row.videoId, DownloaderState.failed);
        await _failFromStatus(row, failure);
      } else if (state == DownloaderState.paused) {
        if (row.status == DownloadStatus.paused) {
          if (row != d) await _store.put(row.copyWith(updatedAt: now));
        } else {
          // Paused in the engine, not by the app (rule 4): the notification's
          // Pause once nothing ran again for a while, else keep running and
          // let the guard check again.
          final stale =
              row.updatedAt != null &&
              now.difference(row.updatedAt!) >= stallGuardDuration;
          if (stale) {
            _setProgress(row.videoId, null);
            _clearTimers(row.videoId);
            _log(
              '${row.videoId} reconcile ${row.status.name} -> paused '
              '(outside the app) '
              'bytes=${row.downloadedBytes}/${row.totalBytes ?? "?"}',
            );
            await _store.put(
              row.copyWith(
                status: DownloadStatus.paused,
                pausedByUser: true,
                updatedAt: now,
              ),
            );
          } else {
            if (row != d) await _store.put(row.copyWith(updatedAt: now));
            _armStallGuard(row.videoId);
          }
        }
      } else if (state == DownloaderState.running) {
        // (A paused row the app is still stopping stays paused.)
        if (row.status == DownloadStatus.queued) {
          _clearTimers(row.videoId);
          _log('${row.videoId} reconcile ${row.status.name} -> running');
          await _store.put(
            row.copyWith(
              status: DownloadStatus.running,
              pausedByUser: false,
              clearProblem: true,
              updatedAt: now,
            ),
          );
        }
      }
    }

    _setMissing(missingNow);

    if (hasPendingUnknown && _rescheduleTimer == null && !_disposed) {
      final remaining = _startedAt == null
          ? rescheduleGrace
          : rescheduleGrace - now.difference(_startedAt!);
      final delay = remaining.isNegative ? Duration.zero : remaining;
      _rescheduleTimer = Timer(delay, () {
        _rescheduleTimer = null;
        if (!_disposed) unawaited(_serial(_reconcile));
      });
    } else if (!hasPendingUnknown) {
      await _sweep();
      await _continueFailed(initial ? 'app started' : 're-check');
    }
  }

  Future<void> _restoreMissingSubtitles(Download d, String videoPath) async {
    final dir = p.dirname(videoPath);
    final stem = p.basenameWithoutExtension(d.fileName);
    try {
      final tracks = oneTrackPerLanguage(await _media.subtitles(d.videoId));
      for (final s in d.subtitles) {
        final target = p.join(dir, s.fileName);
        if (File(target).existsSync()) continue;
        final track = tracks
            .where(
              (t) => t.languageCode == s.language && t.format.name == s.format,
            )
            .firstOrNull;
        if (track == null) continue;
        try {
          await _api.downloadFile(track.url, target);
          _log('${d.videoId} restored missing subtitle $stem (${s.language})');
        } on Object {
          // Offline or unavailable; try again next reconcile.
        }
      }
    } on Object {
      // Offline; skip silently.
    }
  }

  // ---------------------------------------------------------------------------
  // Choosing what to download

  /// Every quality of [videoId], highest first, with file sizes (asked of
  /// the CDN in parallel; `null` when it doesn't say).
  Future<List<DownloadChoice>> choices(String videoId) async {
    final sources = [...await _media.streams(videoId, fresh: true)]
      ..sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    final sizes = await Future.wait(sources.map(sizeOf));
    return [
      for (var i = 0; i < sources.length; i++)
        DownloadChoice(sources[i], sizes[i]),
    ];
  }

  // ---------------------------------------------------------------------------
  // Downloading

  /// Downloads [item] (a movie), or its [episode], in [source]'s quality.
  /// Does nothing when it's already downloaded or on its way.
  Future<void> download(
    MediaItem item, {
    Episode? episode,
    required VideoSource source,
    int? bytes,
  }) async {
    // Android 7–9 asks for shared storage first (§5.6), and Android 13+ for
    // notifications, outside the queue: a dialog waits for the user, and
    // engine events must not.
    await _downloader.askForStorage();
    await _downloader.askToNotify();
    // Where the file is served from, and its ETag, outside the queue too.
    final probe = await _api.probeStream(source.url);
    final queued = await _serial(
      () => _download(
        item,
        episode: episode,
        source: source,
        bytes: bytes,
        probe: probe,
      ),
    );
    // Subtitles come after the video started: a download never waits on
    // them, and the queue never waits on the network.
    if (queued == null) return;
    unawaited(savePosters());
    await _addSubtitles(queued);
  }

  /// Saves [d]'s subtitles outside the queue, then lists them in its row if
  /// the row still has that file. If it's gone (deleted meanwhile), the
  /// files go too.
  Future<void> _addSubtitles(Download d) async {
    final saved = await _saveSubtitles(
      d.videoId,
      _spot(d),
      p.basenameWithoutExtension(d.fileName),
    );
    if (saved.isEmpty || _disposed) return;
    await _serial(() async {
      final now = await _store.get(d.videoId);
      if (now == null || !_sameFile(now, d)) {
        await _dropSubtitles(d, saved);
        return;
      }
      final listed = {for (final s in now.subtitles) s.fileName};
      await _store.put(
        now.copyWith(
          subtitles: [
            ...now.subtitles,
            for (final s in saved)
              if (!listed.contains(s.fileName)) s,
          ],
        ),
      );
    });
  }

  /// The queue's part of [download]: the row and the engine's task. Returns
  /// the queued row, or `null` when nothing was started.
  Future<Download?> _download(
    MediaItem item, {
    Episode? episode,
    required VideoSource source,
    int? bytes,
    StreamProbe? probe,
  }) async {
    final videoId = episode?.id ?? item.id;
    final existing = await _store.get(videoId);
    if (existing != null && existing.status != DownloadStatus.failed) {
      return null;
    }

    // Rule 1: a new attempt removes any old task, resume data and temp file.
    _forget(videoId);
    if (existing != null) {
      await _cancelTask(videoId);
      await _sweep(exclude: {videoId});
    } else {
      // A record a delete left (before §13.23, fault 5) isn't this one's.
      await _downloader.forgetRecord(videoId);
    }

    final root = await _root();
    if (isDesktop && root.directory != _partialRoot) {
      final partial = await platformPartialDir(root);
      if (partial != null) await _downloader.usePartialDir(partial);
      _partialRoot = root.directory;
    }
    final folder = p.join(
      root.directory,
      titleFolderName(item, fallback: item.seriesId),
    );
    final baseStem = videoFileStem(
      item,
      episode: episode,
      quality: source.label,
      fallback: videoId,
    );
    final stem = root.baseDirectory == 'root'
        ? uniqueFileStem(
            folder,
            baseStem,
            ext: '.mp4',
            taken: await _takenPaths(videoId),
          )
        : baseStem;
    final spot = FileSpot(root.baseDirectory, folder, '$stem.mp4');
    _clearMissing(videoId);

    final now = _clock();
    final download = Download(
      videoId: videoId,
      titleId: item.seriesId,
      title: item.title,
      season: episode?.season,
      episode: episode?.episode,
      episodeLast: episode == null || episode.numbering.last == episode.episode
          ? null
          : episode.numbering.last,
      finale: episode?.numbering.isFinale ?? false,
      posterUrl: item.posterUrl ?? item.hdPosterUrl,
      kind: item.kind,
      year: item.year,
      duration: episode?.duration ?? item.duration,
      quality: source.label,
      baseDirectory: spot.baseDirectory,
      directory: spot.directory,
      fileName: spot.fileName,
      totalBytes: bytes ?? _sizeFrom(probe),
      downloadedBytes: 0,
      status: DownloadStatus.queued,
      pausedByUser: false,
      startedOver: false,
      addedAt: now,
      updatedAt: now,
      etag: _etagFrom(probe),
      md5Checksum: _md5From(probe),
    );
    await _store.put(download);
    _log(
      '$videoId none -> queued quality=${source.label} '
      'bytes=0/${download.totalBytes ?? "?"}${_nodeNote(probe)}',
    );
    if (_probeProblem(probe) case final problem?) {
      await _fail(download, problem);
      return null;
    }
    if (!await _downloader.enqueue(
      _job(download, _urlFrom(probe, source.url)),
    )) {
      await _fail(download, DownloadProblem.unknown);
      return null;
    }
    return download;
  }

  /// Queues every episode in [episodes] that isn't downloaded yet, each in
  /// the quality closest to [height], with its own size (for the progress
  /// and the notification). Returns how many were queued.
  Future<int> downloadEpisodes(
    MediaItem series,
    List<Episode> episodes,
    int height,
  ) async {
    var queued = 0;
    for (final e in episodes) {
      final existing = await _store.get(e.id);
      if (existing != null && existing.status != DownloadStatus.failed) {
        continue;
      }
      final List<VideoSource> sources;
      try {
        sources = await _media.streams(e.id, fresh: true);
      } on Object {
        continue;
      }
      final source = pickQuality(sources, height);
      if (source == null) continue;
      await download(
        series,
        episode: e,
        source: source,
        bytes: await sizeOf(source),
      );
      queued++;
    }
    return queued;
  }

  /// [source]'s file size from the CDN, or `null` when it doesn't say.
  /// When the file's node answers `503` there's no size from the front, so
  /// it's asked of the other nodes, as a download would be (§13.2 rule 14;
  /// §13.23, the picker showed no size for such a quality).
  Future<int?> sizeOf(VideoSource source) async {
    try {
      final size = await _api.contentLength(source.url);
      if (size != null) return size;
      final probe = await _api.probeStream(source.url);
      return probe is ProbeServed ? probe.size : null;
    } on Object {
      return null;
    }
  }

  /// The URL to download from: the node [probe] found serving the file
  /// (§13 rule 14), else [fallback], the front's URL, whose redirect the
  /// engine follows.
  static String _urlFrom(StreamProbe? probe, String fallback) =>
      probe is ProbeServed ? probe.url : fallback;

  static String? _etagFrom(StreamProbe? probe) =>
      probe is ProbeServed ? probe.etag : null;

  static String? _md5From(StreamProbe? probe) =>
      probe is ProbeServed ? probe.md5 : null;

  static int? _sizeFrom(StreamProbe? probe) =>
      probe is ProbeServed && (probe.size ?? 0) > 0 ? probe.size : null;

  /// What [probe] says can't be downloaded at all: a file no node serves
  /// (every node answered 503, docs/API.md §3) or one the CDN says isn't
  /// there. Anything else (the network, a refused link) is left to the
  /// engine and its retries, from the front's URL.
  static DownloadProblem? _probeProblem(StreamProbe? probe) => switch (probe) {
    ProbeGone() => DownloadProblem.unavailable,
    ProbeRefused(status: 404 || 410) => DownloadProblem.unavailable,
    _ => null,
  };

  /// For the log: the node that serves the file when it isn't the first
  /// one tried, or why there's none. Hosts only, never a query.
  static String _nodeNote(StreamProbe? probe) => switch (probe) {
    ProbeServed(:final tried) when tried.isNotEmpty =>
      ' node=${Uri.parse(probe.url).host} (503 at '
          '${[for (final t in tried) Uri.parse(t).host].join(", ")})',
    ProbeGone() => ' (503 from every node)',
    ProbeFailed(:final reason) => ' (no probe: $reason)',
    ProbeRefused(:final status) => ' (probe: HTTP $status)',
    _ => '',
  };

  /// The CDN serves ranges (206, strong ETag) but sends no `Accept-Ranges`
  /// on a plain 200, so background_downloader would think a download can't
  /// be paused or resumed. Asking for the whole file as a range from the
  /// first byte gets a 206, and resume adds its offset to this range's
  /// start (docs/API.md §3, File sizes and ranges).
  static const _wholeFile = {'Range': 'bytes=0-'};

  DownloadJob _job(Download d, String url) {
    final name = _displayName(d);
    return DownloadJob(
      taskId: d.videoId,
      url: url,
      headers: {
        ...ApiClient.defaultHeaders,
        ..._wholeFile,
        // §13 rule 13: a file that changed answers 412, never other bytes.
        'If-Match': ?d.etag,
      },
      spot: FileSpot(d.baseDirectory, d.directory, d.fileName),
      displayName: name,
      quality: d.quality,
      notice: _taskNotice(d, name),
      ranges: _ranges?.call(),
    );
  }

  /// The notification texts of [d] (§5.9). The failed text stays generic:
  /// background_downloader fixes it when the task is queued and has no
  /// placeholder for the reason; the app shows the reason.
  DownloadTaskNotice? _taskNotice(Download d, String displayName) {
    final n = _notices;
    if (n == null) return null;
    final size = d.totalBytes != null && n.formatSize != null
        ? n.formatSize!(d.totalBytes!)
        : null;
    final runningParts = [
      d.quality,
      ?size,
      '{progress}',
      '{networkSpeed}',
      '{timeRemaining}',
    ];
    final completeBody = size != null
        ? (isAndroid && n.downloadedFolder != null
              ? n.downloadedFolder!(size)
              : n.downloadedSize != null
              ? n.downloadedSize!(size)
              : n.complete)
        : n.complete;
    return DownloadTaskNotice(
      runningTitle: displayName,
      runningBody: runningParts.join(' · '),
      pausedTitle: displayName,
      pausedBody: '${n.paused} · {progress}',
      completeTitle: displayName,
      completeBody: completeBody,
      errorTitle: displayName,
      errorBody: n.failed,
    );
  }

  static String _titleName(Download d) => d.title.en ?? d.title.ar ?? '';

  static String _displayName(Download d) {
    final title = _titleName(d);
    return d.isEpisode
        ? '$title · S${_two(d.season!)}E${_two(d.episode!)}'
        : title;
  }

  /// Saves the plain Arabic and English subtitles (and the styled Arabic
  /// one when [styledSubtitles]) beside the video. Failures are skipped:
  /// a download never waits on its subtitles.
  Future<List<DownloadedSubtitle>> _saveSubtitles(
    String videoId,
    FileSpot spot,
    String stem,
  ) async {
    final List<SubtitleTrack> tracks;
    try {
      tracks = oneTrackPerLanguage(await _media.subtitles(videoId));
    } on Object {
      return const [];
    }
    final wanted = [
      for (final t in tracks)
        if ((t.languageCode == 'ar' || t.languageCode == 'en') &&
            (!t.isStyled || styledSubtitles))
          t,
    ];
    if (wanted.isEmpty) return const [];
    final String dir;
    try {
      dir = p.dirname(await _downloader.pathOf(spot));
      await Directory(dir).create(recursive: true);
    } on Object {
      return const [];
    }
    final saved = <DownloadedSubtitle>[];
    for (final t in wanted) {
      final name =
          '$stem.${t.languageCode}${t.isStyled ? '.styled' : ''}'
          '.${t.format.name}';
      try {
        await _api.downloadFile(t.url, p.join(dir, name));
        saved.add(
          DownloadedSubtitle(
            language: t.languageCode,
            fileName: name,
            format: t.format.name,
          ),
        );
      } on Object {
        // Without this one.
      }
    }
    return saved;
  }

  // ---------------------------------------------------------------------------
  // Controls

  Future<void> pause(String videoId) => _serial(() async {
    final d = await _store.get(videoId);
    if (d == null ||
        (d.status != DownloadStatus.running &&
            d.status != DownloadStatus.queued)) {
      return;
    }
    _clearTimers(videoId);
    final done = _currentBytes(d);
    _pendingUserPause.add(videoId);
    try {
      final paused = await _downloader.pause(videoId);
      if (!paused) {
        // Not running in the engine: in the holding queue, or between
        // retries, which the engine can't pause. Stop it, keeping what it
        // saved, and mark it paused: Resume continues from those bytes, or
        // enqueues it when there are none (docs/DOWNLOADS.md §5.2, §2
        // decision 15).
        await _stopTask(videoId);
      }
      _appPausedAt[videoId] = _elapsed();
      _lastProgressSavedAt.remove(videoId);
      _log(
        '$videoId ${d.status.name} -> paused (user${paused ? '' : ', engine stop'}) '
        'bytes=$done/${d.totalBytes ?? "?"}',
      );
      await _store.put(
        d.copyWith(
          status: DownloadStatus.paused,
          pausedByUser: true,
          downloadedBytes: done,
          updatedAt: _clock(),
        ),
      );
      _setProgress(videoId, null);
    } finally {
      _pendingUserPause.remove(videoId);
    }
  });

  /// Resumes a paused download, or tries a failed one again, with a fresh
  /// URL: from the partial file when there is one, else from the start.
  ///
  /// When the stored quality is no longer available and [switchTo] is `null`,
  /// returns [ResumeQualityGone] without altering the download so the UI can
  /// ask the user first (docs/DOWNLOADS.md §5.5). Pass [switchTo] once the
  /// user confirms switching quality.
  Future<ResumeOutcome> resume(String videoId, {VideoSource? switchTo}) =>
      _oneAtATime(
        videoId,
        () => _resumeNow(videoId, switchTo: switchTo, when: _stopped),
      );

  /// What the user can resume or retry.
  static bool _stopped(Download d) =>
      d.status == DownloadStatus.paused || d.status == DownloadStatus.failed;

  /// A download that failed for a reason that may pass.
  static bool _failedPassing(Download d) =>
      d.status == DownloadStatus.failed && passingProblems.contains(d.problem);

  /// Anything but the user's own pause, which no automatic retry overrides.
  static bool _notPausedByUser(Download d) =>
      !(d.status == DownloadStatus.paused && d.pausedByUser);

  /// Resumes on their way, by video ID (see [_oneAtATime]).
  final _resumes = <String, Future<void>>{};

  /// Runs [work] once any resume of [videoId] on its way has ended, so two
  /// never start the same download: the second sees what the first did.
  Future<T> _oneAtATime<T>(String videoId, Future<T> Function() work) {
    final result = (_resumes[videoId] ?? Future<void>.value()).then(
      (_) => work(),
    );
    final tail = result.then<void>((_) {}, onError: (_) {});
    _resumes[videoId] = tail;
    unawaited(
      tail.then((_) {
        if (identical(_resumes[videoId], tail)) _resumes.remove(videoId);
      }),
    );
    return result;
  }

  /// An automatic resume of [videoId], if [when] still holds once its fresh
  /// link is in. Called from inside the queue, so never awaited there: the
  /// resume waits its turn in the queue.
  void _resumeLater(
    String videoId, {
    required bool Function(Download) when,
    bool forceRestart = false,
  }) {
    if (_disposed) return;
    unawaited(
      _oneAtATime(
        videoId,
        () => _resumeNow(
          videoId,
          when: when,
          automatic: true,
          forceRestart: forceRestart,
        ),
      ).catchError((Object e) {
        _log('$videoId automatic resume error: $e');
        return const ResumeFailed();
      }),
    );
  }

  /// Fetches what resuming [videoId] needs (a fresh link, or [switchTo]'s
  /// size) outside the queue, so a slow network never holds up other
  /// downloads' events and controls, then applies it in the queue if the
  /// row still is what [when] asks for (the user may have paused or deleted
  /// it meanwhile).
  Future<ResumeOutcome> _resumeNow(
    String videoId, {
    required bool Function(Download) when,
    bool forceRestart = false,
    bool automatic = false,
    VideoSource? switchTo,
  }) async {
    final first = await _store.get(videoId);
    if (first == null || first.status == DownloadStatus.complete) {
      return const ResumeFailed();
    }
    // Downloaded, its file being checked: nothing to resume, whoever asks.
    if (first.status == DownloadStatus.checking) return _alreadyGoing(first);
    if (!when(first)) return _alreadyGoing(first);
    // A damaged file was deleted: its Download again starts from 0, with
    // the file as the server has it now (decision 11).
    if (first.problem == DownloadProblem.damaged) forceRestart = true;

    // The user's Resume while Cinemana can't be reached: it waits at once,
    // not after a request that can't be answered, then looks all the same
    if (!automatic && switchTo == null && !forceRestart && _cinemanaAway) {
      final waits = await _serial(() async {
        final d = await _store.get(videoId);
        return d != null &&
            when(d) &&
            await _waitForConnection(d, "Cinemana can't be reached");
      });
      if (waits) {
        _resumeLater(videoId, when: (d) => d.isWaitingForConnection);
        return const ResumeFailed(DownloadProblem.network);
      }
    }

    List<VideoSource>? sources;
    int? size;
    int? realSize;
    StreamProbe? probe;
    var changed = false;
    if (switchTo != null) {
      probe = await _api.probeStream(switchTo.url);
      size = _sizeFrom(probe) ?? await sizeOf(switchTo);
    } else {
      try {
        sources = await _media.streams(videoId, fresh: true);
      } on Object {
        sources = null;
      }
      final exact = sources?.where((s) => s.label == first.quality).firstOrNull;
      if (exact != null) {
        // The node that serves it now, and whether it's still the same file
        // (§13 rules 13 and 14). A restart takes whatever is there now.
        probe = await _api.probeStream(
          exact.url,
          ifMatch: forceRestart ? null : first.etag,
        );
        if (probe is ProbeChanged) {
          changed = true;
          probe = await _api.probeStream(exact.url);
        }
      }
      // A file at its place but no size on record: finished while the app
      // wasn't listening, or a copy cut short. The real size tells.
      if (exact != null &&
          (first.totalBytes ?? 0) <= 0 &&
          File(await _downloader.pathOf(_spot(first))).existsSync()) {
        final bytes = _sizeFrom(probe) ?? await sizeOf(exact);
        realSize = bytes != null && bytes > 0 ? bytes : null;
      }
    }
    if (_disposed) return const ResumeFailed();

    return _serial(() async {
      final d = await _store.get(videoId);
      if (d == null || d.status == DownloadStatus.complete) {
        return const ResumeFailed();
      }
      if (d.status == DownloadStatus.checking) return _alreadyGoing(d);
      if (!when(d)) return _alreadyGoing(d);
      if (!automatic) _clearRetryCounters(videoId);
      return _applyResume(
        d,
        sources: sources,
        switchTo: switchTo,
        switchSize: size,
        realSize: realSize,
        forceRestart: forceRestart || changed,
        changed: changed,
        automatic: automatic,
        probe: probe,
      );
    });
  }

  /// An automatic continue of [d] whose fresh link couldn't be had though
  /// the device is online: in the background with no download running,
  /// Android gives the app no network (`Failed host lookup`), while a run
  /// of the engine's has it (docs/DOWNLOADS.md §13.28). So the engine
  /// continues with the link it has: its run refreshes it first
  /// (`refreshSignedUrl`, on the same node) and asks for the same file
  /// (`If-Match`). `false` when there's nothing to continue from: the row
  /// fails as before.
  Future<bool> _resumeInEngine(Download d) async {
    if (d.downloadedBytes <= 0) return false;
    final queued = d.copyWith(
      status: DownloadStatus.queued,
      pausedByUser: false,
      clearProblem: true,
      updatedAt: _clock(),
    );
    if (!await _downloader.resume(
      d.videoId,
      null,
      notice: _taskNotice(queued, _displayName(queued)),
    )) {
      return false;
    }
    _reconnectAttempts.remove(d.videoId);
    await _store.put(queued);
    _appPausedAt.remove(d.videoId);
    _log(
      '${d.videoId} ${d.status.name} -> queued (resume, no link from here: '
      'the engine refreshes it) '
      'bytes=${queued.downloadedBytes}/${queued.totalBytes ?? "?"}',
    );
    return true;
  }

  /// A resume that found nothing to do: started already, or stopped again.
  static ResumeOutcome _alreadyGoing(Download d) =>
      d.status == DownloadStatus.queued ||
          d.status == DownloadStatus.running ||
          d.status == DownloadStatus.checking
      ? const ResumeStarted(startedOver: false)
      : const ResumeFailed();

  /// The queue's part of a resume, with what [_resumeNow] fetched:
  /// [sources] is `null` when the fresh link couldn't be had, and
  /// [realSize] the file's size when the row had none.
  Future<ResumeOutcome> _applyResume(
    Download row, {
    required List<VideoSource>? sources,
    required bool forceRestart,
    required bool automatic,
    bool changed = false,
    VideoSource? switchTo,
    int? switchSize,
    int? realSize,
    StreamProbe? probe,
  }) async {
    var d = row;
    final videoId = d.videoId;
    _clearTimers(videoId);

    if (switchTo != null) {
      // The user confirmed another quality: start over in it (rule 1).
      return _restartIn(d, switchTo, bytes: switchSize, probe: probe);
    }

    if (sources == null) {
      _suspectCinemana();
      if (automatic && d.isWaitingForConnection) {
        // The network is back but the API isn't reachable yet.
        _retryReconnect(videoId);
        return const ResumeFailed(DownloadProblem.network);
      }
      if (automatic && _online && !_cinemanaAway && await _resumeInEngine(d)) {
        return const ResumeStarted(startedOver: false);
      }
      await _fail(d, DownloadProblem.network);
      return const ResumeFailed(DownloadProblem.network);
    }
    final exact = sources.where((s) => s.label == d.quality).firstOrNull;
    if (exact == null) {
      final fallback = pickQuality(sources, _height(d.quality));
      if (fallback == null || automatic) {
        // Never switch quality silently on an automatic retry.
        await _fail(d, DownloadProblem.unavailable);
        return const ResumeFailed(DownloadProblem.unavailable);
      }
      _log(
        '$videoId quality ${d.quality} gone -> asking user (fallback=${fallback.label})',
      );
      return ResumeQualityGone(
        previousQuality: d.quality,
        fallback: fallback,
        available: sources,
      );
    }
    if (_probeProblem(probe) case final problem?) {
      _log('${d.videoId} ${d.status.name} -> not served${_nodeNote(probe)}');
      await _fail(d, problem);
      return ResumeFailed(problem);
    }
    if (changed) {
      _log('$videoId the file changed on the server (412) -> starting over');
    }
    final url = _urlFrom(probe, exact.url);
    if ((d.totalBytes ?? 0) <= 0 && realSize != null) {
      final file = File(await _downloader.pathOf(_spot(d)));
      if (file.existsSync() && file.lengthSync() == realSize) {
        _log('$videoId file already whole ($realSize bytes) -> complete');
        await _complete(d.copyWith(totalBytes: realSize));
        return const ResumeStarted(startedOver: false);
      }
      d = d.copyWith(totalBytes: realSize);
    }
    _reconnectAttempts.remove(videoId);

    final queued = d.copyWith(
      status: DownloadStatus.queued,
      pausedByUser: false,
      clearProblem: true,
      updatedAt: _clock(),
    );
    await _store.put(queued);
    _appPausedAt.remove(videoId);

    if (!forceRestart &&
        await _downloader.resume(
          videoId,
          url,
          notice: _taskNotice(queued, _displayName(queued)),
        )) {
      _log(
        '$videoId ${d.status.name} -> queued (resume) '
        'bytes=${queued.downloadedBytes}/${queued.totalBytes ?? "?"}'
        '${_nodeNote(probe)}',
      );
      return const ResumeStarted(startedOver: false);
    }

    // Rule 1: no resume data (or forced restart) -> remove the old task and
    // its temp file first, then enqueue from 0.
    await _cancelTask(videoId);
    final hadProgress = d.downloadedBytes > 0;
    final restarted = queued.copyWith(
      downloadedBytes: 0,
      startedOver: hadProgress || forceRestart,
      updatedAt: _clock(),
      // A new start takes the file as it is now (§13 rules 12 and 13).
      etag: _etagFrom(probe),
      clearEtag: _etagFrom(probe) == null,
      md5Checksum: _md5From(probe),
      clearMd5Checksum: _md5From(probe) == null,
      totalBytes: _sizeFrom(probe),
      clearChecked: true,
    );
    await _store.put(restarted);
    await _sweep(exclude: {videoId});
    _log(
      '$videoId ${d.status.name} -> queued (restart, startedOver=${restarted.startedOver})',
    );
    if (!await _downloader.enqueue(_job(restarted, url))) {
      await _fail(restarted, DownloadProblem.unknown);
      return const ResumeFailed(DownloadProblem.unknown);
    }
    return ResumeStarted(startedOver: restarted.startedOver);
  }

  /// Starts [d] over from 0 in [source]'s quality: a new file name for the
  /// quality (its subtitles renamed to match, so players still pair them),
  /// the new size, and the old task and temp file gone (rule 1).
  Future<ResumeOutcome> _restartIn(
    Download d,
    VideoSource source, {
    required int? bytes,
    bool startedOver = true,
    StreamProbe? probe,
  }) async {
    final videoId = d.videoId;
    if (_probeProblem(probe) case final problem?) {
      _log('$videoId ${source.label} not served${_nodeNote(probe)}');
      return ResumeFailed(problem);
    }
    await _cancelTask(videoId);
    var moved = d;
    if (source.label != d.quality) {
      final oldStem = p.basenameWithoutExtension(d.fileName);
      final ext = p.extension(d.fileName);
      // "Title 1080p (2)" -> "Title 720p", then made unique again.
      final bare = oldStem.replaceFirst(RegExp(r' \(\d+\)$'), '');
      final at = bare.lastIndexOf(d.quality);
      final newBase = at < 0
          ? '$bare ${source.label}'
          : bare.replaceRange(at, at + d.quality.length, source.label);
      final dir = p.dirname(await _downloader.pathOf(_spot(d)));
      final stem = d.baseDirectory == 'root'
          ? uniqueFileStem(
              dir,
              newBase,
              ext: ext,
              taken: await _takenPaths(videoId),
            )
          : newBase;
      final subtitles = <DownloadedSubtitle>[];
      for (final s in d.subtitles) {
        final name = s.fileName.startsWith(oldStem)
            ? '$stem${s.fileName.substring(oldStem.length)}'
            : s.fileName;
        try {
          if (name != s.fileName) {
            await File(p.join(dir, s.fileName)).rename(p.join(dir, name));
          }
          subtitles.add(
            DownloadedSubtitle(
              language: s.language,
              fileName: name,
              format: s.format,
            ),
          );
        } on FileSystemException {
          // Gone: without this one.
        }
      }
      moved = d.copyWith(
        quality: source.label,
        fileName: '$stem$ext',
        subtitles: subtitles,
      );
    }
    final next = moved.copyWith(
      status: DownloadStatus.queued,
      downloadedBytes: 0,
      totalBytes: bytes,
      clearTotalBytes: bytes == null,
      pausedByUser: false,
      startedOver: startedOver && d.downloadedBytes > 0,
      clearProblem: true,
      updatedAt: _clock(),
      etag: _etagFrom(probe),
      clearEtag: _etagFrom(probe) == null,
      md5Checksum: _md5From(probe),
      clearMd5Checksum: _md5From(probe) == null,
      clearChecked: true,
    );
    await _store.put(next);
    _appPausedAt.remove(videoId);
    await _sweep(exclude: {videoId});
    _log(
      '$videoId quality ${d.quality} -> ${source.label} (restart) '
      'bytes=0/${bytes ?? "?"}${_nodeNote(probe)}',
    );
    if (!await _downloader.enqueue(_job(next, _urlFrom(probe, source.url)))) {
      await _fail(next, DownloadProblem.unknown);
      return const ResumeFailed(DownloadProblem.unknown);
    }
    return ResumeStarted(startedOver: next.startedOver);
  }

  /// Downloads again a finished download whose file was removed outside the
  /// app, in the same quality and place, with its subtitles saved again
  /// (docs/DOWNLOADS.md §5.8). The row stays as it is until the download
  /// can start: when its quality is gone it returns [ResumeQualityGone] so
  /// the UI can ask, then pass the user's pick as [switchTo].
  Future<ResumeOutcome> redownload(String videoId, {VideoSource? switchTo}) =>
      _oneAtATime(videoId, () async {
        final first = await _store.get(videoId);
        if (first == null) return const ResumeFailed();
        if (first.status != DownloadStatus.complete) {
          return _resumeNow(videoId, switchTo: switchTo, when: _stopped);
        }
        // The link, the size and the subtitles, outside the queue.
        final VideoSource source;
        if (switchTo != null) {
          source = switchTo;
        } else {
          final List<VideoSource> sources;
          try {
            sources = await _media.streams(videoId, fresh: true);
          } on Object {
            return const ResumeFailed(DownloadProblem.network);
          }
          final exact = sources
              .where((s) => s.label == first.quality)
              .firstOrNull;
          if (exact == null) {
            final fallback = pickQuality(sources, _height(first.quality));
            if (fallback == null) {
              return const ResumeFailed(DownloadProblem.unavailable);
            }
            return ResumeQualityGone(
              previousQuality: first.quality,
              fallback: fallback,
              available: sources,
            );
          }
          source = exact;
        }
        final probe = await _api.probeStream(source.url);
        final bytes = _sizeFrom(probe) ?? await sizeOf(source);
        // Subtitles removed with the video come back now, not after it.
        final dir = p.dirname(await _downloader.pathOf(_spot(first)));
        final lost = first.subtitles.any(
          (s) => !File(p.join(dir, s.fileName)).existsSync(),
        );
        final saved = lost || first.subtitles.isEmpty
            ? await _saveSubtitles(
                videoId,
                _spot(first),
                p.basenameWithoutExtension(first.fileName),
              )
            : const <DownloadedSubtitle>[];
        if (_disposed) return const ResumeFailed();

        return _serial(() async {
          final d = await _store.get(videoId);
          if (d == null || !_sameFile(d, first)) {
            // Deleted meanwhile: what was saved for it goes too.
            await _dropSubtitles(first, saved);
            return const ResumeFailed();
          }
          if (d.status != DownloadStatus.complete) return _alreadyGoing(d);
          _forget(videoId);
          _clearMissing(videoId);
          final row = saved.isNotEmpty ? d.copyWith(subtitles: saved) : d;
          _log('$videoId complete (file removed) -> downloading again');
          return _restartIn(
            row,
            source,
            bytes: bytes,
            startedOver: false,
            probe: probe,
          );
        });
      });

  /// Whether [a] and [b] are the same file.
  static bool _sameFile(Download a, Download b) =>
      a.baseDirectory == b.baseDirectory &&
      a.directory == b.directory &&
      a.fileName == b.fileName;

  /// Deletes [saved] subtitles of [d], whose row is gone or moved, and their
  /// folder if that leaves it empty (they may have made it again).
  Future<void> _dropSubtitles(
    Download d,
    List<DownloadedSubtitle> saved,
  ) async {
    if (saved.isEmpty) return;
    final dir = p.dirname(await _downloader.pathOf(_spot(d)));
    for (final s in saved) {
      try {
        await File(p.join(dir, s.fileName)).delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    try {
      final folder = Directory(dir);
      if (await folder.list().isEmpty) await folder.delete();
    } on FileSystemException {
      // Not empty, or gone.
    }
  }

  /// Stops a download that isn't finished and removes it.
  Future<bool> cancel(String videoId) => delete(videoId);

  /// Removes a download, finished or not: its video, its partial file, its
  /// subtitles and its row.
  ///
  /// False when another program has the video open, which keeps Windows from
  /// deleting it: the download then stays as it was. Before, its row went
  /// and the file stayed on the disk for good, since the cleanup never
  /// touches a video no row claims (docs/DOWNLOADS.md §13.52).
  Future<bool> delete(String videoId) => _serial(() => _delete(videoId));

  Future<bool> _delete(String videoId) async {
    final d = await _store.get(videoId);
    if (d == null) return true;
    final video = await _downloader.pathOf(_spot(d));
    // One the engine still works on has no video yet
    final mayHaveVideo = switch (d.status) {
      DownloadStatus.complete ||
      DownloadStatus.checking ||
      DownloadStatus.failed => true,
      _ => false,
    };
    if (mayHaveVideo) {
      await _stopCheck(videoId); // our own hold on it
      if (!await _deleteVideo(video)) {
        _log('$videoId not deleted: another program has its video open');
        if (d.status == DownloadStatus.checking) await _complete(d);
        return false;
      }
    }
    _forget(videoId);
    _clearMissing(videoId);
    if (d.status.isActive) {
      await _cancelTask(videoId);
    } else {
      // Its "Downloaded" or "Damaged" goes with it (decision 17)
      await _downloader.clearVerdict(videoId);
      // and the engine's record of it: left, the next start took it for a
      // new download of this video (§13.23, fault 5)
      await _downloader.forgetRecord(videoId);
    }
    _setProgress(videoId, null);
    await _store.remove(videoId);
    _log('${d.videoId} ${d.status.name} -> deleted');
    final dir = p.dirname(video);
    for (final path in [
      video,
      for (final s in d.subtitles) p.join(dir, s.fileName),
    ]) {
      try {
        await File(path).delete();
      } on FileSystemException {
        // Already gone.
      }
    }
    try {
      final folder = Directory(dir);
      // Its range files too: canceled in ranges, the engine removes them
      // after this, and the folder they left would stay (T-11, §13.22)
      final name = p.basename(video);
      await for (final e in folder.list(followLinks: false)) {
        if (e is File && isChunkFileOf(p.basename(e.path), name)) {
          try {
            await e.delete();
          } on FileSystemException {
            // Gone already.
          }
        }
      }
      if (await folder.list().isEmpty) await folder.delete();
    } on FileSystemException {
      // Not empty, or gone.
    }
    await _sweep();
    if (!_disposed) _filesDeleted.add(++_filesDeletedCount);
    return true;
  }

  /// Deletes the file at [path]. False only when another program has it
  /// open (Windows' sharing and lock violations) and still does after 2 s:
  /// a virus scanner or a thumbnail lets go sooner, a player doesn't.
  static Future<bool> _deleteVideo(String path) async {
    for (var tries = 1; ; tries++) {
      try {
        await File(path).delete();
        return true;
      } on FileSystemException catch (e) {
        final busy =
            Platform.isWindows && const {32, 33}.contains(e.osError?.errorCode);
        if (!busy) return true; // Already gone.
        if (tries == 8) return false;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
  }

  /// Removes every downloaded episode of [titleId] (or the movie). Returns
  /// how many stayed, their videos open in another program ([delete]).
  Future<int> deleteTitle(String titleId) => _serial(
    () async => _deleteAll([
      for (final d in await _store.all())
        if (d.titleId == titleId) d.videoId,
    ]),
  );

  /// Removes these downloads and their files (a season's episodes). Returns
  /// how many stayed, as [deleteTitle].
  Future<int> deleteEach(Iterable<String> videoIds) {
    final ids = videoIds.toList();
    return _serial(() => _deleteAll(ids));
  }

  Future<int> _deleteAll(List<String> videoIds) async {
    var stayed = 0;
    for (final id in videoIds) {
      if (!await _delete(id)) stayed++;
    }
    return stayed;
  }

  // ---------------------------------------------------------------------------
  // Playing

  /// [videoId]'s downloaded file and subtitles, when it's complete and the
  /// file is still there.
  Future<LocalPlayback?> playable(String videoId) async {
    final d = await _store.get(videoId);
    if (d == null || d.status != DownloadStatus.complete) return null;
    final path = await _downloader.pathOf(_spot(d));
    if (!await File(path).exists()) {
      _markMissing(videoId);
      return null;
    }
    _clearMissing(videoId);
    final dir = p.dirname(path);
    return LocalPlayback(
      path: path,
      quality: d.quality,
      subtitles: [
        for (final s in d.subtitles)
          if (File(p.join(dir, s.fileName)).existsSync())
            SubtitleTrack(
              url: Uri.file(p.join(dir, s.fileName)).toString(),
              languageCode: s.language,
              format:
                  SubtitleFormat.values.asNameMap()[s.format] ??
                  SubtitleFormat.srt,
            ),
      ],
    );
  }

  /// The downloaded episodes of [titleId] whose files are there, in order,
  /// for playing offline.
  Future<List<Episode>> downloadedEpisodes(String titleId) async {
    final episodes = [
      for (final d in await _store.all())
        if (d.titleId == titleId &&
            d.status == DownloadStatus.complete &&
            !_missing.contains(d.videoId))
          ?d.asEpisode,
    ]..sort(byEpisode);
    return episodes;
  }

  /// The bytes the finished downloads take (plus saved partial bytes).
  Future<int> usedBytes() async {
    var total = 0;
    for (final d in await _store.all()) {
      if (d.status == DownloadStatus.complete) {
        if (_missing.contains(d.videoId)) continue;
        total += d.totalBytes ?? 0;
      } else {
        total += _currentBytes(d);
      }
    }
    return total;
  }

  // ---------------------------------------------------------------------------
  // Engine events

  /// Whether the engine runs [d] again although the row says it stopped:
  /// resumed from the notification, or rescheduled (rule 2). Not moments
  /// after the app paused it, when its last events still arrive, and, for a
  /// progress event, only when it's past the saved bytes (a late one from
  /// before the stop never is).
  bool _runsAgain(Download d, {int? done}) {
    if (d.status != DownloadStatus.paused &&
        d.status != DownloadStatus.failed) {
      return false;
    }
    if (_stopping(d.videoId)) return false;
    // The user's pause hasn't reached the engine yet (§13.26): what it runs
    // now is the run the pause is waiting for, not a resume
    if (_pauseNotTaken(d)) return false;
    // Waiting for connection: any sign of life counts.
    if (d.isWaitingForConnection) return true;
    return done == null || done > d.downloadedBytes;
  }

  Future<void> _onEvent(DownloaderEvent event) async {
    final d = await _store.get(event.taskId);
    if (d == null) return;
    // The engine is done with a file being checked or finished: a late event
    // (a second `complete`, progress, the `canceled` of a task the app
    // cleared) has nothing to change. The check's own answer decides
    // ([_afterCheck]); a finished file stays finished (§13.26: a late
    // `complete` at a start checked a verified 15 GB film again).
    if (d.status == DownloadStatus.checking ||
        d.status == DownloadStatus.complete) {
      return;
    }
    switch (event) {
      case DownloaderProgress():
        // Each run that isn't a resume (the engine's own retries) reports
        // 0% before a byte arrives: no measure of what's saved, since the
        // partial file is still there. Its `running` status says it runs.
        if (event.fraction <= 0 && d.downloadedBytes > 0) return;
        final total = event.expectedBytes ?? d.totalBytes;
        final done = total != null && total > 0
            ? (total * event.fraction).round().clamp(0, total)
            : d.downloadedBytes;
        // Rule 2 & §5.2: progress arriving means running, except when
        // complete, or stopped and not running again.
        if (d.status == DownloadStatus.complete) return;
        final stopped =
            d.status == DownloadStatus.failed ||
            d.status == DownloadStatus.paused;
        if (stopped && !_runsAgain(d, done: done)) return;
        _stallTimers.remove(d.videoId)?.cancel();
        final seen = _bytesSeen[d.videoId];
        if (seen == null || done > seen.$1) {
          _bytesSeen[d.videoId] = (done, _elapsed());
        }
        // The last percent: if the engine goes quiet now, its `complete` may
        // be stuck on the native side (seen on the TCL: 99% until the
        // Downloads tab's reconcile fetched it). The guard asks for it.
        if (event.fraction >= _endFraction) _armStallGuard(d.videoId);
        // Every byte is in: what's left is the engine's finish (a rename,
        // or the join of an older download) and then the check. The last
        // speed and time left would stand on the row until `checking`.
        final allIn = event.fraction >= 1;
        _setProgress(
          d.videoId,
          DownloadProgress(
            fraction: event.fraction,
            expectedBytes: total,
            bytesPerSecond: allIn ? null : event.bytesPerSecond,
            timeLeft: allIn ? null : event.timeLeft,
          ),
        );
        final now = _clock();
        final lastSave = _lastProgressSavedAt[d.videoId];
        final shouldPersist =
            d.status != DownloadStatus.running ||
            d.startedOver ||
            (d.totalBytes == null && event.expectedBytes != null) ||
            (done != d.downloadedBytes &&
                (lastSave == null ||
                    now.difference(lastSave) >= progressSaveInterval));
        if (shouldPersist) {
          _lastProgressSavedAt[d.videoId] = now;
          // Data flows again: the next failure starts the slow retries over.
          _slowRetries.remove(d.videoId);
          _awayTries.remove(d.videoId);
          if (d.status != DownloadStatus.running) {
            _log(
              '${d.videoId} ${d.status.name} -> running (progress'
              '${stopped ? ', resumed outside the app' : ''}) '
              'bytes=$done/${total ?? "?"}',
            );
          }
          await _store.put(
            d.copyWith(
              status: DownloadStatus.running,
              totalBytes: total,
              downloadedBytes: done,
              pausedByUser: false,
              startedOver: false,
              clearProblem: true,
              updatedAt: now,
            ),
          );
        }
      case DownloaderStatus(:final state):
        switch (state) {
          case DownloaderState.queued:
            if (d.status == DownloadStatus.queued ||
                d.status == DownloadStatus.running ||
                _runsAgain(d)) {
              final done = _currentBytes(d);
              if (d.status != DownloadStatus.queued ||
                  done != d.downloadedBytes) {
                _log(
                  '${d.videoId} ${d.status.name} -> queued '
                  'bytes=$done/${d.totalBytes ?? "?"}',
                );
                await _store.put(
                  d.copyWith(
                    status: DownloadStatus.queued,
                    downloadedBytes: done,
                    pausedByUser: false,
                    clearProblem: true,
                    updatedAt: _clock(),
                  ),
                );
              }
            }
          case DownloaderState.running:
            if (d.status == DownloadStatus.queued ||
                d.status == DownloadStatus.running ||
                _runsAgain(d)) {
              _stallTimers.remove(d.videoId)?.cancel();
              if (d.status != DownloadStatus.running) {
                // A new run gets its own time to bring bytes: the quiet check
                // paused one Android had started 3 s before (§13.37)
                _bytesSeen[d.videoId] = (_currentBytes(d), _elapsed());
                _log(
                  '${d.videoId} ${d.status.name} -> running '
                  'bytes=${d.downloadedBytes}/${d.totalBytes ?? "?"}',
                );
                await _store.put(
                  d.copyWith(
                    status: DownloadStatus.running,
                    pausedByUser: false,
                    clearProblem: true,
                    updatedAt: _clock(),
                  ),
                );
              }
            }
          case DownloaderState.paused:
            if (d.status == DownloadStatus.complete ||
                d.status == DownloadStatus.failed) {
              return;
            }
            final done = _currentBytes(d);
            if (_pendingUserPause.contains(d.videoId) ||
                (d.status == DownloadStatus.paused && d.pausedByUser)) {
              _clearTimers(d.videoId);
              _setProgress(d.videoId, null);
              await _store.put(
                d.copyWith(
                  status: DownloadStatus.paused,
                  pausedByUser: true,
                  downloadedBytes: done,
                  updatedAt: _clock(),
                ),
              );
            } else if (_pendingNetworkPause.contains(d.videoId) ||
                d.isWaitingForConnection) {
              _clearTimers(d.videoId);
              _setProgress(d.videoId, null);
              await _store.put(
                d.copyWith(
                  status: DownloadStatus.paused,
                  pausedByUser: false,
                  downloadedBytes: done,
                  updatedAt: _clock(),
                ),
              );
            } else {
              // Rule 4 (§5.2): a `paused` the app didn't ask for. Either the
              // engine's time limit (the next run follows within seconds) or
              // the notification's Pause: stay `running`, save the bytes, and
              // let the guard ask the engine again.
              _log(
                '${d.videoId} engine paused, not by the app -> keeping running '
                '(guard armed) bytes=$done/${d.totalBytes ?? "?"}',
              );
              await _store.put(
                d.copyWith(
                  status: DownloadStatus.running,
                  downloadedBytes: done,
                  updatedAt: _clock(),
                ),
              );
              _armStallGuard(d.videoId);
            }
          case DownloaderState.complete:
            _clearTimers(d.videoId);
            await _complete(d);
          case DownloaderState.canceled:
            _clearTimers(d.videoId);
            _setProgress(d.videoId, null);
            await _onCanceled(d);
          case DownloaderState.failed:
            _clearTimers(d.videoId);
            final done = _currentBytes(d);
            _setProgress(d.videoId, null);
            await _failed(d.copyWith(downloadedBytes: done), event);
        }
    }
  }

  /// A `canceled` the app didn't cause is the notification's Cancel: the
  /// user threw the download away, so it's removed like an in-app cancel.
  /// The engine is asked first, so a task that runs again (a new attempt
  /// under the same ID) is never removed.
  Future<void> _onCanceled(Download d) async {
    if (!d.status.isActive) return;
    if (_within(_internalCancelAt, d.videoId, internalCancelWindow)) return;
    final state = (await _downloader.known())[d.videoId]?.state;
    if (state != null && state != DownloaderState.canceled) return;
    _log('${d.videoId} canceled outside the app -> removing');
    await _delete(d.videoId);
  }

  /// The engine finished [d]'s file: check it against the server's
  /// checksum before it counts as downloaded (§13.2 rule 12). The check reads
  /// the whole file (about a minute for a 4K film on a phone), so it runs on
  /// its own isolate, outside the queue: pauses and other downloads go on.
  /// [_afterCheck] applies what it found.
  Future<void> _complete(Download d) async {
    _setProgress(d.videoId, null);
    _forget(d.videoId);
    _clearMissing(d.videoId);
    if (_checks.containsKey(d.videoId)) return;
    final videoPath = await _downloader.pathOf(_spot(d));
    if (d.status != DownloadStatus.checking) {
      _log(
        '${d.videoId} ${d.status.name} -> checking '
        'bytes=${d.totalBytes ?? "?"} etag=${_etagKind(d.etag)}'
        '${d.md5Checksum == null ? "" : " md5chksum"}',
      );
    }
    final checking = d.copyWith(
      status: DownloadStatus.checking,
      downloadedBytes: d.totalBytes ?? d.downloadedBytes,
      pausedByUser: false,
      clearProblem: true,
      updatedAt: _clock(),
    );
    await _store.put(checking);
    // The part MD5s made while it downloaded (Android in ranges, patch P,
    // §13.25): only the parts not in them are read
    final known = await _downloader.knownParts(d.videoId);
    final check = _startCheck(
      videoPath,
      size: d.totalBytes,
      etag: d.etag,
      md5b64: d.md5Checksum,
      known: known,
      // "Checking · 45%" (§13.26): a long read never looks stuck
      onProgress: (f) {
        if (!_disposed && _checks[d.videoId] != null) {
          _setProgress(d.videoId, DownloadProgress(fraction: f));
        }
      },
    );
    _checks[d.videoId] = check;
    unawaited(
      check.result.then((r) async {
        if (_disposed || !identical(_checks[d.videoId], check)) return;
        await _serial(() => _afterCheck(d.videoId, check, videoPath, r));
      }),
    );
  }

  /// What [check] found about [videoId]'s file at [videoPath]: finished, or
  /// deleted and "Damaged" (decision 11: nothing downloads again by itself).
  /// A row deleted, cancelled or restarted meanwhile is left alone.
  Future<void> _afterCheck(
    String videoId,
    FileCheck check,
    String videoPath,
    FileCheckResult r,
  ) async {
    if (!identical(_checks[videoId], check)) return;
    _checks.remove(videoId);
    _setProgress(videoId, null);
    await _downloader.forgetKnownParts(videoId);
    final d = await _store.get(videoId);
    if (d == null || d.status != DownloadStatus.checking) return;
    final now = _clock();
    if (r.outcome == FileCheckOutcome.damaged) {
      _log(
        '$videoId checking -> failed reason=damaged (${r.how}, '
        '${r.took.inMilliseconds} ms) -> file deleted',
      );
      try {
        await File(videoPath).delete();
      } on FileSystemException {
        // Gone already, or held open (Windows): the janitor takes it later.
      }
      await _store.put(
        d.copyWith(
          status: DownloadStatus.failed,
          problem: DownloadProblem.damaged,
          problemDetail: r.how,
          downloadedBytes: 0,
          startedOver: false,
          updatedAt: now,
        ),
      );
      _tellVerdict(d, ok: false);
      return;
    }
    int? size;
    try {
      size = await File(videoPath).length();
    } on FileSystemException {
      size = d.totalBytes;
    }
    await _keepHidden();
    await scanMediaFile(videoPath);
    final checked = r.outcome == FileCheckOutcome.verified
        ? DownloadCheck.verified
        : DownloadCheck.unverifiable;
    // Of what was read: with part MD5s made while downloading, often
    // nothing (patch P)
    final read = r.read ?? size;
    final mbps = r.took.inMilliseconds > 0 && read != null && read > 0
        ? ' ${(read / 1e3 / r.took.inMilliseconds).toStringAsFixed(0)} MB/s'
        : '';
    final readNote = r.read == null ? '' : ', read ${r.read}';
    _log(
      '$videoId checking -> complete bytes=${size ?? "?"} '
      '${checked.name} (${r.how}$readNote, ${r.took.inMilliseconds} ms$mbps)',
    );
    final done = d.copyWith(
      status: DownloadStatus.complete,
      totalBytes: size,
      downloadedBytes: size ?? d.downloadedBytes,
      pausedByUser: false,
      startedOver: false,
      updatedAt: now,
      completedAt: now,
      clearProblem: true,
      checked: checked,
    );
    await _store.put(done);
    _tellVerdict(done, ok: true);
    await _sweep();
  }

  /// The system notification for what the check of [d]'s file found
  /// (docs/DOWNLOADS.md §2, decision 17): "Downloaded" with the size and
  /// the folder, or damaged. Only now: the engine says nothing at the end.
  void _tellVerdict(Download d, {required bool ok}) {
    final n = _notices;
    if (n == null) return;
    final name = _displayName(d);
    final body = ok
        ? _taskNotice(d, name)!.completeBody
        : n.damaged ?? n.failed;
    unawaited(
      _downloader.showVerdict(
        d.videoId,
        title: name,
        body: body,
        ok: ok,
        // A series' finished episodes are one notification; a damaged one
        // stays apart, as it needs the user
        group: ok && d.isEpisode ? (id: d.titleId, title: _titleName(d)) : null,
      ),
    );
  }

  /// Stops checking [videoId]'s file, if it is (the row is going away or
  /// starting over). Completes once the check has closed the file: Windows
  /// can't delete a file that is still open.
  Future<void> _stopCheck(String videoId) async =>
      _checks.remove(videoId)?.cancel();

  static String _etagKind(String? etag) {
    if (etag == null) return 'none';
    final e = etag.replaceAll('"', '');
    final dash = e.lastIndexOf('-');
    return dash < 0 ? 'md5' : 'parts${e.substring(dash)}';
  }

  Future<void> _failed(Download d, DownloaderStatus e) async {
    final code = e.httpCode;

    // The user paused it: no automatic retry overrides that.
    if (d.status == DownloadStatus.paused && d.pausedByUser) {
      await _failFromStatus(d, e);
      return;
    }

    // HTTP 401/403 (expired signed link): fetch fresh URL and resume once.
    if ((code == 401 || code == 403) && _autoRetried.add(d.videoId)) {
      _log('${d.videoId} HTTP $code -> auto-retrying with fresh URL');
      _resumeLater(d.videoId, when: _notPausedByUser);
      return;
    }

    // "Task timed out": shouldn't happen in foreground mode; retry once.
    if (e.timedOut && _timeoutRetried.add(d.videoId)) {
      _log('${d.videoId} timed out -> auto-retrying once');
      _resumeLater(d.videoId, when: _notPausedByUser);
      return;
    }

    // HTTP 412: the file changed on the server since the download started
    // (If-Match, §13 rule 13). Its bytes can't be continued: start over with
    // the file as it is now, once, and say so ("Started over").
    if (code == 412 && _changedRetried.add(d.videoId)) {
      _log('${d.videoId} HTTP 412 (the file changed) -> starting over');
      _resumeLater(d.videoId, forceRestart: true, when: _notPausedByUser);
      return;
    }

    // HTTP 416 or ETag/resume mismatch: delete temp file and restart from 0.
    if ((code == 416 || e.resumeError) && _restartRetried.add(d.videoId)) {
      _log(
        '${d.videoId} resume error (HTTP ${code ?? "-"}) -> restarting from 0',
      );
      _resumeLater(d.videoId, forceRestart: true, when: _notPausedByUser);
      return;
    }

    // HTTP 5xx: retry with exponential backoff up to 3 times.
    if (code != null && code >= 500 && code < 600) {
      final attempt = (_serverRetries[d.videoId] ?? 0) + 1;
      if (attempt <= 3) {
        _serverRetries[d.videoId] = attempt;
        final delay = serverRetryBaseDelay * (1 << (attempt - 1));
        _log(
          '${d.videoId} HTTP $code -> scheduling server retry $attempt/3 '
          'in ${delay.inSeconds}s',
        );
        await _store.put(
          d.copyWith(status: DownloadStatus.queued, updatedAt: _clock()),
        );
        _retryTimers.remove(d.videoId)?.cancel();
        _retryTimers[d.videoId] = Timer(delay, () {
          _retryTimers.remove(d.videoId);
          if (!_disposed) _resumeLater(d.videoId, when: _notPausedByUser);
        });
        return;
      }
    }

    await _failFromStatus(d, e);
  }

  Future<void> _failFromStatus(Download d, DownloaderStatus e) {
    final code = e.httpCode;
    final problem = e.noSpace
        ? DownloadProblem.noSpace
        : e.fileError
        ? DownloadProblem.storage
        : e.timedOut
        ? DownloadProblem.interrupted
        : (code == 401 || code == 403)
        ? DownloadProblem.linkExpired
        : (code == 404 || code == 410)
        ? DownloadProblem.unavailable
        : (code != null && code >= 500 && code < 600)
        ? DownloadProblem.server
        : (e.connectionError || code == null)
        ? DownloadProblem.network
        : DownloadProblem.unknown;
    return _fail(d, problem, detail: e.detail);
  }

  /// How recent a network failure counts as the network going (see
  /// [_onConnectivity]).
  static const _justFailed = Duration(seconds: 30);

  /// Makes [d] wait for the connection ("Waiting for connection", resumed
  /// when the network is back) if it can continue from its bytes. False when
  /// it can't: it stays as it is.
  Future<bool> _waitForConnection(Download d, String why) async {
    if (d.downloadedBytes > 0 && !await _downloader.canResume(d.videoId)) {
      return false;
    }
    _clearTimers(d.videoId);
    _setProgress(d.videoId, null);
    _log(
      '${d.videoId} ${d.status.name} -> paused (waiting for connection; '
      '$why) bytes=${d.downloadedBytes}/${d.totalBytes ?? "?"}',
    );
    await _store.put(
      d.copyWith(
        status: DownloadStatus.paused,
        pausedByUser: false,
        updatedAt: _clock(),
      ),
    );
    if (_online) _tryAgainAway(d.videoId);
    return true;
  }

  Future<void> _fail(
    Download d,
    DownloadProblem problem, {
    String? detail,
  }) async {
    // The network is gone, or it isn't Earthlink's: not a failure, a wait
    // (docs/DOWNLOADS.md §13.21, docs/OFFLINE.md §4.8)
    if (problem == DownloadProblem.network) {
      if ((!_online || _cinemanaAway) &&
          await _waitForConnection(
            d,
            _online ? "Cinemana can't be reached" : 'offline',
          )) {
        return;
      }
      // Only this one, or Cinemana? If it's away, [_onReach] hears it
      _suspectCinemana();
    }
    _clearTimers(d.videoId);
    _lastProgressSavedAt.remove(d.videoId);
    _log(
      '${d.videoId} ${d.status.name} -> failed reason=${problem.name} '
      'bytes=${d.downloadedBytes}/${d.totalBytes ?? "?"}'
      '${detail == null ? "" : " detail=$detail"}',
    );
    await _store.put(
      d.copyWith(
        status: DownloadStatus.failed,
        problem: problem,
        problemDetail: detail,
        pausedByUser: false,
        updatedAt: _clock(),
      ),
    );
    await _sweep();
    if (problem == DownloadProblem.network &&
        _online &&
        (detail?.contains('stopped by the system') ?? false)) {
      _scheduleSystemStopRetry(d.videoId);
    } else if (passingProblems.contains(problem)) {
      _scheduleSlowRetry(d.videoId);
    }
  }

  /// Android stopped the download's job ("Task was stopped by the system"),
  /// but the network is up: nothing to wait for, so it continues from its
  /// bytes in [systemStopRetryDelay], not a slow retry's 2 min. If the stop
  /// was the network going, the app hears it within that time and the
  /// download waits for the connection instead (docs/DOWNLOADS.md §13.21).
  void _scheduleSystemStopRetry(String id) {
    if (_disposed) return;
    _log(
      '$id stopped by the system -> continuing in '
      '${systemStopRetryDelay.inSeconds} s',
    );
    _retryTimers.remove(id)?.cancel();
    _retryTimers[id] = Timer(systemStopRetryDelay, () {
      _retryTimers.remove(id);
      if (_disposed || !_online) return;
      unawaited(
        _serial(() async {
          final d = await _store.get(id);
          if (d == null || !_failedPassing(d)) return;
          if (d.downloadedBytes > 0 && !await _downloader.canResume(id)) {
            // It would start over: left to the user's Retry, as a slow
            // retry does
            _scheduleSlowRetry(id);
            return;
          }
          _autoContinuedAt[id] = _elapsed();
          _resumeLater(id, when: _failedPassing);
        }),
      );
    });
  }

  /// The files every other row holds or will hold: a download's file only
  /// appears when it finishes, so the disk alone would hand its name out
  /// again, and two rows on one file overwrite and delete each other.
  Future<Set<String>> _takenPaths(String exceptVideoId) async => {
    for (final d in await _store.all())
      if (d.videoId != exceptVideoId)
        takenKey(await _downloader.pathOf(_spot(d))),
  };

  static FileSpot _spot(Download d) =>
      FileSpot(d.baseDirectory, d.directory, d.fileName);

  static int _height(String quality) =>
      int.tryParse(RegExp(r'\d{3,4}').firstMatch(quality)?[0] ?? '') ?? 1080;

  static String _two(int n) => n.toString().padLeft(2, '0');
}

final downloadStoreProvider = Provider<DownloadStore>(
  (ref) => DriftDownloadStore(ref.watch(appDatabaseProvider)),
);

/// Where new downloads go, asked at each download (the desktop folder can
/// change). Tests point it at a temporary folder.
final downloadRootProvider = Provider<Future<DownloadRoot> Function()>(
  (ref) =>
      () => platformDownloadRoot(ref.read(settingsProvider).downloadFolder),
);

/// The download folder's `.nomedia` (docs/DOWNLOADS.md §5.6a). Tests stand
/// in for the platform channel.
final noMediaFolderProvider = Provider<NoMediaFolder>(
  (ref) => const NoMediaFolder(),
);

/// Ranges per download (docs/DOWNLOADS.md §13.10, §13.12): 4 on every
/// platform, one download at a time (the owner, 2026-12-09, §2 decision
/// 16), unless the user picked another number (§13.31, decision 19).
/// `--dart-define=CINEMAKOM_DOWNLOAD_RANGES=N` sets it for a test, over the
/// setting (1: one connection, two downloads at a time).
final int downloadRanges = _testRanges ?? DownloadConnections.standard.count;

final int? _testRanges = switch (const int.fromEnvironment(
  'CINEMAKOM_DOWNLOAD_RANGES',
)) {
  > 0 && final n => n,
  _ => null,
};

final downloaderProvider = Provider<Downloader>(
  (ref) => BackgroundFileDownloader(chunks: downloadRanges),
);

/// Downloads for the whole app session (never disposed: it follows the
/// engine's events). Tests override [downloadStoreProvider] and
/// [downloaderProvider].
/// Checks finished downloads on a background isolate (§13.2 rule 12).
/// Overridden in widget tests, whose fake clock never lets an isolate answer.
final fileCheckProvider = Provider<StartFileCheck>((ref) => FileCheck.start);

/// Whether the app is the one on screen (unknown counts as yes).
bool _appInFront() {
  final state = SchedulerBinding.instance.lifecycleState;
  return state == null || state == AppLifecycleState.resumed;
}

final downloadsRepositoryProvider = Provider<DownloadsRepository>((ref) {
  final repo = DownloadsRepository(
    store: ref.watch(downloadStoreProvider),
    downloader: ref.watch(downloaderProvider),
    // Not gated by `Reachability` (docs/OFFLINE.md O7)
    media: MediaRepository(ref.watch(apiClientProvider).ungated),
    api: ref.watch(apiClientProvider).ungated,
    root: ref.watch(downloadRootProvider),
    connectivity: ref.watch(connectivityMonitorProvider),
    // docs/DOWNLOADS.md §13.23, fault 4 and §13.37: the ranges retry unseen.
    quietLimit: const Duration(seconds: 90),
    quietOnReturn: isAndroid ? const Duration(seconds: 20) : null,
    inFront: isAndroid ? _appInFront : null,
    reach: ref.watch(reachabilityProvider),
    posters: ref.watch(savedPostersProvider),
    styledSubtitles: !isAndroid,
    hideFromGallery:
        ref.read(settingsProvider).downloadsInGallery ==
        DownloadsInGallery.hide,
    noMedia: ref.watch(noMediaFolderProvider),
    // Read for each download as it starts.
    ranges: () =>
        _testRanges ?? ref.read(settingsProvider).downloadConnections.count,
    fileCheck: ref.watch(fileCheckProvider),
  );
  ref.onDispose(repo.dispose);
  return repo;
});

final downloadsProvider = StreamProvider<List<Download>>(
  (ref) => ref.watch(downloadsRepositoryProvider).watchAll(),
);

final downloadProgressProvider = StreamProvider<Map<String, DownloadProgress>>(
  (ref) => ref.watch(downloadsRepositoryProvider).watchProgress(),
);

/// Changes when a deleted download's files are gone: what reads free space
/// watches it beside [downloadsProvider].
final downloadFilesDeletedProvider = StreamProvider<int>(
  (ref) => ref.watch(downloadsRepositoryProvider).watchFilesDeleted(),
);

final downloadMissingProvider = StreamProvider<Set<String>>(
  (ref) => ref.watch(downloadsRepositoryProvider).watchMissing(),
);
