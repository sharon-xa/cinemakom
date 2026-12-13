import 'dart:async';
import 'dart:io';

import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/network/reachability.dart'
    show Reachability, SystemNetwork;
import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/core/downloads/connectivity_monitor.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/downloads/file_check.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/cdn.dart';
import 'package:cinemakom/main.dart';
import 'package:cinemakom/core/storage/database.dart';
import 'package:cinemakom/core/storage/saved_posters.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_models.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_janitor.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:cinemakom/features/downloads/download_flow.dart';
import 'package:drift/native.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_harness.dart' show fixtureApi;
import '../helpers/fake_downloader.dart';
import '../helpers/fake_file_check.dart';
import '../helpers/fake_no_media_folder.dart';
import '../helpers/fake_reachability.dart';
import '../repositories/fake_api_client.dart';

const movie = MediaItem(
  id: '3119279',
  title: LocalizedText(en: 'Eve of Destruction', ar: 'حواء المدمرة'),
  posterUrl: 'https://img/p.jpg',
  kind: VideoKind.movies,
  year: 1991,
);

const series = MediaItem(
  id: '4328',
  title: LocalizedText(en: 'Friends'),
  kind: VideoKind.series,
);

Episode ep(String id, int season, int episode) =>
    Episode(id: id, season: season, episode: episode);

const srt = '1\n00:00:01,000 --> 00:00:02,000\nHello\n';

class FakeConnectivity implements ConnectivityMonitor {
  final _controller = StreamController<bool>.broadcast();

  void setOnline(bool online) => _controller.add(online);

  void close() => _controller.close();

  @override
  Stream<bool> get onChanged => _controller.stream;

  @override
  Stream<SystemNetwork> get networks => const Stream.empty();
}

class Env {
  Env({
    List<(bool Function(ApiRequest), Object? Function(ApiRequest))> routes =
        const [],
    Duration rescheduleGrace = Duration.zero,
    Duration stallGuardDuration = const Duration(seconds: 60),
    Duration progressSaveInterval = const Duration(seconds: 2),
    Duration reconcileCooldown = const Duration(seconds: 5),
    Duration serverRetryBaseDelay = const Duration(seconds: 2),
    Duration systemStopRetryDelay = const Duration(milliseconds: 30),
    DateTime Function()? clock,
    Duration Function()? elapsed,
    Duration userPauseGrace = const Duration(seconds: 3),
    Duration? quietLimit,
    Duration? quietOnReturn,
    bool Function()? inFront,
    List<Duration>? slowRetryDelays,
    bool hideFromGallery = false,
    int? Function()? ranges,
    Reachability? reach,
    bool posters = false,
  }) : dir = Directory.systemTemp.createTempSync('dl-test') {
    api = fixtureApi([
      ...routes,
      FakeApiClient.path('https://cnth2', srt),
      FakeApiClient.path('size:', (ApiRequest r) => 3000000000),
    ]);
    downloader = FakeDownloader(root: dir.path);
    connectivity = FakeConnectivity();
    repo = DownloadsRepository(
      store: store,
      downloader: downloader,
      media: MediaRepository(api),
      api: api,
      root: () async => (baseDirectory: 'root', directory: folder ?? dir.path),
      connectivity: connectivity,
      styledSubtitles: false,
      clock: clock ?? () => DateTime(2026, 11, 19, 12, tick++),
      elapsed: elapsed,
      userPauseGrace: userPauseGrace,
      quietLimit: quietLimit,
      quietOnReturn: quietOnReturn,
      inFront: inFront,
      slowRetryDelays: slowRetryDelays ?? const [Duration(minutes: 2)],
      reconnectRetryBaseDelay: const Duration(milliseconds: 10),
      rescheduleGrace: rescheduleGrace,
      stallGuardDuration: stallGuardDuration,
      progressSaveInterval: progressSaveInterval,
      reconcileCooldown: reconcileCooldown,
      serverRetryBaseDelay: serverRetryBaseDelay,
      systemStopRetryDelay: systemStopRetryDelay,
      hideFromGallery: hideFromGallery,
      noMedia: noMedia,
      ranges: ranges,
      reach: reach,
      posters: posters ? this.posters : null,
      fileCheck: checks.start,
    );
  }

  /// The finished-file checks: verified at once unless a test says.
  final checks = FakeFileChecks();

  final noMedia = FakeNoMediaFolder();

  late final posterDir = Directory(p.join(dir.path, 'posters'));
  late final posters = SavedPosters(() async => posterDir.path);
  List<(String, bool)> get noMediaCalls => noMedia.calls;

  File get noMediaFile => File(p.join(dir.path, '.nomedia'));

  final Directory dir;

  /// The download folder once the user changed it.
  String? folder;
  late final FakeApiClient api;
  late final FakeDownloader downloader;
  late final FakeConnectivity connectivity;
  final store = MemoryDownloadStore();
  late final DownloadsRepository repo;
  int tick = 0;

  Future<void> start() => repo.start(
    const DownloadNotices(
      running: 'Downloading',
      complete: 'Downloaded',
      failed: 'Stopped',
      paused: 'Paused',
    ),
  );

  /// Lets queued event handling run.
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 20));

  Future<VideoSource> source(String label) async =>
      (await repo.choices(movie.id))
          .firstWhere((c) => c.source.label == label)
          .source;
}

void main() {
  late Env env;
  setUp(() => env = Env());
  tearDown(() {
    env.repo.dispose();
    env.connectivity.close();
    env.dir.deleteSync(recursive: true);
  });

  test('choices: every quality, highest first, with sizes', () async {
    final choices = await env.repo.choices(movie.id);
    expect(choices.map((c) => c.source.label), [
      '1080p',
      '720p',
      '480p',
      '360p',
      '240p',
    ]);
    expect(choices.first.bytes, 3000000000);
    // Always fresh URLs: past the API cache.
    expect(
      env.api.requests
          .where((r) => r.path.startsWith('transcoddedFiles'))
          .single
          .query,
      contains('_'),
    );
    expect(env.api.probes, isEmpty, reason: 'the front gave every size');
  });

  // DOWNLOADS.md §13.23: a quality whose node answers 503 had no size in
  // the picker, though its download moved node.
  test('choices: a size the front can\'t give is asked of the other nodes, '
      'as a download would be', () async {
    final e = Env(
      routes: [
        FakeApiClient.path('size:', (ApiRequest r) => null),
        FakeApiClient.path(
          'probe:',
          (ApiRequest r) => ProbeServed(
            url: r.path.substring('probe:'.length),
            size: 155710174,
            etag: null,
            tried: const ['https://cndw2.shabakaty.com'],
          ),
        ),
      ],
    );
    addTearDown(() {
      e.repo.dispose();
      e.connectivity.close();
      e.dir.deleteSync(recursive: true);
    });
    final choices = await e.repo.choices(movie.id);
    expect(choices, hasLength(5));
    expect(choices.map((c) => c.bytes), everyElement(155710174));
    expect(e.api.probes.map((p) => p.$1).toSet(), {
      for (final c in choices) c.source.url,
    });
  });

  test('choices: no size when no node serves the file', () async {
    final e = Env(
      routes: [
        FakeApiClient.path('size:', (ApiRequest r) => null),
        FakeApiClient.path('probe:', (ApiRequest r) => const ProbeGone()),
      ],
    );
    addTearDown(() {
      e.repo.dispose();
      e.connectivity.close();
      e.dir.deleteSync(recursive: true);
    });
    final choices = await e.repo.choices(movie.id);
    expect(choices, hasLength(5));
    expect(choices.map((c) => c.bytes), everyElement(isNull));
  });

  test('a movie: subtitles saved, the video queued with the headers', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('720p'), bytes: 5);
    final job = env.downloader.enqueued.single;
    expect(job.taskId, movie.id);
    expect(job.headers['Referer'], 'https://cinemana.shabakaty.com/');
    expect(
      job.spot.directory,
      p.join(env.dir.path, 'Eve of Destruction (1991)'),
    );
    expect(job.spot.fileName, 'Eve of Destruction 720p.mp4');

    final d = (await env.store.get(movie.id))!;
    expect(d.status, DownloadStatus.queued);
    expect((d.quality, d.totalBytes), ('720p', 5));
    expect(d.subtitles.map((s) => s.fileName), [
      'Eve of Destruction 720p.ar.srt',
      'Eve of Destruction 720p.en.srt',
    ]);
    expect(
      File(p.join(job.spot.directory, d.subtitles.first.fileName))
          .readAsStringSync(),
      srt,
    );
    // Asking again does nothing.
    await env.repo.download(movie, source: await env.source('720p'));
    expect(env.downloader.enqueued, hasLength(1));
  });

  // docs/DOWNLOADS.md §13.56: they finish with a rename, on one drive.
  test(
    'the partial files follow the download folder when it changes',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await env.start();
      final source = await env.source('720p');
      await env.repo.download(movie, source: source);
      expect(env.downloader.partialDirs, isEmpty);
      await env.repo.delete(movie.id);
      final other = env.folder = p.join(env.dir.path, 'other');
      await env.repo.download(movie, source: source);
      expect(env.downloader.partialDirs, [p.join(other, '.partial')]);
    },
  );

  // docs/DOWNLOADS.md §13.31.
  test('the download speed is read as each download starts, and one already '
      'there keeps its ranges', () async {
    var speed = 6;
    final e = Env(ranges: () => speed);
    addTearDown(() {
      e.repo.dispose();
      e.connectivity.close();
      e.dir.deleteSync(recursive: true);
    });
    await e.start();
    await e.repo.download(movie, source: await e.source('720p'), bytes: 1000);
    e.downloader.send(DownloaderStatus(movie.id, DownloaderState.running));
    await e.settle();

    // Changed while it runs, then paused and resumed: the same task goes on.
    speed = 2;
    await e.repo.pause(movie.id);
    e.downloader.send(DownloaderStatus(movie.id, DownloaderState.paused));
    await e.settle();
    await e.repo.resume(movie.id);
    expect(e.downloader.resumed, hasLength(1));
    expect(e.downloader.enqueued.single.ranges, 6);

    await e.repo.download(
      series,
      episode: ep('e1', 2, 5),
      source: const VideoSource(url: 'https://x', resolution: '1080p'),
    );
    expect(e.downloader.enqueued.map((j) => j.ranges), [6, 2]);
  });

  test('an episode is named by season and episode', () async {
    await env.start();
    await env.repo.download(
      series,
      episode: ep('e1', 2, 5),
      source: const VideoSource(url: 'https://x', resolution: '1080p'),
    );
    final job = env.downloader.enqueued.single;
    expect(job.spot.fileName, 'Friends S02E05 1080p.mp4');
    expect(job.displayName, 'Friends · S02E05');
    final d = (await env.store.get('e1'))!;
    expect((d.titleId, d.season, d.episode), ('4328', 2, 5));
  });

  // A file only appears on disk when its download finishes, so the disk
  // alone can't tell that a queued download already took a name. Two
  // series with the same English title (a dubbed and a subtitled release),
  // or a season listing one episode twice, must not share a file: one
  // would overwrite the other, and deleting either would delete both.
  test('downloads on their way never share a file', () async {
    await env.start();
    const dubbed = MediaItem(
      id: '9001',
      title: LocalizedText(en: 'Friends'),
      kind: VideoKind.series,
    );
    const src = VideoSource(url: 'https://x', resolution: '1080p');
    await env.repo.download(series, episode: ep('e1', 1, 1), source: src);
    await env.repo.download(dubbed, episode: ep('d1', 1, 1), source: src);
    await env.repo.download(series, episode: ep('e1b', 1, 1), source: src);
    final paths = {
      for (final id in ['e1', 'd1', 'e1b'])
        await env.repo.filePath((await env.store.get(id))!),
    };
    expect(paths, hasLength(3));
    expect(env.downloader.enqueued.map((j) => j.spot.fileName), [
      'Friends S01E01 1080p.mp4',
      'Friends S01E01 1080p (2).mp4',
      'Friends S01E01 1080p (3).mp4',
    ]);
  });

  test(
    'progress, then complete: playable from disk with its subtitles',
    () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('240p'));
      final job = env.downloader.enqueued.single;
      final progress = <Map<String, DownloadProgress>>[];
      final sub = env.repo.watchProgress().listen(progress.add);

      env.downloader.send(
        DownloaderProgress(
          movie.id,
          fraction: 0.5,
          expectedBytes: 2000,
          bytesPerSecond: 100,
        ),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.running);
      expect(progress.last[movie.id]!.fraction, 0.5);

      await env.downloader.finish(job, bytes: 1234);
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      expect(d.status, DownloadStatus.complete);
      expect(d.totalBytes, 1234);
      expect(progress.last, isEmpty);

      final local = (await env.repo.playable(movie.id))!;
      expect(local.path, p.join(job.spot.directory, job.spot.fileName));
      expect(local.quality, '240p');
      expect(local.subtitles.map((s) => s.languageCode), ['ar', 'en']);
      expect(local.subtitles.first.url, startsWith('file://'));
      expect(await env.repo.usedBytes(), 1234);
      await sub.cancel();
    },
  );

  // VLC got the video alone, 2026-12-13 (docs/DOWNLOADS.md §13.45)
  test('Open with hands over the subtitles there are, the default language '
      'first, shown only when it is there', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('240p'));
    await env.downloader.finish(env.downloader.enqueued.single, bytes: 1234);
    await env.settle();
    final d = (await env.store.get(movie.id))!;
    final folder = p.dirname(await env.repo.filePath(d));
    List<String> languages() => [
      for (final s in env.downloader.openedSubtitles) s.name,
    ];

    await env.repo.openWith(d, title: 'A film', preferred: 'en');
    expect(env.downloader.opened.single, await env.repo.filePath(d));
    expect(env.downloader.openedTitle, 'A film');
    expect(languages(), ['en', 'ar']);
    expect(env.downloader.openedShown, isTrue);
    expect(
      env.downloader.openedSubtitles.every((s) => File(s.path).existsSync()),
      isTrue,
    );

    await env.repo.openWith(d, preferred: 'ar', nameOf: (l) => 'name-$l');
    expect(languages(), ['name-ar', 'name-en']);

    await env.repo.openWith(d);
    expect(env.downloader.openedShown, isFalse, reason: 'off in Settings');

    File(
      p.join(
        folder,
        d.subtitles.firstWhere((s) => s.language == 'ar').fileName,
      ),
    ).deleteSync();
    await env.repo.openWith(d, preferred: 'ar');
    expect(languages(), ['en']);
    expect(env.downloader.openedShown, isFalse, reason: 'never another one');
  });

  test('every byte in: the row drops its speed and time left before the '
      'finish', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('240p'));
    final progress = <Map<String, DownloadProgress>>[];
    final sub = env.repo.watchProgress().listen(progress.add);

    env.downloader.send(
      const DownloaderProgress(
        '3119279',
        fraction: 0.97,
        expectedBytes: 2000,
        bytesPerSecond: 12e6,
        timeLeft: Duration(seconds: 3),
      ),
    );
    await env.settle();
    expect(progress.last[movie.id]!.bytesPerSecond, 12e6);
    expect(progress.last[movie.id]!.timeLeft, const Duration(seconds: 3));

    // The last range done (patch K): 100% at once, the engine still
    // finishing; its speed is the one it last measured.
    env.downloader.send(
      const DownloaderProgress(
        '3119279',
        fraction: 1,
        expectedBytes: 2000,
        bytesPerSecond: 12e6,
        timeLeft: Duration.zero,
      ),
    );
    await env.settle();
    final last = progress.last[movie.id]!;
    expect(last.fraction, 1);
    expect(last.expectedBytes, 2000);
    expect(last.bytesPerSecond, isNull);
    expect(last.timeLeft, isNull);
    expect((await env.store.get(movie.id))!.status, DownloadStatus.running);
    await sub.cancel();
  });

  test('a refused URL is retried once with a fresh one, then fails', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('720p'));
    env.downloader.send(
      const DownloaderStatus('3119279', DownloaderState.failed, httpCode: 403),
    );
    await env.settle();
    expect(env.downloader.resumed.single.$1, movie.id);
    expect(env.downloader.resumed.single.$2, startsWith('https://'));

    env.downloader.send(
      const DownloaderStatus('3119279', DownloaderState.failed, httpCode: 403),
    );
    await env.settle();
    final d = (await env.store.get(movie.id))!;
    expect(d.status, DownloadStatus.failed);
    expect(d.problem, DownloadProblem.linkExpired);
    expect(env.downloader.resumed, hasLength(1));
  });

  test('a dropped connection fails; Try again resumes, or restarts', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('720p'));
    env.downloader.send(
      const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
    );
    await env.settle();
    env.downloader.send(
      const DownloaderStatus('3119279', DownloaderState.failed),
    );
    await env.settle();
    final failed = (await env.store.get(movie.id))!;
    expect(failed.problem, DownloadProblem.network);
    expect(failed.downloadedBytes, 400);

    await env.repo.resume(movie.id);
    expect(env.downloader.resumed, hasLength(1));
    final resumed = (await env.store.get(movie.id))!;
    expect(resumed.status, DownloadStatus.queued);
    expect(resumed.downloadedBytes, 400);
    expect(resumed.startedOver, isFalse);

    // No partial file left: cancels old task (rule 1), starts over with startedOver.
    // (It fails first: Resume does nothing to a download already going.)
    env.downloader.send(
      const DownloaderStatus('3119279', DownloaderState.failed),
    );
    await env.settle();
    env.downloader.resumeAllowed = false;
    await env.repo.resume(movie.id);
    expect(env.downloader.canceled, contains(movie.id));
    expect(env.downloader.enqueued, hasLength(2));
    expect(
      env.downloader.enqueued.last.spot.fileName,
      'Eve of Destruction 720p.mp4',
    );
    final restarted = (await env.store.get(movie.id))!;
    expect(restarted.downloadedBytes, 0);
    expect(restarted.startedOver, isTrue);
  });

  test('no space and file errors say so', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('720p'));
    env.downloader.send(
      const DownloaderStatus('3119279', DownloaderState.failed, noSpace: true),
    );
    await env.settle();
    expect((await env.store.get(movie.id))!.problem, DownloadProblem.noSpace);
  });

  test(
    'pause, then delete removes the files, the row and the folder',
    () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('240p'));
      await env.repo.pause(movie.id);
      expect((await env.store.get(movie.id))!.status, DownloadStatus.paused);

      final job = env.downloader.enqueued.single;
      await env.downloader.finish(job);
      await env.settle();
      await env.repo.delete(movie.id);
      expect(await env.store.get(movie.id), isNull);
      expect(Directory(job.spot.directory).existsSync(), isFalse);
      expect(
        env.downloader.canceled,
        isEmpty,
        reason: 'a finished one has no task',
      );
    },
  );

  test('the video open in another program (Windows): a delete leaves the '
      'download as it was, and works once it is closed', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('240p'));
    final job = env.downloader.enqueued.single;
    await env.downloader.finish(job);
    await env.settle();
    final video = File(p.join(job.spot.directory, job.spot.fileName));
    final row = (await env.store.get(movie.id))!;
    expect(row.status, DownloadStatus.complete);

    final open = video.openSync();
    expect(await env.repo.delete(movie.id), isFalse);
    expect((await env.store.get(movie.id))!.status, DownloadStatus.complete);
    expect(await env.repo.playable(movie.id), isNotNull);
    for (final s in row.subtitles) {
      expect(File(p.join(job.spot.directory, s.fileName)).existsSync(), isTrue);
    }
    expect(await env.repo.deleteTitle(movie.id), 1);

    open.closeSync();
    expect(await env.repo.delete(movie.id), isTrue);
    expect(await env.store.get(movie.id), isNull);
    expect(Directory(job.spot.directory).existsSync(), isFalse);
  }, skip: !Platform.isWindows);

  test('a missing file is not playable', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('240p'));
    final job = env.downloader.enqueued.single;
    await env.downloader.finish(job);
    await env.settle();
    File(p.join(job.spot.directory, job.spot.fileName)).deleteSync();
    expect(await env.repo.playable(movie.id), isNull);
  });

  test('a season: queues what is missing, in the closest quality', () async {
    await env.start();
    await env.repo.download(
      series,
      episode: ep('e1', 1, 1),
      source: const VideoSource(url: 'https://x', resolution: '720p'),
    );
    final queued = await env.repo.downloadEpisodes(series, [
      ep('e1', 1, 1),
      ep('e2', 1, 2),
      ep('e3', 1, 3),
    ], 1080);
    expect(queued, 2);
    expect(env.downloader.enqueued.map((j) => j.taskId), ['e1', 'e2', 'e3']);
    expect((await env.store.get('e2'))!.quality, '1080p');
    final eps = await env.repo.downloadedEpisodes('4328');
    expect(eps, isEmpty, reason: 'none finished yet');
  });

  test('after a restart: a lost task continues by itself, a finished one '
      'completes', () async {
    final base = Download(
      videoId: 'a',
      titleId: 'a',
      title: const LocalizedText(en: 'A'),
      quality: '720p',
      baseDirectory: 'root',
      directory: env.dir.path,
      fileName: 'a.mp4',
      status: DownloadStatus.running,
      addedAt: DateTime(2026),
    );
    await env.store.put(base);
    await env.store.put(
      Download(
        videoId: 'b',
        titleId: 'b',
        title: const LocalizedText(en: 'B'),
        quality: '720p',
        baseDirectory: 'root',
        directory: env.dir.path,
        fileName: 'b.mp4',
        status: DownloadStatus.running,
        addedAt: DateTime(2026),
      ),
    );
    File(p.join(env.dir.path, 'b.mp4')).writeAsBytesSync([1, 2, 3]);
    env.downloader.knownStates['b'] = DownloaderState.complete;
    await env.start();
    await env.settle();
    // Interrupted (unknown to the engine), then continued from its partial
    // file (docs/DOWNLOADS.md §5.5), once its fresh link is in.
    expect((await env.store.get('a'))!.status, DownloadStatus.queued);
    expect(env.downloader.resumed.map((r) => r.$1), ['a']);
    final b = (await env.store.get('b'))!;
    expect((b.status, b.totalBytes), (DownloadStatus.complete, 3));
  });

  // Finished while the app wasn't listening, with no size on record: the
  // check after a restart can't tell it from a copy cut short, so it's
  // "interrupted". The cleanup must keep it, and the automatic continue,
  // with a fresh link in hand, asks the real size and finishes it.
  group('a file of unknown size at its place after a restart', () {
    Future<Download> lostRow(int onDisk, {required int realSize}) async {
      env.repo.dispose();
      env.connectivity.close();
      env.dir.deleteSync(recursive: true);
      env = Env(routes: [FakeApiClient.path('size:', realSize)]);
      final row = Download(
        videoId: movie.id,
        titleId: movie.id,
        title: movie.title,
        quality: '720p',
        baseDirectory: 'root',
        directory: env.dir.path,
        fileName: 'm.mp4',
        status: DownloadStatus.running,
        addedAt: DateTime(2026),
      );
      await env.store.put(row);
      File(p.join(env.dir.path, 'm.mp4'))
          .writeAsBytesSync(List.filled(onDisk, 1));
      return row;
    }

    test('the whole file: kept, and finished without downloading', () async {
      await lostRow(1000, realSize: 1000);
      await env.start();
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      expect((d.status, d.totalBytes), (DownloadStatus.complete, 1000));
      expect(File(p.join(env.dir.path, 'm.mp4')).lengthSync(), 1000);
      expect(env.downloader.resumed, isEmpty);
      expect(env.downloader.enqueued, isEmpty);
      expect(await env.repo.playable(movie.id), isNotNull);
    });

    test('a copy cut short: continues, now knowing its size', () async {
      await lostRow(400, realSize: 1000);
      await env.start();
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      expect((d.status, d.totalBytes), (DownloadStatus.queued, 1000));
      expect(env.downloader.resumed.map((r) => r.$1), [movie.id]);
    });

    test('the size still unknown: kept, and continued', () async {
      await lostRow(400, realSize: 0);
      await env.start();
      await env.settle();
      expect(File(p.join(env.dir.path, 'm.mp4')).existsSync(), isTrue);
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
    });
  });

  // Each run of the engine that isn't a resume (its own retries after a
  // dropped connection) reports 0% before a byte arrives. That is no
  // measure of what's saved: the partial file is still there. Taken as one,
  // the row showed 0% and an automatic restart thought nothing was lost.
  test(
    'the engine\'s 0% at the start of a retry keeps the saved bytes',
    () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      final seen = <double>[];
      final sub = env.repo.watchProgress().listen((m) {
        if (m[movie.id] case final p?) seen.add(p.fraction);
      });
      addTearDown(sub.cancel);
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.downloadedBytes, 400);

      // The connection drops; the engine tries again.
      for (final e in [
        const DownloaderStatus('3119279', DownloaderState.queued),
        const DownloaderStatus('3119279', DownloaderState.running),
        const DownloaderProgress('3119279', fraction: 0, expectedBytes: 1000),
        const DownloaderStatus('3119279', DownloaderState.queued),
      ]) {
        env.downloader.send(e);
        await env.settle();
        expect(
          (await env.store.get(movie.id))!.downloadedBytes,
          400,
          reason: '$e',
        );
      }
      expect(seen, isNot(contains(0.0)));
      expect(await env.repo.usedBytes(), 400);

      // Real progress counts again, lower too (the engine started over).
      env.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.45,
          expectedBytes: 1000,
        ),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.downloadedBytes, 450);
    },
  );

  test(
    'the flight recorder has each download\'s steps and the network',
    () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.connectivity.setOnline(false);
      await env.settle();
      env.connectivity.setOnline(true);
      await env.settle();
      final log = [
        for (final e in EventLog.instance.recent)
          if (e.tag == 'downloads') e.message,
      ];
      expect(log, contains(startsWith('3119279 none -> queued quality=720p')));
      expect(log, containsAllInOrder(['network gone', 'network back']));
    },
  );

  test('events are handled in order', () async {
    await env.start();
    await env.repo.download(movie, source: await env.source('240p'));
    final job = env.downloader.enqueued.single;
    // A late progress event must not undo "complete".
    await env.downloader.finish(job);
    env.downloader.send(const DownloaderProgress('3119279', fraction: 0.9));
    await env.settle();
    expect((await env.store.get(movie.id))!.status, DownloadStatus.complete);
  });

  group('D2 state machine & saved progress', () {
    test('time-limit paused without user pause keeps running and keeps saved bytes', () async {
      await env.start();
      await env.repo.download(
        movie,
        source: await env.source('720p'),
        bytes: 10000,
      );
      env.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.36,
          expectedBytes: 10000,
        ),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.downloadedBytes, 3600);

      // Engine emits time-limit paused on its own (user did NOT press Pause).
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.paused),
      );
      await env.settle();
      final afterTimeout = (await env.store.get(movie.id))!;
      expect(afterTimeout.status, DownloadStatus.running);
      expect(afterTimeout.pausedByUser, isFalse);
      expect(afterTimeout.downloadedBytes, 3600);

      // Next run arrives with progress -> stays running, advances bytes.
      env.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.45,
          expectedBytes: 10000,
        ),
      );
      await env.settle();
      final next = (await env.store.get(movie.id))!;
      expect(next.status, DownloadStatus.running);
      expect(next.downloadedBytes, 4500);
    });

    test(
      'progress after user pause is ignored; after Resume it runs again',
      () async {
        await env.start();
        await env.repo.download(
          movie,
          source: await env.source('720p'),
          bytes: 10000,
        );
        env.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.25,
            expectedBytes: 10000,
          ),
        );
        await env.settle();

        await env.repo.pause(movie.id);
        final paused = (await env.store.get(movie.id))!;
        expect(paused.status, DownloadStatus.paused);
        expect(paused.pausedByUser, isTrue);
        expect(paused.downloadedBytes, 2500);

        // Trailing progress from the stopping engine must be ignored.
        env.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.30,
            expectedBytes: 10000,
          ),
        );
        env.downloader.send(
          const DownloaderStatus('3119279', DownloaderState.running),
        );
        await env.settle();
        expect((await env.store.get(movie.id))!.status, DownloadStatus.paused);
        expect((await env.store.get(movie.id))!.pausedByUser, isTrue);

        // Resume clears pausedByUser; next progress moves to running.
        await env.repo.resume(movie.id);
        env.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.31,
            expectedBytes: 10000,
          ),
        );
        await env.settle();
        final resumed = (await env.store.get(movie.id))!;
        expect(resumed.status, DownloadStatus.running);
        expect(resumed.pausedByUser, isFalse);
        expect(resumed.downloadedBytes, 3100);
      },
    );

    test(
      'late paused arriving after running of the next run stays running',
      () async {
        await env.start();
        await env.repo.download(
          movie,
          source: await env.source('720p'),
          bytes: 10000,
        );
        env.downloader.send(
          const DownloaderStatus('3119279', DownloaderState.running),
        );
        env.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.5,
            expectedBytes: 10000,
          ),
        );
        // Late timeout-paused from previous run arrives after running/progress.
        env.downloader.send(
          const DownloaderStatus('3119279', DownloaderState.paused),
        );
        await env.settle();
        final d = (await env.store.get(movie.id))!;
        expect(d.status, DownloadStatus.running);
        expect(d.downloadedBytes, 5000);
      },
    );

    for (final (engine, status, problem) in [
      // The notification's Pause: the engine keeps the task paused.
      (DownloaderState.paused, DownloadStatus.paused, null),
      // The engine lost the task.
      (null, DownloadStatus.failed, DownloadProblem.interrupted),
    ]) {
      test('a pause the app did not ask for, engine then '
          '${engine?.name ?? "unknown"}: ${status.name} after the guard', () {
        fakeAsync((async) {
          final e = Env(
            routes: [
              FakeApiClient.path(
                'translationFiles/',
                const <String, Object?>{},
              ),
            ],
            clock: () => async.getClock(DateTime(2026, 11, 21, 12)).now(),
            elapsed: () => async.elapsed,
            stallGuardDuration: const Duration(seconds: 8),
          );
          addTearDown(() {
            e.repo.dispose();
            e.dir.deleteSync(recursive: true);
          });
          e.start();
          async.flushMicrotasks();
          e.repo.download(
            movie,
            source: const VideoSource(
              url: 'https://x/v.mp4',
              resolution: '720p',
            ),
            bytes: 10000,
          );
          async.flushMicrotasks();
          e.downloader.send(
            const DownloaderProgress(
              '3119279',
              fraction: 0.4,
              expectedBytes: 10000,
            ),
          );
          async.flushMicrotasks();

          e.downloader.knownStates[movie.id] = DownloaderState.paused;
          e.downloader.send(
            const DownloaderStatus('3119279', DownloaderState.paused),
          );
          async.flushMicrotasks();
          if (engine == null) e.downloader.knownStates.remove(movie.id);

          // Rule 4: still "downloading" while the next run may follow.
          async.elapse(const Duration(seconds: 7));
          Download? row;
          e.store.get(movie.id).then((v) => row = v);
          async.flushMicrotasks();
          expect(row!.status, DownloadStatus.running);

          async.elapse(const Duration(seconds: 2));
          e.store.get(movie.id).then((v) => row = v);
          async.flushMicrotasks();
          expect(row!.status, status);
          expect(row!.problem, problem);
          expect(row!.pausedByUser, engine != null);
          expect(row!.downloadedBytes, 4000);
        });
      });
    }

    test(
      'at 99% with no complete event, the guard fetches it from the engine',
      () async {
        final e = Env(
          routes: [
            FakeApiClient.path('translationFiles/', const <String, Object?>{}),
          ],
          stallGuardDuration: const Duration(milliseconds: 30),
        );
        addTearDown(() {
          e.repo.dispose();
          e.dir.deleteSync(recursive: true);
        });
        await e.start();
        await e.repo.download(
          movie,
          source: const VideoSource(url: 'https://x/v.mp4', resolution: '720p'),
          bytes: 10000,
        );
        e.downloader.knownStates[movie.id] = DownloaderState.running;
        e.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.995,
            expectedBytes: 10000,
          ),
        );
        final syncs = e.downloader.syncCalls;

        // Still moving the file: the guard asks the engine, and keeps asking.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(e.downloader.syncCalls, greaterThan(syncs + 1));
        expect((await e.store.get(movie.id))!.status, DownloadStatus.running);

        // Done, but its event never came: the next check finishes it.
        e.downloader.knownStates[movie.id] = DownloaderState.complete;
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
      },
    );

    test('a pause in the last instant: the engine answers complete, and the '
        'download is checked, not paused (TODO 24)', () async {
      await env.start();
      await env.repo.download(
        movie,
        source: await env.source('720p'),
        bytes: 5000,
      );
      final job = env.downloader.enqueued.single;
      env.downloader.send(DownloaderStatus(movie.id, DownloaderState.running));
      await env.settle();
      await env.repo.pause(movie.id);
      await env.downloader.finish(job);
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      expect(d.status, DownloadStatus.complete);
      expect(d.pausedByUser, isFalse);
    });

    test('pause while in holding queue stops the engine task and Resume enqueues it', () async {
      await env.start();
      await env.repo.download(
        movie,
        source: await env.source('720p'),
        bytes: 5000,
      );
      // Holding-queue tasks return false from pause().
      env.downloader.pauseReturns = false;
      await env.repo.pause(movie.id);

      final paused = (await env.store.get(movie.id))!;
      expect(paused.status, DownloadStatus.paused);
      expect(paused.pausedByUser, isTrue);
      expect(env.downloader.stopped, contains(movie.id));
      expect(env.downloader.canceled, isEmpty, reason: 'nothing dropped');

      // Resume has no partial file -> enqueues fresh without startedOver.
      env.downloader.resumeAllowed = false;
      await env.repo.resume(movie.id);
      expect(env.downloader.enqueued, hasLength(2));
      final resumed = (await env.store.get(movie.id))!;
      expect(resumed.status, DownloadStatus.queued);
      expect(resumed.pausedByUser, isFalse);
      expect(resumed.startedOver, isFalse);
    });

    test('pause between two tries keeps the bytes: Resume continues from '
        'them (decision 15)', () async {
      await env.start();
      await env.repo.download(
        movie,
        source: await env.source('720p'),
        bytes: 5000,
      );
      env.downloader
        ..send(const DownloaderStatus('3119279', DownloaderState.running))
        ..send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.4,
            expectedBytes: 5000,
          ),
        );
      await env.settle();
      // The connection dies: the engine waits to retry, and can't pause it
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.queued),
      );
      await env.settle();
      env.downloader.pauseReturns = false;
      await env.repo.pause(movie.id);
      expect(env.downloader.stopped, [movie.id]);
      expect(env.downloader.canceled, isEmpty);
      final paused = (await env.store.get(movie.id))!;
      expect(
        (paused.status, paused.downloadedBytes),
        (DownloadStatus.paused, 2000),
      );

      final outcome = await env.repo.resume(movie.id);
      expect(
        outcome,
        isA<ResumeStarted>().having((o) => o.startedOver, 'startedOver', false),
      );
      expect(env.downloader.resumed.single.$1, movie.id);
      expect(env.downloader.enqueued, hasLength(1), reason: 'not again');
    });

    test('failure reasons and auto-actions match §5.5 table', () async {
      await env.start();

      // 404 -> unavailable immediately (no auto-retry).
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 404,
          detail: 'HTTP 404 Not Found',
        ),
      );
      await env.settle();
      var d = (await env.store.get(movie.id))!;
      expect(d.problem, DownloadProblem.unavailable);
      expect(d.problemDetail, 'HTTP 404 Not Found');
      expect(env.downloader.resumed, isEmpty);

      // fileError -> storage.
      await env.repo.resume(movie.id);
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          fileError: true,
          detail: 'Permission denied',
        ),
      );
      await env.settle();
      d = (await env.store.get(movie.id))!;
      expect(d.problem, DownloadProblem.storage);
      expect(d.problemDetail, 'Permission denied');

      // timedOut -> retries once automatically, second time fails interrupted.
      await env.repo.resume(movie.id);
      final resumedBefore = env.downloader.resumed.length;
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          timedOut: true,
          detail: 'Task timed out',
        ),
      );
      await env.settle();
      expect(env.downloader.resumed.length, resumedBefore + 1);
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          timedOut: true,
          detail: 'Task timed out',
        ),
      );
      await env.settle();
      d = (await env.store.get(movie.id))!;
      expect(d.problem, DownloadProblem.interrupted);

      // HTTP 416 / resumeError -> cancels and restarts from 0 with startedOver;
      // next progress clears startedOver.
      await env.repo.resume(movie.id);
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.5, expectedBytes: 2000),
      );
      await env.settle();
      final enqBefore = env.downloader.enqueued.length;
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 416,
          resumeError: true,
        ),
      );
      await env.settle();
      expect(env.downloader.enqueued.length, enqBefore + 1);
      d = (await env.store.get(movie.id))!;
      expect(d.status, DownloadStatus.queued);
      expect(d.downloadedBytes, 0);
      expect(d.startedOver, isTrue);

      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.1, expectedBytes: 2000),
      );
      await env.settle();
      d = (await env.store.get(movie.id))!;
      expect(d.startedOver, isFalse);
      expect(d.downloadedBytes, 200);
    });

    test('HTTP 5xx retries 3 times with backoff, then fails server', () {
      fakeAsync((async) {
        final e = Env(
          routes: [
            FakeApiClient.path('translationFiles/', const <String, Object?>{}),
          ],
          clock: () => async.getClock(DateTime(2026, 11, 21, 12)).now(),
          serverRetryBaseDelay: const Duration(seconds: 2),
        );
        addTearDown(() {
          e.repo.dispose();
          e.dir.deleteSync(recursive: true);
        });
        e.start();
        e.repo.download(
          movie,
          source: const VideoSource(url: 'https://x/v.mp4', resolution: '720p'),
        );
        async.flushMicrotasks();

        // Attempts 1 (2s), 2 (4s), 3 (8s).
        for (final wait in [2, 4, 8]) {
          e.downloader.send(
            const DownloaderStatus(
              '3119279',
              DownloaderState.failed,
              httpCode: 503,
            ),
          );
          async.flushMicrotasks();
          async.elapse(Duration(seconds: wait));
        }
        expect(e.downloader.resumed, hasLength(3));

        // 4th 5xx fails with server.
        e.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            httpCode: 503,
            detail: 'Service Unavailable',
          ),
        );
        async.flushMicrotasks();
        Download? row;
        e.store.get(movie.id).then((v) => row = v);
        async.flushMicrotasks();
        expect(row!.status, DownloadStatus.failed);
        expect(row!.problem, DownloadProblem.server);
        expect(row!.problemDetail, 'Service Unavailable');
      });
    });

    test(
      'reconcile waits for reschedule grace before failing unknown tasks',
      () {
        fakeAsync((async) {
          final e = Env(
            clock: () => async.getClock(DateTime(2026, 11, 21, 12)).now(),
            rescheduleGrace: const Duration(seconds: 6),
          );
          addTearDown(() {
            e.repo.dispose();
            e.dir.deleteSync(recursive: true);
          });
          e.store.put(
            Download(
              videoId: 'lost',
              titleId: 'lost',
              title: const LocalizedText(en: 'Lost'),
              quality: '720p',
              baseDirectory: 'root',
              directory: e.dir.path,
              fileName: 'lost.mp4',
              status: DownloadStatus.running,
              totalBytes: 10000,
              downloadedBytes: 3000,
              addedAt: DateTime(2026, 11, 21, 11),
            ),
          );
          e.downloader.resumeAllowed = false;
          e.start();
          async.flushMicrotasks();

          // Still inside grace window at t=5s -> stays running.
          async.elapse(const Duration(seconds: 5));
          Download? row;
          e.store.get('lost').then((v) => row = v);
          async.flushMicrotasks();
          expect(row!.status, DownloadStatus.running);

          // After grace window (t=6s) -> interrupted + startedOver, bytes kept.
          async.elapse(const Duration(seconds: 2));
          e.store.get('lost').then((v) => row = v);
          async.flushMicrotasks();
          expect(row!.status, DownloadStatus.failed);
          expect(row!.problem, DownloadProblem.interrupted);
          expect(row!.startedOver, isTrue);
          expect(row!.downloadedBytes, 3000);
        });
      },
    );

    test('saved bytes survive pause, failure, restart on new repository, and reconcile', () async {
      await env.start();
      await env.repo.download(
        movie,
        source: await env.source('720p'),
        bytes: 27000000000,
      );
      env.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.2,
          expectedBytes: 27000000000,
        ),
      );
      await env.settle();
      await env.repo.pause(movie.id);

      // Simulate app restart with a fresh repository on the same store.
      final repo2 = DownloadsRepository(
        store: env.store,
        downloader: env.downloader,
        media: MediaRepository(env.api),
        api: env.api,
        root: () async => (baseDirectory: 'root', directory: env.dir.path),
        styledSubtitles: false,
        rescheduleGrace: Duration.zero,
      );
      addTearDown(repo2.dispose);
      await repo2.start(
        const DownloadNotices(
          running: 'Downloading',
          complete: 'Downloaded',
          failed: 'Stopped',
          paused: 'Paused',
        ),
      );

      final row = (await env.store.get(movie.id))!;
      expect(row.status, DownloadStatus.paused);
      expect(row.pausedByUser, isTrue);
      expect(row.downloadedBytes, 5400000000);
      expect(row.savedFraction, closeTo(0.2, 0.001));
    });
  });

  group('D3 retry, connectivity & D4 janitor', () {
    test('no network pauses active tasks as waiting; network back auto-resumes only those', () async {
      await env.start();
      await env.repo.download(
        series,
        episode: ep('e1', 1, 1),
        source: const VideoSource(url: 'https://x/1', resolution: '720p'),
        bytes: 10000,
      );
      await env.repo.download(
        series,
        episode: ep('e2', 1, 2),
        source: const VideoSource(url: 'https://x/2', resolution: '720p'),
        bytes: 10000,
      );
      env.downloader.send(
        const DownloaderProgress('e1', fraction: 0.4, expectedBytes: 10000),
      );
      env.downloader.send(
        const DownloaderProgress('e2', fraction: 0.2, expectedBytes: 10000),
      );
      await env.settle();

      // User explicitly pauses e2; e1 stays running.
      await env.repo.pause('e2');
      expect((await env.store.get('e2'))!.pausedByUser, isTrue);

      // Connectivity drops -> e1 pauses with pausedByUser=false; e2 stays user-paused.
      env.connectivity.setOnline(false);
      await env.settle();

      final e1Offline = (await env.store.get('e1'))!;
      final e2Offline = (await env.store.get('e2'))!;
      expect(e1Offline.status, DownloadStatus.paused);
      expect(e1Offline.pausedByUser, isFalse);
      expect(e1Offline.isWaitingForConnection, isTrue);
      expect(e1Offline.downloadedBytes, 4000);
      expect(e2Offline.status, DownloadStatus.paused);
      expect(e2Offline.pausedByUser, isTrue);

      // Connectivity returns -> e1 auto-resumes with fresh URL; e2 stays paused!
      env.connectivity.setOnline(true);
      await env.settle();

      expect(env.downloader.resumed.map((r) => r.$1), ['e1']);
      expect((await env.store.get('e1'))!.status, DownloadStatus.queued);
      expect((await env.store.get('e2'))!.status, DownloadStatus.paused);
      expect((await env.store.get('e2'))!.pausedByUser, isTrue);
    });

    // docs/DOWNLOADS.md §13.23, fault 4: on desktop a range could stay
    // unrun after a resume, and the download sat "running" for good.
    group('a download that gets no bytes', () {
      late Env quiet;
      setUp(() => quiet = Env(quietLimit: const Duration(milliseconds: 120)));
      tearDown(() async {
        quiet.repo.dispose();
        quiet.connectivity.close();
      });

      Future<void> startOne() async {
        await quiet.start();
        await quiet.repo.download(
          series,
          episode: ep('e1', 1, 1),
          source: const VideoSource(url: 'https://x/1', resolution: '720p'),
          bytes: 10000,
        );
        quiet.downloader.send(
          const DownloaderProgress('e1', fraction: 0.4, expectedBytes: 10000),
        );
        await quiet.settle();
      }

      test('is paused with its bytes and resumed', () async {
        await startOne();
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(quiet.downloader.resumed.map((r) => r.$1), ['e1']);
        expect(
          EventLog.instance.recent.map((e) => e.message),
          containsAllInOrder([
            contains(
              'e1 running -> paused (waiting for connection, no bytes '
              'for 0 s) bytes=4000/10000',
            ),
            contains('e1 no bytes for 0 s -> resuming'),
          ]),
        );
      });

      test('is left alone while its bytes grow', () async {
        await startOne();
        for (var i = 1; i <= 10; i++) {
          quiet.downloader.send(
            DownloaderProgress(
              'e1',
              fraction: 0.4 + i / 100,
              expectedBytes: 10000,
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 40));
        }
        expect(quiet.downloader.resumed, isEmpty);
        expect((await quiet.store.get('e1'))!.status, DownloadStatus.running);
      });

      test('offline, waits for the network as before', () async {
        await startOne();
        quiet.connectivity.setOnline(false);
        await Future<void>.delayed(const Duration(milliseconds: 400));
        expect(quiet.downloader.resumed, isEmpty);
        expect((await quiet.store.get('e1'))!.isWaitingForConnection, isTrue);
      });
    });

    // docs/DOWNLOADS.md §13.37: an Android TV asleep blocks the app's
    // network with the Wi-Fi up; awake, the ranges still waited for minutes.
    group('a download gone quiet in the background', () {
      late Env tv;
      var elapsed = Duration.zero;
      var front = true;
      Completer<void>? held;
      void open({required Duration quietLimit}) {
        elapsed = Duration.zero;
        front = true;
        held = null;
        tv = Env(
          routes: [
            (
              (r) => held != null && r.path.startsWith('transcoddedFiles'),
              (r) async {
                await held!.future;
                held = null;
                return fixtureApi().fetch(r);
              },
            ),
          ],
          quietLimit: quietLimit,
          quietOnReturn: const Duration(seconds: 20),
          inFront: () => front,
          elapsed: () => elapsed,
          reconcileCooldown: Duration.zero,
        );
        addTearDown(() {
          tv.repo.dispose();
          tv.connectivity.close();
        });
      }

      Future<void> startOne() async {
        await tv.start();
        await tv.repo.download(
          series,
          episode: ep('e1', 1, 1),
          source: const VideoSource(url: 'https://x/1', resolution: '720p'),
          bytes: 10000,
        );
        tv.downloader.send(
          const DownloaderProgress('e1', fraction: 0.9, expectedBytes: 10000),
        );
        await tv.settle();
      }

      test('is left alone there, and continues from its bytes as soon as the '
          'app is in front', () async {
        // Its watch looks every 10 ms
        open(quietLimit: const Duration(milliseconds: 60));
        await startOne();
        front = false;
        elapsed = const Duration(minutes: 11);
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(
          tv.downloader.resumed,
          isEmpty,
          reason: 'the network is blocked',
        );
        expect((await tv.store.get('e1'))!.status, DownloadStatus.running);

        front = true;
        await tv.repo.reconcile();
        await tv.settle();
        expect(tv.downloader.resumed.map((r) => r.$1), ['e1']);
        expect(
          EventLog.instance.recent.map((e) => e.message),
          contains(contains('no bytes for 660 s) bytes=9000/10000')),
        );
        expect((await tv.store.get('e1'))!.startedOver, isFalse);
      });

      // The phone, 2026-12-13 (docs/DOWNLOADS.md §13.44)
      group('cut off behind', () {
        late int waited;
        Future<void> cutBehind() async {
          open(quietLimit: const Duration(seconds: 90));
          await startOne();
          waited = 0;
          tv.repo.waitedBehind.listen((_) => waited++);
          front = false;
          tv.connectivity.setOnline(false);
          await tv.settle();
        }

        Future<void> openApp() async {
          front = true;
          tv.repo.cameToFront();
          await tv.repo.reconcile();
          await tv.settle();
        }

        test('the network heard back only once the app is open: it '
            'waited', () async {
          await cutBehind();
          elapsed = const Duration(minutes: 3);
          await openApp();
          expect(waited, 0, reason: 'still offline');
          elapsed += const Duration(milliseconds: 1500);
          tv.connectivity.setOnline(true);
          await tv.settle();
          expect(waited, 1);
        });

        test('the network back long after the app is open: the network was '
            'gone, nothing waited for the app', () async {
          await cutBehind();
          elapsed = const Duration(minutes: 3);
          await openApp();
          elapsed += const Duration(minutes: 1);
          tv.connectivity.setOnline(true);
          await tv.settle();
          expect(waited, 0);
        });

        test('it continued behind: nothing to say, now or later', () async {
          await cutBehind();
          elapsed = const Duration(minutes: 3);
          tv.connectivity.setOnline(true);
          await tv.settle();
          await openApp();
          expect(waited, 0);
          tv.connectivity.setOnline(false);
          await tv.settle();
          tv.connectivity.setOnline(true);
          await tv.settle();
          expect(waited, 0);
        });

        test('the network back behind, but no bytes until the app is open: it '
            'waited', () async {
          open(quietLimit: const Duration(seconds: 90));
          await startOne();
          await tv.repo.reconcile();
          waited = 0;
          tv.repo.waitedBehind.listen((_) => waited++);
          front = false;
          // The engine held it, not pausable: left as it is
          tv.downloader.pauseable['e1'] = false;
          tv.connectivity.setOnline(false);
          await tv.settle();
          tv.connectivity.setOnline(true);
          await tv.settle();
          tv.downloader.pauseable.remove('e1');
          elapsed = const Duration(minutes: 11);
          await openApp();
          expect(waited, 1);
          expect(tv.downloader.resumed.map((r) => r.$1), ['e1']);
        });
      });

      test('a late progress event after the app paused it is no resume from '
          'outside: it still continues by itself', () async {
        open(quietLimit: const Duration(seconds: 90));
        await startOne();
        elapsed = const Duration(minutes: 27);
        // As on the TV: the ranges' last bytes, then their `paused`, both
        // before the fresh link is in
        final link = held = Completer<void>();
        await tv.repo.reconcile();
        await tv.settle();
        tv.downloader
          ..send(
            const DownloaderProgress(
              'e1',
              fraction: 0.92,
              expectedBytes: 10000,
            ),
          )
          ..send(const DownloaderStatus('e1', DownloaderState.paused));
        await tv.settle();
        expect((await tv.store.get('e1'))!.isWaitingForConnection, isTrue);
        link.complete();
        await tv.settle();
        expect(tv.downloader.resumed.map((r) => r.$1), ['e1']);
        expect((await tv.store.get('e1'))!.pausedByUser, isFalse);
      });

      test('one the engine holds between retries is stopped, its bytes kept, '
          'and continues', () async {
        open(quietLimit: const Duration(seconds: 90));
        await startOne();
        tv.downloader
          ..waitingToRetry.add('e1')
          ..knownStates['e1'] = DownloaderState.queued
          ..pauseable['e1'] = false
          ..send(const DownloaderStatus('e1', DownloaderState.queued));
        await tv.settle();
        expect((await tv.store.get('e1'))!.status, DownloadStatus.queued);
        elapsed = const Duration(minutes: 27);
        await tv.repo.reconcile();
        await tv.settle();
        expect(tv.downloader.stopped, ['e1']);
        expect(tv.downloader.resumed.map((r) => r.$1), ['e1']);
        expect((await tv.store.get('e1'))!.downloadedBytes, 9000);
      });

      test('one the system had just started again is left running', () async {
        open(quietLimit: const Duration(seconds: 90));
        await startOne();
        tv.downloader.send(
          const DownloaderStatus('e1', DownloaderState.queued),
        );
        await tv.settle();
        elapsed = const Duration(minutes: 16);
        tv.downloader.send(
          const DownloaderStatus('e1', DownloaderState.running),
        );
        await tv.settle();
        elapsed += const Duration(seconds: 3);
        await tv.repo.reconcile();
        await tv.settle();
        expect(tv.downloader.paused, isEmpty);
        expect((await tv.store.get('e1'))!.status, DownloadStatus.running);
        // Still nothing 20 s on: it's quiet after all
        elapsed += const Duration(seconds: 20);
        await tv.repo.reconcile();
        await tv.settle();
        expect(tv.downloader.resumed.map((r) => r.$1), ['e1']);
      });

      test('one waiting its turn in the queue is left alone', () async {
        open(quietLimit: const Duration(seconds: 90));
        await startOne();
        tv.downloader
          ..knownStates['e1'] = DownloaderState.queued
          ..send(const DownloaderStatus('e1', DownloaderState.queued));
        await tv.settle();
        elapsed = const Duration(minutes: 27);
        await tv.repo.reconcile();
        await tv.settle();
        expect(tv.downloader.stopped, isEmpty);
        expect(tv.downloader.resumed, isEmpty);
      });

      test('but not one that got bytes just before', () async {
        open(quietLimit: const Duration(seconds: 90));
        await startOne();
        front = false;
        elapsed = const Duration(minutes: 11);
        tv.downloader.send(
          const DownloaderProgress('e1', fraction: 0.95, expectedBytes: 10000),
        );
        await tv.settle();
        elapsed += const Duration(seconds: 5);
        front = true;
        await tv.repo.reconcile();
        await tv.settle();
        expect((await tv.store.get('e1'))!.status, DownloadStatus.running);
      });
    });

    // docs/DOWNLOADS.md §13.21: Android stops a download's job when the
    // network goes, often before the app hears it: a network failure.
    test('a network failure just before the network goes waits for it, '
        'and continues when it is back', () async {
      // "Just before" is real time: the usual clock moves a minute a call
      env.repo.dispose();
      env.connectivity.close();
      env.dir.deleteSync(recursive: true);
      env = Env(clock: DateTime.now);
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await env.settle();
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          detail: 'TaskException: Task was stopped by the system',
        ),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.failed);

      env.connectivity.setOnline(false);
      await env.settle();
      final waiting = (await env.store.get(movie.id))!;
      expect(waiting.isWaitingForConnection, isTrue);
      expect(waiting.downloadedBytes, 400);

      env.connectivity.setOnline(true);
      await env.settle();
      expect(env.downloader.resumed.map((r) => r.$1), [movie.id]);
      expect(env.downloader.enqueued, hasLength(1), reason: 'not again from 0');
    });

    test('a stop by the system with the network up continues from its '
        'bytes in seconds, not a slow retry', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await env.settle();
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          detail: 'TaskException: Task was stopped by the system',
        ),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.failed);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(env.downloader.resumed.map((r) => r.$1), [movie.id]);
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
      expect(env.downloader.enqueued, hasLength(1), reason: 'not again from 0');
    });

    // docs/DOWNLOADS.md §13.28: in the background with no download running,
    // Android gives the app no network, so its fresh link can't be had;
    // the engine's run can, and refreshes the link itself.
    test('a stop by the system in the background: no fresh link from the '
        'app, so the engine continues with the link it has', () async {
      var down = false;
      final e = Env(
        routes: [
          (
            (ApiRequest r) => down && r.path.startsWith('transcoddedFiles'),
            (ApiRequest r) => offline,
          ),
        ],
      );
      addTearDown(() {
        e.repo.dispose();
        e.connectivity.close();
        e.dir.deleteSync(recursive: true);
      });
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      e.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await e.settle();
      down = true;
      e.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          detail: 'TaskException: Task was stopped by the system',
        ),
      );
      await e.settle();
      final stopped = (await e.store.get(movie.id))!;
      expect(stopped.stoppedBySystem, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await e.settle();
      expect(e.downloader.resumed, [(movie.id, null)]);
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.queued);
      expect(d.problem, isNull);
      expect(d.downloadedBytes, 400);
      expect(e.downloader.enqueued, hasLength(1), reason: 'not again from 0');
      expect(
        EventLog.instance.recent.map((l) => l.message),
        contains(contains('the engine refreshes it')),
      );
    });

    test(
      'no fresh link and nothing to continue from: fails as before',
      () async {
        var down = false;
        final e = Env(
          routes: [
            (
              (ApiRequest r) => down && r.path.startsWith('transcoddedFiles'),
              (ApiRequest r) => offline,
            ),
          ],
        );
        addTearDown(() {
          e.repo.dispose();
          e.connectivity.close();
          e.dir.deleteSync(recursive: true);
        });
        await e.start();
        await e.repo.download(movie, source: await e.source('720p'));
        e.downloader.send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.4,
            expectedBytes: 1000,
          ),
        );
        await e.settle();
        down = true;
        e.downloader.resumeAllowed = false;
        e.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            detail: 'TaskException: Task was stopped by the system',
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        await e.settle();
        final d = (await e.store.get(movie.id))!;
        expect(d.status, DownloadStatus.failed);
        expect(d.problem, DownloadProblem.network);
      },
    );

    test('a network failure while offline waits for the connection; one '
        'that cannot continue from its bytes stays failed', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await env.settle();
      // The engine can't pause it (stopping already), then it fails
      env.downloader.pauseReturns = false;
      env.connectivity.setOnline(false);
      await env.settle();
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.isWaitingForConnection, isTrue);

      // Without its resume data it would start over: failed, for the user
      await env.store.put(
        (await env.store.get(movie.id))!
            .copyWith(status: DownloadStatus.running),
      );
      env.downloader.resumeAllowed = false;
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await env.settle();
      final failed = (await env.store.get(movie.id))!;
      expect(failed.status, DownloadStatus.failed);
      expect(failed.problem, DownloadProblem.network);
    });

    test('quality gone on Retry asks instead of switching silently; switchTo starts over', () async {
      await env.start();
      await env.store.put(
        Download(
          videoId: movie.id,
          titleId: movie.id,
          title: movie.title,
          quality: '2160p', // Fixture streams_movie only has 1080p..240p.
          baseDirectory: 'root',
          directory: env.dir.path,
          fileName: 'm.mp4',
          status: DownloadStatus.failed,
          problem: DownloadProblem.network,
          totalBytes: 10000,
          downloadedBytes: 3000,
          addedAt: DateTime(2026, 11, 21),
        ),
      );

      final outcome = await env.repo.resume(movie.id);
      expect(outcome, isA<ResumeQualityGone>());
      final gone = outcome as ResumeQualityGone;
      expect(gone.previousQuality, '2160p');
      expect(gone.fallback.label, '1080p');
      // Row was NOT mutated and nothing was cancelled or enqueued yet!
      expect(env.downloader.canceled, isEmpty);
      expect(env.downloader.enqueued, isEmpty);
      expect((await env.store.get(movie.id))!.quality, '2160p');

      // User confirms switching to fallback quality.
      final confirmed = await env.repo.resume(
        movie.id,
        switchTo: gone.fallback,
      );
      expect(confirmed, isA<ResumeStarted>());
      expect((confirmed as ResumeStarted).startedOver, isTrue);
      expect(env.downloader.canceled, contains(movie.id));
      expect(env.downloader.enqueued, hasLength(1));
      final row = (await env.store.get(movie.id))!;
      expect(row.quality, '1080p');
      expect(row.downloadedBytes, 0);
      expect(row.startedOver, isTrue);
    });

    test(
      'Rule 1: re-downloading a failed title cancels old task first',
      () async {
        await env.start();
        await env.repo.download(movie, source: await env.source('720p'));
        env.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            httpCode: 404,
          ),
        );
        await env.settle();
        expect((await env.store.get(movie.id))!.status, DownloadStatus.failed);

        await env.repo.download(movie, source: await env.source('1080p'));
        expect(env.downloader.canceled, contains(movie.id));
        expect(env.downloader.enqueued, hasLength(2));
        expect((await env.store.get(movie.id))!.quality, '1080p');
      },
    );

    test('janitor sweeps stray temp files on delete and final failure', () async {
      final tempDir = Directory(p.join(env.dir.path, 'tmp'))..createSync();
      env.downloader.tempDirectories.add(tempDir.path);
      final stray = File(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}old'),
      )..writeAsBytesSync(List.filled(512, 1));

      await env.start();
      // No active downloads -> startup reconcile sweeps the stray immediately.
      expect(stray.existsSync(), isFalse);

      // Failed non-resumable download also triggers sweep.
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.resumeAllowed = false;
      final failedTemp = File(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}fail'),
      )..writeAsBytesSync(List.filled(256, 2));
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          noSpace: true,
        ),
      );
      await env.settle();
      expect(failedTemp.existsSync(), isFalse);
    });
    test('canceling a download in ranges takes its range files and its '
        'empty folder with it (T-11)', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      final job = env.downloader.enqueued.single;
      final dir = Directory(job.spot.directory)..createSync(recursive: true);
      final name = job.spot.fileName;
      final chunks = [
        for (var i = 0; i < 4; i++)
          File(p.join(dir.path, '.$name.$i.chunk${p.extension(name)}'))
            ..writeAsBytesSync(List.filled(64, i)),
      ];
      await env.repo.cancel(movie.id);
      await env.settle();
      expect(chunks.any((c) => c.existsSync()), isFalse);
      expect(dir.existsSync(), isFalse);
    });
  });

  group('D5 outside changes & D6 notifications', () {
    test(
      'reconcile detects missing finished file; redownload queues again',
      () async {
        await env.start();
        await env.repo.download(movie, source: await env.source('240p'));
        final job = env.downloader.enqueued.single;
        await env.downloader.finish(job, bytes: 100);
        await env.settle();

        final missingHistory = <Set<String>>[];
        final sub = env.repo.watchMissing().listen(missingHistory.add);
        addTearDown(sub.cancel);
        await env.settle();
        expect(missingHistory.last, isEmpty);

        // User deletes the finished video outside the app.
        File(p.join(job.spot.directory, job.spot.fileName)).deleteSync();
        await env.repo.reconcile(force: true);
        await env.settle();
        expect(missingHistory.last, contains(movie.id));
        expect(await env.repo.playable(movie.id), isNull);

        // Download again clears missing and enqueues fresh in same quality.
        final outcome = await env.repo.redownload(movie.id);
        expect(outcome, isA<ResumeStarted>());
        await env.settle();
        expect(missingHistory.last, isEmpty);
        expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
      },
    );

    test('enqueued job carries per-task notification texts', () async {
      await env.repo.start(
        DownloadNotices(
          running: 'Downloading',
          complete: 'Downloaded',
          failed: 'Download stopped',
          paused: 'Paused',
          formatSize: (b) => '${b ~/ (1024 * 1024 * 1024)} GB',
          downloadedSize: (s) => 'Downloaded · $s',
        ),
      );
      await env.repo.download(
        movie,
        source: await env.source('1080p'),
        bytes: 3 * 1024 * 1024 * 1024,
      );
      final notice = env.downloader.enqueued.single.notice!;
      expect(notice.runningTitle, 'Eve of Destruction');
      expect(notice.runningBody, contains('1080p'));
      expect(notice.runningBody, contains('3 GB'));
      expect(notice.runningBody, contains('{progress}'));
      expect(notice.runningBody, contains('{networkSpeed}'));
      expect(notice.pausedBody, 'Paused · {progress}');
      expect(notice.completeBody, contains('3 GB'));
    });

    test('completing episode 1 while episode 2 already wrote to disk and episode 3 is queued never deadlocks or deletes ep2', () async {
      await env.start();
      await env.repo.download(
        series,
        episode: ep('e1', 1, 1),
        source: const VideoSource(url: 'https://x/1', resolution: '720p'),
        bytes: 1000,
      );
      await env.repo.download(
        series,
        episode: ep('e2', 1, 2),
        source: const VideoSource(url: 'https://x/2', resolution: '720p'),
        bytes: 1000,
      );
      await env.repo.download(
        series,
        episode: ep('e3', 1, 3),
        source: const VideoSource(url: 'https://x/3', resolution: '720p'),
        bytes: 1000,
      );

      final job1 = env.downloader.enqueued[0];
      final job2 = env.downloader.enqueued[1];
      // Native engine already wrote ep2.mp4 to disk right before ep1's complete
      // event triggers janitor sweep (race condition regression test).
      final ep2Path = await env.downloader.pathOf(job2.spot);
      File(ep2Path)
        ..parent.createSync(recursive: true)
        ..writeAsBytesSync(List.filled(1000, 0));

      await env.downloader.finish(job1, bytes: 1000);
      await env.settle();
      // Janitor must NOT have deleted ep2's finished file!
      expect(File(ep2Path).existsSync(), isTrue);

      await env.downloader.finish(job2, bytes: 1000);
      await env.settle();
      await env.repo.reconcile(force: true);

      expect((await env.store.get('e1'))!.status, DownloadStatus.complete);
      expect((await env.store.get('e2'))!.status, DownloadStatus.complete);
      expect((await env.store.get('e3'))!.status, DownloadStatus.queued);
      expect(await env.repo.playable('e2'), isNotNull);
    });
  });

  group('PR #4 review fixes', () {
    const v720 = VideoSource(url: 'https://x/v.mp4', resolution: '720p');

    Future<Env> running(Env e, {String id = '3119279'}) async {
      await e.start();
      await e.repo.download(movie, source: v720, bytes: 10000);
      e.downloader.send(
        DownloaderProgress(id, fraction: 0.4, expectedBytes: 10000),
      );
      await e.settle();
      return e;
    }

    Env fresh({
      List<(bool Function(ApiRequest), Object? Function(ApiRequest))> routes =
          const [],
      Duration userPauseGrace = Duration.zero,
    }) {
      final e = Env(routes: routes, userPauseGrace: userPauseGrace);
      addTearDown(() {
        e.repo.dispose();
        e.connectivity.close();
        e.dir.deleteSync(recursive: true);
      });
      return e;
    }

    test('a pause the engine has not taken yet stays a pause: the engine '
        'running is the run it waits for, and the pause is asked again '
        '(§13.26)', () async {
      final e = await running(fresh());
      e.downloader.unconfirmedPauses.add(movie.id);
      await e.repo.pause(movie.id);
      expect(e.downloader.paused, [movie.id]);
      // The engine's parent job runs again (the system had stopped it)
      e.downloader.knownStates[movie.id] = DownloaderState.queued;
      e.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.running),
      );
      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.6,
          expectedBytes: 10000,
        ),
      );
      await e.settle();
      await e.repo.reconcile(force: true);
      final row = (await e.store.get(movie.id))!;
      expect((row.status, row.pausedByUser), (DownloadStatus.paused, true));
      expect(e.downloader.paused, [movie.id, movie.id], reason: 'asked again');

      // Taken: a later run is a resume (the notification's), as before
      e.downloader.unconfirmedPauses.clear();
      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.7,
          expectedBytes: 10000,
        ),
      );
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.running);
    });

    test('critical 4: the notification\'s Resume after an in-app pause runs '
        'again; a late event from before the stop does not', () async {
      final e = await running(fresh());
      await e.repo.pause(movie.id);
      var row = (await e.store.get(movie.id))!;
      expect(
        (row.status, row.pausedByUser, row.downloadedBytes),
        (DownloadStatus.paused, true, 4000),
      );

      // Not past the saved bytes: from before the stop.
      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.4,
          expectedBytes: 10000,
        ),
      );
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.paused);

      e.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.running),
      );
      await e.settle();
      row = (await e.store.get(movie.id))!;
      expect((row.status, row.pausedByUser), (DownloadStatus.running, false));

      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.5,
          expectedBytes: 10000,
        ),
      );
      await e.settle();
      expect((await e.store.get(movie.id))!.downloadedBytes, 5000);
    });

    test('critical 4: progress past the saved bytes resumes a user-paused '
        'row without a running event', () async {
      final e = await running(fresh());
      await e.repo.pause(movie.id);
      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.6,
          expectedBytes: 10000,
        ),
      );
      await e.settle();
      final row = (await e.store.get(movie.id))!;
      expect((row.status, row.downloadedBytes), (DownloadStatus.running, 6000));
    });

    test('moments after an in-app pause, the engine\'s last events are '
        'ignored', () async {
      final e = await running(
        fresh(userPauseGrace: const Duration(minutes: 1)),
      );
      await e.repo.pause(movie.id);
      e.downloader
        ..send(const DownloaderStatus('3119279', DownloaderState.running))
        ..send(
          const DownloaderProgress(
            '3119279',
            fraction: 0.7,
            expectedBytes: 10000,
          ),
        );
      await e.settle();
      // A reconcile while the engine catches up doesn't undo it either.
      e.downloader.knownStates[movie.id] = DownloaderState.running;
      await e.repo.reconcile(force: true);
      await e.settle();
      final row = (await e.store.get(movie.id))!;
      expect(
        (row.status, row.pausedByUser, row.downloadedBytes),
        (DownloadStatus.paused, true, 4000),
      );
    });

    test('critical 4: reconcile follows the engine for a paused row resumed '
        'outside the app', () async {
      final e = await running(fresh());
      await e.repo.pause(movie.id);
      e.downloader.knownStates[movie.id] = DownloaderState.running;
      await e.repo.reconcile(force: true);
      final row = (await e.store.get(movie.id))!;
      expect((row.status, row.pausedByUser), (DownloadStatus.running, false));
    });

    test('critical 4: the notification\'s Cancel removes the download and '
        'its subtitles', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      final job = env.downloader.enqueued.single;
      final subs = (await env.store.get(movie.id))!.subtitles;
      expect(subs, isNotEmpty);
      env.downloader.knownStates.remove(movie.id);
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.canceled),
      );
      await env.settle();
      expect(await env.store.get(movie.id), isNull);
      for (final s in subs) {
        expect(
          File(p.join(job.spot.directory, s.fileName)).existsSync(),
          isFalse,
        );
      }
    });

    test('the app\'s own cancels never remove the row', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      // Pausing in the holding queue stops the engine task.
      env.downloader.pauseReturns = false;
      await env.repo.pause(movie.id);
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.canceled),
      );
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.paused);

      // A canceled while the engine still has the task (a new attempt).
      await env.store.put(
        (await env.store.get(movie.id))!
            .copyWith(status: DownloadStatus.queued),
      );
      env.downloader.knownStates[movie.id] = DownloaderState.queued;
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.canceled),
      );
      await env.settle();
      expect(await env.store.get(movie.id), isNotNull);
    });

    test('critical 3: "Waiting for connection" survives a reconcile with the '
        'engine paused, then resumes when the network is back', () async {
      final e = await running(fresh());
      e.connectivity.setOnline(false);
      await e.settle();
      expect((await e.store.get(movie.id))!.isWaitingForConnection, isTrue);
      expect(e.downloader.knownStates[movie.id], DownloaderState.paused);

      await e.repo.reconcile(force: true);
      await e.settle();
      expect((await e.store.get(movie.id))!.isWaitingForConnection, isTrue);

      e.connectivity.setOnline(true);
      await e.settle();
      expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
      // The resume carries the per-task notification again.
      expect(
        e.downloader.resumeNotices[movie.id]?.runningBody,
        contains('720p'),
      );
      expect((await e.store.get(movie.id))!.status, DownloadStatus.queued);
    });

    test('high 5: offline leaves queued downloads to the engine, and a running '
        'one it could not pause as it is', () async {
      await env.start();
      await env.repo.download(
        series,
        episode: ep('e1', 1, 1),
        source: v720,
        bytes: 10000,
      );
      await env.repo.download(
        series,
        episode: ep('e2', 1, 2),
        source: v720,
        bytes: 10000,
      );
      env.downloader.send(
        const DownloaderProgress('e2', fraction: 0.3, expectedBytes: 10000),
      );
      await env.settle();
      env.downloader.pauseable['e2'] = false;

      env.connectivity.setOnline(false);
      await env.settle();
      expect((await env.store.get('e1'))!.status, DownloadStatus.queued);
      expect((await env.store.get('e2'))!.status, DownloadStatus.running);
      expect(env.downloader.canceled, isEmpty);
    });

    test('high 5: network back but no fresh URL yet: stays waiting and asks '
        'again', () async {
      var down = false;
      final e = fresh(
        routes: [
          (
            (ApiRequest r) => down && r.path.startsWith('transcoddedFiles'),
            (ApiRequest r) => offline,
          ),
        ],
      );
      await running(e);
      e.connectivity.setOnline(false);
      await e.settle();
      down = true;
      e.connectivity.setOnline(true);
      await e.settle();
      final row = (await e.store.get(movie.id))!;
      expect(row.isWaitingForConnection, isTrue);
      expect(row.problem, isNull);

      down = false;
      await Future<void>.delayed(const Duration(milliseconds: 80));
      await e.settle();
      expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
      expect((await e.store.get(movie.id))!.status, DownloadStatus.queued);
    });

    // docs/DOWNLOADS.md §13.23, fault 4: the CDN down with the network up.
    test('no bytes with the CDN down: waits, tries again after its tries ran '
        'out, and continues when the CDN is back', () async {
      var down = false;
      final e = Env(
        routes: [
          (
            (ApiRequest r) => down && r.path.startsWith('transcoddedFiles'),
            (ApiRequest r) => offline,
          ),
        ],
        userPauseGrace: Duration.zero,
        quietLimit: const Duration(milliseconds: 120),
        slowRetryDelays: const [Duration(milliseconds: 300)],
      );
      addTearDown(() {
        e.repo.dispose();
        e.connectivity.close();
        e.dir.deleteSync(recursive: true);
      });
      down = true;
      await running(e);
      // Quiet: paused, its resume fails 5 times (10 ms to 160 ms apart).
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect((await e.store.get(movie.id))!.isWaitingForConnection, isTrue);
      expect(e.downloader.resumed, isEmpty);
      expect(
        EventLog.instance.recent.map((l) => l.message),
        contains(contains('still no fresh URL after 5 tries: waiting')),
      );
      down = false;
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await e.settle();
      expect(
        EventLog.instance.recent.map((l) => l.message),
        contains(contains('waiting with the network up -> resuming')),
      );
      expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
    });

    test('high 6: a season\'s episodes each carry their size', () async {
      await env.start();
      await env.repo.downloadEpisodes(series, [
        ep('e1', 1, 1),
        ep('e2', 1, 2),
      ], 720);
      for (final id in ['e1', 'e2']) {
        expect((await env.store.get(id))!.totalBytes, 3000000000);
      }
    });

    test('high 7: reconcile never completes a file of unknown size', () async {
      await env.start();
      Download row(String id, int? total) => Download(
        videoId: id,
        titleId: id,
        title: const LocalizedText(en: 'X'),
        quality: '720p',
        baseDirectory: 'root',
        directory: env.dir.path,
        fileName: '$id.mp4',
        status: DownloadStatus.running,
        totalBytes: total,
        addedAt: DateTime(2026, 11, 22),
      );
      for (final id in ['unknown', 'exact']) {
        File(p.join(env.dir.path, '$id.mp4'))
            .writeAsBytesSync(List.filled(100, 1));
      }
      await env.store.put(row('unknown', null));
      await env.store.put(row('exact', 100));
      await env.repo.reconcile(force: true);
      // The file is checked first (F2), then counts as finished.
      await env.settle();
      expect(
        (await env.store.get('unknown'))!.status,
        isNot(DownloadStatus.complete),
      );
      expect((await env.store.get('exact'))!.status, DownloadStatus.complete);
    });

    test(
      'high 8: Download again asks when the quality is gone and keeps the '
      'row; the pick renames the file and subtitles and takes the new size',
      () async {
        await env.start();
        final dir = p.join(env.dir.path, 'Eve of Destruction (1991)');
        final sub = File(p.join(dir, 'Eve 2160p.ar.srt'))
          ..createSync(recursive: true)
          ..writeAsStringSync(srt);
        final done = Download(
          videoId: movie.id,
          titleId: movie.id,
          title: movie.title,
          quality: '2160p',
          baseDirectory: 'root',
          directory: dir,
          fileName: 'Eve 2160p.mp4',
          subtitles: const [
            DownloadedSubtitle(
              language: 'ar',
              fileName: 'Eve 2160p.ar.srt',
              format: 'srt',
            ),
          ],
          status: DownloadStatus.complete,
          totalBytes: 9,
          downloadedBytes: 9,
          addedAt: DateTime(2026, 11, 21),
        );
        await env.store.put(done);

        final outcome = await env.repo.redownload(movie.id);
        expect(outcome, isA<ResumeQualityGone>());
        expect(
          (await env.store.get(movie.id))!.status,
          DownloadStatus.complete,
        );
        expect(env.downloader.enqueued, isEmpty);

        final started = await env.repo.redownload(
          movie.id,
          switchTo: (outcome as ResumeQualityGone).fallback,
        );
        expect(started, isA<ResumeStarted>());
        expect((started as ResumeStarted).startedOver, isFalse);
        final row = (await env.store.get(movie.id))!;
        expect(row.status, DownloadStatus.queued);
        expect(row.quality, '1080p');
        expect(row.fileName, 'Eve 1080p.mp4');
        expect(row.totalBytes, 3000000000);
        expect(row.startedOver, isFalse);
        expect(row.subtitles.single.fileName, 'Eve 1080p.ar.srt');
        expect(sub.existsSync(), isFalse);
        expect(File(p.join(dir, 'Eve 1080p.ar.srt')).existsSync(), isTrue);
        expect(env.downloader.enqueued.single.spot.fileName, 'Eve 1080p.mp4');
      },
    );

    test(
      'high 8: Download again saves removed subtitles again at once',
      () async {
        await env.start();
        await env.repo.download(movie, source: await env.source('240p'));
        final job = env.downloader.enqueued.single;
        await env.downloader.finish(job, bytes: 100);
        await env.settle();
        final d = (await env.store.get(movie.id))!;
        for (final name in [
          d.fileName,
          for (final s in d.subtitles) s.fileName,
        ]) {
          File(p.join(job.spot.directory, name)).deleteSync();
        }
        await env.repo.reconcile(force: true);

        await env.repo.redownload(movie.id);
        final row = (await env.store.get(movie.id))!;
        expect(row.status, DownloadStatus.queued);
        expect(row.startedOver, isFalse);
        for (final s in row.subtitles) {
          expect(
            File(p.join(job.spot.directory, s.fileName)).existsSync(),
            isTrue,
          );
        }
      },
    );

    test('high 8: a Retry that must start over removes the old temp file '
        'before enqueueing', () async {
      final tempDir = Directory(p.join(env.dir.path, 'tmp'))..createSync();
      env.downloader.tempDirectories.add(tempDir.path);
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      final stale = File(
        p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}old'),
      )..writeAsBytesSync(List.filled(64, 1));
      env.downloader.resumeAllowed = false;
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          connectionError: true,
        ),
      );
      await env.settle();
      // (The failed row has no resume data: the sweep after the failure
      // already removed it; a new one appears as the engine retries.)
      stale.writeAsBytesSync(List.filled(64, 1));
      await env.repo.resume(movie.id);
      expect(stale.existsSync(), isFalse);
      expect(env.downloader.enqueued, hasLength(2));
    });

    test('Android 7-9: a download asks for shared storage first', () async {
      await env.start();
      await env.repo.download(movie, source: v720);
      expect(env.downloader.storageAsks, 1);
    });
  });

  group('slow connections and huge files', () {
    const v720 = VideoSource(url: 'https://x/v.mp4', resolution: '720p');

    test('a passing failure continues by itself later, from its partial '
        'file; one that cannot pass does not', () {
      fakeAsync((async) {
        final e = Env(
          routes: [
            FakeApiClient.path('translationFiles/', const <String, Object?>{}),
          ],
          clock: () => async.getClock(DateTime(2026, 11, 22, 12)).now(),
          elapsed: () => async.elapsed,
        );
        addTearDown(() {
          e.repo.dispose();
          e.dir.deleteSync(recursive: true);
        });
        e.start();
        async.flushMicrotasks();
        e.repo.download(movie, source: v720, bytes: 10000);
        e.repo.download(
          series,
          episode: ep('e1', 1, 1),
          source: v720,
          bytes: 10000,
        );
        async.flushMicrotasks();
        e.downloader
          ..send(
            const DownloaderProgress(
              '3119279',
              fraction: 0.5,
              expectedBytes: 10000,
            ),
          )
          ..send(
            const DownloaderStatus(
              '3119279',
              DownloaderState.failed,
              connectionError: true,
            ),
          )
          ..send(
            const DownloaderStatus('e1', DownloaderState.failed, noSpace: true),
          );
        async.flushMicrotasks();
        Download? row;
        e.store.get(movie.id).then((v) => row = v);
        async.flushMicrotasks();
        expect(row!.status, DownloadStatus.failed);

        async.elapse(const Duration(minutes: 2, seconds: 1));
        e.store.get(movie.id).then((v) => row = v);
        async.flushMicrotasks();
        expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
        expect(row!.status, DownloadStatus.queued);
        expect(row!.downloadedBytes, 5000);

        async.elapse(const Duration(hours: 1));
        e.store.get('e1').then((v) => row = v);
        async.flushMicrotasks();
        expect(row!.status, DownloadStatus.failed);
        expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
      });
    });

    test('the app coming to the front continues failed downloads that can '
        'continue; one that could only start over waits for Retry', () async {
      await env.start();
      await env.repo.download(movie, source: v720, bytes: 10000);
      await env.repo.download(
        series,
        episode: ep('e1', 1, 1),
        source: v720,
        bytes: 10000,
      );
      for (final id in ['3119279', 'e1']) {
        env.downloader.send(
          DownloaderProgress(id, fraction: 0.3, expectedBytes: 10000),
        );
      }
      await env.settle();
      env.downloader.resumable['e1'] = false;
      for (final id in ['3119279', 'e1']) {
        env.downloader.knownStates[id] = DownloaderState.failed;
        env.downloader.send(
          DownloaderStatus(id, DownloaderState.failed, connectionError: true),
        );
      }
      await env.settle();

      await env.repo.reconcile(force: true);
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
      final e1 = (await env.store.get('e1'))!;
      expect((e1.status, e1.downloadedBytes), (DownloadStatus.failed, 3000));
      expect(env.downloader.resumed.map((r) => r.$1), [movie.id]);
    });

    test(
      'the network coming back continues downloads that failed on it',
      () async {
        await env.start();
        await env.repo.download(movie, source: v720, bytes: 10000);
        env.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            connectionError: true,
          ),
        );
        await env.settle();
        env.connectivity.setOnline(false);
        await env.settle();
        expect((await env.store.get(movie.id))!.status, DownloadStatus.failed);
        env.connectivity.setOnline(true);
        await env.settle();
        expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
      },
    );

    test('a job carries its quality, so the engine can refresh its URL in '
        'the same one', () async {
      await env.start();
      await env.repo.download(movie, source: v720);
      expect(env.downloader.enqueued.single.quality, '720p');
    });

    test(
      'the sweep protects the partial file the engine can continue from',
      () async {
        final tempDir = Directory(p.join(env.dir.path, 'tmp'))..createSync();
        env.downloader.tempDirectories.add(tempDir.path);
        await env.start();
        await env.repo.download(movie, source: v720);
        final kept = File(
          p.join(tempDir.path, '${DownloadsJanitor.tempFilePrefix}kept'),
        )..writeAsBytesSync(List.filled(64, 1));
        env.downloader
          ..resumeAllowed = false
          ..protectedFiles[movie.id] = kept.path;
        env.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            noSpace: true,
          ),
        );
        await env.settle();
        expect(kept.existsSync(), isTrue);

        // Once the download is gone, so is its protection.
        env.downloader.protectedFiles.clear();
        await env.repo.delete(movie.id);
        expect(kept.existsSync(), isFalse);
      },
    );
  });

  // Engine events and the user's controls wait their turn in one queue. A
  // slow network or a permission dialog must never be what they wait on:
  // on a weak connection Pause and Delete would hang for minutes.
  // docs/OFFLINE.md §4.8
  group('Cinemana out of reach', () {
    const v720 = VideoSource(url: 'https://x/v.mp4', resolution: '720p');
    const failure = DownloaderStatus(
      '3119279',
      DownloaderState.failed,
      connectionError: true,
    );

    /// A movie half downloaded, on a network the test controls.
    void away(
      void Function(
        FakeAsync async,
        Env e,
        FakeReachability reach,
        Download Function() row,
      )
      body, {
      bool Function()? inFront,
      Duration? quietLimit,
    }) => fakeAsync((async) {
      final reach = FakeReachability();
      final e = Env(
        routes: [
          FakeApiClient.path('translationFiles/', const <String, Object?>{}),
          (
            (r) => !reach.world,
            (_) => const ApiException(ApiErrorKind.timeout, connecting: true),
          ),
        ],
        clock: () => async.getClock(DateTime(2026, 12, 13, 12)).now(),
        elapsed: () => async.elapsed,
        reach: reach,
        inFront: inFront,
        quietLimit: quietLimit,
      );
      reach.start();
      e.start();
      async.flushMicrotasks();
      e.repo.download(movie, source: v720, bytes: 10000);
      async.flushMicrotasks();
      e.downloader.send(
        const DownloaderProgress(
          '3119279',
          fraction: 0.5,
          expectedBytes: 10000,
        ),
      );
      async.flushMicrotasks();
      body(async, e, reach, () {
        late Download row;
        e.store.get(movie.id).then((d) => row = d!);
        async.flushMicrotasks();
        return row;
      });
      e.repo.dispose();
      reach.dispose();
      e.dir.deleteSync(recursive: true);
    });

    test('a running download is left alone; its failure waits, however long, '
        'and Cinemana\'s return resumes it', () {
      away((async, e, reach, row) {
        reach.lose();
        async.elapse(const Duration(seconds: 10));
        expect(reach.value.isAway, isTrue);
        expect(row().status, DownloadStatus.running);
        expect(e.downloader.paused, isEmpty);

        e.downloader.send(failure);
        async.flushMicrotasks();
        expect(row().isWaitingForConnection, isTrue);
        expect(row().downloadedBytes, 5000);

        // Far past the 12 tries a failure has
        async.elapse(const Duration(hours: 12));
        expect(row().isWaitingForConnection, isTrue);
        expect(e.downloader.resumed, isEmpty);

        reach.comeBack();
        async.elapse(const Duration(seconds: 1));
        expect(e.downloader.resumed.map((r) => r.$1), [movie.id]);
        expect(row().status, DownloadStatus.queued);
      });
    });

    test('a failure just before it is known waits too', () {
      away((async, e, reach, row) {
        // Nothing said the network changed: the failure makes it look
        reach.answers = false;
        e.downloader.send(failure);
        async.flushMicrotasks();
        expect(row().status, DownloadStatus.failed);
        async.elapse(const Duration(seconds: 5));
        expect(reach.value.isAway, isTrue);
        expect(row().isWaitingForConnection, isTrue);
      });
    });

    test('gone silent with nothing else asking: the quiet watch finds out, '
        'and its return is heard', () {
      away((async, e, reach, row) {
        reach.answers = false;
        async.elapse(const Duration(seconds: 80));
        expect(reach.value.isAway, isFalse);
        async.elapse(const Duration(minutes: 2));
        expect(reach.value.isAway, isTrue);
        expect(row().isWaitingForConnection, isTrue);

        final tries = e.downloader.resumed.length;
        reach.answers = true;
        async.elapse(const Duration(seconds: 61));
        expect(e.downloader.resumed, hasLength(tries + 1));
        expect(row().status, DownloadStatus.queued);
      }, quietLimit: const Duration(seconds: 90));
    });

    // Seen on the TV: the system killed the run, the engine's record still
    // said running, and the row said so too instead of waiting.
    test("the engine's old record doesn't turn waiting back into "
        'running', () {
      away((async, e, reach, row) {
        reach.lose();
        async.elapse(const Duration(seconds: 5));
        e.downloader.send(failure);
        async.flushMicrotasks();
        e.downloader.knownStates[movie.id] = DownloaderState.running;
        e.downloader.recordsOnly.add(movie.id);
        e.repo.reconcile(force: true);
        async.elapse(const Duration(seconds: 1));
        expect(row().isWaitingForConnection, isTrue);

        // One it does run is running
        e.downloader.recordsOnly.clear();
        e.repo.reconcile(force: true);
        async.elapse(const Duration(seconds: 1));
        expect(row().status, DownloadStatus.running);
      });
    });

    test('only this download failed: a failure, as before', () {
      away((async, e, reach, row) {
        e.downloader.send(failure);
        async.elapse(const Duration(seconds: 10));
        expect(reach.value.isAway, isFalse);
        expect(row().status, DownloadStatus.failed);
        async.elapse(const Duration(minutes: 2));
        expect(row().status, DownloadStatus.queued);
      });
    });

    test('its return continues what failed before, and leaves the user\'s '
        'own pause', () {
      away((async, e, reach, row) {
        e.repo.download(
          series,
          episode: ep('e1', 1, 1),
          source: v720,
          bytes: 10000,
        );
        async.flushMicrotasks();
        e.repo.pause('e1');
        e.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            httpCode: 401,
          ),
        );
        async.flushMicrotasks();
        reach.lose();
        async.elapse(const Duration(seconds: 10));
        reach.comeBack();
        async.elapse(const Duration(seconds: 1));
        expect(row().status, DownloadStatus.queued);
        Download? e1;
        e.store.get('e1').then((d) => e1 = d);
        async.flushMicrotasks();
        expect(e1!.pausedByUser, isTrue);
      });
    });

    test('another network continues what failed, once Cinemana answers', () {
      away((async, e, reach, row) {
        e.downloader.send(failure);
        async.elapse(const Duration(seconds: 5));
        expect(row().status, DownloadStatus.failed);
        reach.system(online: true, id: 'another');
        async.elapse(const Duration(seconds: 1));
        expect(row().status, DownloadStatus.queued);
      });
    });

    test('Resume waits at once, and looks all the same', () {
      away((async, e, reach, row) {
        e.repo.pause(movie.id);
        async.flushMicrotasks();
        expect(row().pausedByUser, isTrue);
        reach.lose();
        async.elapse(const Duration(seconds: 5));
        ResumeOutcome? outcome;
        e.repo.resume(movie.id).then((o) => outcome = o);
        async.flushMicrotasks();
        expect(outcome, isA<ResumeFailed>());
        expect(row().isWaitingForConnection, isTrue);

        // It answers after all, before the app has noticed
        reach.answers = true;
        async.elapse(const Duration(minutes: 3));
        expect(row().status, DownloadStatus.queued);
      });
    });

    // docs/DOWNLOADS.md §13.28: behind, Android gives the app no network
    // while the engine's runs have it.
    test('behind, what the app last knew does not count', () {
      var inFront = true;
      away(inFront: () => inFront, (async, e, reach, row) {
        reach.lose();
        async.elapse(const Duration(seconds: 5));
        inFront = false;
        e.downloader.send(failure);
        async.flushMicrotasks();
        expect(row().status, DownloadStatus.failed);
        // The engine continues with the link it has
        async.elapse(const Duration(minutes: 2, seconds: 1));
        expect(e.downloader.resumed.map((r) => r.$2), [null]);
      });
    });
  });

  // docs/OFFLINE.md §4.8
  group('posters', () {
    late FakeReachability reach;
    late Env e;
    List<String> saved() => [
      if (e.posterDir.existsSync())
        for (final f in e.posterDir.listSync()) p.basename(f.path),
    ];
    Env make({Object? poster = 'picture'}) {
      reach = FakeReachability();
      return e = Env(
        routes: [FakeApiClient.path('https://img/', poster)],
        reach: reach,
        posters: true,
      );
    }

    tearDown(() {
      e.repo.dispose();
      e.connectivity.close();
      reach.dispose();
      e.dir.deleteSync(recursive: true);
    });

    test('saved with the download, outside its folder, and gone with '
        'it', () async {
      make();
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      await e.settle();
      final file = (await e.posters.find('https://img/p.jpg'))!;
      expect(file.readAsStringSync(), 'picture');
      expect(p.dirname(file.path), e.posterDir.path);
      expect(saved(), hasLength(1));

      await e.repo.delete(movie.id);
      expect(saved(), isEmpty);
    });

    test('a download from before gets its own once Cinemana answers', () async {
      make();
      await e.store.put(
        Download(
          videoId: 'old',
          titleId: 'old',
          title: const LocalizedText(en: 'Old'),
          posterUrl: 'https://img/old.jpg',
          quality: '720p',
          baseDirectory: 'root',
          directory: e.dir.path,
          fileName: 'old.mp4',
          status: DownloadStatus.complete,
          addedAt: DateTime(2026),
        ),
      );
      await e.start();
      await e.settle();
      expect(saved(), isEmpty);
      reach.start();
      await e.settle();
      expect(await e.posters.find('https://img/old.jpg'), isNotNull);
    });

    test('one that is not there is asked for once, and leaves '
        'nothing', () async {
      make(poster: const ApiException(ApiErrorKind.http, statusCode: 404));
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      await e.settle();
      await e.repo.savePosters();
      expect(
        e.api.requests.where((r) => r.path.startsWith('https://img/')),
        hasLength(1),
      );
      expect(saved(), isEmpty);
      expect((await e.store.get(movie.id))!.status, DownloadStatus.queued);
    });
  });

  group('the network never holds up the queue', () {
    late Completer<void> net;
    var hang = false;

    /// [env] with every request matching [what] held until [net] completes.
    void hangOn(bool Function(ApiRequest) what) {
      env.repo.dispose();
      env.connectivity.close();
      env.dir.deleteSync(recursive: true);
      net = Completer<void>();
      hang = false;
      env = Env(
        routes: [
          (
            (r) => hang && what(r) && !r.path.startsWith('size:'),
            (r) async {
              await net.future;
              // Then answered as usual.
              hang = false;
              return fixtureApi().fetch(r);
            },
          ),
          FakeApiClient.path('size:', (ApiRequest r) async {
            if (hang && what(r)) await net.future;
            return 3000000000;
          }),
        ],
      );
    }

    /// The episode `e1`, running at 40%.
    Future<void> runningEpisode() async {
      await env.repo.download(
        series,
        episode: ep('e1', 1, 1),
        source: const VideoSource(url: 'https://x', resolution: '1080p'),
      );
      env.downloader.send(
        const DownloaderProgress('e1', fraction: 0.4, expectedBytes: 1000),
      );
      await env.settle();
      expect((await env.store.get('e1'))!.status, DownloadStatus.running);
    }

    /// Pauses `e1` and checks that it happened at once.
    Future<void> pauseIsPrompt() async {
      await env.repo.pause('e1').timeout(const Duration(seconds: 2));
      final e1 = (await env.store.get('e1'))!;
      expect(e1.status, DownloadStatus.paused);
      expect(e1.downloadedBytes, 400);
    }

    test('a Resume waiting for a fresh link', () async {
      hangOn((r) => r.path.startsWith('transcoddedFiles/id/3119279'));
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await env.settle();
      await runningEpisode();

      hang = true;
      final resuming = env.repo.resume(movie.id);
      await env.settle();
      await pauseIsPrompt();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.failed);

      net.complete();
      expect(await resuming, isA<ResumeStarted>());
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
      expect(env.downloader.resumed.single.$1, movie.id);
    });

    test('a new download fetching its subtitles: the video starts first, '
        'the subtitles join it', () async {
      hangOn((r) => r.path.startsWith('translationFiles/id/3119279'));
      await env.start();
      await runningEpisode();
      final source = await env.source('720p');

      hang = true;
      final adding = env.repo.download(movie, source: source);
      await env.settle();
      await pauseIsPrompt();
      expect(env.downloader.enqueued.map((j) => j.taskId), contains(movie.id));

      net.complete();
      await adding;
      final d = (await env.store.get(movie.id))!;
      expect(d.subtitles.map((s) => s.language), ['ar', 'en']);
      final dir = p.dirname(await env.repo.filePath(d));
      for (final s in d.subtitles) {
        expect(File(p.join(dir, s.fileName)).existsSync(), isTrue);
      }
    });

    test('subtitles that arrive after their download was deleted are '
        'deleted too, with the folder they made', () async {
      hangOn((r) => r.path.startsWith('translationFiles/id/3119279'));
      await env.start();
      final source = await env.source('720p');
      hang = true;
      final adding = env.repo.download(movie, source: source);
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      final dir = p.dirname(await env.repo.filePath(d));
      await env.repo.delete(movie.id).timeout(const Duration(seconds: 2));

      net.complete();
      await adding;
      expect(await env.store.get(movie.id), isNull);
      expect(Directory(dir).existsSync(), isFalse, reason: 'nothing left');
    });

    test('a quality switch waiting for the new size', () async {
      hangOn((r) => r.path.startsWith('size:'));
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await env.settle();
      await runningEpisode();
      final to = await env.source('480p');

      hang = true;
      final switching = env.repo.resume(movie.id, switchTo: to);
      await env.settle();
      await pauseIsPrompt();

      net.complete();
      expect(await switching, isA<ResumeStarted>());
      final d = (await env.store.get(movie.id))!;
      expect((d.quality, d.totalBytes), ('480p', 3000000000));
    });

    test('the notification permission dialog', () async {
      hangOn((_) => false);
      await env.start();
      await runningEpisode();
      final source = await env.source('720p');

      final dialog = env.downloader.notifyDialog = Completer<void>();
      final adding = env.repo.download(movie, source: source);
      await env.settle();
      await pauseIsPrompt();

      dialog.complete();
      await adding;
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
    });

    test('a re-download of a removed file waiting for a fresh link', () async {
      hangOn((r) => r.path.startsWith('transcoddedFiles/id/3119279'));
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      await env.downloader.finish(env.downloader.enqueued.last);
      await env.settle();
      final done = (await env.store.get(movie.id))!;
      expect(done.status, DownloadStatus.complete);
      File(await env.repo.filePath(done)).deleteSync();
      await runningEpisode();

      hang = true;
      final again = env.repo.redownload(movie.id);
      await env.settle();
      await pauseIsPrompt();

      net.complete();
      expect(await again, isA<ResumeStarted>());
      expect((await env.store.get(movie.id))!.status, DownloadStatus.queued);
    });

    test('two Resumes at once start the download once', () async {
      hangOn((r) => r.path.startsWith('transcoddedFiles/id/3119279'));
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await env.settle();

      hang = true;
      final first = env.repo.resume(movie.id);
      final second = env.repo.resume(movie.id);
      await env.settle();
      net.complete();
      expect(await first, isA<ResumeStarted>());
      expect(await second, isA<ResumeStarted>());
      expect(env.downloader.resumed, hasLength(1));
    });

    test('a Pause while an automatic retry fetches its link wins', () async {
      hangOn((r) => r.path.startsWith('transcoddedFiles/id/3119279'));
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      env.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.5, expectedBytes: 1000),
      );
      await env.settle();

      hang = true;
      // An expired link: retried by itself with a fresh one.
      env.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 403,
        ),
      );
      await env.settle();
      await env.repo.pause(movie.id).timeout(const Duration(seconds: 2));

      net.complete();
      await env.settle();
      await env.settle();
      final d = (await env.store.get(movie.id))!;
      expect((d.status, d.pausedByUser), (DownloadStatus.paused, true));
      expect(env.downloader.resumed, isEmpty);
    });
  });

  // docs/DOWNLOADS.md §13.2 rules 13 and 14: every download starts from the
  // node that serves its file, with its ETag as If-Match.
  group('F1: nodes, If-Match and files that changed', () {
    const etag = '"0f15c4ad66dd65211872bad0ba44f937"';
    const newEtag = '"3bf6f0c0c360c2a8331202cb1d08cad8-2"';

    /// A node URL with the same path and query as the front's [url].
    String at(String url, String node) => onNode(url, node);

    /// A CDN where each probe gets [answer] (of the URL and If-Match).
    Env cdn(
      StreamProbe Function(String url, String? ifMatch) answer, {
      Duration serverRetryBaseDelay = const Duration(seconds: 2),
    }) => Env(
      serverRetryBaseDelay: serverRetryBaseDelay,
      routes: [
        FakeApiClient.path(
          'probe:',
          (ApiRequest r) => answer(
            r.path.substring('probe:'.length),
            r.query['ifMatch'] as String?,
          ),
        ),
      ],
    );

    Future<void> drop(Env e) async {
      e.repo.dispose();
      e.connectivity.close();
      e.dir.deleteSync(recursive: true);
    }

    test('a new download comes from the node that serves it, with If-Match, '
        'its size and ETag saved', () async {
      final e = cdn(
        (url, _) => ProbeServed(
          url: at(url, 'cndw1.shabakaty.com'),
          size: 155710174,
          etag: etag,
          tried: const ['https://cndw2.shabakaty.com'],
        ),
      );
      addTearDown(() => drop(e));
      await e.start();
      final source = await e.source('720p');
      await e.repo.download(movie, source: source);
      final job = e.downloader.enqueued.single;
      expect(Uri.parse(job.url).host, 'cndw1.shabakaty.com');
      expect(Uri.parse(job.url).query, Uri.parse(source.url).query);
      expect(job.headers['If-Match'], etag);
      expect(job.headers['Range'], 'bytes=0-');
      final d = (await e.store.get(movie.id))!;
      expect((d.etag, d.totalBytes), (etag, 155710174));
      final log = EventLog.instance.recent.map((x) => x.message).join('\n');
      expect(log, contains('node=cndw1.shabakaty.com (503 at cndw2'));
      expect(log, isNot(contains('Signature')));
      expect(e.api.probes.single.$2, isNull, reason: 'no ETag yet');
    });

    test('without a probe (offline), the front\'s URL and no If-Match, as '
        'before', () async {
      await env.start();
      final source = await env.source('720p');
      await env.repo.download(movie, source: source);
      final job = env.downloader.enqueued.single;
      expect(job.url, source.url);
      expect(job.headers.containsKey('If-Match'), isFalse);
      expect((await env.store.get(movie.id))!.etag, isNull);
    });

    test('a file no node serves fails at once: not available, nothing '
        'queued, nothing retried', () async {
      final e = cdn((_, _) => const ProbeGone());
      addTearDown(() => drop(e));
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      await e.settle();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.failed);
      expect(d.problem, DownloadProblem.unavailable);
      expect(e.downloader.enqueued, isEmpty);
      expect(
        DownloadsRepository.passingProblems,
        isNot(contains(DownloadProblem.unavailable)),
        reason: 'never continued by itself',
      );
    });

    test('Resume asks with the saved ETag and continues from the node that '
        'serves it now', () async {
      final e = cdn(
        (url, ifMatch) => ProbeServed(
          url: at(
            url,
            ifMatch == null ? 'cndw2.shabakaty.com' : 'cndw3.shabakaty.com',
          ),
          size: 1000,
          etag: etag,
        ),
      );
      addTearDown(() => drop(e));
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      e.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.4, expectedBytes: 1000),
      );
      await e.settle();
      e.downloader.send(
        const DownloaderStatus('3119279', DownloaderState.failed),
      );
      await e.settle();
      await e.repo.resume(movie.id);
      expect(e.api.probes.last.$2, etag);
      final (id, url) = e.downloader.resumed.single;
      expect(id, movie.id);
      expect(Uri.parse(url!).host, 'cndw3.shabakaty.com');
      final d = (await e.store.get(movie.id))!;
      expect((d.downloadedBytes, d.startedOver, d.etag), (400, false, etag));
    });

    test('Resume finds the file changed (412): starts over at once with the '
        'new file, and says so', () async {
      final e = cdn(
        (url, ifMatch) => ifMatch == etag
            ? const ProbeChanged()
            : ProbeServed(
                url: at(url, 'cndw5.shabakaty.com'),
                size: 2000,
                etag: newEtag,
              ),
      );
      addTearDown(() => drop(e));
      await e.start();
      await e.store.put(
        Download(
          videoId: movie.id,
          titleId: movie.id,
          title: movie.title,
          quality: '720p',
          baseDirectory: 'root',
          directory: e.dir.path,
          fileName: 'Eve of Destruction 720p.mp4',
          status: DownloadStatus.failed,
          problem: DownloadProblem.network,
          totalBytes: 1000,
          downloadedBytes: 400,
          etag: etag,
          addedAt: DateTime(2026, 12, 8),
        ),
      );
      final outcome = await e.repo.resume(movie.id);
      expect(outcome, isA<ResumeStarted>());
      expect((outcome as ResumeStarted).startedOver, isTrue);
      expect(e.downloader.resumed, isEmpty, reason: 'never glued on');
      expect(e.downloader.canceled, contains(movie.id));
      final job = e.downloader.enqueued.single;
      expect(job.headers['If-Match'], newEtag);
      expect(Uri.parse(job.url).host, 'cndw5.shabakaty.com');
      final d = (await e.store.get(movie.id))!;
      expect(
        (d.downloadedBytes, d.startedOver, d.etag, d.totalBytes),
        (0, true, newEtag, 2000),
      );
    });

    test('the engine gets 412 mid-download: starts over once with the new '
        'file; a second 412 fails', () async {
      var current = etag;
      final e = cdn(
        (url, ifMatch) => ifMatch != null && ifMatch != current
            ? const ProbeChanged()
            : ProbeServed(
                url: at(url, 'cndw4.shabakaty.com'),
                size: 900,
                etag: current,
              ),
      );
      addTearDown(() => drop(e));
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      e.downloader.send(
        const DownloaderProgress('3119279', fraction: 0.5, expectedBytes: 900),
      );
      await e.settle();
      current = newEtag; // The file changes on the server.
      e.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 412,
          detail: 'Precondition Failed',
        ),
      );
      await e.settle();
      expect(e.downloader.enqueued, hasLength(2));
      expect(e.downloader.enqueued.last.headers['If-Match'], newEtag);
      expect(e.downloader.resumed, isEmpty);
      var d = (await e.store.get(movie.id))!;
      expect(
        (d.status, d.startedOver, d.etag, d.downloadedBytes),
        (DownloadStatus.queued, true, newEtag, 0),
      );

      e.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 412,
        ),
      );
      await e.settle();
      d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.failed);
      expect(e.downloader.enqueued, hasLength(2));
    });

    test(
      'the engine gets 503 from its node: continues from another node',
      () async {
        var down = <String>{};
        final e = cdn(
          (url, _) => ProbeServed(
            url: at(
              url,
              down.contains('cndw2.shabakaty.com')
                  ? 'cndw1.shabakaty.com'
                  : 'cndw2.shabakaty.com',
            ),
            size: 900,
            etag: etag,
            tried: [
              if (down.contains('cndw2.shabakaty.com'))
                'https://cndw2.shabakaty.com',
            ],
          ),
          serverRetryBaseDelay: Duration.zero,
        );
        addTearDown(() => drop(e));
        await e.start();
        await e.repo.download(movie, source: await e.source('720p'));
        expect(
          Uri.parse(e.downloader.enqueued.single.url).host,
          'cndw2.shabakaty.com',
        );
        down = {'cndw2.shabakaty.com'};
        e.downloader.send(
          const DownloaderStatus(
            '3119279',
            DownloaderState.failed,
            httpCode: 503,
          ),
        );
        await e.settle();
        await e.settle();
        final (_, url) = e.downloader.resumed.single;
        expect(Uri.parse(url!).host, 'cndw1.shabakaty.com');
        expect(e.api.probes.last.$2, etag);
      },
    );

    test('the engine gets 503 and no node serves the file any more: not '
        'available, at once', () async {
      var gone = false;
      final e = cdn(
        (url, _) => gone
            ? const ProbeGone()
            : ProbeServed(
                url: at(url, 'cndw2.shabakaty.com'),
                size: 900,
                etag: etag,
              ),
        serverRetryBaseDelay: Duration.zero,
      );
      addTearDown(() => drop(e));
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      gone = true;
      e.downloader.send(
        const DownloaderStatus(
          '3119279',
          DownloaderState.failed,
          httpCode: 503,
        ),
      );
      await e.settle();
      await e.settle();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.failed);
      expect(d.problem, DownloadProblem.unavailable);
      expect(e.downloader.resumed, isEmpty);
    });

    test(
      'another quality starts from its own node with its own ETag',
      () async {
        final e = cdn(
          (url, _) => ProbeServed(
            url: at(url, 'cndw6.shabakaty.com'),
            size: 777,
            etag: newEtag,
          ),
        );
        addTearDown(() => drop(e));
        await e.start();
        await e.store.put(
          Download(
            videoId: movie.id,
            titleId: movie.id,
            title: movie.title,
            quality: '2160p',
            baseDirectory: 'root',
            directory: e.dir.path,
            fileName: 'm 2160p.mp4',
            status: DownloadStatus.failed,
            problem: DownloadProblem.network,
            totalBytes: 10000,
            downloadedBytes: 3000,
            etag: etag,
            addedAt: DateTime(2026, 11, 21),
          ),
        );
        final gone = await e.repo.resume(movie.id) as ResumeQualityGone;
        await e.repo.resume(movie.id, switchTo: gone.fallback);
        final job = e.downloader.enqueued.single;
        expect(Uri.parse(job.url).host, 'cndw6.shabakaty.com');
        expect(job.headers['If-Match'], newEtag);
        final d = (await e.store.get(movie.id))!;
        expect((d.quality, d.etag, d.totalBytes), ('1080p', newEtag, 777));
      },
    );
  });

  group('DriftDownloadStore', () {
    test('reads back every field, newest first', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final store = DriftDownloadStore(db);
      final d = Download(
        videoId: 'e1',
        titleId: 's',
        title: const LocalizedText(en: 'S', ar: 'س'),
        season: 1,
        episode: 7,
        episodeLast: 8,
        finale: true,
        posterUrl: 'https://img',
        kind: VideoKind.series,
        year: 2020,
        duration: const Duration(minutes: 44),
        quality: '1080p',
        baseDirectory: 'root',
        directory: '/x',
        fileName: 'f.mp4',
        subtitles: const [
          DownloadedSubtitle(
            language: 'ar',
            fileName: 'f.ar.srt',
            format: 'srt',
          ),
        ],
        totalBytes: 99,
        downloadedBytes: 42,
        status: DownloadStatus.failed,
        pausedByUser: true,
        startedOver: true,
        problem: DownloadProblem.noSpace,
        problemDetail: 'ENOSPC: no space left',
        addedAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 2),
        contentUri: 'content://media/external/video/media/99',
      );
      await store.put(d);
      await store.put(
        Download(
          videoId: 'm',
          titleId: 'm',
          title: const LocalizedText(en: 'M'),
          quality: '720p',
          baseDirectory: 'root',
          directory: '/x',
          fileName: 'm.mp4',
          status: DownloadStatus.complete,
          addedAt: DateTime(2026, 2, 1),
        ),
      );
      expect((await store.all()).map((d) => d.videoId), ['m', 'e1']);
      final back = (await store.get('e1'))!;
      expect(back.asEpisode!.numbering.numbers, [7, 8]);
      expect(back.asEpisode!.numbering.isFinale, isTrue);
      expect(back.subtitles.single.fileName, 'f.ar.srt');
      expect(
        (
          back.problem,
          back.problemDetail,
          back.downloadedBytes,
          back.pausedByUser,
          back.startedOver,
          back.updatedAt,
          back.contentUri,
          back.duration,
          back.title.ar,
        ),
        (
          DownloadProblem.noSpace,
          'ENOSPC: no space left',
          42,
          true,
          true,
          DateTime(2026, 1, 2),
          'content://media/external/video/media/99',
          const Duration(minutes: 44),
          'س',
        ),
      );
      await store.remove('e1');
      expect(await store.get('e1'), isNull);
      expect(await store.watchAll().first, hasLength(1));
    });

    test('a version 3 database gains schema 4 download columns', () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) => raw
            ..execute(
              'CREATE TABLE watch_history (video_id TEXT NOT NULL, '
              'series_id TEXT, season INTEGER, episode INTEGER, '
              'position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL, '
              'finished INTEGER NOT NULL, updated_at INTEGER NOT NULL, '
              'title_en TEXT, title_ar TEXT, poster_url TEXT, kind TEXT, '
              'PRIMARY KEY (video_id))',
            )
            ..execute(
              'CREATE TABLE favorites (title_id TEXT NOT NULL, title_en TEXT, '
              'title_ar TEXT, poster_url TEXT, kind TEXT, year INTEGER, '
              'genre_en TEXT, genre_ar TEXT, added_at INTEGER NOT NULL, '
              'PRIMARY KEY (title_id))',
            )
            ..execute(
              'CREATE TABLE continue_hidden (title_id TEXT NOT NULL, '
              'hidden_at INTEGER NOT NULL, PRIMARY KEY (title_id))',
            )
            ..execute(
              'CREATE TABLE downloads (video_id TEXT NOT NULL, '
              'title_id TEXT NOT NULL, season INTEGER, episode INTEGER, '
              'episode_last INTEGER, finale INTEGER NOT NULL DEFAULT 0, '
              'title_en TEXT, title_ar TEXT, poster_url TEXT, kind TEXT, '
              'year INTEGER, duration_ms INTEGER, quality TEXT NOT NULL, '
              'base_directory TEXT NOT NULL, directory TEXT NOT NULL, '
              'file_name TEXT NOT NULL, subtitles TEXT NOT NULL DEFAULT \'[]\', '
              'total_bytes INTEGER, status TEXT NOT NULL, problem TEXT, '
              'added_at INTEGER NOT NULL, completed_at INTEGER, '
              'PRIMARY KEY (video_id))',
            )
            ..execute(
              "INSERT INTO downloads (video_id, title_id, title_en, quality, "
              "base_directory, directory, file_name, total_bytes, status, "
              "added_at) VALUES ('v1', 'v1', 'Old', '1080p', 'root', '/x', "
              "'old.mp4', 1000, 'paused', 1700000000)",
            )
            ..execute('PRAGMA user_version = 3'),
        ),
      );
      addTearDown(db.close);
      final rows = await DriftDownloadStore(db).all();
      expect(rows, hasLength(1));
      expect(rows.single.downloadedBytes, 0);
      expect(rows.single.pausedByUser, isFalse);
      expect(rows.single.startedOver, isFalse);
      expect(rows.single.problemDetail, isNull);
    });

    test('a version 2 database gains the downloads table', () async {
      final db = AppDatabase(
        NativeDatabase.memory(
          setup: (raw) => raw
            ..execute(
              'CREATE TABLE watch_history (video_id TEXT NOT NULL, '
              'series_id TEXT, season INTEGER, episode INTEGER, '
              'position_ms INTEGER NOT NULL, duration_ms INTEGER NOT NULL, '
              'finished INTEGER NOT NULL, updated_at INTEGER NOT NULL, '
              'title_en TEXT, title_ar TEXT, poster_url TEXT, kind TEXT, '
              'PRIMARY KEY (video_id))',
            )
            ..execute(
              'CREATE TABLE favorites (title_id TEXT NOT NULL, title_en TEXT, '
              'title_ar TEXT, poster_url TEXT, kind TEXT, year INTEGER, '
              'genre_en TEXT, genre_ar TEXT, added_at INTEGER NOT NULL, '
              'PRIMARY KEY (title_id))',
            )
            ..execute(
              'CREATE TABLE continue_hidden (title_id TEXT NOT NULL, '
              'hidden_at INTEGER NOT NULL, PRIMARY KEY (title_id))',
            )
            ..execute('PRAGMA user_version = 2'),
        ),
      );
      addTearDown(db.close);
      expect(await DriftDownloadStore(db).all(), isEmpty);
    });
  });

  // Settings → Downloads → Gallery and video apps (docs/DOWNLOADS.md
  // §5.6a): a `.nomedia` file in the download folder.
  group('hidden from the gallery', () {
    test('shown (the default): the folder is never touched', () async {
      await env.start();
      await env.repo.download(movie, source: await env.source('720p'));
      await env.downloader.finish(env.downloader.enqueued.single);
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.complete);
      expect(env.noMediaCalls, isEmpty);
      expect(env.noMediaFile.existsSync(), isFalse);
    });

    test('hidden at start: the folder gets its .nomedia, and gets it again '
        'before a finished file is indexed', () async {
      env.repo.dispose();
      env.connectivity.close();
      env.dir.deleteSync(recursive: true);
      env = Env(hideFromGallery: true);
      await env.start();
      expect(env.noMediaCalls, [(env.dir.path, true)]);
      expect(env.noMediaFile.existsSync(), isTrue);

      // The user deleted it; a finished download puts it back.
      env.noMediaFile.deleteSync();
      await env.repo.download(movie, source: await env.source('720p'));
      await env.downloader.finish(env.downloader.enqueued.single);
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.complete);
      expect(env.noMediaFile.existsSync(), isTrue);
    });

    test('Android 11+: hiding asks for the folder; a refusal or another '
        'folder changes nothing', () async {
      await env.start();
      env.noMedia.granted = false;
      expect(await env.repo.galleryNeedsAccess(), isTrue);

      // Without asking (a start, a finished download): nothing happens.
      env.noMedia.answer = 'cancelled';
      expect(await env.repo.setHideFromGallery(true), GalleryChange.failed);
      expect(env.noMedia.asked, 0);

      expect(
        await env.repo.setHideFromGallery(true, ask: true),
        GalleryChange.cancelled,
      );
      env.noMedia.answer = 'wrong-folder';
      expect(
        await env.repo.setHideFromGallery(true, ask: true),
        GalleryChange.wrongFolder,
      );
      expect(env.noMediaFile.existsSync(), isFalse);

      // Still shown: a finished download doesn't try to hide the folder.
      env.noMedia.calls.clear();
      await env.repo.download(movie, source: await env.source('720p'));
      await env.downloader.finish(env.downloader.enqueued.single);
      await env.settle();
      expect((await env.store.get(movie.id))!.status, DownloadStatus.complete);
      expect(env.noMediaCalls, isEmpty);

      env.noMedia.answer = 'granted';
      expect(
        await env.repo.setHideFromGallery(true, ask: true),
        GalleryChange.done,
      );
      expect(env.noMediaFile.existsSync(), isTrue);
      expect(env.noMedia.asked, 3);
      expect(await env.repo.galleryNeedsAccess(), isFalse);
    });

    test(
      'changing the setting hides, then shows, and keeps the files',
      () async {
        await env.start();
        await env.repo.download(movie, source: await env.source('720p'));
        final job = env.downloader.enqueued.single;
        await env.downloader.finish(job);
        await env.settle();
        final video = File(await env.downloader.pathOf(job.spot));

        // Asked quickly one after the other: applied in order.
        final hide = env.repo.setHideFromGallery(true);
        final show = env.repo.setHideFromGallery(false);
        await Future.wait([hide, show]);
        expect(env.noMediaCalls, [(env.dir.path, true), (env.dir.path, false)]);
        expect(env.noMediaFile.existsSync(), isFalse);

        await env.repo.setHideFromGallery(true);
        expect(env.noMediaFile.existsSync(), isTrue);
        expect(video.existsSync(), isTrue);
        expect(
          (await env.store.get(movie.id))!.status,
          DownloadStatus.complete,
        );
        expect(
          EventLog.instance.recent.map((e) => e.message),
          contains('gallery hide: changed'),
        );
      },
    );
  });

  // docs/DOWNLOADS.md §13.2 rule 12, decision 11.
  group('F2: every finished file is checked', () {
    const etag = '"0f15c4ad66dd65211872bad0ba44f937-3"';
    const md5b64 = '/zgtd3upFKAVVhld4a3b4Q==';

    Env served() => Env(
      routes: [
        FakeApiClient.path(
          'probe:',
          (ApiRequest r) => ProbeServed(
            url: r.path.substring('probe:'.length),
            size: 1000,
            etag: etag,
            md5: md5b64,
          ),
        ),
      ],
    );

    Future<void> drop(Env e) async {
      e.repo.dispose();
      e.connectivity.close();
      e.dir.deleteSync(recursive: true);
    }

    Future<(Env, DownloadJob)> finished({bool hold = true}) async {
      final e = served();
      addTearDown(() => drop(e));
      e.checks.hold = hold;
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      final job = e.downloader.enqueued.single;
      await e.downloader.finish(job);
      await e.settle();
      return (e, job);
    }

    String log() => EventLog.instance.recent.map((x) => x.message).join('\n');

    test('a check\'s progress is the checking row\'s, and goes with its '
        'answer (§13.26)', () async {
      final (e, _) = await finished();
      final seen = <Map<String, DownloadProgress>>[];
      final sub = e.repo.watchProgress().listen(seen.add);
      addTearDown(sub.cancel);
      e.checks.progress.single!(0.45);
      await e.settle();
      expect(seen.last[movie.id]?.fraction, 0.45);
      e.checks.release();
      await e.settle();
      expect(seen.last.containsKey(movie.id), isFalse);
      expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
    });

    test('a late "complete" from the engine never checks a finished file '
        'again (§13.26)', () async {
      final (e, job) = await finished(hold: false);
      expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
      expect(e.checks.calls, hasLength(1));
      e.downloader.send(DownloaderStatus(job.taskId, DownloaderState.complete));
      e.downloader.send(DownloaderProgress(job.taskId, fraction: 1));
      await e.settle();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.complete);
      expect(d.checked, DownloadCheck.verified);
      expect(e.checks.calls, hasLength(1), reason: 'no second check');
      expect(log(), isNot(contains('complete -> checking')));
    });

    test('the part MD5s made while downloading go to the check, and are '
        'dropped after it (patch P, §13.25)', () async {
      final e = served();
      addTearDown(() => drop(e));
      e.checks.hold = true;
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      final job = e.downloader.enqueued.single;
      const parts = KnownParts(1 << 30, 1000, {0: 'abc'});
      e.downloader.parts[movie.id] = parts;
      await e.downloader.finish(job);
      await e.settle();
      expect(e.checks.calls.single.known, same(parts));
      expect(e.downloader.forgottenParts, isEmpty);

      e.checks.release();
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
      expect(e.downloader.forgottenParts, [movie.id]);
    });

    test('a finished file is "Checking" with what the probe saw, then '
        'complete and verified', () async {
      final (e, job) = await finished();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.checking);
      expect(d.status.isActive, isTrue, reason: 'still in Downloading');
      final call = e.checks.calls.single;
      expect(call.path, await e.downloader.pathOf(job.spot));
      expect((call.size, call.etag, call.md5), (1000, etag, md5b64));
      expect(e.checks.waiting, 1);

      e.checks.release();
      await e.settle();
      final done = (await e.store.get(movie.id))!;
      expect(done.status, DownloadStatus.complete);
      expect(done.checked, DownloadCheck.verified);
      expect(done.completedAt, isNotNull);
      expect(File(call.path).existsSync(), isTrue);
      expect(log(), contains('checking -> complete bytes=1000 verified'));
    });

    test('nothing to check against: kept, complete, marked unverifiable, '
        'never damaged', () async {
      final e = served();
      addTearDown(() => drop(e));
      e.checks.outcome = FileCheckOutcome.unverifiable;
      await e.start();
      await e.repo.download(movie, source: await e.source('720p'));
      final job = e.downloader.enqueued.single;
      await e.downloader.finish(job);
      await e.settle();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.complete);
      expect(d.checked, DownloadCheck.unverifiable);
      expect(File(await e.downloader.pathOf(job.spot)).existsSync(), isTrue);
    });

    test('damaged: the file is deleted, the row says so, and nothing '
        'downloads again by itself', () async {
      final (e, job) = await finished();
      final path = await e.downloader.pathOf(job.spot);
      e.checks.outcome = FileCheckOutcome.damaged;
      e.checks.how = 'parts 32 MiB x 3';
      e.checks.release();
      await e.settle();
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.failed);
      expect(d.problem, DownloadProblem.damaged);
      expect(d.problemDetail, 'parts 32 MiB x 3');
      expect(d.downloadedBytes, 0);
      expect(File(path).existsSync(), isFalse);
      expect(log(), contains('checking -> failed reason=damaged'));
      // The app opened again: the engine still says complete, but the file is
      // gone, so nothing is checked (or said) twice
      final verdicts = e.downloader.verdicts.length;
      await e.repo.reconcile(force: true);
      await e.settle();
      expect(log(), isNot(contains('failed -> checking')));
      expect(e.downloader.verdicts, hasLength(verdicts));
      // Decision 11: no automatic retry, however long it waits.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(e.downloader.enqueued, hasLength(1));
      expect(e.downloader.resumed, isEmpty);
      expect(
        DownloadsRepository.passingProblems,
        isNot(contains(DownloadProblem.damaged)),
      );
    });

    test('the notification says "Downloaded" only after the check, or '
        'that it came out damaged (decision 17)', () async {
      final (e, _) = await finished();
      expect(e.downloader.verdicts, isEmpty, reason: 'not while it checks');
      e.checks.release();
      await e.settle();
      expect(e.downloader.verdicts, [
        (
          taskId: movie.id,
          title: 'Eve of Destruction',
          body: 'Downloaded',
          ok: true,
        ),
      ]);
      // Deleting it takes the notification away
      await e.repo.delete(movie.id);
      expect(e.downloader.clearedVerdicts, [movie.id]);

      final (d, _) = await finished();
      d.checks.outcome = FileCheckOutcome.damaged;
      d.checks.release();
      await d.settle();
      expect(d.downloader.verdicts.single.ok, isFalse);
      expect(
        d.downloader.verdicts.single.body,
        'Stopped',
        reason:
            'the '
            'failed text where no damaged one is given',
      );
    });

    test('a series\' finished episodes are one notification group; a film '
        'and a damaged episode have none (§13.35)', () async {
      final (film, _) = await finished(hold: false);
      expect(film.downloader.verdictGroups, [null]);

      final e = served();
      addTearDown(() => drop(e));
      await e.start();
      Future<void> episode(String id, int number) async {
        await e.repo.download(
          series,
          episode: ep(id, 3, number),
          source: await e.source('720p'),
        );
        await e.settle();
        await e.downloader.finish(e.downloader.enqueued.last);
        await e.settle();
      }

      await episode('e1', 1);
      await episode('e2', 2);
      e.checks.outcome = FileCheckOutcome.damaged;
      await episode('e3', 3);
      final group = (id: series.seriesId, title: series.title.en!);
      expect(e.downloader.verdicts.map((v) => v.ok), [true, true, false]);
      expect(e.downloader.verdictGroups, [group, group, null]);
    });

    test(
      'Download again on a damaged file starts from 0, with a fresh probe',
      () async {
        final (e, _) = await finished();
        e.checks.outcome = FileCheckOutcome.damaged;
        e.checks.release();
        await e.settle();
        e.checks.outcome = FileCheckOutcome.verified;
        e.checks.hold = false;
        final probes = e.api.probes.length;

        final outcome = await e.repo.resume(movie.id);
        expect(outcome, isA<ResumeStarted>());
        expect(e.api.probes.length, greaterThan(probes));
        expect(
          e.api.probes.last.$2,
          isNull,
          reason: 'no If-Match: a new start',
        );
        expect(e.downloader.resumed, isEmpty, reason: 'never resumed');
        final again = e.downloader.enqueued.last;
        expect(e.downloader.enqueued, hasLength(2));
        expect(again.headers['Range'], 'bytes=0-');
        final d = (await e.store.get(movie.id))!;
        expect(d.status, DownloadStatus.queued);
        expect((d.problem, d.checked), (null, null));

        await e.downloader.finish(again);
        await e.settle();
        expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
      },
    );

    // docs/DOWNLOADS.md §13.23, fault 5: a deleted download's "complete"
    // record was taken for the next download of the same video.
    test('a delete drops the engine\'s record, and a new download drops one '
        'a delete left', () async {
      final (e, _) = await finished();
      e.checks.release();
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
      final before = e.downloader.forgotten.length;
      await e.repo.delete(movie.id);
      expect(e.downloader.forgotten.skip(before), [movie.id]);
      await e.repo.download(
        movie,
        source: const VideoSource(url: 'https://x/v.mp4', resolution: '240p'),
        bytes: 10000,
      );
      expect(e.downloader.forgotten.skip(before), [movie.id, movie.id]);
    });

    // The phone, 2026-12-13: 28 GB deleted, and Downloads still said 19 GB
    // free: its row went before its file, and free space was read between.
    // The video goes before the row now (§13.52), a partial file after it.
    test('the free space is read again once a deleted file is gone', () async {
      final (e, job) = await finished();
      e.checks.release();
      await e.settle();
      final file = File(await e.downloader.pathOf(job.spot));
      expect(file.existsSync(), isTrue);
      final container = ProviderContainer(
        retry: noRetry,
        overrides: [
          downloadsRepositoryProvider.overrideWithValue(e.repo),
          downloadFreeSpaceProvider.overrideWithValue(
            () async => file.existsSync() ? 19 : 47,
          ),
        ],
      );
      addTearDown(container.dispose);
      container.listen(downloadStorageInfoProvider, (_, _) {});
      await e.settle();
      expect(container.read(downloadStorageInfoProvider).value?.freeBytes, 19);
      final slow = Completer<void>();
      e.downloader.holdPaths = slow.future;
      final said = <(bool, bool)>[];
      final sub = e.repo.watchFilesDeleted().listen((_) async {
        final there = file.existsSync();
        said.add((there, await e.store.get(movie.id) != null));
      });
      addTearDown(sub.cancel);
      final deleted = e.repo.delete(movie.id);
      await e.settle();
      expect(said, isEmpty);
      expect(container.read(downloadStorageInfoProvider).value?.freeBytes, 19);
      slow.complete();
      await deleted;
      await e.settle();
      expect(said, [(false, false)], reason: 'once, file and row gone');
      expect(container.read(downloadStorageInfoProvider).value?.freeBytes, 47);
    });

    test('pause and resume do nothing while it checks', () async {
      final (e, _) = await finished();
      await e.repo.pause(movie.id);
      expect(await e.repo.resume(movie.id), isA<ResumeStarted>());
      final d = (await e.store.get(movie.id))!;
      expect(d.status, DownloadStatus.checking);
      expect(e.downloader.enqueued, hasLength(1));
      expect(e.downloader.resumed, isEmpty);
      expect(e.checks.calls, hasLength(1));
    });

    test('late engine events change nothing while it checks', () async {
      final (e, _) = await finished();
      e.downloader
        ..send(DownloaderProgress(movie.id, fraction: 0.5))
        ..send(DownloaderStatus(movie.id, DownloaderState.complete))
        ..send(DownloaderStatus(movie.id, DownloaderState.canceled))
        ..send(
          DownloaderStatus(movie.id, DownloaderState.failed, httpCode: 503),
        );
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.checking);
      expect(e.checks.calls, hasLength(1), reason: 'one check, not two');
      e.checks.release();
      await e.settle();
      expect((await e.store.get(movie.id))!.status, DownloadStatus.complete);
    });

    test('deleted while it checks: the check stops and its answer is '
        'ignored', () async {
      final (e, job) = await finished();
      await e.repo.delete(movie.id);
      expect(e.checks.canceled, 1);
      expect(await e.store.get(movie.id), isNull);
      expect(File(await e.downloader.pathOf(job.spot)).existsSync(), isFalse);
      e.checks.release();
      await e.settle();
      expect(await e.store.get(movie.id), isNull);
    });

    test('the cleanup keeps a file while it is checked', () async {
      final (e, job) = await finished();
      await e.repo.reconcile(force: true);
      await e.settle();
      expect(File(await e.downloader.pathOf(job.spot)).existsSync(), isTrue);
      expect(e.checks.calls, hasLength(1), reason: 'reconcile waits for it');
    });

    test(
      'the app stopped while it checked: the next start checks it again',
      () async {
        final (e, job) = await finished();
        e.repo.dispose();
        expect(e.checks.canceled, 1);
        // The engine forgot the task meanwhile; the file is still there,
        // and no size is on record (so the old "a whole file is finished"
        // net doesn't catch it: the check must run again by itself).
        e.downloader.knownStates.remove(movie.id);
        final row = (await e.store.get(movie.id))!;
        await e.store.put(row.copyWith(clearTotalBytes: true));
        final probes = e.api.probes.length;
        e.checks.hold = false;
        final again = DownloadsRepository(
          store: e.store,
          downloader: e.downloader,
          media: MediaRepository(e.api),
          api: e.api,
          root: () async => (baseDirectory: 'root', directory: e.dir.path),
          connectivity: e.connectivity,
          styledSubtitles: false,
          rescheduleGrace: Duration.zero,
          fileCheck: e.checks.start,
        );
        addTearDown(again.dispose);
        await again.start(
          const DownloadNotices(
            running: 'Downloading',
            complete: 'Downloaded',
            failed: 'Stopped',
            paused: 'Paused',
          ),
        );
        await e.settle();
        // Straight back to checking: never "interrupted", nothing asked of
        // the network (offline, a detour through Resume would stay failed).
        final restartLog = EventLog.instance.recent
            .map((x) => x.message)
            .join('\n');
        expect(restartLog, isNot(contains('checking -> failed')));
        expect(e.api.probes, hasLength(probes));
        expect(e.checks.calls, hasLength(2));
        expect(e.checks.calls.last.path, await e.downloader.pathOf(job.spot));
        final d = (await e.store.get(movie.id))!;
        expect(d.status, DownloadStatus.complete);
        expect(d.checked, DownloadCheck.verified);
      },
    );

    test(
      'the md5chksum is saved with the ETag, and the check is recorded',
      () async {
        final (e, _) = await finished(hold: false);
        final d = (await e.store.get(movie.id))!;
        expect(d.md5Checksum, md5b64);
        expect(d.checked, DownloadCheck.verified);
      },
    );
  });
}
