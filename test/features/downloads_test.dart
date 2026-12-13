import 'dart:io';

import 'package:cinemakom/app/shell/floating_tab_bar.dart';
import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/router.dart';
import 'package:cinemakom/app/widgets/controls.dart';
import 'package:cinemakom/app/widgets/media_image.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/features/details/details_screen.dart';
import 'package:cinemakom/features/downloads/background_hint.dart';
import 'package:cinemakom/features/downloads/download_flow.dart';
import 'package:cinemakom/features/downloads/downloads_screen.dart';
import 'package:cinemakom/features/player/player_screen.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_harness.dart';
import '../helpers/fake_downloader.dart';
import '../helpers/fake_file_check.dart';
import '../repositories/fake_api_client.dart';
import 'player/fake_engine.dart';

Future<void> _push(WidgetTester tester, String location) async {
  ProviderScope.containerOf(tester.element(find.byType(CinemakomApp)))
      .read(routerProvider)
      .push(location);
  await tester.pumpAndSettle();
}

/// Lets real file and timer work finish, then rebuilds.
Future<void> _io(WidgetTester tester) async {
  // Each file step finishes on the real event loop, then the next starts.
  for (var i = 0; i < 30; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Future<void> _openDownloads(WidgetTester tester) async {
  await tester.tap(findTab('Downloads'));
  await tester.pumpAndSettle();
}

final _dir = Directory.systemTemp.createTempSync('dl-ui').path;

Download _row(
  String id, {
  String titleId = '3119279',
  String title = 'Eve of Destruction',
  String? titleAr,
  DownloadStatus status = DownloadStatus.complete,
  int? season,
  int? episode,
  int bytes = 2 * 1024 * 1024 * 1024,
  int downloadedBytes = 0,
  bool pausedByUser = false,
  bool startedOver = false,
  DownloadProblem? problem,
  String? problemDetail,
  String? dir,
  bool createFile = true,
}) {
  final folder = dir ?? _dir;
  if (status == DownloadStatus.complete && createFile) {
    final f = File(p.join(folder, '$id.mp4'));
    if (!f.existsSync()) {
      f.parent.createSync(recursive: true);
      f.writeAsBytesSync(const [0]);
    }
  }
  return Download(
    videoId: id,
    titleId: titleId,
    title: LocalizedText(en: title, ar: titleAr),
    season: season,
    episode: episode,
    kind: season == null ? VideoKind.movies : VideoKind.series,
    quality: '1080p',
    baseDirectory: 'root',
    directory: folder,
    fileName: '$id.mp4',
    status: status,
    problem: problem,
    problemDetail: problemDetail,
    totalBytes: bytes,
    downloadedBytes: downloadedBytes,
    pausedByUser: pausedByUser,
    startedOver: startedOver,
    addedAt: DateTime(2026, 11, 19),
  );
}

void main() {
  testWidgets('an empty Downloads tab says what goes there', (tester) async {
    await pumpApp(tester);
    await _openDownloads(tester);
    expect(find.text('DOWNLOADS'), findsOneWidget);
    expect(
      find.text(
        'Movies and episodes you download show up here, and play without '
        'a connection.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a movie: pick a quality with its size, then it queues', (
    tester,
  ) async {
    final downloader = FakeDownloader();
    final store = MemoryDownloadStore();
    await pumpApp(
      tester,
      downloads: store,
      downloader: downloader,
      api: fixtureApi([
        FakeApiClient.path('size:', (ApiRequest r) => 2 * 1024 * 1024 * 1024),
        FakeApiClient.path(
          'https://cnth2',
          '1\n00:00:01,000 --> 00:00:02,000\nHi\n',
        ),
      ]),
    );
    await _push(tester, '/home/title/3119279');
    await tester.tap(find.text('Download'));
    await tester.pumpAndSettle();
    expect(find.text('Download quality'), findsOneWidget);
    expect(find.text('1080p · 2.0 GB'), findsOneWidget);
    await tester.tap(find.text('720p · 2.0 GB'));
    await tester.pumpAndSettle();
    await _io(tester);

    expect(downloader.enqueued.single.taskId, '3119279');
    expect(store.rows['3119279']!.quality, '720p');
    expect(find.text('Added to downloads'), findsOneWidget);
    expect(find.text('Waiting'), findsOneWidget);
  });

  testWidgets('a series shows a download button per episode and the season', (
    tester,
  ) async {
    await pumpApp(tester);
    await _push(tester, '/home/title/4328');
    await tester.scrollUntilVisible(
      find.text('Download season'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.byTooltip('Download episode'), findsWidgets);
    // A series has no movie Download pill.
    expect(find.text('Download'), findsNothing);
  });

  testWidgets('Downloading and On this device, a series as one row', (
    tester,
  ) async {
    final downloader = FakeDownloader();
    final store = MemoryDownloadStore([
      _row(
        'run',
        title: 'Tenet',
        titleId: 'run',
        status: DownloadStatus.running,
      ),
      _row(
        'bad',
        title: 'Dune',
        titleId: 'bad',
        status: DownloadStatus.failed,
        problem: DownloadProblem.noSpace,
      ),
      _row('3119279'),
      _row('e1', titleId: '4328', title: 'Friends', season: 1, episode: 1),
      _row('e2', titleId: '4328', title: 'Friends', season: 1, episode: 2),
    ]);
    // The engine still runs it (else startup marks it lost).
    downloader.knownStates['run'] = DownloaderState.running;
    await pumpApp(tester, downloads: store, downloader: downloader);
    await _openDownloads(tester);

    expect(find.text('DOWNLOADING'), findsOneWidget);
    expect(find.text('ON THIS DEVICE'), findsOneWidget);
    expect(find.text('6.0 GB used by Cinemakom'), findsOneWidget);
    expect(find.text('Not enough space on this device'), findsOneWidget);
    expect(find.text('2 episodes · 4.0 GB'), findsOneWidget);
    expect(find.text('1080p · 2.0 GB'), findsOneWidget);

    await tester.tap(find.byTooltip('Pause'));
    await tester.pumpAndSettle();
    expect(downloader.paused, ['run']);

    await tester.tap(find.text('Friends'));
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsOneWidget);
    expect(find.text('Season 1'), findsOneWidget);
    expect(find.text('2 episodes · 4.0 GB'), findsOneWidget);
    expect(find.text('Episode 1'), findsOneWidget);
    expect(find.text('Episode 2'), findsOneWidget);
    // The only season: nothing to switch to, and Delete all is enough.
    expect(find.byType(FilterPill), findsNothing);
    expect(find.byTooltip('Delete season'), findsNothing);
  });

  // The owner, 2026-12-12: two seasons were one long list.
  group('a downloaded series with two seasons', () {
    MemoryDownloadStore twoSeasons(String dir) => MemoryDownloadStore([
      for (final (season, episodes) in [(2, 2), (3, 3)])
        for (var e = 1; e <= episodes; e++)
          _row(
            's${season}e$e',
            titleId: '4328',
            title: 'Friends',
            season: season,
            episode: e,
            dir: dir,
          ),
    ]);
    WatchProgress seen(String id, int season, int episode, int minutes) =>
        WatchProgress(
          videoId: id,
          seriesId: '4328',
          season: season,
          episode: episode,
          position: Duration(minutes: minutes),
          duration: const Duration(minutes: 20),
          updatedAt: DateTime(2026, 12, 1, episode),
          title: const LocalizedText(en: 'Friends'),
          kind: VideoKind.series,
        );

    testWidgets('shows one at a time, its poster once', (tester) async {
      await pumpApp(tester, downloads: twoSeasons(_dir));
      await _openDownloads(tester);
      await tester.tap(find.text('Friends'));
      await tester.pumpAndSettle();
      expect(find.text('2 episodes · 4.0 GB'), findsOneWidget);
      expect(find.text('Episode 3'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(SavedSeriesScreen),
          matching: find.byType(MediaImage),
        ),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(FilterPill, 'Season 3'));
      await tester.pumpAndSettle();
      expect(find.text('3 episodes · 6.0 GB'), findsOneWidget);
      expect(find.text('Episode 3'), findsOneWidget);
    });

    testWidgets('opens on the season being watched and shows how far', (
      tester,
    ) async {
      await pumpApp(
        tester,
        downloads: twoSeasons(_dir),
        library: MemoryLibraryRepository([
          seen('s3e1', 3, 1, 20),
          seen('s3e2', 3, 2, 10),
        ]),
      );
      await _openDownloads(tester);
      await tester.tap(find.text('Friends').last);
      await tester.pumpAndSettle();
      expect(find.text('3 episodes · 6.0 GB'), findsOneWidget);
      expect(find.text('1080p · 2.0 GB · watched'), findsOneWidget);
      expect(find.text('1080p · 2.0 GB · 10 min left'), findsOneWidget);
      expect(find.text('1080p · 2.0 GB'), findsOneWidget);
    });

    testWidgets('deletes one season, after asking', (tester) async {
      final store = twoSeasons(
        Directory.systemTemp.createTempSync('dl-season').path,
      );
      await pumpApp(tester, downloads: store);
      await _openDownloads(tester);
      await tester.tap(find.text('Friends'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete season'));
      await tester.pumpAndSettle();
      expect(find.text('Delete season 2?'), findsOneWidget);
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(store.rows, hasLength(5));

      await tester.tap(find.byTooltip('Delete season'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await _io(tester);
      await tester.pumpAndSettle();
      expect(store.rows.keys, {'s3e1', 's3e2', 's3e3'});
      // What's left is on screen.
      expect(find.text('3 episodes · 6.0 GB'), findsOneWidget);
      expect(find.byType(FilterPill), findsNothing);
    });

    for (final language in ['en', 'ar']) {
      testWidgets('fits a phone at 2× text ($language)', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpApp(
          tester,
          width: 360,
          store: MemoryPreferenceStore({PreferenceKeys.language: language}),
          downloads: twoSeasons(_dir),
        );
        await tapTab(tester, language == 'ar' ? 'التنزيلات' : 'Downloads');
        await tester.tap(find.text('Friends'));
        await tester.pumpAndSettle();
        expect(find.byType(SavedSeriesScreen), findsOneWidget);
        if (language == 'ar') {
          // Each part isolated once: joined twice, the size came first.
          expect(
            tester.widget<Text>(find.textContaining('1080p').first).data,
            startsWith('\u20681080p\u2069 · '),
          );
        }
      });
    }
  });

  testWidgets('cancel asks first; a series row long-presses to delete all', (
    tester,
  ) async {
    final downloader = FakeDownloader();
    // Its own folder: deleting a series removes the series' folder.
    final own = Directory.systemTemp.createTempSync('dl-series').path;
    final store = MemoryDownloadStore([
      _row(
        'run',
        title: 'Tenet',
        titleId: 'run',
        status: DownloadStatus.running,
        dir: own,
      ),
      for (final e in [1, 2])
        _row(
          'e$e',
          titleId: '4328',
          title: 'Friends',
          season: 1,
          episode: e,
          dir: own,
        ),
    ]);
    downloader.knownStates['run'] = DownloaderState.running;
    await pumpApp(tester, downloads: store, downloader: downloader);
    await _openDownloads(tester);

    await tester.tap(find.byTooltip('Cancel download'));
    await tester.pumpAndSettle();
    expect(find.text("What's downloaded so far is lost."), findsOneWidget);
    expect(downloader.canceled, isEmpty);
    await tester.tap(find.text('Cancel download').last);
    await tester.pumpAndSettle();
    expect(downloader.canceled, ['run']);

    // The series' menu: its page or delete all; delete still asks.
    await tester.longPress(find.text('Friends'));
    await tester.pumpAndSettle();
    expect(find.text('Go to series'), findsOneWidget);
    await tester.tap(find.text('Delete all episodes'));
    await tester.pumpAndSettle();
    expect(store.rows.keys, contains('e1'));
    await tester.tap(find.text('Delete'));
    await _io(tester);
    expect(store.rows.keys, isNot(contains('e1')));
    expect(store.rows.keys, isNot(contains('e2')));
  });

  testWidgets('a downloaded movie plays from disk, with no stream request', (
    tester,
  ) async {
    final file = File(p.join(_dir, '3119279.mp4'))..writeAsBytesSync([0]);
    addTearDown(() => file.existsSync() ? file.deleteSync() : null);
    final api = fixtureApi();
    final engine = FakeEngine();
    await pumpApp(
      tester,
      api: api,
      engine: engine,
      downloads: MemoryDownloadStore([_row('3119279')]),
    );
    await _openDownloads(tester);
    await tester.tap(find.byTooltip('Play'));
    await tester.pump();
    await _io(tester);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(engine.opened.last.source.uri, Uri.file(file.path).toString());
    expect(
      api.requests.where((r) => r.path.startsWith('transcoddedFiles')),
      isEmpty,
    );
  });

  testWidgets(
    'paused, waiting and failed rows show saved bytes (never 1 MB of 27 GB) and Details',
    (tester) async {
      const gb = 1024 * 1024 * 1024;
      // Failed rows whose partial file is gone wait for the user's Retry
      // instead of continuing by themselves.
      final downloader = FakeDownloader()..resumeAllowed = false;
      final store = MemoryDownloadStore([
        _row(
          'p1',
          titleId: 'p1',
          title: 'The Odyssey',
          status: DownloadStatus.paused,
          pausedByUser: true,
          bytes: 27 * gb,
          downloadedBytes: (3.6 * gb).round(),
        ),
        _row(
          'w1',
          titleId: 'w1',
          title: 'Arrival',
          status: DownloadStatus.paused,
          pausedByUser: false,
          bytes: 4 * gb,
          downloadedBytes: 1 * gb,
        ),
        _row(
          'f1',
          titleId: 'f1',
          title: 'Dune',
          status: DownloadStatus.failed,
          // A reason that never continues by itself.
          problem: DownloadProblem.storage,
          problemDetail: 'Permission denied',
          bytes: 27 * gb,
          downloadedBytes: 0,
        ),
      ]);
      await pumpApp(tester, downloads: store, downloader: downloader);
      await _openDownloads(tester);

      expect(find.textContaining('Paused · 3.6 GB of 27 GB'), findsOneWidget);
      expect(
        find.textContaining('Waiting for connection · 1.0 GB of 4.0 GB'),
        findsOneWidget,
      );
      // 0 saved bytes must NEVER show "1 MB of 27 GB".
      expect(find.textContaining('1 MB'), findsNothing);
      expect(find.text("Couldn't save the file"), findsOneWidget);

      // Long-press opens menu -> Details shows engine message & path.
      await tester.longPress(find.text('Dune'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Details'));
      await tester.pumpAndSettle();
      expect(find.text('Permission denied'), findsOneWidget);
      expect(find.textContaining('f1.mp4'), findsOneWidget);
    },
  );

  testWidgets('Arabic RTL Downloads rows show saved bytes and reasons', (
    tester,
  ) async {
    const gb = 1024 * 1024 * 1024;
    // Failed rows whose partial file is gone wait for the user's Retry
    // instead of continuing by themselves.
    final downloader = FakeDownloader()..resumeAllowed = false;
    final store = MemoryDownloadStore([
      _row(
        'p1',
        titleId: 'p1',
        title: 'The Odyssey',
        titleAr: 'الأوديسة',
        status: DownloadStatus.paused,
        pausedByUser: true,
        bytes: 27 * gb,
        downloadedBytes: (3.6 * gb).round(),
      ),
      _row(
        'f1',
        titleId: 'f1',
        title: 'Dune',
        titleAr: 'كثيب',
        status: DownloadStatus.failed,
        problem: DownloadProblem.server,
        bytes: 4 * gb,
        downloadedBytes: 2 * gb,
      ),
    ]);
    await pumpApp(
      tester,
      downloads: store,
      downloader: downloader,
      store: MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
    );
    await tester.tap(findTab('التنزيلات'));
    await tester.pumpAndSettle();
    expect(directionAt(tester, find.text('الأوديسة')), TextDirection.rtl);
    expect(find.textContaining('متوقف مؤقتًا'), findsOneWidget);
    expect(find.textContaining('3.6 غ.ب من 27 غ.ب'), findsOneWidget);
    expect(find.textContaining('توقف: خطأ في الخادم'), findsOneWidget);
  });

  // The owner (2026-12-10): a stopped download's button never hides whether
  // its saved bytes are kept. Continue when they are; when they can't be
  // used the row says so and the button is Start over.
  for (final arabic in [false, true]) {
    testWidgets('a stopped download: Continue with its bytes, or Start over '
        "when they can't be used (${arabic ? 'Arabic' : 'English'})", (
      tester,
    ) async {
      const gb = 1024 * 1024 * 1024;
      final downloader = FakeDownloader()
        ..resumable['c1'] = true
        ..resumable['s1'] = false;
      final store = MemoryDownloadStore([
        for (final (id, title) in [('c1', 'Dune'), ('s1', 'Arrival')])
          _row(
            id,
            titleId: id,
            title: title,
            status: DownloadStatus.failed,
            // A reason that never continues by itself.
            problem: DownloadProblem.storage,
            bytes: 4 * gb,
            downloadedBytes: 1 * gb,
          ),
      ]);
      await pumpApp(
        tester,
        downloads: store,
        downloader: downloader,
        store: arabic
            ? MemoryPreferenceStore({PreferenceKeys.language: 'ar'})
            : null,
      );
      if (arabic) {
        await tester.tap(findTab('التنزيلات'));
        await tester.pumpAndSettle();
      } else {
        await _openDownloads(tester);
      }
      if (arabic) {
        expect(find.byTooltip('متابعة'), findsOneWidget);
        expect(find.byTooltip('البدء من جديد'), findsOneWidget);
        expect(find.textContaining('لا يمكن المتابعة'), findsOneWidget);
      } else {
        expect(find.byTooltip('Continue'), findsOneWidget);
        expect(find.byTooltip('Start over'), findsOneWidget);
        expect(find.byTooltip('Try again'), findsNothing);
        expect(
          find.textContaining("Can't continue · it starts over"),
          findsOneWidget,
        );
        // Only the one that continues shows its saved bytes
        expect(find.textContaining('1.0 GB of 4.0 GB'), findsOneWidget);
      }
    });
  }

  // docs/DOWNLOADS.md §13.2 rule 12, decision 11.
  testWidgets('a file being checked says "Checking", with nothing to pause '
      'or resume; then it is downloaded', (tester) async {
    final checks = FakeFileChecks()..hold = true;
    final store = MemoryDownloadStore([
      _row('c1', status: DownloadStatus.checking, downloadedBytes: 2 << 30),
    ]);
    await pumpApp(tester, downloads: store, fileChecks: checks);
    await _openDownloads(tester);
    expect(find.text('Checking'), findsOneWidget);
    expect(find.byTooltip('Pause'), findsNothing);
    expect(find.byTooltip('Resume'), findsNothing);
    expect(find.byTooltip('Cancel download'), findsOneWidget);
    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    expect(find.text('Pause'), findsNothing);
    expect(find.text('Resume'), findsNothing);
    expect(find.text('Details'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    checks.release();
    await _io(tester);
    expect(find.text('Checking'), findsNothing);
    expect((await store.get('c1'))!.status, DownloadStatus.complete);
  });

  testWidgets('a damaged file says so; Download again starts it from 0', (
    tester,
  ) async {
    final downloader = FakeDownloader();
    final store = MemoryDownloadStore([
      _row(
        'd1',
        status: DownloadStatus.failed,
        problem: DownloadProblem.damaged,
        problemDetail: 'md5',
      ),
    ]);
    await pumpApp(tester, downloads: store, downloader: downloader);
    await _openDownloads(tester);
    expect(find.textContaining('The file came out damaged'), findsOneWidget);
    expect(find.byTooltip('Retry'), findsNothing);
    // A download arrow, not Retry's ↻ (docs/DOWNLOADS.md §2, decision 18)
    expect(
      find.descendant(
        of: find.byTooltip('Download again'),
        matching: find.byIcon(Icons.download_rounded),
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.refresh_rounded), findsNothing);
    await tester.tap(find.byTooltip('Download again'));
    await _io(tester);
    expect(downloader.resumed, isEmpty);
    expect(downloader.enqueued.single.headers['Range'], 'bytes=0-');
    expect((await store.get('d1'))!.problem, isNull);
  });

  testWidgets('Arabic: Checking and damaged rows', (tester) async {
    final store = MemoryDownloadStore([
      _row(
        'c1',
        titleId: 'c1',
        title: 'Dune',
        titleAr: 'كثيب',
        status: DownloadStatus.checking,
      ),
      _row(
        'd1',
        titleId: 'd1',
        title: 'The Odyssey',
        titleAr: 'الأوديسة',
        status: DownloadStatus.failed,
        problem: DownloadProblem.damaged,
      ),
    ]);
    await pumpApp(
      tester,
      downloads: store,
      fileChecks: FakeFileChecks()..hold = true,
      downloader: FakeDownloader()..resumeAllowed = false,
      store: MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
    );
    await tester.tap(findTab('التنزيلات'));
    await tester.pumpAndSettle();
    expect(directionAt(tester, find.text('كثيب')), TextDirection.rtl);
    expect(find.text('جارٍ التحقق'), findsOneWidget);
    expect(find.textContaining('وصل الملف تالفًا'), findsOneWidget);
    expect(find.byTooltip('التنزيل مجددًا'), findsOneWidget);
  });

  // The phone, 2026-12-13: "Not available for downlo…" at normal text size,
  // "Paused · 2…" at 2×.
  for (final (language, scale) in [('en', 1.0), ('en', 2.0), ('ar', 2.0)]) {
    testWidgets("an unfinished row's state is never cut ($language, $scale×)", (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(
        tester,
        width: 360,
        height: 1600,
        store: MemoryPreferenceStore({PreferenceKeys.language: language}),
        downloads: MemoryDownloadStore([
          _row(
            'm1',
            titleId: 'm1',
            status: DownloadStatus.failed,
            problem: DownloadProblem.unavailable,
            downloadedBytes: 200 * 1024 * 1024,
          ),
          _row(
            'm2',
            titleId: 'm2',
            status: DownloadStatus.paused,
            pausedByUser: true,
            downloadedBytes: 200 * 1024 * 1024,
          ),
        ]),
        downloader: FakeDownloader(),
      );
      await tester.tap(findTab(language == 'ar' ? 'التنزيلات' : 'Downloads'));
      await tester.pumpAndSettle();
      for (final state
          in language == 'ar'
              ? ['غير متاح للتنزيل', 'متوقف']
              : ['Not available for download', 'Paused']) {
        final line = tester.renderObject<RenderParagraph>(
          find.textContaining(state).first,
        );
        expect(line.didExceedMaxLines, isFalse, reason: '$state is cut');
      }
    });
  }

  // docs/DOWNLOADS.md §13.44
  group('the background activity hint', () {
    final hint = find.textContaining('allow background activity');
    MemoryPreferenceStore due() => MemoryPreferenceStore({
      PreferenceKeys.language: 'en',
      PreferenceKeys.backgroundHint: 'due',
    });
    MemoryDownloadStore one() => MemoryDownloadStore([
      _row(
        'm1',
        titleId: 'm1',
        status: DownloadStatus.paused,
        pausedByUser: true,
        downloadedBytes: 1024,
      ),
    ]);

    testWidgets('shows after a download waited for the app, opens App info, '
        'and is gone once allowed', (tester) async {
      final background = FakeBackgroundActivity(isAllowed: false);
      final store = due();
      await pumpApp(
        tester,
        store: store,
        downloads: one(),
        background: background,
      );
      await _openDownloads(tester);
      expect(hint, findsOneWidget);
      await tester.tap(find.text('Open App info'));
      await tester.pumpAndSettle();
      expect(background.opened, 1);
      expect(hint, findsOneWidget);

      background.isAllowed = true;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      expect(store.values[PreferenceKeys.backgroundHint], isNot('due'));
    });

    testWidgets('never shows when nothing waited, or where it is allowed', (
      tester,
    ) async {
      await pumpApp(
        tester,
        downloads: one(),
        background: FakeBackgroundActivity(isAllowed: false),
      );
      await _openDownloads(tester);
      expect(hint, findsNothing);
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, store: due(), downloads: one());
      await _openDownloads(tester);
      expect(hint, findsNothing);
    });

    testWidgets('No thanks hides it for good', (tester) async {
      final store = due();
      await pumpApp(
        tester,
        store: store,
        downloads: one(),
        background: FakeBackgroundActivity(isAllowed: false),
      );
      await _openDownloads(tester);
      await tester.tap(find.text('No thanks'));
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(CinemakomApp)),
      );
      await container.read(backgroundHintProvider.notifier).due();
      await tester.pumpAndSettle();
      expect(hint, findsNothing);
    });

    for (final language in ['en', 'ar']) {
      testWidgets('lays out at 2× text ($language)', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = 2;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await pumpApp(
          tester,
          width: 360,
          store: MemoryPreferenceStore({
            PreferenceKeys.language: language,
            PreferenceKeys.backgroundHint: 'due',
          }),
          downloads: one(),
          background: FakeBackgroundActivity(isAllowed: false),
        );
        await tester.tap(findTab(language == 'ar' ? 'التنزيلات' : 'Downloads'));
        await tester.pumpAndSettle();
        expect(
          find.text(language == 'ar' ? 'فتح معلومات التطبيق' : 'Open App info'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  });

  testWidgets(
    'storage line shows used and free space when free space is known',
    (tester) async {
      const gb = 1024 * 1024 * 1024;
      final store = MemoryDownloadStore([_row('3119279', bytes: 27 * gb)]);
      await pumpApp(tester, downloads: store, freeSpace: 120 * gb);
      await _openDownloads(tester);
      expect(find.text('Downloads use 27 GB · 120 GB free'), findsOneWidget);
    },
  );

  test('joining the ranges needs room for one more range', () {
    const gb = 1024 * 1024 * 1024;
    expect(downloadFits(16 * gb, 18 * gb), isTrue);
    expect(downloadFits(16 * gb, 18 * gb, joinBytes: 4 * gb), isFalse);
    expect(downloadFits(16 * gb, 21 * gb, joinBytes: 4 * gb), isTrue);
  });

  test('a film being checked counts whole, whatever the check has read', () {
    const gb = 1024 * 1024 * 1024;
    final film = _row(
      '3119279',
      bytes: 14 * gb,
    ).copyWith(status: DownloadStatus.checking);
    expect(
      downloadUsedBytes(
        [film],
        {'3119279': const DownloadProgress(fraction: 0.1)},
        tempBytes: 2 * gb,
      ),
      16 * gb,
    );
  });

  testWidgets('the free space is read again when the download folder changes', (
    tester,
  ) async {
    await pumpApp(tester, downloads: MemoryDownloadStore());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CinemakomApp)),
    );
    var reads = 0;
    final free = container.listen(downloadStorageInfoProvider, (_, next) {
      if (next.hasValue && !next.isLoading) reads++;
    });
    await tester.pumpAndSettle();
    final before = reads;
    await container.read(settingsProvider.notifier).setDownloadFolder('D:/x');
    await tester.pumpAndSettle();
    expect(reads, greaterThan(before));
    free.close();
  });

  testWidgets(
    'missing finished file shows File removed with Download again and Remove',
    (tester) async {
      final goneDir = Directory.systemTemp.createTempSync('dl-gone').path;
      addTearDown(() => Directory(goneDir).deleteSync(recursive: true));
      final downloader = FakeDownloader();
      final store = MemoryDownloadStore([
        _row('3119279', dir: goneDir, createFile: false),
      ]);
      await pumpApp(tester, downloads: store, downloader: downloader);
      await _openDownloads(tester);

      expect(find.text('File removed'), findsOneWidget);
      await tester.tap(find.text('Eve of Destruction'));
      await tester.pumpAndSettle();
      expect(find.text('Download again'), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
    },
  );

  testWidgets('tapping a download notification navigates to Downloads tab', (
    tester,
  ) async {
    final downloader = FakeDownloader();
    await pumpApp(tester, downloader: downloader);
    expect(find.text('DOWNLOADS'), findsNothing);

    downloader.tapNotification('3119279');
    await tester.pumpAndSettle();
    expect(find.text('DOWNLOADS'), findsOneWidget);
  });

  // The owner, 2026-12-13: the Friends card opened Downloads, not Friends
  testWidgets("a finished episode's notification, or its series' card, opens "
      'the series, and Back goes to Downloads; a running one and a movie '
      'open Downloads', (tester) async {
    final downloader = FakeDownloader();
    await pumpApp(
      tester,
      downloader: downloader,
      downloads: MemoryDownloadStore([
        _row('e1', titleId: '4328', season: 1, episode: 1),
        _row(
          'e2',
          titleId: '4328',
          season: 1,
          episode: 2,
          status: DownloadStatus.paused,
          pausedByUser: true,
        ),
        _row('3119279'),
      ]),
    );
    downloader.tapNotification('3119279');
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsNothing);
    expect(find.text('DOWNLOADS'), findsOneWidget);

    downloader.tapNotification('e1');
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsOneWidget);

    // Again, while it's open: still one page over Downloads
    downloader.tapNotification('e1');
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsNothing);
    expect(find.text('DOWNLOADS'), findsOneWidget);

    downloader.tapNotification('e2');
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsNothing);
    expect(find.text('DOWNLOADS'), findsOneWidget);
  });

  testWidgets('a season that would not fit says how much more it needs', (
    tester,
  ) async {
    const gb = 1024 * 1024 * 1024;
    final downloader = FakeDownloader();
    await pumpApp(
      tester,
      downloader: downloader,
      // The fixture's season has one episode of 2 GB, plus the reserve.
      freeSpace: 2 * gb,
      api: fixtureApi([FakeApiClient.path('size:', (ApiRequest r) => 2 * gb)]),
    );
    await _push(tester, '/home/title/4328');
    await tester.scrollUntilVisible(
      find.text('Download season'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Download season'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('720p · about 2.0 GB each'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Storage full:'), findsOneWidget);
    expect(downloader.enqueued, isEmpty);
  });

  testWidgets("a finished download's Details shows its size, not progress, "
      'and Go to movie opens its page', (tester) async {
    await pumpApp(tester, downloads: MemoryDownloadStore([_row('3119279')]));
    await _openDownloads(tester);
    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    expect(find.text('Size'), findsOneWidget);
    expect(find.text('2.0 GB'), findsOneWidget);
    expect(find.text('Progress'), findsNothing);
    expect(find.textContaining('GB of'), findsNothing);
    expect(find.text('Quality'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Go to movie'));
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);
    // Inside the Downloads tab: the nav bar stays and back returns.
    expect(find.byType(FloatingTabBar), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsNothing);
  });

  testWidgets("an episode's and a movie's menu clear their progress, only "
      'once watched', (tester) async {
    final library = MemoryLibraryRepository([
      WatchProgress(
        videoId: 'e1',
        seriesId: '4328',
        season: 1,
        episode: 1,
        position: const Duration(minutes: 12),
        duration: const Duration(minutes: 22),
        updatedAt: DateTime(2026, 12, 13),
        title: const LocalizedText(en: 'Friends'),
        kind: VideoKind.series,
      ),
    ]);
    await pumpApp(
      tester,
      library: library,
      downloads: MemoryDownloadStore([
        _row('3119279'),
        _row('e1', titleId: '4328', title: 'Friends', season: 1, episode: 1),
        _row('e2', titleId: '4328', title: 'Friends', season: 1, episode: 2),
      ]),
    );
    await _openDownloads(tester);
    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    expect(find.text('Delete download'), findsOneWidget);
    expect(find.text('Clear progress'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('2 episodes'));
    await tester.pumpAndSettle();
    expect(find.textContaining('10 min left'), findsOneWidget);
    await tester.tap(find.byTooltip('More options').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clear progress'));
    await tester.pumpAndSettle();
    expect(find.textContaining('min left'), findsNothing);
    expect(library.rows, isEmpty);
    expect(find.text('Progress cleared'), findsOneWidget);
    await tester.tap(find.byTooltip('More options').first);
    await tester.pumpAndSettle();
    expect(find.text('Clear progress'), findsNothing);
  });

  testWidgets("a series' page is one Go to series, not one per episode", (
    tester,
  ) async {
    await pumpApp(
      tester,
      downloads: MemoryDownloadStore([
        _row('e1', titleId: '4328', title: 'Friends', season: 1, episode: 1),
        _row('e2', titleId: '4328', title: 'Friends', season: 1, episode: 2),
        // Unfinished: shown on its own under Downloading, so its menu links.
        _row(
          'e3',
          titleId: '4328',
          title: 'Friends',
          season: 1,
          episode: 3,
          status: DownloadStatus.paused,
          pausedByUser: true,
          downloadedBytes: 1024,
        ),
      ]),
    );
    await _openDownloads(tester);
    await tester.longPress(find.text('Season 1 · Episode 3'));
    await tester.pumpAndSettle();
    expect(find.text('Go to series'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    // The finished episodes' own screen: no link in an episode's menu...
    await tester.tap(find.textContaining('2 episodes'));
    await tester.pumpAndSettle();
    expect(find.byType(SavedSeriesScreen), findsOneWidget);
    // Two widths at one edge looked bad (the owner, 2026-12-12).
    final go = find.widgetWithText(OutlinedButton, 'Go to series');
    final deleteAll = find.widgetWithText(OutlinedButton, 'Delete all');
    expect(tester.getSize(go), tester.getSize(deleteAll));
    await tester.longPress(find.text('Episode 1'));
    await tester.pumpAndSettle();
    expect(find.text('Details'), findsOneWidget);
    expect(find.text('Go to series'), findsOneWidget); // the screen's button
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    // ...but one button for the series.
    await tester.tap(find.widgetWithText(OutlinedButton, 'Go to series'));
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);
  });

  testWidgets('on a phone, a finished download offers Open with, not '
      'Show in folder, and hands over its file', (tester) async {
    final downloader = FakeDownloader();
    await pumpApp(
      tester,
      downloader: downloader,
      downloads: MemoryDownloadStore([_row('3119279')]),
    );
    await _openDownloads(tester);
    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    expect(find.text('Show in folder'), findsNothing);
    await tester.tap(find.text('Open with…'));
    await tester.pumpAndSettle();
    expect(downloader.opened, [p.join(_dir, '3119279.mp4')]);

    // Details offers it too.
    await tester.longPress(find.text('Eve of Destruction'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Details'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open with…'));
    await tester.pumpAndSettle();
    expect(downloader.opened, hasLength(2));
  });

  testWidgets('a removed file shows "File removed" on its Details button '
      'and is not counted as used', (tester) async {
    const gb = 1024 * 1024 * 1024;
    final goneDir = Directory.systemTemp.createTempSync('dl-gone').path;
    addTearDown(() => Directory(goneDir).deleteSync(recursive: true));
    final store = MemoryDownloadStore([
      _row('3119279', dir: goneDir, createFile: false, bytes: 27 * gb),
    ]);
    await pumpApp(tester, downloads: store, freeSpace: 120 * gb);
    await _openDownloads(tester);
    await _io(tester);
    expect(find.text('Downloads use 0 MB · 120 GB free'), findsOneWidget);

    await _push(tester, '/home/title/3119279');
    expect(
      find.descendant(
        of: find.byType(OutlinedButton),
        matching: find.text('File removed'),
      ),
      findsOneWidget,
    );
  });
}
