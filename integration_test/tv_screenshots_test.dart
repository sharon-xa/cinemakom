// Drives the TV UI (lib/tv) with the remote's keys at 960 × 540 dp ×2, the
// TCL's canvas, on the live API with real fonts, and saves a PNG of each
// screen for design review against the TV artboards (docs/TV.md TV-6):
//
//   fvm flutter test integration_test/tv_screenshots_test.dart -d linux
//
// The PNGs go to $SCREENSHOT_DIR (default build/screenshots), named tv-*.
// The player plays a real stream (media_kit on Linux).
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/player/media_kit_engine.dart';
import 'package:cinemakom/core/network/api_endpoints.dart' show VideoKind;
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/playback_request.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:cinemakom/features/updates/update_providers.dart';
import 'package:cinemakom/tv/tv_app.dart';
import 'package:cinemakom/tv/tv_router.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show SizedBox;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import '../test/helpers/fake_downloader.dart';
import '../test/helpers/fake_file_check.dart';
import '../test/tv/tv_driver.dart';

final _dir = Directory(
  Platform.environment['SCREENSHOT_DIR'] ?? 'build/screenshots',
)..createSync(recursive: true);

/// Lets real time pass (live API calls, images, the stream) while pumping.
Future<void> _wait(WidgetTester tester, [int ms = 2500]) async {
  for (var t = 0; t < ms; t += 250) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 250)),
    );
    await tester.pump();
  }
}

Future<void> _shot(WidgetTester tester, String name, {int wait = 2500}) async {
  await _wait(tester, wait);
  final view = tester.binding.renderViews.first;
  final layer = view.debugLayer! as OffsetLayer;
  await tester.runAsync(() async {
    final image = await layer.toImage(
      Offset.zero & (view.size * tester.view.devicePixelRatio),
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${_dir.path}/tv-$name.png')
        .writeAsBytesSync(png!.buffer.asUint8List());
  });
}

/// One press of a remote key, then a moment for focus and scrolling.
Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  int times = 1,
}) async {
  for (var i = 0; i < times; i++) {
    await tester.sendKeyEvent(key);
    await _wait(tester, 300);
  }
}

/// Seek steps, quicker than the player's 600 ms settle, then the shot
/// while the seek is still pending.
Future<void> _seek(WidgetTester tester, String name, int steps) async {
  for (var i = 0; i < steps; i++) {
    await tester.sendKeyEvent(_right);
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 100));
  await _shot(tester, name, wait: 0);
}

const _up = LogicalKeyboardKey.arrowUp;
const _down = LogicalKeyboardKey.arrowDown;
const _left = LogicalKeyboardKey.arrowLeft;
const _right = LogicalKeyboardKey.arrowRight;
// Enter: Linux has no Select key (the remote's OK).
const _ok = LogicalKeyboardKey.enter;
const _back = LogicalKeyboardKey.escape;

const _min = Duration(minutes: 1);

Future<void> _pump(
  WidgetTester tester, {
  required bool arabic,
  List<Override> overrides = const [],
}) async {
  tester.view
    ..physicalSize = const Size(960, 540) * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  // A TV's text size, whatever this desktop's is.
  tester.platformDispatcher.textScaleFactorTestValue = 1;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    ProviderScope(
      retry: noRetry,
      overrides: [
        preferenceStoreProvider.overrideWith(
          (ref) => MemoryPreferenceStore({
            PreferenceKeys.language: arabic ? 'ar' : 'en',
            PreferenceKeys.searchHistory: '["dune","friends"]',
          }),
        ),
        libraryRepositoryProvider.overrideWithValue(
          MemoryLibraryRepository([
            WatchProgress(
              videoId: '4401',
              seriesId: '4328',
              season: 2,
              episode: 1,
              position: _min * 10,
              duration: _min * 22,
              updatedAt: DateTime(2026, 11, 20, 12),
              title: const LocalizedText(en: 'Friends'),
              kind: VideoKind.series,
            ),
            WatchProgress(
              videoId: '3119279',
              position: _min * 60,
              duration: _min * 100,
              updatedAt: DateTime(2026, 11, 19),
              title: const LocalizedText(en: 'Eve of Destruction'),
              kind: VideoKind.movies,
            ),
          ]),
        ),
        ...overrides,
      ],
      child: const TvApp(),
    ),
  );
  await _wait(tester, 500);
}

void _push(WidgetTester tester, String location, {Object? extra}) =>
    ProviderScope.containerOf(tester.element(find.byType(TvApp)))
        .read(tvRouterProvider)
        .push(location, extra: extra);

void main() {
  // Every frame drawn. By default this binding builds only the pumped ones
  // but still runs the others' callbacks: the focus watchdog (R7) counted
  // its frames before a panel was built, and reported focus as lost.
  IntegrationTestWidgetsFlutterBinding.ensureInitialized().framePolicy =
      LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;
  MediaKit.ensureInitialized();
  // Flutter's screenshots can't see the video layer: the texture instead.
  MediaKitEngine.videoLayerAllowed = false;

  for (final arabic in [false, true]) {
    final l = arabic ? 'ar' : 'en';
    // The tabs run along the reading direction (R12).
    final along = arabic ? _left : _right;

    // A newer version is out: Home's notice, how to get it, and Settings.
    testWidgets('TV update notice ($l)', (tester) async {
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        arabic: arabic,
        overrides: [latestTagProvider.overrideWithValue(() async => 'v99.1.0')],
      );
      await _wait(tester, 5000);
      await _key(tester, _down);
      await _shot(tester, '$l-update-home', wait: 1000);
      await _key(tester, _ok);
      await _shot(tester, '$l-update-panel', wait: 1000);
      await _key(tester, _back);
      await _key(tester, _up, times: 2);
      await _key(tester, along, times: 4);
      await _key(tester, _down, times: 6);
      await _shot(tester, '$l-update-settings', wait: 1000);
      // Up to date: the version installed, then a check.
      await tester.pumpWidget(const SizedBox());
      await _pump(
        tester,
        arabic: arabic,
        overrides: [latestTagProvider.overrideWithValue(() async => 'v1.0.0')],
      );
      await _wait(tester, 5000);
      await _key(tester, _up, times: 2);
      await _key(tester, along, times: 4);
      await _key(tester, _down, times: 6);
      await _shot(tester, '$l-version-settings', wait: 1000);
      await _key(tester, _ok);
      await _shot(tester, '$l-version-checked', wait: 1000);
    });

    // Our keyboard over Search, with real results, and its setting.
    testWidgets('TV keyboard ($l)', (tester) async {
      await _pump(tester, arabic: arabic);
      await _wait(tester, 4000);
      await _key(tester, _up, times: 2);
      await _key(tester, along);
      await _key(tester, _down);
      await _key(tester, _ok);
      await _shot(tester, '$l-keyboard', wait: 1000);
      final tv = TvDriver(tester, checkRings: false);
      for (final c in (arabic ? 'باتمان' : 'batman').split('')) {
        await tv.focusLabel(c);
        await _key(tester, _ok);
      }
      await _shot(tester, '$l-keyboard-results', wait: 5000);
      await tv.focusLabel('123');
      await _key(tester, _ok);
      await _shot(tester, '$l-keyboard-123', wait: 500);
      await _key(tester, _right);
      await _key(tester, _ok); // the other language's letters
      await _shot(tester, '$l-keyboard-other', wait: 500);
      await _key(tester, _back);
      await _shot(tester, '$l-keyboard-closed', wait: 1000);
      await _key(tester, _up);
      await _key(tester, along, times: 3);
      await _key(tester, _down, times: 2);
      await _key(tester, _ok);
      await _shot(tester, '$l-keyboard-setting', wait: 1000);
    });

    testWidgets('TV screens ($l)', (tester) async {
      await _pump(tester, arabic: arabic);
      await _shot(tester, '$l-01-home', wait: 7000);
      await _key(tester, _down, times: 2);
      await _shot(tester, '$l-02-home-rows', wait: 3000);

      _push(tester, '/home/title/4328'); // Friends
      await _shot(tester, '$l-03-details-series', wait: 5000);
      await _key(tester, _down);
      await _shot(tester, '$l-04-details-episodes', wait: 2000);
      // Clear progress, beside the episode that was watched, and its question.
      await _key(tester, along, times: 2);
      await _shot(tester, '$l-04b-clear-progress', wait: 500);
      await _key(tester, _ok);
      await _shot(tester, '$l-04c-clear-progress-panel', wait: 1000);
      await _key(tester, _back, times: 2);
      _push(tester, '/home/title/3119279'); // a movie, partly watched
      await _wait(tester, 5000);
      await _key(tester, along, times: 3);
      await _shot(tester, '$l-04d-details-movie', wait: 500);
      await _key(tester, _back);

      // The tabs, by remote.
      await _key(tester, _up, times: 3);
      await _key(tester, along);
      await _key(tester, _down);
      await _shot(tester, '$l-05-search', wait: 3000);
      await _key(tester, _up);
      await _key(tester, along);
      await _key(tester, _down);
      await _shot(tester, '$l-06-library', wait: 3000);
      await _key(tester, _up);
      await _key(tester, along);
      await _key(tester, _down);
      await _shot(tester, '$l-07-downloads');
      await _key(tester, _up);
      await _key(tester, along);
      await _key(tester, _down);
      await _shot(tester, '$l-08-settings');
      await _key(tester, _ok);
      await _shot(tester, '$l-09-settings-language-panel', wait: 1000);
      await _key(tester, _back);
      // Settings → Help → Activity log, then its QR code (the real server,
      // on this machine's Wi-Fi, closed with the panel).
      await _key(tester, _down, times: 8);
      await _key(tester, _ok);
      await _shot(tester, '$l-09b-activity-log', wait: 1000);
      await _key(tester, _ok);
      await _shot(tester, '$l-09c-activity-log-phone', wait: 1500);
      await _key(tester, _back);
      await _key(tester, _back);

      // The player on a live stream: controls, a seek, a panel.
      _push(
        tester,
        '/watch/4401',
        extra: const PlaybackRequest(
          item: MediaItem(
            id: '4328',
            title: LocalizedText(en: 'Friends'),
            kind: VideoKind.series,
          ),
          episodeId: '4401',
        ),
      );
      await _wait(tester, 8000);
      final tv = TvDriver(tester);
      await tv.focusLabel(arabic ? 'إيقاف مؤقت' : 'Pause');
      await _key(tester, _ok); // pause, so the controls stay
      await _shot(tester, '$l-10-player-controls', wait: 1500);
      await tv.focusLabel(arabic ? 'موضع التشغيل' : 'Playback position');
      await _seek(tester, '$l-11-player-seek-bar', 3);
      // Down leaves the bar, seeking or not (taking the shot can outlast the
      // 600 ms settle).
      await _key(tester, _down);
      await tv.focusLabel(
        arabic ? 'السرعة: \u20661×\u2069' : 'Speed: \u20661×\u2069',
      );
      await _key(tester, _ok);
      await _shot(tester, '$l-12-player-panel', wait: 1000);
      await _key(tester, _back); // close the panel
      await _key(tester, _back); // hide the controls
      await _seek(tester, '$l-13-player-watching-seek', 2);
      await _wait(tester, 1000); // the seek settles
      await _key(tester, _back); // leave
      await _wait(tester, 1000);
    });

    // docs/DOWNLOADS.md §13 (F5): every state a download row can show, in
    // memory (no engine): downloading with its speed, started over,
    // checking, damaged (Download again), no space, and downloaded.
    testWidgets('TV downloads, every state ($l)', (tester) async {
      const gb = 1024 * 1024 * 1024;
      const poster = 'https://cnth2.shabakaty.com/vascin-poster-images/';
      Download row(
        String id,
        String title,
        String image,
        DownloadStatus status, {
        DownloadProblem? problem,
        bool startedOver = false,
        String quality = '1080p',
        int bytes = 2 * gb,
      }) => Download(
        videoId: id,
        titleId: id,
        title: LocalizedText(en: title),
        posterUrl: '$poster$image',
        kind: VideoKind.movies,
        quality: quality,
        baseDirectory: 'root',
        directory: Directory.systemTemp.path,
        fileName: '$id.mp4',
        status: status,
        problem: problem,
        startedOver: startedOver,
        totalBytes: bytes,
        downloadedBytes: status == DownloadStatus.running && !startedOver
            ? bytes ~/ 3
            : 0,
        addedAt: DateTime(2026, 11, 19),
      );
      final store = MemoryDownloadStore([
        row(
          '3157703',
          'The Beast',
          'EC21480E-8A60-E47C-05A8-1C2FC08888DC_poster_medium_thumb.jpg',
          DownloadStatus.running,
          bytes: 3 * gb,
        ),
        row(
          '3158537',
          'Never Surrender',
          '99A25CF4-2214-DDAF-797A-DB73DB8E21D8_poster_medium_thumb.jpg',
          // restarted from 0, no bytes yet: "Started over" until they come
          DownloadStatus.running,
          startedOver: true,
        ),
        row(
          '301561',
          'Avengers: Endgame',
          '730ACA64-4DF2-55D8-1F93-82D5FC797DF1_poster_medium_thumb.jpg',
          DownloadStatus.checking,
          quality: '2160p',
          bytes: 16 * gb,
        ),
        row(
          '3158525',
          'Other Mommy',
          '688F6978-E550-3DC6-54C9-399FD85B4ADF_poster_medium_thumb.jpg',
          DownloadStatus.failed,
          problem: DownloadProblem.damaged,
        ),
        row(
          '3158531',
          'Heartland',
          '5F822ED6-2C66-ADCB-8B9C-12AE905FAAAE_poster_medium_thumb.jpg',
          DownloadStatus.failed,
          problem: DownloadProblem.noSpace,
        ),
        row(
          '3119279',
          'Eve of Destruction',
          '4E5E5E90-65C3-D435-FEF5-F40D6D3A7BE4_poster_medium_thumb.jpg',
          DownloadStatus.complete,
          quality: '720p',
          bytes: 283327732,
        ),
      ]);
      // The file being checked is there (sparse: no disk), or the row
      // would read "file removed"
      final checking = File('${Directory.systemTemp.path}/301561.mp4');
      (checking.openSync(
        mode: FileMode.write,
      )..truncateSync(16 * gb)).closeSync();
      addTearDown(() => checking.deleteSync());
      final downloader = FakeDownloader()
        ..knownStates['3157703'] = DownloaderState.running
        ..knownStates['3158537'] = DownloaderState.running;
      await _pump(
        tester,
        arabic: arabic,
        overrides: [
          downloadStoreProvider.overrideWithValue(store),
          downloaderProvider.overrideWithValue(downloader),
          // A check that never answers: the "Checking" row stays checking
          fileCheckProvider.overrideWithValue(
            (FakeFileChecks()..hold = true).start,
          ),
        ],
      );
      await _wait(tester, 3000);
      downloader.send(
        const DownloaderProgress(
          '3157703',
          fraction: 0.42,
          bytesPerSecond: 14.6 * 1024 * 1024,
          timeLeft: Duration(minutes: 2),
        ),
      );
      // Home, then the Downloads tab by remote: up to the tabs, three along
      await _key(tester, _up, times: 3);
      await _key(tester, along, times: 3);
      await _key(tester, _down);
      await _shot(tester, '$l-20-downloads-states', wait: 3000);
      // Down to the file being checked (active rows come first), then the
      // damaged one: its Download again button
      await _key(tester, _down, times: 2);
      await _shot(tester, '$l-21-downloads-checking', wait: 1500);
      await _key(tester, _down);
      await _key(tester, along);
      await _shot(tester, '$l-22-downloads-damaged', wait: 1500);
    });
  }
}
