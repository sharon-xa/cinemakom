import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/diagnostics/event_log.dart';
import '../models/download.dart';

/// A range file's name: `.<file name>.<n>.chunk`, then the video's own
/// extension since patch J (docs/DOWNLOADS.md §13.16).
final _chunkName = RegExp(r'^\..+\.\d+\.chunk(\.[^./]+)?$');

/// Whether [name] is one of the range files of the download whose video is
/// named [videoName] (`.<video name>.<n>.chunk<.ext>`, docs/DOWNLOADS.md
/// §13.16).
bool isChunkFileOf(String name, String videoName) =>
    _chunkName.hasMatch(name) && name.startsWith('.$videoName.');

/// What [DownloadsJanitor.sweep] removed.
class JanitorReport {
  const JanitorReport({
    this.removedTempFiles = 0,
    this.removedVideos = 0,
    this.removedSubtitles = 0,
    this.removedDirs = 0,
    this.reclaimedBytes = 0,
  });

  final int removedTempFiles;
  final int removedVideos;
  final int removedSubtitles;
  final int removedDirs;
  final int reclaimedBytes;

  int get totalRemoved =>
      removedTempFiles + removedVideos + removedSubtitles + removedDirs;

  @override
  String toString() =>
      'JanitorReport(temp=$removedTempFiles, videos=$removedVideos, '
      'subs=$removedSubtitles, dirs=$removedDirs, bytes=$reclaimedBytes)';
}

/// Sweeps stray files left behind by the download engine (docs/DOWNLOADS.md
/// §5.7):
/// 1. Stray `com.bbflight.background_downloader*` temp files in every engine
///    temp folder.
/// 2. The leftover video of a *failed* download, at that download's own path,
///    when it's known to be cut short (its size is known and the file isn't
///    that size; one of unknown size may be whole). Nothing else: the download folders are the
///    user's (`Movies/Cinemakom`, `~/Videos/Cinemakom`), so a video or
///    subtitle no row claims (renamed, from an earlier install, put there by
///    hand) and a finished download's video are never deleted (PR #4 review,
///    critical 1, 2026-11-22).
/// 3. The subtitles of a failed row whose video is gone, and empty folders.
///
/// Pure file-system logic so it can be unit-tested on a real temp directory.
class DownloadsJanitor {
  const DownloadsJanitor({
    this.activeTempWindow = const Duration(minutes: 2),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  static const tempFilePrefix = 'com.bbflight.background_downloader';
  static const _videoExts = {'.mp4', '.mkv', '.webm', '.mov', '.m4v'};
  static const _subtitleExts = {'.srt', '.vtt', '.ass'};

  /// A temp file written within this window is treated as belonging to a
  /// currently running download.
  final Duration activeTempWindow;
  final DateTime Function() _clock;

  /// Total bytes of all `com.bbflight.background_downloader*` temp files in
  /// [tempDirs] (for the Downloads screen storage line, §5.7).
  Future<int> tempBytes(Iterable<String> tempDirs) async {
    var total = 0;
    for (final dirPath in tempDirs.toSet()) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          if (!p.basename(entity.path).startsWith(tempFilePrefix)) continue;
          try {
            total += entity.lengthSync();
          } on FileSystemException {
            // File disappeared while measuring.
          }
        }
      } on FileSystemException {
        // Folder unreadable.
      }
    }
    return total;
  }

  /// Removes stray temp files, half-written videos, orphan subtitles and empty
  /// directories. Logs a single `[downloads]` line when anything is removed.
  ///
  /// [privateRoots] are app-private download folders (the Phase 6
  /// `Android/data/<pkg>/files/Downloads`): the user can't see or manage
  /// them, so there a video or subtitle no row claims is removed too.
  /// [exclude] lists rows whose temp file was just discarded (a restart), so
  /// they don't keep a temp-file slot.
  Future<JanitorReport> sweep({
    required List<Download> rows,
    required Iterable<String> tempDirs,
    required Iterable<String> downloadRoots,
    required Future<String> Function(Download) pathOf,
    required Future<bool> Function(String videoId) canResume,
    Iterable<String> privateRoots = const [],
    Set<String> exclude = const {},
    Map<String, List<String>> protectedTemp = const {},
    int tempFilesPerDownload = 1,
  }) async {
    var removedTemp = 0;
    var removedVideos = 0;
    var removedSubs = 0;
    var removedDirs = 0;
    var reclaimed = 0;

    // 1. Stray temp files.
    final tempResult = await _sweepTempFiles(
      rows: [
        for (final d in rows)
          if (!exclude.contains(d.videoId)) d,
      ],
      tempDirs: tempDirs,
      canResume: canResume,
      protectedTemp: {
        for (final e in protectedTemp.entries)
          if (!exclude.contains(e.key)) e.key: e.value,
      },
      perDownload: tempFilesPerDownload < 1 ? 1 : tempFilesPerDownload,
    );
    removedTemp += tempResult.$1;
    reclaimed += tempResult.$2;

    // 1b. Finished chunks of a download in ranges left beside its file
    // (docs/DOWNLOADS.md §13.12): kept while their download can continue.
    final chunkResult = await _sweepChunkFiles(
      rows: [
        for (final d in rows)
          if (!exclude.contains(d.videoId)) d,
      ],
      roots: {...downloadRoots, ...privateRoots},
      pathOf: pathOf,
      canResume: canResume,
    );
    removedTemp += chunkResult.$1;
    reclaimed += chunkResult.$2;
    removedDirs += chunkResult.$3;

    // The paths rows own. Only a failed row's leftover video may go; a
    // complete, queued, running or paused row's file is kept (a queued or
    // running one may have just been moved into place natively, moments
    // before its `complete` event reaches Dart).
    // A failed row that can still continue (the network gone, stopped by
    // the system) keeps its files as a paused one does: in ranges its video
    // isn't there until the end, and its subtitles and folder went with the
    // cut-short ones (§13.26: the phone, three times in one morning).
    final continuable = <String>{
      for (final d in rows)
        if (d.status == DownloadStatus.failed && await canResume(d.videoId))
          d.videoId,
    };
    final failedVideos = <String>{};
    final keptRowVideos = <String>{};
    final rowVideoPaths = <String, String>{};
    final claimedSubtitles = <String>{};
    for (final d in rows) {
      final rawPath = await pathOf(d);
      final videoPath = _norm(rawPath);
      rowVideoPaths[d.videoId] = videoPath;
      if (d.status == DownloadStatus.failed &&
          !continuable.contains(d.videoId) &&
          _cutShort(d, rawPath)) {
        failedVideos.add(videoPath);
      } else {
        keptRowVideos.add(videoPath);
      }
      for (final s in d.subtitles) {
        claimedSubtitles.add(_norm(p.join(p.dirname(videoPath), s.fileName)));
      }
    }
    // Two rows can share a path (a failed attempt, then a new one): keep it.
    failedVideos.removeAll(keptRowVideos);

    final normalizedTempDirs = {for (final t in tempDirs) _norm(t)};
    final private = {for (final r in privateRoots) _norm(r)};

    // 2. Half-written / orphaned videos and 3. Orphan subtitles + empty dirs.
    //
    // A download root the user can see (the default folder, or one they
    // chose: it can be ~/Videos, or their home) is never listed or swept as
    // a whole. Only the failed rows' own files and folders are touched, by
    // their exact paths.
    for (final rootPath in {...downloadRoots}) {
      final normRoot = _norm(rootPath);
      if (private.contains(normRoot) || !Directory(rootPath).existsSync()) {
        continue;
      }
      final (videos, subs, dirs, bytes) = await _sweepFailedRows(
        rows: rows,
        normRoot: normRoot,
        rowVideoPaths: rowVideoPaths,
        keptRowVideos: keptRowVideos,
        normalizedTempDirs: normalizedTempDirs,
        pathOf: pathOf,
        continuable: continuable,
      );
      removedVideos += videos;
      removedSubs += subs;
      removedDirs += dirs;
      reclaimed += bytes;
    }

    // App-private roots (the Phase 6 folder): the user can't see them, so
    // whatever no row claims goes.
    for (final rootPath in {...privateRoots}) {
      final root = Directory(rootPath);
      if (!root.existsSync()) continue;
      final normRoot = _norm(rootPath);

      final allFiles = <File>[];
      final subDirs = <Directory>[];
      try {
        for (final entity in root.listSync(
          recursive: true,
          followLinks: false,
        )) {
          final norm = _norm(entity.path);
          if (_isUnderAny(norm, normalizedTempDirs) ||
              p.basename(entity.path) == '.partial' ||
              p.split(entity.path).contains('.partial')) {
            continue;
          }
          if (entity is File) {
            allFiles.add(entity);
          } else if (entity is Directory) {
            subDirs.add(entity);
          }
        }
      } on FileSystemException {
        continue;
      }

      // 2a. Videos: a failed row's leftover, and any video no kept row claims.
      final survivingVideos = <String>{};
      for (final file in allFiles) {
        final ext = p.extension(file.path).toLowerCase();
        if (!_videoExts.contains(ext)) continue;
        final norm = _norm(file.path);
        if (!failedVideos.contains(norm) && keptRowVideos.contains(norm)) {
          survivingVideos.add(norm);
          continue;
        }
        final size = _safeLengthSync(file);
        if (await _deleteFile(file)) {
          removedVideos++;
          reclaimed += size;
        }
      }

      // 3a. The subtitles of a failed row whose video is gone, and any
      // subtitle no row lists. A finished row's stay even if its video was
      // renamed (they go with it).
      final keptSubtitles = <String>{};
      final droppedSubtitles = <String>{};
      for (final d in rows) {
        final videoPath = rowVideoPaths[d.videoId]!;
        final dir = p.dirname(videoPath);
        final keep =
            d.status != DownloadStatus.failed ||
            continuable.contains(d.videoId) ||
            survivingVideos.contains(videoPath);
        for (final s in d.subtitles) {
          (keep ? keptSubtitles : droppedSubtitles).add(
            _norm(p.join(dir, s.fileName)),
          );
        }
      }
      droppedSubtitles.removeAll(keptSubtitles);

      for (final file in allFiles) {
        final ext = p.extension(file.path).toLowerCase();
        if (!_subtitleExts.contains(ext)) continue;
        final norm = _norm(file.path);
        if (droppedSubtitles.contains(norm) ||
            !claimedSubtitles.contains(norm)) {
          final size = _safeLengthSync(file);
          if (await _deleteFile(file)) {
            removedSubs++;
            reclaimed += size;
          }
        }
      }

      // 3b. Empty folders (deepest first; never delete the download root).
      subDirs.sort((a, b) => b.path.length.compareTo(a.path.length));
      for (final dir in subDirs) {
        if (_norm(dir.path) == normRoot) continue;
        try {
          if (dir.listSync(followLinks: false).isEmpty) {
            dir.deleteSync();
            removedDirs++;
          }
        } on FileSystemException {
          // Not empty or already gone.
        }
      }
    }

    final report = JanitorReport(
      removedTempFiles: removedTemp,
      removedVideos: removedVideos,
      removedSubtitles: removedSubs,
      removedDirs: removedDirs,
      reclaimedBytes: reclaimed,
    );
    if (report.totalRemoved > 0) {
      logEvent(
        'downloads',
        'janitor removed temp=$removedTemp videos=$removedVideos '
            'subs=$removedSubs dirs=$removedDirs reclaimed=$reclaimed bytes',
      );
    }
    return report;
  }

  /// Step 2 and 3 in a root the user can see: each failed row's leftover
  /// video, then its subtitles once the video is gone, then its folder when
  /// that is empty. Never the root itself, and never a path a kept row
  /// (complete, queued, running, paused) also uses.
  Future<(int, int, int, int)> _sweepFailedRows({
    required List<Download> rows,
    required String normRoot,
    required Map<String, String> rowVideoPaths,
    required Set<String> keptRowVideos,
    required Set<String> normalizedTempDirs,
    required Future<String> Function(Download) pathOf,
    required Set<String> continuable,
  }) async {
    var videos = 0;
    var subs = 0;
    var dirs = 0;
    var bytes = 0;
    final keptSubtitles = <String>{
      for (final d in rows)
        if (d.status != DownloadStatus.failed ||
            continuable.contains(d.videoId))
          for (final s in d.subtitles)
            _norm(p.join(p.dirname(rowVideoPaths[d.videoId]!), s.fileName)),
    };
    final emptiedDirs = <String>{};
    for (final d in rows) {
      if (d.status != DownloadStatus.failed) continue;
      if (continuable.contains(d.videoId)) continue;
      final norm = rowVideoPaths[d.videoId]!;
      if (keptRowVideos.contains(norm)) continue;
      if (!_isUnderAny(norm, {normRoot}) || norm == normRoot) continue;
      if (_isUnderAny(norm, normalizedTempDirs) ||
          p.split(norm).contains('.partial')) {
        continue;
      }
      final videoPath = await pathOf(d);
      final video = File(videoPath);
      if (video.existsSync()) {
        final size = _safeLengthSync(video);
        if (!await _deleteFile(video)) continue;
        videos++;
        bytes += size;
      }
      final dir = p.dirname(videoPath);
      for (final s in d.subtitles) {
        final sub = File(p.join(dir, s.fileName));
        if (keptSubtitles.contains(_norm(sub.path)) || !sub.existsSync()) {
          continue;
        }
        final size = _safeLengthSync(sub);
        if (await _deleteFile(sub)) {
          subs++;
          bytes += size;
        }
      }
      if (_norm(dir) != normRoot) emptiedDirs.add(dir);
    }
    for (final dir in emptiedDirs) {
      try {
        final folder = Directory(dir);
        if (folder.existsSync() &&
            folder.listSync(followLinks: false).isEmpty) {
          folder.deleteSync();
          dirs++;
        }
      } on FileSystemException {
        // Not empty or already gone.
      }
    }
    return (videos, subs, dirs, bytes);
  }

  /// `.<file name>.<n>.chunk<.ext>` files under [roots] (the finished chunks
  /// of a download in ranges, waiting for the join; before patch J, without
  /// the `<.ext>`, docs/DOWNLOADS.md §13.16): kept while their row is
  /// running, queued or paused, or failed and can resume; deleted when no
  /// such row owns them. A title's folder they leave empty goes too (a
  /// download in ranges canceled while its chunks were still being written:
  /// docs/DOWNLOADS.md §13.22, T-11). Returns (files, bytes, folders).
  Future<(int, int, int)> _sweepChunkFiles({
    required List<Download> rows,
    required Iterable<String> roots,
    required Future<String> Function(Download) pathOf,
    required Future<bool> Function(String videoId) canResume,
  }) async {
    final chunkFiles = <File>[];
    for (final rootPath in roots.toSet()) {
      final root = Directory(rootPath);
      if (!root.existsSync()) continue;
      try {
        for (final entity in root.listSync(
          recursive: true,
          followLinks: false,
        )) {
          final name = p.basename(entity.path);
          if (entity is File && _chunkName.hasMatch(name)) {
            chunkFiles.add(entity);
          }
        }
      } on FileSystemException {
        continue;
      }
    }
    if (chunkFiles.isEmpty) return (0, 0, 0);
    final rootDirs = {for (final r in roots) _norm(r)};
    // Each live row's folder and chunk-name prefix.
    final owners = <(String, String)>[];
    for (final d in rows) {
      final live = switch (d.status) {
        DownloadStatus.running ||
        DownloadStatus.queued ||
        DownloadStatus.paused => true,
        DownloadStatus.failed => await canResume(d.videoId),
        DownloadStatus.checking || DownloadStatus.complete => false,
      };
      if (!live) continue;
      final path = await pathOf(d);
      owners.add((_norm(p.dirname(path)), '.${p.basename(path)}.'));
    }
    var files = 0;
    var bytes = 0;
    final emptied = <Directory>{};
    for (final file in chunkFiles) {
      final dir = _norm(file.parent.path);
      final name = p.basename(file.path);
      if (owners.any((o) => o.$1 == dir && name.startsWith(o.$2))) continue;
      final size = _safeLengthSync(file);
      if (await _deleteFile(file)) {
        files++;
        bytes += size;
        if (!rootDirs.contains(dir)) emptied.add(file.parent);
      }
    }
    var dirs = 0;
    for (final folder in emptied) {
      try {
        if (folder.existsSync() &&
            folder.listSync(followLinks: false).isEmpty) {
          folder.deleteSync();
          dirs++;
        }
      } on FileSystemException {
        // Not empty or already gone.
      }
    }
    return (files, bytes, dirs);
  }

  Future<(int, int)> _sweepTempFiles({
    required List<Download> rows,
    required Iterable<String> tempDirs,
    required Future<bool> Function(String videoId) canResume,
    required Map<String, List<String>> protectedTemp,
    required int perDownload,
  }) async {
    // Files the engine's resume data names exactly are kept, and a paused
    // or failed row with them needs no slot below.
    final protectedPaths = {
      for (final paths in protectedTemp.values)
        for (final path in paths) _norm(path),
    };
    // Each unfinished download owns at most one temp file (rule 1). Running
    // and queued rows each keep a slot: a queued row may be waiting to
    // retry from its partial file (up to 512 s between tries), or be the
    // holding queue's next task, started natively moments before Dart
    // hears of it (PR #4 review, critical 2). A paused or failed row keeps
    // one only while the engine can still resume it.
    // A download in ranges owns [perDownload] of them (its chunks); a
    // running one keeps its slots even with some protected: a chunk only
    // gets resume data once it pauses or fails.
    var slots = 0;
    // Only a running or queued download writes to a temp file, or one that
    // stopped just now and can go on: its ranges end one by one, and the
    // engine reports each one's bytes as it ends (docs/DOWNLOADS.md §13.57).
    var anyLive = false;
    final now = _clock();
    for (final d in rows) {
      switch (d.status) {
        case DownloadStatus.running || DownloadStatus.queued:
          slots += perDownload;
          anyLive = true;
        case DownloadStatus.paused || DownloadStatus.failed:
          final named = protectedTemp.containsKey(d.videoId);
          // Never asked of queued tasks: background_downloader's
          // `taskCanResume` blocks until a task starts.
          if (!named && !await canResume(d.videoId)) continue;
          if (!named) slots += perDownload;
          if (now.difference(d.updatedAt ?? d.addedAt) <= activeTempWindow) {
            anyLive = true;
          }
        // A checked or finished file is the destination, not a temp file.
        case DownloadStatus.checking || DownloadStatus.complete:
          break;
      }
    }

    final entries = <({File file, DateTime modified, int size})>[];
    for (final dirPath in tempDirs.toSet()) {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) continue;
      try {
        for (final entity in dir.listSync(followLinks: false)) {
          if (entity is! File) continue;
          if (!p.basename(entity.path).startsWith(tempFilePrefix)) continue;
          try {
            final stat = entity.statSync();
            entries.add((
              file: entity,
              modified: stat.modified,
              size: stat.size,
            ));
          } on FileSystemException {
            // File disappeared while listing.
          }
        }
      } on FileSystemException {
        // Folder unreadable.
      }
    }

    entries.removeWhere((e) => protectedPaths.contains(_norm(e.file.path)));
    if (entries.isEmpty) return (0, 0);

    // Newest first: the engine writes to the live ones. Which file is whose
    // isn't known (§5.7), so the newest [slots] stay, and so does any file
    // written in the last [activeTempWindow] while one runs, waits or just
    // stopped.
    entries.sort((a, b) => b.modified.compareTo(a.modified));
    final keep = <String>{};
    for (var i = 0; i < entries.length; i++) {
      final e = entries[i];
      final recent = now.difference(e.modified) <= activeTempWindow;
      if (i < slots || (anyLive && recent)) keep.add(_norm(e.file.path));
    }

    var removed = 0;
    var reclaimed = 0;
    for (final e in entries) {
      if (keep.contains(_norm(e.file.path))) continue;
      if (await _deleteFile(e.file)) {
        removed++;
        reclaimed += e.size;
      }
    }
    return (removed, reclaimed);
  }

  /// Whether a failed download's file at [path] is a copy cut short: only
  /// when its size is known and the file isn't that size (or isn't there).
  /// One of unknown size may be the whole film, finished while the app
  /// wasn't listening, so it's kept until the download learns its size.
  static bool _cutShort(Download d, String path) {
    final file = File(path);
    if (!file.existsSync()) return true;
    final total = d.totalBytes;
    return total != null && total > 0 && _safeLengthSync(file) != total;
  }

  static String _norm(String path) => p.normalize(path).toLowerCase();

  static bool _isUnderAny(String path, Set<String> roots) =>
      roots.any((r) => path == r || path.startsWith('$r${p.separator}'));

  static int _safeLengthSync(File file) {
    try {
      return file.lengthSync();
    } on FileSystemException {
      return 0;
    }
  }

  /// Off the UI thread (dart:io's own): removing a 28 GB file takes
  /// seconds on a phone, and a sync delete froze the app for 7 s after a
  /// cancel (docs/DOWNLOADS.md §13.26).
  static Future<bool> _deleteFile(File file) async {
    try {
      await file.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
