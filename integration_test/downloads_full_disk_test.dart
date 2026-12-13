// Downloads on a disk that fills up (docs/DOWNLOADS.md §13.56): the real
// DownloadsRepository and background_downloader, on a small drive this test
// fills. It must say "Not enough space" at once, keep every byte, and
// continue from them once there is room.
//
// It needs the stand-in and a spare drive of 100 MB to 2 GB (a virtual one:
// `diskpart` on Windows, a mounted tmpfs on Linux), away from the app's data
// as downloads_cdn_test says:
//
//   tool/cdn_stand_in.py &
//   fvm flutter test integration_test/downloads_full_disk_test.dart -d linux \
//     --dart-define=FULL_DISK_DIR=/mnt/small
//
// Offline, ~10 s.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/core/downloads/background_file_downloader.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/network/api_client.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/platform/storage_space.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_models.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

const standIn = 'http://127.0.0.1:8790';
const disk = String.fromEnvironment('FULL_DISK_DIR');
const mb = 1 << 20;

class _Media extends MediaRepository {
  _Media(super.api);

  @override
  Future<List<VideoSource>> streams(String id, {bool fresh = false}) async => [
    VideoSource(url: '$standIn/v/$id.mp4?k=1', resolution: '240p'),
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late File filler;
  late DownloadsRepository repo;
  late int size;
  late String sum;
  final store = MemoryDownloadStore();
  final engine = BackgroundFileDownloader(chunks: downloadRanges);

  setUpAll(() async {
    if (disk.isEmpty) fail('--dart-define=FULL_DISK_DIR=<a small drive>');
    final free = await freeBytes(disk) ?? 0;
    if (free < 100 * mb || free > 2048 * mb) {
      fail('$disk has ${free ~/ mb} MB free: not a small spare drive');
    }
    final base = Directory(disk).createTempSync('cinemakom-full');
    filler = File(p.join(base.path, 'filler'));
    dir = Directory(p.join(base.path, 'videos'))..createSync();
    await _get('$standIn/_reset');
    final meta = await _get('$standIn/_meta') as Map<String, Object?>;
    size = meta['size']! as int;
    sum = meta['md5']! as String;
    final api = ApiClient(nodes: [for (final n in meta['nodes'] as List) '$n']);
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
    dir.parent.deleteSync(recursive: true);
  });

  /// Fills the disk until [left] bytes are free.
  Future<void> fill(int left) async {
    final out = await filler.open(mode: FileMode.write);
    final block = Uint8List(mb);
    while (true) {
      final over = (await freeBytes(disk))! - left;
      if (over < 4096) break;
      await out.writeFrom(block, 0, over < mb ? over : mb);
      if (over < 16 * mb) await out.flush();
    }
    await out.close();
  }

  Future<Download> settled(String id) async {
    final watch = Stopwatch()..start();
    while (true) {
      final d = await store.get(id);
      if (d != null &&
          (d.status == DownloadStatus.complete ||
              d.status == DownloadStatus.failed)) {
        return d;
      }
      if (watch.elapsed > const Duration(minutes: 2)) {
        fail('$id still ${d?.status}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// How many of the file's bytes were asked for since the last reset.
  Future<int> asked() async {
    var bytes = 0;
    for (final e in await _get('$standIn/_log') as List) {
      final range = RegExp(r'bytes=(\d+)-(\d*)').firstMatch('${e['range']}');
      if (!'${e['at']}'.startsWith('node') || range == null) continue;
      if (e['range'] == 'bytes=0-0') continue;
      final end = int.tryParse(range[2]!) ?? size - 1;
      bytes += end - int.parse(range[1]!) + 1;
    }
    return bytes;
  }

  Future<void> check(String id, {required int left, required int again}) async {
    await _get('$standIn/_reset');
    await fill(left);
    await repo.download(
      MediaItem(
        id: id,
        title: LocalizedText(en: id),
        kind: VideoKind.movies,
      ),
      source: VideoSource(url: '$standIn/v/$id.mp4?k=1', resolution: '240p'),
    );
    final watch = Stopwatch()..start();
    final failed = await settled(id);
    final took = watch.elapsed;
    expect(failed.status, DownloadStatus.failed, reason: 'it fits after all');
    expect(
      failed.problem,
      DownloadProblem.noSpace,
      reason: '${failed.problemDetail}',
    );
    // At once, not after the engine's tries
    expect(took, lessThan(const Duration(seconds: 20)));
    final saved = await repo.tempBytes();
    await _get('$standIn/_reset');

    // Still full: it stops again and loses nothing
    await repo.resume(id);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect((await settled(id)).problem, DownloadProblem.noSpace);
    await _get('$standIn/_reset');

    await filler.delete();
    await repo.resume(id);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    final d = await settled(id);
    expect(d.status, DownloadStatus.complete, reason: '${d.problemDetail}');
    final file = File(
      await engine.pathOf(FileSpot(d.baseDirectory, d.directory, d.fileName)),
    );
    expect((await md5.bind(file.openRead()).first).toString(), sum);
    final rest = await asked();
    expect(rest, lessThanOrEqualTo(again));
    expect(d.startedOver, isFalse);
    expect(
      EventLog.instance.recent.map((e) => e.message).join('\n'),
      isNot(contains('restarting from 0')),
    );
    debugPrint(
      '[full] $id: stopped after ${took.inMilliseconds} ms, '
      '${saved ~/ mb} MB partial, then ${rest ~/ 1024} KB of '
      '${size ~/ 1024} KB asked for; ${p.basename(file.path)} whole',
    );
    await repo.delete(id);
    expect(
      [for (final e in dir.listSync(recursive: true)) p.basename(e.path)],
      ['.partial'],
    );
  }

  test('the disk fills while the bytes come', () async {
    await check(
      'full-while-downloading',
      left: 12 * mb,
      again: size - 10 * mb, // what the full disk refused
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('the disk fills as finished parts come from another drive', () async {
    // The download folder was changed as it waited: copied, not renamed
    final other = Directory.systemTemp.createTempSync('cinemakom-partial');
    await engine.usePartialDir(other.path);
    try {
      await check(
        'full-at-the-copy',
        left: 12 * mb,
        // A last byte each; a range that was still coming, its rest
        again: size ~/ 2,
      );
      expect(other.listSync(), isEmpty);
    } finally {
      await engine.usePartialDir(p.join(dir.path, '.partial'));
      other.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test(
    'the disk fills as the ranges are joined',
    () async {
      // Room for every range, none for the second one's copy
      await check('full-at-the-join', left: size + 3 * mb, again: 0);
    },
    skip: downloadRanges == 1,
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
