// Downloads against the CDN's failures (docs/DOWNLOADS.md §13, F1): the real
// DownloadsRepository and background_downloader on Linux.
//
// The live CDN:
//  1. A newest-bucket file whose node answers 503 downloads through another
//     node, byte-exact.
//  2. A transfer cut partway (tool/cut_proxy.py) resumes from its bytes and
//     finishes, byte-exact.
// A local stand-in (tool/cdn_stand_in.py: a front and three nodes):
//  3. A cut transfer resumes, with If-Match.
//  4. The file changes mid-download (412): it starts over at once with the
//     new file, never glued to the old one, never retried for minutes.
//  5. The node goes down mid-download (503): it continues from another node.
//  6. No node serves the file: "not available", in seconds.
//  7. The front answers 503: a node serves it anyway.
//  8. A connection goes silent: it fails after 60 s and continues.
//  9. A Pause right after a start or a Resume, before the engine knows its
//     ranges (§13.33): it still continues to the end.
//  10. A Pause as the last range ends (§13.32), swept in 15 ms steps: the
//     file finishes, or is Paused and continues, never Paused when whole.
//  11. Every connection goes silent (the cable out), then a Pause and a
//     Resume soon after (§13.55): it continues at once, from its bytes.
//  12. The same while the ranges wait for an answer that doesn't come.
//
// Start the tools, then the test, away from the real app's data
// (flutter test -d linux uses the app's own folders):
//
//   tool/cdn_stand_in.py & tool/cut_proxy.py --cuts 0 &
//   d=$(mktemp -d); XDG_DATA_HOME=$d/data XDG_CACHE_HOME=$d/cache \
//     XDG_STATE_HOME=$d/state TMPDIR=$d/tmp \
//     fvm flutter test integration_test/downloads_cdn_test.dart -d linux
//
// About 400 MB from the CDN (a 240p film and a 240p episode), ~3 minutes.
import 'dart:convert';
import 'dart:io';

import 'package:background_downloader/background_downloader.dart'
    show Config, FileDownloader;
import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/core/downloads/background_file_downloader.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/network/api_client.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/cdn.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_models.dart';
import 'package:cinemakom/data/parsers/media_parser.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

const standIn = 'http://127.0.0.1:8790';
const proxyPort = 8799;
const proxy = 'http://127.0.0.1:$proxyPort';

/// The stand-in's files: a source per test, so no two share an engine task.
const standInPrefix = 'standin-';

/// The stand-in's link to [id]: test 9's files answer late, as on a weak
/// connection, so a Pause can come before the answer.
String standInUrl(String id) =>
    '$standIn/v/$id.mp4?k=1${id.contains('early') ? '&answerAfter=300' : ''}';

/// The live API for real titles; the stand-in's front for the others.
class _Media extends MediaRepository {
  _Media(super.api);

  @override
  Future<List<VideoSource>> streams(String id, {bool fresh = false}) async =>
      id.startsWith(standInPrefix)
      ? [VideoSource(url: standInUrl(id), resolution: '240p')]
      : super.streams(id, fresh: fresh);

  @override
  Future<List<SubtitleTrack>> subtitles(String id) async =>
      id.startsWith(standInPrefix) ? const [] : super.subtitles(id);
}

/// The live CDN's nodes for its URLs, the stand-in's for its own.
class _Api extends ApiClient {
  _Api(this._local);

  final ApiClient _local;

  @override
  Future<StreamProbe> probeStream(String url, {String? ifMatch}) =>
      url.startsWith('http://127.0.0.1')
      ? _local.probeStream(url, ifMatch: ifMatch)
      : super.probeStream(url, ifMatch: ifMatch);
}

Future<Object?> _get(String url) async {
  final client = HttpClient();
  try {
    final response = await (await client.getUrl(Uri.parse(url))).close();
    return jsonDecode(await response.transform(utf8.decoder).join());
  } finally {
    client.close();
  }
}

Future<String> _md5(File f) async =>
    (await md5.bind(f.openRead()).first).toString();

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late DownloadsRepository repo;
  final store = MemoryDownloadStore();
  // --dart-define=CINEMAKOM_DOWNLOAD_RANGES=4 runs it in ranges (F4).
  final engine = BackgroundFileDownloader(chunks: downloadRanges);
  late List<String> standInNodes;

  setUpAll(() async {
    dir = Directory.systemTemp.createTempSync('cinemakom-cdn');
    final meta = await _get('$standIn/_meta') as Map<String, Object?>;
    standInNodes = [for (final n in meta['nodes'] as List) '$n'];
    final api = _Api(ApiClient(nodes: standInNodes));
    repo = DownloadsRepository(
      store: store,
      downloader: engine,
      media: _Media(api),
      api: api,
      root: () async => (baseDirectory: 'root', directory: dir.path),
      styledSubtitles: false,
    );
    await repo.start(
      const DownloadNotices(
        running: 'Downloading',
        complete: 'Downloaded',
        failed: 'Stopped',
        paused: 'Paused',
      ),
    );
  });
  tearDownAll(() {
    repo.dispose();
    dir.deleteSync(recursive: true);
  });

  /// Waits until [videoId]'s row is finished (complete or failed).
  Future<(Download, Duration)> settled(
    String videoId, {
    Duration limit = const Duration(minutes: 10),
  }) async {
    final watch = Stopwatch()..start();
    while (true) {
      final d = await store.get(videoId);
      if (d != null &&
          (d.status == DownloadStatus.complete ||
              d.status == DownloadStatus.failed)) {
        return (d, watch.elapsed);
      }
      if (watch.elapsed > limit) fail('$videoId still ${d?.status} at $limit');
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  Future<File> fileOf(Download d) async => File(
    await engine.pathOf(FileSpot(d.baseDirectory, d.directory, d.fileName)),
  );

  String log() =>
      EventLog.instance.recent.map((e) => '${e.tag} ${e.message}').join('\n');

  MediaItem item(String id, String title) => MediaItem(
    id: id,
    title: LocalizedText(en: title),
    kind: VideoKind.movies,
  );

  /// Checks [f] against the CDN's checksum: the MD5 when the ETag is one
  /// (no `-N`), or `x-amz-meta-md5chksum`. Multipart files are F2's.
  Future<String> exact(File f, ProbeServed probe) async {
    expect(f.lengthSync(), probe.size, reason: 'size');
    final sum = await _md5(f);
    final etag = probe.etag!.replaceAll('"', '');
    if (!etag.contains('-')) {
      expect(sum, etag, reason: 'MD5 = ETag');
      return 'MD5 = ETag';
    }
    if (probe.md5 case final b64?) {
      expect(
        sum,
        base64
            .decode(b64)
            .map((b) => b.toRadixString(16).padLeft(2, '0'))
            .join(),
        reason: 'MD5 = x-amz-meta-md5chksum',
      );
      return 'MD5 = md5chksum';
    }
    return 'size only (multipart)';
  }

  group('the live CDN', () {
    final live = ApiClient();

    setUp(() async {
      // The engine's connections only (the app's own requests go direct).
      await FileDownloader().configure(
        globalConfig: [(Config.proxy, ('127.0.0.1', proxyPort))],
      );
    });
    tearDown(() async {
      await FileDownloader().configure(globalConfig: [(Config.proxy, false)]);
    });

    test('1. a file whose node answers 503 downloads through another node, '
        'byte-exact', () async {
      // The newest bucket's files are sent to a node that refuses them
      // (docs/API.md §3); look for one now, smallest first.
      final media = MediaRepository(live);
      (String, VideoSource, ProbeServed)? found;
      final ids = [
        '3161351',
        for (final i in parseMediaItems(
          await live.fetch(ApiEndpoints.latestMovies(itemsPerPage: 48)),
        ))
          i.id,
      ];
      for (final id in ids.toSet()) {
        final sources = [...await media.streams(id, fresh: true)]
          ..sort((a, b) => (a.height ?? 0).compareTo(b.height ?? 0));
        final small = sources.firstOrNull;
        if (small == null) continue;
        final probe = await live.probeStream(small.url);
        if (probe is ProbeServed &&
            probe.tried.any((t) => Uri.parse(t).host.startsWith('cndw')) &&
            (probe.size ?? 1 << 40) < 600 << 20) {
          found = (id, small, probe);
          break;
        }
      }
      if (found == null) {
        markTestSkipped('No file with a 503 node among the newest today');
        return;
      }
      final (id, source, probe) = found;
      debugPrint(
        '[cdn] $id ${source.label}: 503 at '
        '${probe.tried.map((t) => Uri.parse(t).host)}, served by '
        '${Uri.parse(probe.url).host}, ${probe.size} bytes, ETag ${probe.etag}',
      );
      await _get('$proxy/_arm?cuts=0');
      await repo.download(item(id, 'Failover $id'), source: source);
      final (d, took) = await settled(id);
      expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
      final check = await exact(await fileOf(d), probe);
      // The engine's own connections went to the serving node, never to the
      // one that refused.
      final tunnels = [
        for (final t in await _get('$proxy/_log') as List)
          (t as Map)['host'] as String,
      ];
      expect(tunnels, contains(Uri.parse(probe.url).host));
      for (final refused in probe.tried) {
        expect(tunnels, isNot(contains(Uri.parse(refused).host)));
      }
      expect(log(), contains('node=${Uri.parse(probe.url).host}'));
      debugPrint(
        '[cdn] 1 done in ${took.inSeconds} s, $check, tunnels $tunnels',
      );
    }, timeout: const Timeout(Duration(minutes: 11)));

    test('2. a transfer cut partway resumes from its bytes and finishes, '
        'byte-exact', () async {
      const id = '4328'; // Friends S1E1, about 47 MB at 240p.
      final source = (await MediaRepository(
        live,
      ).streams(id, fresh: true)).firstWhere((s) => s.label == '240p');
      final probe = await live.probeStream(source.url) as ProbeServed;
      // Inside one range of the four (about 12.4 MB each) or the whole file.
      final cutAt = downloadRanges > 1 ? 6000000 : 15000000;
      await _get('$proxy/_arm?cuts=1&after=$cutAt');
      await repo.download(item(id, 'Friends'), source: source);
      final (d, took) = await settled(id);
      expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
      final check = await exact(await fileOf(d), probe);
      final tunnels = [
        for (final t in await _get('$proxy/_log') as List)
          if (((t as Map)['host'] as String).startsWith('cndw')) t,
      ];
      debugPrint('[cdn] 2 tunnels: $tunnels');
      final cut = tunnels.where((t) => t['cut'] == true).toList();
      expect(cut, hasLength(1));
      expect(cut.single['down'] as int, greaterThanOrEqualTo(cutAt));
      // In all, the file once: the cut part continued from its bytes, not
      // fetched again (that would add [cutAt]; TLS adds a little).
      final total = tunnels.fold<int>(0, (n, t) => n + (t['down'] as int));
      expect(total, lessThan(probe.size! + (2 << 20)));
      expect(total, greaterThanOrEqualTo(probe.size!));
      debugPrint(
        '[cdn] 2 done in ${took.inSeconds} s, $check, '
        '${total ~/ 1000000} MB through ${tunnels.length} tunnels',
      );
    }, timeout: const Timeout(Duration(minutes: 11)));
  });

  group('the stand-in', () {
    late Map<String, Object?> meta;

    setUp(() async {
      await _get('$standIn/_reset');
      meta = await _get('$standIn/_meta') as Map<String, Object?>;
    });

    Future<List<Map<String, Object?>>> nodeLog() async => [
      for (final e in await _get('$standIn/_log') as List)
        if ('${(e as Map)['at']}'.startsWith('node')) e.cast(),
    ];

    // Inside one range of the four (8 MiB each) or the whole file (32 MiB).
    const cutAt = 4 << 20;

    /// The node GETs of the file (not a probe's single byte).
    Future<List<Map<String, Object?>>> gets() async => [
      for (final e in await nodeLog())
        if (e['method'] == 'GET' && e['range'] != 'bytes=0-0') e,
    ];

    /// Checks that the answer [stopped] (cut or silent after [after]
    /// bytes) was continued from there, to the same end, by a later GET
    /// (on [node] when given), and its range never fetched from its start
    /// again. Returns that GET.
    Map<String, Object?> continued(
      List<Map<String, Object?>> all,
      Map<String, Object?> stopped,
      int after, {
      String? node,
    }) {
      final later = all.skip(all.indexOf(stopped) + 1).toList();
      final next = later.where(
        (e) =>
            e['start'] == (stopped['start'] as int) + after &&
            e['end'] == stopped['end'] &&
            e['answer'] == 206 &&
            (node == null || e['at'] == node),
      );
      expect(next, isNotEmpty, reason: 'continued from its bytes: $all');
      expect(
        later.where(
          (e) => e['start'] == stopped['start'] && e['answer'] == 206,
        ),
        isEmpty,
        reason: 'never fetched from its start again: $all',
      );
      return next.first;
    }

    Future<(Download, Duration)> run(String name) async {
      final id = '$standInPrefix$name';
      await repo.download(
        item(id, name),
        source: VideoSource(url: '$standIn/v/$id.mp4?k=1', resolution: '240p'),
      );
      return settled(id, limit: const Duration(minutes: 3));
    }

    test('3. a cut transfer resumes with If-Match', () async {
      await _get('$standIn/_cut?after=$cutAt');
      final (d, _) = await run('cut');
      expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
      expect(await _md5(await fileOf(d)), meta['md5']);
      final all = await gets();
      final cut = all.firstWhere((e) => e['cutAfter'] != null);
      continued(all, cut, cutAt);
      for (final g in all) {
        expect(g['ifMatch'], meta['etag']);
      }
    });

    test('4. the file changes mid-download: starts over at once with the new '
        'file', () async {
      await _get('$standIn/_cut?after=$cutAt&then=change');
      final (d, took) = await run('changed');
      expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
      final now = await _get('$standIn/_meta') as Map<String, Object?>;
      expect(now['etag'], isNot(meta['etag']));
      expect(await _md5(await fileOf(d)), now['md5'], reason: 'the new file');
      expect(d.etag, now['etag']);
      expect(took, lessThan(const Duration(seconds: 60)));
      final answers = [for (final e in await nodeLog()) e['answer']];
      expect(answers.where((a) => a == 412), hasLength(1), reason: '$answers');
      expect(log(), contains('HTTP 412 (the file changed) -> starting over'));
    });

    test(
      '5. the node goes down mid-download: continues from another node',
      () async {
        await _get('$standIn/_cut?after=$cutAt&then=down');
        final (d, took) = await run('down');
        expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
        expect(await _md5(await fileOf(d)), meta['md5']);
        expect(took, lessThan(const Duration(seconds: 60)));
        final all = await gets();
        final cut = all.firstWhere((e) => e['cutAfter'] != null);
        expect(cut['at'], 'node0');
        final next = continued(all, cut, cutAt, node: 'node1');
        expect(next['ifMatch'], meta['etag']);
      },
    );

    test('6. no node serves the file: not available, in seconds', () async {
      await _get('$standIn/_node?i=all&up=0');
      final (d, took) = await run('gone');
      expect(d.status, DownloadStatus.failed);
      expect(d.problem, DownloadProblem.unavailable);
      expect(took, lessThan(const Duration(seconds: 10)));
      final asked = {for (final e in await nodeLog()) e['at']};
      expect(asked, {'node0', 'node1', 'node2'});
    });

    test('7. the front answers 503: a node serves it anyway', () async {
      await _get('$standIn/_front?up=0');
      final (d, _) = await run('front');
      expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
      expect(await _md5(await fileOf(d)), meta['md5']);
    });

    test(
      '8. a connection goes silent: fails after 60 s and continues',
      () async {
        await _get('$standIn/_silent?after=$cutAt');
        final (d, took) = await run('silent');
        expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
        expect(await _md5(await fileOf(d)), meta['md5']);
        expect(took, greaterThan(const Duration(seconds: 58)));
        final all = await gets();
        final silent = all.firstWhere((e) => e['silentAfter'] != null);
        continued(all, silent, cutAt);
        debugPrint('[cdn] 8 done in ${took.inSeconds} s');
      },
      timeout: const Timeout(Duration(minutes: 4)),
    );

    test('9. Pause right after a start and right after a Resume: it still '
        'continues to the end', () async {
      for (final ms in [0, 50, 150, 250, 350, 500]) {
        final id = '${standInPrefix}early$ms';
        final wait = Duration(milliseconds: ms);
        await repo.download(
          item(id, 'Standin early $ms'),
          source: VideoSource(url: standInUrl(id), resolution: '240p'),
        );
        await Future<void>.delayed(wait);
        await repo.pause(id);
        expect((await store.get(id))!.status, DownloadStatus.paused);
        await repo.resume(id);
        await Future<void>.delayed(wait);
        await repo.pause(id);
        expect((await store.get(id))!.status, DownloadStatus.paused);
        await repo.resume(id);
        final (d, took) = await settled(id, limit: const Duration(minutes: 1));
        expect(d.status, DownloadStatus.complete, reason: '$ms ms');
        expect(await _md5(await fileOf(d)), meta['md5']);
        debugPrint('[cdn] 9 paused after $ms ms: done in ${took.inSeconds} s');
      }
      expect(log(), isNot(contains('no paused from the engine')));
    }, timeout: const Timeout(Duration(minutes: 6)));

    test('10. Pause as the last range ends: a whole file is never left '
        'Paused', () async {
      Future<Download> row(String id) async => (await store.get(id))!;

      /// Starts [id] and returns a clock running since it did.
      Future<Stopwatch> started(String id) async {
        await repo.download(
          item(id, id),
          source: VideoSource(url: standInUrl(id), resolution: '240p'),
        );
        while ((await row(id)).status == DownloadStatus.queued) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        return Stopwatch()..start();
      }

      // How long it takes by itself, start to finish.
      final times = <int>[];
      for (var i = 0; i < 3; i++) {
        final id = '${standInPrefix}whole$i';
        final watch = await started(id);
        while ((await row(id)).status == DownloadStatus.running) {
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        times.add(watch.elapsedMilliseconds);
        expect((await settled(id)).$1.status, DownloadStatus.complete);
      }
      times.sort();
      final usual = times[1];
      debugPrint('[cdn] 10 unpaused: $times ms');

      var finished = 0, paused = 0;
      for (var early = 600; early >= 0; early -= 15) {
        final id = '${standInPrefix}last$early';
        final watch = await started(id);
        final wait = usual - early - watch.elapsedMilliseconds;
        if (wait > 0) await Future<void>.delayed(Duration(milliseconds: wait));
        await repo.pause(id);
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        final after = await row(id);
        if (after.status == DownloadStatus.paused) {
          paused++;
          final whole = (await fileOf(after)).existsSync();
          expect(whole, isFalse, reason: '$early ms: Paused, the file whole');
          await repo.resume(id);
        } else {
          finished++;
        }
        final (d, _) = await settled(id, limit: const Duration(minutes: 1));
        expect(d.status, DownloadStatus.complete, reason: '$early ms');
        expect(await _md5(await fileOf(d)), meta['md5']);
        await repo.delete(id);
      }
      debugPrint('[cdn] 10 paused $paused, finished $finished');
      // Both sides of the last instant were reached.
      expect(paused, greaterThan(0));
      expect(finished, greaterThan(0));
      expect(log(), isNot(contains('no paused from the engine')));
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('11. every connection goes silent, then Pause and Resume: it '
        'continues at once, from its bytes', () async {
      for (final wait in [0, 200, 3000]) {
        await _get('$standIn/_reset');
        for (var i = 0; i < downloadRanges; i++) {
          await _get('$standIn/_silent?after=$cutAt');
        }
        final id = '${standInPrefix}cable$wait';
        await repo.download(
          item(id, 'Standin cable $wait'),
          source: VideoSource(url: standInUrl(id), resolution: '240p'),
        );
        await Future<void>.delayed(const Duration(seconds: 4));
        final before = await gets();
        final silent = [
          for (final e in before)
            if (e['silentAfter'] != null) e,
        ];
        expect(silent, hasLength(downloadRanges), reason: '$before');
        await repo.pause(id);
        expect((await store.get(id))!.status, DownloadStatus.paused);
        await Future<void>.delayed(Duration(milliseconds: wait));
        await repo.resume(id);
        final (d, took) = await settled(id, limit: const Duration(minutes: 3));
        debugPrint('[cdn] 11 resumed after $wait ms: ${took.inSeconds} s');
        expect(d.status, DownloadStatus.complete, reason: d.problemDetail);
        expect(await _md5(await fileOf(d)), meta['md5']);
        final all = await gets();
        expect(took, lessThan(const Duration(seconds: 15)), reason: '$all');
        for (final e in silent) {
          continued(all, all.firstWhere((a) => '$a' == '$e'), cutAt);
        }
      }
      expect(log(), isNot(contains('no paused from the engine')));
    }, timeout: const Timeout(Duration(minutes: 10)));

    test('12. Pause and Resume while the ranges wait for an answer that '
        "doesn't come: it continues at once, from its bytes", () async {
      final id = '${standInPrefix}mute';
      Future<void> mute() async {
        for (var i = 0; i < downloadRanges; i++) {
          await _get('$standIn/_mute');
        }
      }

      Future<void> pauseAndResume() async {
        await repo.pause(id);
        expect((await store.get(id))!.status, DownloadStatus.paused);
        await repo.resume(id);
      }

      // Before the first byte.
      await mute();
      await repo.download(
        item(id, 'Standin mute'),
        source: VideoSource(url: standInUrl(id), resolution: '240p'),
      );
      await Future<void>.delayed(const Duration(seconds: 2));
      for (var i = 0; i < downloadRanges; i++) {
        await _get('$standIn/_silent?after=$cutAt');
      }
      await pauseAndResume();
      // With bytes, the next answers silent, then none at all.
      await Future<void>.delayed(const Duration(seconds: 4));
      await mute();
      await pauseAndResume();
      await Future<void>.delayed(const Duration(seconds: 2));
      await pauseAndResume();
      final (d, took) = await settled(id, limit: const Duration(minutes: 3));
      final all = await gets();
      debugPrint('[cdn] 12 resumed: ${took.inSeconds} s');
      expect(d.status, DownloadStatus.complete, reason: d.problemDetail);
      expect(await _md5(await fileOf(d)), meta['md5']);
      expect(took, lessThan(const Duration(seconds: 15)), reason: '$all');
      expect(
        all.where((e) => e['muted'] == true),
        hasLength(2 * downloadRanges),
      );
      final silent = all.where((e) => e['silentAfter'] != null).toList();
      expect(silent, hasLength(downloadRanges));
      for (final e in silent) {
        continued(all, e, cutAt);
      }
    }, timeout: const Timeout(Duration(minutes: 5)));
  });
}
