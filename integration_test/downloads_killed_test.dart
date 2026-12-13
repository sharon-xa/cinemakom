// The app killed mid-download (docs/DOWNLOADS.md §13.12, F4): the real
// DownloadsRepository, its drift store and background_downloader with our
// patches, on Linux or Windows, against the local stand-in
// (tool/cdn_stand_in.py), its
// 32 MiB file throttled to 1 MB/s a connection.
//
// Two runs of this file on the same app data (tool/killed_download_test.sh
// runs both, in ranges or on one connection):
//  start:    a download starts; once 40% is saved the app kills itself
//            (SIGKILL; on Windows TerminateProcess: no pause, no resume
//            data, nothing flushed by the app). With KILLED_AFTER_RESUME it
//            was paused and resumed at 15% (docs/DOWNLOADS.md §13.53).
//  continue: the app starts again. The download continues by itself, from
//            the bytes each range (or the one connection) had saved: after
//            the kill no range is asked for from its start, each part is
//            asked for once, and what the nodes send is about what was
//            left, not the file again; the file verifies against its ETag
//            (F2), and no partial or range file is left behind.
//
// Before patch F a killed download started over from 0, in ranges each
// range twice (§13.6).
import 'dart:convert';
import 'dart:io';

import 'package:cinemakom/core/downloads/background_file_downloader.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/network/api_client.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/platform/app_dirs.dart';
import 'package:cinemakom/core/storage/database.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_models.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

const standIn = 'http://127.0.0.1:8790';
const id = 'standin-killed';
const phase = String.fromEnvironment('KILLED_PHASE');
const afterResume = bool.fromEnvironment('KILLED_AFTER_RESUME');

/// Every folder the app and the engine use, inside the script's: Windows
/// takes them from the system, not from variables as XDG does, so without
/// this the test would run on the real library and the engine's real tasks.
class _IsolatedFolders extends PathProviderPlatform {
  _IsolatedFolders(this.base);
  final String base;

  String _dir(String name) =>
      (Directory(p.join(base, name))..createSync(recursive: true)).path;

  @override
  Future<String?> getApplicationSupportPath() async => _dir('support');
  @override
  Future<String?> getApplicationCachePath() async => _dir('local');
  @override
  Future<String?> getApplicationDocumentsPath() async => _dir('documents');
  @override
  Future<String?> getTemporaryPath() async => _dir('tmp');
}

class _Media extends MediaRepository {
  _Media(super.api);

  @override
  Future<List<VideoSource>> streams(String id, {bool fresh = false}) async => [
    VideoSource(url: '$standIn/v/$id.mp4?k=1&rate=1000000', resolution: '240p'),
  ];

  @override
  Future<List<SubtitleTrack>> subtitles(String id) async => const [];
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

Future<List<Map<String, Object?>>> _nodeLog() async => [
  for (final e in await _get('$standIn/_log') as List)
    if ('${(e as Map)['at']}'.startsWith('node')) e.cast(),
];

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  // The same folders in both runs: the app's data (XDG_DATA_HOME, isolated
  // by the script) holds the drift database, the engine's records and the
  // downloads.
  final data = Platform.environment['XDG_DATA_HOME'];
  final root = Directory('$data/killed-test');
  final marker = File('${root.path}/killed.json');

  Future<(DownloadsRepository, DownloadStore)> open() async {
    // The app's folders (XDG), so the database is in the isolated data
    // folder: without them drift falls back to Documents
    if (Platform.isWindows) {
      PathProviderPlatform.instance = _IsolatedFolders(data!);
    }
    await initAppDirs();
    expect(AppDirs.current!.data, startsWith(data!));
    // The engine's word on what it continued (patch F's log)
    Logger.root.level = Level.ALL;
    Logger.root.onRecord.listen((r) {
      if (r.loggerName == 'KilledTasks' || r.message.contains('esume')) {
        debugPrint('[engine] ${r.loggerName}: ${r.message}');
      }
    });
    final meta = await _get('$standIn/_meta') as Map<String, Object?>;
    final api = ApiClient(nodes: [for (final n in meta['nodes'] as List) '$n']);
    final store = DriftDownloadStore(AppDatabase());
    final repo = DownloadsRepository(
      store: store,
      downloader: BackgroundFileDownloader(chunks: downloadRanges),
      media: _Media(api),
      api: api,
      root: () async => (baseDirectory: 'root', directory: root.path),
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
    return (repo, store);
  }

  test('start: the app is killed at 40%', () async {
    expect(data, isNotNull, reason: 'run through tool/killed_download_test.sh');
    root.createSync(recursive: true);
    final (repo, store) = await open();
    await repo.download(
      MediaItem(
        id: id,
        title: LocalizedText(en: 'Killed'),
        kind: VideoKind.movies,
      ),
      source: (await _Media(ApiClient()).streams(id)).single,
    );
    final watch = Stopwatch()..start();
    var resumed = !afterResume;
    while (true) {
      final d = await store.get(id);
      final total = d?.totalBytes;
      if (!resumed && total != null && d!.downloadedBytes >= total * 0.15) {
        await repo.pause(id);
        await Future<void>.delayed(const Duration(seconds: 2));
        expect((await store.get(id))!.status, DownloadStatus.paused);
        await repo.resume(id);
        resumed = true;
        debugPrint('[killed] start: paused and resumed');
      }
      if (d != null && total != null && d.downloadedBytes >= total * 0.4) {
        final log = await _nodeLog();
        marker.writeAsStringSync(
          jsonEncode({
            'saved': d.downloadedBytes,
            'total': total,
            'log': log.length,
            'ranges': downloadRanges,
          }),
        );
        debugPrint(
          '[killed] start: killing the app at ${d.downloadedBytes} of $total',
        );
        Process.killPid(pid, ProcessSignal.sigkill);
        await Future<void>.delayed(const Duration(seconds: 30));
        fail('still alive');
      }
      expect(d?.status, isNot(DownloadStatus.failed), reason: d?.problemDetail);
      if (watch.elapsed > const Duration(minutes: 2)) fail('never reached 40%');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }, skip: phase != 'start');

  test('continue: it continues from its bytes and verifies', () async {
    final killed =
        jsonDecode(marker.readAsStringSync()) as Map<String, Object?>;
    final total = killed['total']! as int;
    final saved = killed['saved']! as int;
    expect(killed['ranges'], downloadRanges);
    final (_, store) = await open();
    final watch = Stopwatch()..start();
    late Download d;
    while (true) {
      d = (await store.get(id))!;
      if (d.status == DownloadStatus.complete) break;
      expect(d.status, isNot(DownloadStatus.failed), reason: d.problemDetail);
      if (watch.elapsed > const Duration(minutes: 2)) fail('still ${d.status}');
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    // F2's check: complete once the file was read and verified
    expect(d.checked, DownloadCheck.verified);
    final meta = await _get('$standIn/_meta') as Map<String, Object?>;
    expect(d.totalBytes, total);

    final log = await _nodeLog();
    final before = log.take(killed['log']! as int).toList();
    final after = log.skip(killed['log']! as int).toList();
    debugPrint(
      '[killed] continue: ${watch.elapsed.inSeconds} s; after: $after',
    );
    bool isFile(Map<String, Object?> e) =>
        e['method'] == 'GET' && e['range'] != 'bytes=0-0';
    // Each part's last request: after a pause, the resumed one
    final parts = {for (final e in before.where(isFile)) e['end']: e}.values
        .toList();
    final again = after.where((e) => isFile(e) && e['answer'] == 206).toList();
    expect(parts, hasLength(downloadRanges > 1 ? downloadRanges : 1));
    expect(again, isNotEmpty);
    for (final g in again) {
      expect(g['ifMatch'], meta['etag']);
      // Each continues a part of the first run, from past its start, to
      // its end; never a part's start again
      final part = parts.where(
        (p) =>
            p['end'] == g['end'] && (p['start'] as int) < (g['start'] as int),
      );
      expect(part, hasLength(1), reason: 'continues a part: $g of $parts');
      expect(
        again.where((o) => o['start'] == part.single['start']),
        isEmpty,
        reason: 'never a part from its start again',
      );
    }
    expect(
      {for (final g in again) g['end']},
      hasLength(again.length),
      reason: 'each part asked for once',
    );
    // What was sent after the kill: what was left, give or take what was
    // on disk but not yet counted when the app died (never the file again)
    final sentAfter = again.fold<int>(
      0,
      (n, g) => n + (g['end'] as int) - (g['start'] as int) + 1,
    );
    debugPrint(
      '[killed] continue: $saved saved when killed, $sentAfter of $total '
      'asked for after',
    );
    expect(sentAfter, lessThanOrEqualTo(total - saved));
    expect(sentAfter, greaterThan(0));

    // Nothing left behind: no partial file, no range file
    final left = [
      for (final f in root.listSync(recursive: true))
        if (f is File &&
            (f.path.contains('com.bbflight.background_downloader') ||
                f.path.contains('.chunk')))
          f.path,
    ];
    expect(left, isEmpty);
  }, skip: phase != 'continue');
}
