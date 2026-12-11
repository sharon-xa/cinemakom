// The player on the real engine (mpv on Linux and Windows, ExoPlayer on
// Android) when the server refuses a quality, as the CDN did for one film's
// 4K (a 503 for that file only, 2026-12-07): it retries the same quality,
// then moves down one and keeps playing at the same place. Offline: a 90 s
// clip served from the device itself, where each quality's file can answer
// 503 or be cut mid-play. On a computer ffmpeg (on the PATH) makes the clip.
//
//   fvm flutter test integration_test/quality_fallback_test.dart -d linux
//
// A phone has no ffmpeg: the test fetches the clip from this computer
// (FALLBACK_CLIP, through adb reverse), and runs as a profile build (plain
// http to the device itself; it replaces the installed app):
//
//   ffmpeg -f lavfi -i testsrc2=duration=90:size=1280x720:rate=25 \
//     -f lavfi -i sine=frequency=440:duration=90 -shortest -c:v libx264 \
//     -preset ultrafast -pix_fmt yuv420p -c:a aac build/fallback/clip.mp4
//   tool/serve_video.py build/fallback/clip.mp4 &
//   adb -s <phone> reverse tcp:8765 tcp:8765
//   fvm flutter drive --profile --no-dds -d <phone> \
//     --driver=test_driver/perf_driver.dart \
//     --target=integration_test/quality_fallback_test.dart \
//     --dart-define=FALLBACK_CLIP=http://127.0.0.1:8765/clip.mp4
import 'dart:async';
import 'dart:io';

import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_providers.dart';
import 'package:cinemakom/core/player/media_kit_engine.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_details.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_models.dart';
import 'package:cinemakom/data/models/playback_request.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:cinemakom/features/player/player_controller.dart';
import 'package:cinemakom/features/player/player_state.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart' show MediaKit;

import '../test/helpers/fake_downloader.dart';
import '../test/repositories/fake_api_client.dart';

/// The player's retries of one quality before it moves down: fewer on
/// ExoPlayer, which retries each refused open itself.
final retries = Platform.isAndroid
    ? PlayerController.retriesBeforeLoweringSelfRetrying
    : PlayerController.retriesBeforeLowering;

/// The clip's URL on the computer, for a device without ffmpeg.
const clipUrl = String.fromEnvironment('FALLBACK_CLIP');

const movie = PlaybackRequest(
  item: MediaItem(
    id: '7',
    title: LocalizedText(en: 'Movie'),
    kind: VideoKind.movies,
  ),
);

/// Serves one clip as each quality's file, with ranges as the CDN does.
class ClipServer {
  ClipServer(this.clip);

  final File clip;
  late final HttpServer _server;

  /// Qualities whose file answers 503 (a small HTML page, like the CDN).
  final refused = <int>{};

  /// Each quality's requests, refused ones included, and the refused ones.
  final requests = <int, int>{};
  final refusals = <int, int>{};

  /// Set to cut the responses still being sent, mid-file.
  bool cut = false;

  /// Responses cut part way.
  int cuts = 0;

  /// When set, each response is sent no faster than this (bytes a second),
  /// like a real connection: from this machine mpv reads the whole clip
  /// in a moment, and a cut would find nothing left to cut.
  int? bytesPerSecond;

  String url(int height) =>
      'http://127.0.0.1:${_server.port}/$height/video.mp4';

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_serve);
  }

  /// The clip as each response still sending has it open.
  final _open = <RandomAccessFile>{};

  /// Stops the server and closes the clip under responses cut off waiting
  /// (they never reach their `finally`): Windows can't delete an open file.
  Future<void> stop() async {
    await _server.close(force: true);
    for (final f in [..._open]) {
      try {
        await f.close();
        _open.remove(f);
      } on Object {
        // A read still pending: the response closes it when that ends.
      }
    }
  }

  Future<void> _serve(HttpRequest r) async {
    final height = int.tryParse(r.uri.pathSegments.first) ?? 0;
    requests.update(height, (n) => n + 1, ifAbsent: () => 1);
    final res = r.response;
    if (refused.contains(height)) {
      refusals.update(height, (n) => n + 1, ifAbsent: () => 1);
      res
        ..statusCode = 503
        ..headers.contentType = ContentType.html
        ..write('<html><body>503 Service Unavailable</body></html>');
      await res.close();
      return;
    }
    final size = clip.lengthSync();
    var from = 0;
    var to = size - 1;
    final range = RegExp(r'bytes=(\d+)-(\d*)')
        .firstMatch(r.headers.value(HttpHeaders.rangeHeader) ?? '');
    if (range != null) {
      from = int.parse(range.group(1)!);
      if (range.group(2)!.isNotEmpty) to = int.parse(range.group(2)!);
      if (from >= size) {
        res.statusCode = 416;
        await res.close();
        return;
      }
      res
        ..statusCode = 206
        ..headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-$to/$size');
    }
    res
      ..headers.contentType = ContentType('video', 'mp4')
      ..contentLength = to - from + 1;
    final file = await clip.open();
    _open.add(file);
    try {
      await file.setPosition(from);
      var left = to - from + 1;
      var sent = 0;
      final clock = Stopwatch()..start();
      while (left > 0) {
        final rate = bytesPerSecond;
        if (rate != null) {
          final due = Duration(microseconds: sent * 1000000 ~/ rate);
          if (due > clock.elapsed) {
            await Future<void>.delayed(due - clock.elapsed);
          }
        }
        if (cut) {
          // The connection drops part way (a body shorter than its length:
          // Dart's server closes the socket); what follows is refused.
          cuts++;
          await res.close();
          return;
        }
        final chunk = await file.read(left < 65536 ? left : 65536);
        res.add(chunk);
        left -= chunk.length;
        sent += chunk.length;
        await res.flush();
      }
      await res.close();
    } on Object {
      // The player closed the connection: nothing to do.
    } finally {
      if (_open.remove(file)) await file.close();
    }
  }
}

/// The three qualities, all on [server].
class LocalStreams extends MediaRepository {
  LocalStreams(super.api, this.server);

  final ClipServer server;

  @override
  Future<List<VideoSource>> streams(String id, {bool fresh = false}) async => [
    for (final h in [2160, 1080, 720])
      VideoSource(
        url: server.url(h),
        name: 'mp4-$h',
        resolution: '${h}p',
        container: 'mp4',
      ),
  ];

  @override
  Future<MediaDetails?> details(String id) async => null;

  @override
  Future<List<SubtitleTrack>> subtitles(String id) async => const [];

  @override
  Future<SeekPreview?> seekPreview(String id) async => null;
}

Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  if (!Platform.isAndroid) MediaKit.ensureInitialized();

  late Directory media;
  late File clip;
  setUpAll(() async {
    media = Directory.systemTemp.createTempSync('cinemakom-fallback');
    clip = File('${media.path}/clip.mp4');
    // 90 s at 720p: big enough (tens of MB) that mpv's 20 s read-ahead
    // leaves most of it on the server, so a cut lands mid-file.
    if (clipUrl.isNotEmpty) {
      // From the computer (a phone has no ffmpeg).
      final http = HttpClient();
      final res = await (await http.getUrl(Uri.parse(clipUrl))).close();
      if (res.statusCode != 200) fail('$clipUrl: ${res.statusCode}');
      await res.pipe(clip.openWrite());
      http.close();
    } else {
      final r = await Process.run('ffmpeg', [
        '-loglevel', 'error', '-y', //
        '-f', 'lavfi', '-i', 'testsrc2=duration=90:size=1280x720:rate=25',
        '-f', 'lavfi', '-i', 'sine=frequency=440:duration=90',
        '-shortest', '-c:v', 'libx264', '-preset', 'ultrafast',
        '-pix_fmt', 'yuv420p', '-c:a', 'aac', clip.path,
      ]);
      if (r.exitCode != 0) fail('ffmpeg failed: ${r.stderr}');
    }
  });
  tearDownAll(() => media.deleteSync(recursive: true));

  late ClipServer server;
  late ProviderContainer c;
  late int before;

  setUp(() async {
    before = MediaKitEngine.livePlayers;
    server = ClipServer(clip);
    await server.start();
  });

  tearDown(() async {
    c.dispose();
    final end = DateTime.now().add(const Duration(seconds: 10));
    while (MediaKitEngine.livePlayers != before &&
        DateTime.now().isBefore(end)) {
      await wait(50);
    }
    expect(MediaKitEngine.livePlayers, before, reason: 'a player left open');
    await server.stop();
  });

  /// The player, on the real engine, playing [movie] from [server].
  PlayerState Function() open() {
    c = ProviderContainer(
      retry: noRetry,
      overrides: [
        preferenceStoreProvider.overrideWith(
          (ref) => MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
        ),
        apiClientProvider.overrideWithValue(FakeApiClient(const [])),
        mediaRepositoryProvider.overrideWith(
          (ref) => LocalStreams(ref.watch(apiClientProvider), server),
        ),
        libraryRepositoryProvider.overrideWithValue(MemoryLibraryRepository()),
        downloadStoreProvider.overrideWithValue(MemoryDownloadStore()),
        downloaderProvider.overrideWithValue(FakeDownloader()),
      ],
    );
    c.listen(playerControllerProvider(movie), (_, _) {});
    return () => c.read(playerControllerProvider(movie));
  }

  PlayerController controller() =>
      c.read(playerControllerProvider(movie).notifier);

  /// Waits for [done] up to [seconds]; returns how long it took.
  Future<Duration> until(
    String what,
    bool Function() done, {
    int seconds = 60,
  }) async {
    final watch = Stopwatch()..start();
    while (!done()) {
      if (watch.elapsed > Duration(seconds: seconds)) {
        fail(
          'Timed out after ${seconds}s waiting for $what. '
          'Player log:\n${playerLines().join('\n')}',
        );
      }
      await wait(50);
    }
    return watch.elapsed;
  }

  bool playingAt(PlayerState s, int height) =>
      s.phase == PlayerPhase.ready && s.playing && s.quality?.height == height;

  testWidgets('a 4K file the server refuses: retried, then 1080p plays', (
    tester,
  ) async {
    server.refused.add(2160);
    final state = open();
    final took = await until('1080p playing', () => playingAt(state(), 1080));
    final s = state();
    expect(s.loweredFrom?.height, 2160);
    expect(s.loweredWhy, QualityDrop.stream);
    // The first open and every retry asked the server for 4K.
    expect(server.requests[2160], greaterThanOrEqualTo(1 + retries));
    expect(server.requests[720], isNull);
    final at = controller().position.value;
    await wait(3000);
    expect(
      controller().position.value - at,
      greaterThan(const Duration(seconds: 2)),
    );
    debugPrintLine(
      '4K refused -> 1080p playing in ${took.inMilliseconds} ms; '
      '4K requests: ${server.requests[2160]}',
    );
  });

  testWidgets('a 4K file that comes back after a retry stays 4K', (
    tester,
  ) async {
    server.refused.add(2160);
    // mpv: refused for the first open and the first two retries (0 s, then
    // 2 s later); back before the third (5 s after that). ExoPlayer: back
    // during its own retries of the first open (0, 1 and 2 s apart).
    Timer(
      Duration(seconds: Platform.isAndroid ? 2 : 4),
      () => server.refused.remove(2160),
    );
    final state = open();
    final took = await until('4K playing', () => playingAt(state(), 2160));
    expect(state().loweredFrom, isNull);
    expect(server.requests[1080], isNull);
    // It was refused at least once after the first open: a retry played it.
    expect(server.refusals[2160], greaterThanOrEqualTo(2));
    debugPrintLine(
      '4K back after retries: playing in '
      '${took.inMilliseconds} ms',
    );
  });

  testWidgets('a 4K file cut mid-play goes on in 1080p at the same place', (
    tester,
  ) async {
    // Twice the clip's bitrate: mpv's buffer runs a few seconds ahead.
    server.bytesPerSecond = clip.lengthSync() * 2 ~/ 90;
    final state = open();
    await until('4K playing', () => playingAt(state(), 2160));
    await until(
      '6 s played',
      () => controller().position.value > const Duration(seconds: 6),
    );
    final cutAt = controller().position.value;
    server
      ..cut = true
      ..refused.add(2160);
    await wait(500);
    server.cut = false;
    expect(server.cuts, greaterThan(0), reason: 'nothing was being sent');
    final took = await until(
      '1080p playing',
      () => playingAt(state(), 1080),
      seconds: 120,
    );
    final at = controller().position.value;
    // It goes on from where the stream ran out, never from the start.
    expect(at, greaterThanOrEqualTo(cutAt));
    expect(state().loweredWhy, QualityDrop.stream);
    debugPrintLine(
      'cut at ${cutAt.inSeconds} s -> 1080p at ${at.inSeconds} s '
      'after ${took.inMilliseconds} ms',
    );
  });

  testWidgets('every quality refused: each is retried, then the error', (
    tester,
  ) async {
    server.refused.addAll([2160, 1080, 720]);
    final state = open();
    final took = await until(
      'the error',
      () => state().phase == PlayerPhase.failed,
      seconds: 180,
    );
    expect(state().error, PlayerFailure.playback);
    for (final h in [2160, 1080]) {
      expect(server.requests[h], greaterThanOrEqualTo(1 + retries));
    }
    expect(
      server.requests[720],
      greaterThanOrEqualTo(1 + PlayerController.recoveryDelays.length),
    );
    debugPrintLine(
      'all refused -> the error after ${took.inSeconds} s; '
      'requests: ${server.requests}',
    );
  });
}

/// The player's lines in the flight recorder.
List<String> playerLines() => [
  for (final e in EventLog.instance.recent)
    if (e.tag == 'player') e.message,
];

// ignore: avoid_print
void debugPrintLine(String line) => print('FALLBACK $line');
