import 'dart:io';

import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/repositories/downloads_janitor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Download _row(
  String id, {
  required String dir,
  required String fileName,
  DownloadStatus status = DownloadStatus.complete,
  int? totalBytes,
  List<DownloadedSubtitle> subtitles = const [],
}) => Download(
  videoId: id,
  titleId: id,
  title: LocalizedText(en: id),
  quality: '1080p',
  baseDirectory: 'root',
  directory: dir,
  fileName: fileName,
  status: status,
  totalBytes: totalBytes,
  subtitles: subtitles,
  addedAt: DateTime(2026, 11, 21),
);

File _write(String path, int bytes, {DateTime? modified}) {
  final f = File(path)..createSync(recursive: true);
  f.writeAsBytesSync(List.filled(bytes, 7));
  if (modified != null) f.setLastModifiedSync(modified);
  return f;
}

void main() {
  late Directory root;
  late Directory tempDir;
  late Directory dlRoot;
  final now = DateTime(2026, 11, 21, 12, 0);

  setUp(() {
    root = Directory.systemTemp.createTempSync('janitor-test');
    tempDir = Directory(p.join(root.path, 'engine_temp'))..createSync();
    dlRoot = Directory(p.join(root.path, 'Downloads'))..createSync();
  });

  tearDown(() => root.deleteSync(recursive: true));

  test(
    'removes all stray temp files when there are no unfinished tasks',
    () async {
      final stray1 = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}111'),
        500,
        modified: now.subtract(const Duration(seconds: 10)),
      );
      final stray2 = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}222'),
        700,
        modified: now.subtract(const Duration(hours: 2)),
      );
      final unrelated = _write(p.join(tempDir.path, 'other.db'), 100);

      final janitor = DownloadsJanitor(clock: () => now);
      expect(await janitor.tempBytes([tempDir.path]), 1200);

      final report = await janitor.sweep(
        rows: const [],
        tempDirs: [tempDir.path],
        downloadRoots: [dlRoot.path],
        pathOf: (d) async => p.join(d.directory, d.fileName),
        canResume: (_) async => false,
      );

      expect(report.removedTempFiles, 2);
      expect(report.reclaimedBytes, 1200);
      expect(stray1.existsSync(), isFalse);
      expect(stray2.existsSync(), isFalse);
      expect(unrelated.existsSync(), isTrue);
      expect(await janitor.tempBytes([tempDir.path]), 0);
    },
  );

  test(
    'keeps running (recent) and resumable paused temp files, deletes strays',
    () async {
      final runningTemp = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}run'),
        1000,
        modified: now.subtract(const Duration(seconds: 30)),
      );
      final pausedTemp = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}paused'),
        2000,
        modified: now.subtract(const Duration(hours: 1)),
      );
      final oldStray = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}stray'),
        3000,
        modified: now.subtract(const Duration(days: 1)),
      );

      final rows = [
        _row(
          'r1',
          dir: dlRoot.path,
          fileName: 'r1.mp4',
          status: DownloadStatus.running,
        ),
        _row(
          'p1',
          dir: dlRoot.path,
          fileName: 'p1.mp4',
          status: DownloadStatus.paused,
        ),
        _row(
          'f1',
          dir: dlRoot.path,
          fileName: 'f1.mp4',
          status: DownloadStatus.failed,
        ),
      ];

      final janitor = DownloadsJanitor(clock: () => now);
      final report = await janitor.sweep(
        rows: rows,
        tempDirs: [tempDir.path],
        downloadRoots: [dlRoot.path],
        pathOf: (d) async => p.join(d.directory, d.fileName),
        // Only p1 is resumable; f1 is not.
        canResume: (id) async => id == 'p1',
      );

      expect(report.removedTempFiles, 1);
      expect(report.reclaimedBytes, 3000);
      expect(runningTemp.existsSync(), isTrue);
      expect(pausedTemp.existsSync(), isTrue);
      expect(oldStray.existsSync(), isFalse);
    },
  );

  // A failed download's file is only known to be a cut-short copy when its
  // size is known and the file isn't that size. A file of unknown size may
  // be the whole film, finished while the app wasn't listening.
  test('a failed download\'s file of unknown or full size is kept', () async {
    final unknown = _write(p.join(dlRoot.path, 'U', 'U 1080p.mp4'), 700);
    final full = _write(p.join(dlRoot.path, 'F', 'F 1080p.mp4'), 800);
    final fullSub = _write(p.join(dlRoot.path, 'F', 'F 1080p.ar.srt'), 20);
    final cut = _write(p.join(dlRoot.path, 'C', 'C 1080p.mp4'), 100);
    final private = Directory(p.join(root.path, 'private'))..createSync();
    final privUnknown = _write(p.join(private.path, 'P', 'P 1080p.mp4'), 50);
    final rows = [
      _row(
        'u',
        dir: p.dirname(unknown.path),
        fileName: 'U 1080p.mp4',
        status: DownloadStatus.failed,
      ),
      _row(
        'f',
        dir: p.dirname(full.path),
        fileName: 'F 1080p.mp4',
        status: DownloadStatus.failed,
        totalBytes: 800,
        subtitles: const [
          DownloadedSubtitle(
            language: 'ar',
            fileName: 'F 1080p.ar.srt',
            format: 'srt',
          ),
        ],
      ),
      _row(
        'c',
        dir: p.dirname(cut.path),
        fileName: 'C 1080p.mp4',
        status: DownloadStatus.failed,
        totalBytes: 800,
      ),
      _row(
        'pu',
        dir: p.dirname(privUnknown.path),
        fileName: 'P 1080p.mp4',
        status: DownloadStatus.failed,
      ),
    ];
    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: rows,
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      privateRoots: [private.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => false,
    );
    expect(unknown.existsSync(), isTrue);
    expect(full.existsSync(), isTrue);
    expect(fullSub.existsSync(), isTrue);
    expect(privUnknown.existsSync(), isTrue);
    expect(cut.existsSync(), isFalse, reason: 'known size, cut short');
    expect(report.removedVideos, 1);
  });

  test('a failed download that can continue keeps its subtitles, range '
      'files and folder; one that can\'t loses them (§13.26)', () async {
    // In ranges: no video until the end, the first range's file and the
    // subtitles beside it
    final waitDir = p.join(dlRoot.path, 'Waiting Movie');
    final waitRange = _write(
      p.join(waitDir, '.Waiting Movie 2160p.mp4.0.chunk.mp4'),
      500,
    );
    final waitSub = _write(p.join(waitDir, 'Waiting Movie 2160p.ar.srt'), 30);
    final deadDir = p.join(dlRoot.path, 'Dead Movie');
    final deadSub = _write(p.join(deadDir, 'Dead Movie 2160p.ar.srt'), 30);
    DownloadedSubtitle sub(String name) =>
        DownloadedSubtitle(language: 'ar', fileName: name, format: 'srt');
    final rows = [
      _row(
        'wait',
        dir: waitDir,
        fileName: 'Waiting Movie 2160p.mp4',
        status: DownloadStatus.failed,
        totalBytes: 29901349360,
        subtitles: [sub('Waiting Movie 2160p.ar.srt')],
      ),
      _row(
        'dead',
        dir: deadDir,
        fileName: 'Dead Movie 2160p.mp4',
        status: DownloadStatus.failed,
        totalBytes: 1000,
        subtitles: [sub('Dead Movie 2160p.ar.srt')],
      ),
    ];
    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: rows,
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (id) async => id == 'wait',
    );
    expect(waitSub.existsSync(), isTrue);
    expect(waitRange.existsSync(), isTrue);
    expect(deadSub.existsSync(), isFalse);
    expect(Directory(deadDir).existsSync(), isFalse);
    expect(report.removedSubtitles, 1);
  });

  test('keeps every video the user owns; removes only a failed download\'s '
      'leftover, its subtitles and its emptied folder', () async {
    final goodDir = p.join(dlRoot.path, 'Good Movie');
    final goodVideo = _write(p.join(goodDir, 'Good Movie 1080p.mp4'), 1000);
    final goodSub = _write(p.join(goodDir, 'Good Movie 1080p.ar.srt'), 50);

    // A finished download whose size doesn't match: still the user's.
    final halfDir = p.join(dlRoot.path, 'Half Movie');
    final halfVideo = _write(p.join(halfDir, 'Half Movie 1080p.mp4'), 400);
    final halfSub = _write(p.join(halfDir, 'Half Movie 1080p.en.srt'), 40);

    // A finished download the user renamed: the row's path is gone.
    final renamedDir = p.join(dlRoot.path, 'Renamed Movie');
    final renamedVideo = _write(p.join(renamedDir, 'My copy.mp4'), 900);
    final renamedSub = _write(
      p.join(renamedDir, 'Renamed Movie 1080p.ar.srt'),
      45,
    );

    final activeDir = p.join(dlRoot.path, 'Active Movie');
    final activeSub = _write(p.join(activeDir, 'Active Movie 720p.ar.srt'), 30);

    // No row at all: an earlier install's download, or the user's own.
    final strayDir = p.join(dlRoot.path, 'Orphan');
    final strayVideo = _write(p.join(strayDir, 'stray.mp4'), 250);
    final straySub = _write(p.join(strayDir, 'stray.srt'), 20);

    // A failed download's interrupted copy at its own path.
    final brokenDir = p.join(dlRoot.path, 'Broken Movie');
    final brokenVideo = _write(p.join(brokenDir, 'Broken Movie 720p.mp4'), 300);
    final brokenSub = _write(p.join(brokenDir, 'Broken Movie 720p.ar.srt'), 25);

    // An empty folder no row owns: the user's (it's their folder).
    final emptyDir = Directory(p.join(dlRoot.path, 'Empty'))..createSync();

    const arSub = DownloadedSubtitle(
      language: 'ar',
      fileName: 'Good Movie 1080p.ar.srt',
      format: 'srt',
    );
    final rows = [
      _row(
        'good',
        dir: goodDir,
        fileName: 'Good Movie 1080p.mp4',
        totalBytes: 1000,
        subtitles: const [arSub],
      ),
      _row(
        'half',
        dir: halfDir,
        fileName: 'Half Movie 1080p.mp4',
        totalBytes: 2000, // mismatch: only 400 bytes on disk
        subtitles: const [
          DownloadedSubtitle(
            language: 'en',
            fileName: 'Half Movie 1080p.en.srt',
            format: 'srt',
          ),
        ],
      ),
      _row(
        'renamed',
        dir: renamedDir,
        fileName: 'Renamed Movie 1080p.mp4',
        totalBytes: 900,
        subtitles: const [
          DownloadedSubtitle(
            language: 'ar',
            fileName: 'Renamed Movie 1080p.ar.srt',
            format: 'srt',
          ),
        ],
      ),
      _row(
        'active',
        dir: activeDir,
        fileName: 'Active Movie 720p.mp4',
        status: DownloadStatus.running,
        subtitles: const [
          DownloadedSubtitle(
            language: 'ar',
            fileName: 'Active Movie 720p.ar.srt',
            format: 'srt',
          ),
        ],
      ),
      _row(
        'broken',
        dir: brokenDir,
        fileName: 'Broken Movie 720p.mp4',
        status: DownloadStatus.failed,
        totalBytes: 1000, // 300 on disk: a copy cut short
        subtitles: const [
          DownloadedSubtitle(
            language: 'ar',
            fileName: 'Broken Movie 720p.ar.srt',
            format: 'srt',
          ),
        ],
      ),
    ];

    final janitor = DownloadsJanitor(clock: () => now);
    final report = await janitor.sweep(
      rows: rows,
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => false,
    );

    for (final kept in [
      goodVideo,
      goodSub,
      halfVideo,
      halfSub,
      renamedVideo,
      renamedSub,
      activeSub,
      strayVideo,
      straySub,
    ]) {
      expect(kept.existsSync(), isTrue, reason: kept.path);
    }

    expect(brokenVideo.existsSync(), isFalse);
    expect(brokenSub.existsSync(), isFalse);
    expect(Directory(brokenDir).existsSync(), isFalse);
    expect(emptyDir.existsSync(), isTrue);
    expect(dlRoot.existsSync(), isTrue);

    expect(report.removedVideos, 1);
    expect(report.removedSubtitles, 1);
    expect(report.removedDirs, 1);
    expect(report.reclaimedBytes, 300 + 25);
  });

  test('after the app\'s data is cleared (no rows), nothing in the download '
      'folder is deleted', () async {
    final video = _write(
      p.join(dlRoot.path, 'Old', 'Old Movie 1080p.mp4'),
      800,
    );
    final sub = _write(
      p.join(dlRoot.path, 'Old', 'Old Movie 1080p.ar.srt'),
      30,
    );
    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: const [],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => false,
    );
    expect(video.existsSync(), isTrue);
    expect(sub.existsSync(), isTrue);
    expect(report.removedVideos, 0);
    expect(report.removedSubtitles, 0);
  });

  test('never queries canResume on queued/running tasks and never deletes in-progress videos', () async {
    final queried = <String>[];
    final ep2Video = _write(p.join(dlRoot.path, 'Show', 'ep2.mp4'), 2048);
    final rows = [
      _row(
        'q1',
        dir: p.join(dlRoot.path, 'Show'),
        fileName: 'q1.mp4',
        status: DownloadStatus.queued,
      ),
      _row(
        'ep2',
        dir: p.join(dlRoot.path, 'Show'),
        fileName: 'ep2.mp4',
        status: DownloadStatus.running,
      ),
      _row(
        'p1',
        dir: p.join(dlRoot.path, 'Show'),
        fileName: 'p1.mp4',
        status: DownloadStatus.paused,
      ),
    ];
    final janitor = DownloadsJanitor(clock: () => now);
    final report = await janitor.sweep(
      rows: rows,
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (id) async {
        queried.add(id);
        return true;
      },
    );
    expect(queried, ['p1']);
    expect(ep2Video.existsSync(), isTrue);
    expect(report.removedVideos, 0);
  });

  group('PR #4 review, critical 2: temp files of queued downloads', () {
    Future<JanitorReport> sweep(List<Download> rows, {Set<String>? exclude}) =>
        DownloadsJanitor(clock: () => now).sweep(
          rows: rows,
          tempDirs: [tempDir.path],
          downloadRoots: [dlRoot.path],
          pathOf: (d) async => p.join(d.directory, d.fileName),
          canResume: (_) async => false,
          exclude: exclude ?? const {},
        );

    test('a download waiting to retry keeps its old partial file', () async {
      // Written 6 minutes ago, before the connection dropped; the engine
      // waits up to 512 s between tries.
      final waiting = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}wait'),
        900,
        modified: now.subtract(const Duration(minutes: 6)),
      );
      final stray = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}old'),
        300,
        modified: now.subtract(const Duration(hours: 3)),
      );
      final report = await sweep([
        _row(
          'a',
          dir: dlRoot.path,
          fileName: 'a.mp4',
          status: DownloadStatus.queued,
        ),
      ]);
      expect(waiting.existsSync(), isTrue);
      expect(stray.existsSync(), isFalse);
      expect(report.removedTempFiles, 1);
    });

    test('the holding queue\'s next task, started natively before Dart '
        'knows, keeps its new file when another finishes', () async {
      final ep2 = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}ep2'),
        800,
        modified: now.subtract(const Duration(seconds: 5)),
      );
      final ep3 = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}ep3'),
        10,
        modified: now.subtract(const Duration(seconds: 1)),
      );
      await sweep([
        _row('e1', dir: dlRoot.path, fileName: 'e1.mp4'),
        _row(
          'e2',
          dir: dlRoot.path,
          fileName: 'e2.mp4',
          status: DownloadStatus.running,
        ),
        _row(
          'e3',
          dir: dlRoot.path,
          fileName: 'e3.mp4',
          status: DownloadStatus.queued,
        ),
      ]);
      expect(ep2.existsSync(), isTrue);
      expect(ep3.existsSync(), isTrue);
    });

    test('a restart (excluded) frees its slot; a failed one keeps no recent '
        'file', () async {
      final old = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}old'),
        400,
        modified: now.subtract(const Duration(seconds: 20)),
      );
      final queued = _row(
        'a',
        dir: dlRoot.path,
        fileName: 'a.mp4',
        status: DownloadStatus.queued,
      );
      await sweep([queued], exclude: {'a'});
      expect(old.existsSync(), isFalse);

      final failedTemp = _write(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}f'),
        400,
        modified: now.subtract(const Duration(seconds: 5)),
      );
      await sweep([
        _row(
          'b',
          dir: dlRoot.path,
          fileName: 'b.mp4',
          status: DownloadStatus.failed,
        ),
      ]);
      expect(failedTemp.existsSync(), isFalse);
    });
  });

  test('an app-private root (Phase 6 Downloads) loses what no row claims, '
      'never what a row does', () async {
    final legacy = Directory(p.join(root.path, 'legacy'))..createSync();
    final title = p.join(legacy.path, 'Movie (2020)');
    final orphan = _write(p.join(title, 'Movie 1080p.mp4'), 1000);
    final orphanSub = _write(p.join(title, 'Movie 1080p.ar.srt'), 10);
    final keptDir = p.join(legacy.path, 'Kept (2021)');
    final kept = _write(p.join(keptDir, 'Kept 720p.mp4'), 500);
    final keptSub = _write(p.join(keptDir, 'Kept 720p.en.srt'), 10);
    // The user's public folder is never swept that way.
    final mine = _write(p.join(dlRoot.path, 'Mine', 'renamed.mp4'), 700);

    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: [
        _row(
          'k',
          dir: keptDir,
          fileName: 'Kept 720p.mp4',
          subtitles: const [
            DownloadedSubtitle(
              language: 'en',
              fileName: 'Kept 720p.en.srt',
              format: 'srt',
            ),
          ],
        ),
      ],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      privateRoots: [legacy.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => false,
    );
    expect(orphan.existsSync(), isFalse);
    expect(orphanSub.existsSync(), isFalse);
    expect(Directory(title).existsSync(), isFalse);
    expect(kept.existsSync(), isTrue);
    expect(keptSub.existsSync(), isTrue);
    expect(mine.existsSync(), isTrue);
    expect(report.removedVideos, 1);
  });

  test('a partial file named by resume data is kept exactly, and its row '
      'takes no guessed slot', () async {
    // A failed download's partial file, hours old, kept for Retry.
    final kept = _write(
      p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}kept'),
      900,
      modified: now.subtract(const Duration(hours: 5)),
    );
    final stray = _write(
      p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}stray'),
      100,
      modified: now.subtract(const Duration(hours: 1)),
    );
    await DownloadsJanitor(clock: () => now).sweep(
      rows: [
        _row(
          'f',
          dir: dlRoot.path,
          fileName: 'f.mp4',
          status: DownloadStatus.failed,
        ),
      ],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      // Would give the failed row a slot (and keep the newer stray).
      canResume: (_) async => true,
      protectedTemp: {
        'f': [kept.path],
      },
    );
    expect(kept.existsSync(), isTrue);
    expect(stray.existsSync(), isFalse);
  });

  // docs/DOWNLOADS.md §13.12: downloads in ranges.
  test('a download in ranges keeps a temp file per range', () async {
    final files = [
      for (var i = 0; i < 6; i++)
        _write(
          p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}r$i'),
          100,
          modified: now.subtract(Duration(hours: 2, minutes: i)),
        ),
    ];
    await DownloadsJanitor(clock: () => now).sweep(
      rows: [
        _row(
          'r',
          dir: dlRoot.path,
          fileName: 'r.mp4',
          status: DownloadStatus.running,
        ),
      ],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => true,
      tempFilesPerDownload: 4,
    );
    // The newest four stay (its ranges), the two older go.
    expect(
      [for (final f in files) f.existsSync()],
      [true, true, true, true, false, false],
    );
  });

  test('a paused download in ranges with every chunk protected keeps them '
      'and gives no slot to a stray', () async {
    final chunks = [
      for (var i = 0; i < 4; i++)
        _write(
          p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}c$i'),
          100,
          modified: now.subtract(const Duration(hours: 3)),
        ),
    ];
    final stray = _write(
      p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}stray'),
      100,
      modified: now.subtract(const Duration(hours: 1)),
    );
    await DownloadsJanitor(clock: () => now).sweep(
      rows: [
        _row(
          'r',
          dir: dlRoot.path,
          fileName: 'r.mp4',
          status: DownloadStatus.paused,
        ),
      ],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => true,
      protectedTemp: {
        'r': [for (final c in chunks) c.path],
      },
      tempFilesPerDownload: 4,
    );
    expect(chunks.every((c) => c.existsSync()), isTrue);
    expect(stray.existsSync(), isFalse);
  });

  // docs/DOWNLOADS.md §13.57: the ranges report their saved bytes one by one
  // as they end, and the sweep runs at the first one's failure.
  test('a download in ranges that stopped just now keeps the ranges the '
      "engine hasn't reported yet", () async {
    for (final status in [DownloadStatus.failed, DownloadStatus.paused]) {
      final chunks = [
        for (var i = 0; i < 4; i++)
          _write(
            p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}r$i'),
            100,
            modified: now.subtract(const Duration(seconds: 1)),
          ),
      ];
      Future<void> sweep(DateTime stopped) =>
          DownloadsJanitor(clock: () => now).sweep(
            rows: [
              _row(
                'r',
                dir: dlRoot.path,
                fileName: 'r.mp4',
                status: status,
              ).copyWith(updatedAt: stopped),
            ],
            tempDirs: [tempDir.path],
            downloadRoots: [dlRoot.path],
            pathOf: (d) async => p.join(d.directory, d.fileName),
            canResume: (_) async => true,
            protectedTemp: {
              'r': [chunks.first.path],
            },
            tempFilesPerDownload: 4,
          );
      await sweep(now);
      expect(chunks.every((c) => c.existsSync()), isTrue, reason: '$status');

      // Long stopped: what it can't continue from goes
      await sweep(now.subtract(const Duration(minutes: 5)));
      expect(
        [for (final c in chunks) c.existsSync()],
        [true, false, false, false],
      );
    }
  });

  test('finished chunks beside a file stay while their download can '
      'continue, and go when nothing owns them', () async {
    final dir = p.join(dlRoot.path, 'Show');
    // Since patch J they end in the video's own extension (Android refuses
    // any other in Movies/, docs/DOWNLOADS.md §13.16)
    String chunk(String file, int n) =>
        p.join(dir, '.$file.$n.chunk${p.extension(file)}');
    final paused = _write(chunk('paused.mp4', 0), 10);
    final failedLive = _write(chunk('failed.mp4', 1), 10);
    final failedDead = _write(chunk('dead.mp4', 2), 10);
    final finished = _write(chunk('done.mp4', 3), 10);
    final orphan = _write(chunk('gone.mp4', 0), 10);
    // One left by a version before patch J, its download gone
    final oldOrphan = _write(p.join(dir, '.old.mp4.1.chunk'), 10);
    // A hidden video that isn't a range file stays
    final hidden = _write(p.join(dir, '.mine.mp4'), 10);
    _write(p.join(dir, 'done.mp4'), 10);
    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: [
        _row(
          'p',
          dir: dir,
          fileName: 'paused.mp4',
          status: DownloadStatus.paused,
        ),
        _row(
          'f',
          dir: dir,
          fileName: 'failed.mp4',
          status: DownloadStatus.failed,
        ),
        _row(
          'x',
          dir: dir,
          fileName: 'dead.mp4',
          status: DownloadStatus.failed,
        ),
        _row('d', dir: dir, fileName: 'done.mp4'),
      ],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (id) async => id != 'x',
    );
    expect(paused.existsSync(), isTrue);
    expect(failedLive.existsSync(), isTrue);
    expect(failedDead.existsSync(), isFalse);
    expect(finished.existsSync(), isFalse);
    expect(orphan.existsSync(), isFalse);
    expect(oldOrphan.existsSync(), isFalse);
    expect(hidden.existsSync(), isTrue);
    expect(report.removedTempFiles, 4);
  });

  test('a title folder left with only stray range files goes with them; the '
      'download folder itself stays', () async {
    // T-11 on the TV: canceled in ranges, its range files were removed after
    // the delete looked at the folder, so the folder stayed, empty
    final show = p.join(dlRoot.path, 'Show (2026)');
    final chunks = [
      for (var i = 0; i < 4; i++)
        _write(p.join(show, '.Show S01E01.mp4.$i.chunk.mp4'), 10),
    ];
    // A folder with something else in it stays
    final kept = p.join(dlRoot.path, 'Kept');
    _write(p.join(kept, '.gone.mp4.0.chunk.mp4'), 10);
    final mine = _write(p.join(kept, 'notes.txt'), 10);
    // A stray range file right in the download folder: the folder stays
    _write(p.join(dlRoot.path, '.top.mp4.0.chunk.mp4'), 10);
    final report = await DownloadsJanitor(clock: () => now).sweep(
      rows: const [],
      tempDirs: [tempDir.path],
      downloadRoots: [dlRoot.path],
      pathOf: (d) async => p.join(d.directory, d.fileName),
      canResume: (_) async => false,
    );
    expect(chunks.any((c) => c.existsSync()), isFalse);
    expect(Directory(show).existsSync(), isFalse);
    expect(mine.existsSync(), isTrue);
    expect(dlRoot.existsSync(), isTrue);
    expect(report.removedTempFiles, 6);
    expect(report.removedDirs, 1);
  });

  test('isChunkFileOf matches only that video\'s range files', () {
    expect(isChunkFileOf('.a b.mp4.0.chunk.mp4', 'a b.mp4'), isTrue);
    expect(isChunkFileOf('.a b.mp4.3.chunk', 'a b.mp4'), isTrue);
    expect(isChunkFileOf('.a b.mp4.0.chunk.mp4', 'a.mp4'), isFalse);
    expect(isChunkFileOf('a b.mp4', 'a b.mp4'), isFalse);
    expect(isChunkFileOf('.a b.mp4.x.chunk.mp4', 'a b.mp4'), isFalse);
  });
}
