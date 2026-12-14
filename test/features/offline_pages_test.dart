import 'dart:io';

import 'package:cinemakom/app/navigation_args.dart';
import 'package:cinemakom/app/router.dart';
import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/widgets/bulb_loader.dart';
import 'package:cinemakom/app/widgets/error_view.dart';
import 'package:cinemakom/app/widgets/media_image.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/features/details/widgets/episode_list.dart';
import 'package:cinemakom/features/downloads/download_actions.dart';
import 'package:cinemakom/features/library/widgets/continue_card.dart';
import 'package:cinemakom/features/player/player_screen.dart';
import 'package:cinemakom/features/player/widgets/up_next_card.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../fixture.dart';
import '../helpers/app_harness.dart';
import '../helpers/fake_reachability.dart';
import '../repositories/fake_api_client.dart';
import 'player/fake_engine.dart';

/// Details, Continue watching and Search without Cinemana on phones and
/// desktop (docs/OFFLINE.md §4.7).
final _dir = Directory.systemTemp.createTempSync('offline-pages').path;
final _day = DateTime(2026, 12);

/// The series of the fixtures.
const _series = '4328';

Download _episode(int season, int n) =>
    _download('${season * 1000 + n}', series: _series, season: season, n: n);

Download _download(String id, {String? series, int season = 1, int n = 1}) {
  File(p.join(_dir, '$id.mp4')).writeAsBytesSync(const [0]);
  return Download(
    videoId: id,
    titleId: series ?? id,
    title: LocalizedText(en: series == null ? 'Movie $id' : 'A show'),
    season: series == null ? null : season,
    episode: series == null ? null : n,
    kind: series == null ? VideoKind.movies : VideoKind.series,
    posterUrl: 'https://cnth2.shabakaty.com/poster-$id.jpg',
    quality: '1080p',
    baseDirectory: 'root',
    directory: _dir,
    fileName: '$id.mp4',
    totalBytes: 1,
    status: DownloadStatus.complete,
    addedAt: _day,
  );
}

/// The server's list: 6 episodes in each of 2 seasons.
List<Object?> _all() {
  final model = (fixture('series_episodes')! as List).first as Map;
  return [
    for (final s in [1, 2])
      for (var n = 1; n <= 6; n++)
        {
          ...model,
          'nb': '${s * 1000 + n}',
          'season': '$s',
          'episodeNummer': '$n',
        },
  ];
}

WatchProgress _watched(int season, int n, {bool finished = false}) =>
    WatchProgress(
      videoId: '${season * 1000 + n}',
      seriesId: _series,
      season: season,
      episode: n,
      position: Duration(minutes: finished ? 22 : 12),
      duration: const Duration(minutes: 22),
      updatedAt: _day.add(const Duration(days: 1)),
      title: const LocalizedText(en: 'A show'),
      kind: VideoKind.series,
    );

void main() {
  const offline = "You're offline.";

  late FakeReachability reach;

  Future<void> pump(
    WidgetTester tester, {
    List<Download> downloads = const [],
    List<WatchProgress> library = const [],
    bool answers = false,
    String language = 'en',
    double width = 390,
    double height = 844,
    FakeEngine? engine,
  }) async {
    reach = FakeReachability(answers: answers, online: answers);
    await pumpApp(
      tester,
      reach: reach,
      api: gated(
        fixtureApi([FakeApiClient.path('videoSeason/', _all())]),
        reach,
      ),
      downloads: MemoryDownloadStore(downloads),
      library: MemoryLibraryRepository(library),
      engine: engine,
      store: MemoryPreferenceStore({PreferenceKeys.language: language}),
      width: width,
      height: height,
    );
  }

  /// Opens a title's page as a list does, with what the list knew.
  Future<void> open(
    WidgetTester tester, {
    String id = _series,
    VideoKind kind = VideoKind.series,
  }) async {
    ProviderScope.containerOf(tester.element(find.byType(CinemakomApp)))
        .read(routerProvider)
        .push(
          '/home/title/$id',
          extra: TitleArgs(
            MediaItem(
              id: id,
              title: LocalizedText(
                en: kind == VideoKind.series ? 'A show' : 'Movie $id',
              ),
              posterUrl: 'https://cnth2.shabakaty.com/poster-$id.jpg',
              kind: kind,
            ),
          ),
        );
    await tester.pumpAndSettle();
  }

  List<String> listed(WidgetTester tester) => [
    for (final e in find.byType(EpisodeRow).evaluate())
      (e.widget as EpisodeRow).episode.id,
  ];

  for (final (name, width, height) in [
    ('phone', 390.0, 844.0),
    ('desktop', 1280.0, 900.0),
  ]) {
    testWidgets('a series: one message, its downloaded episodes ($name)', (
      tester,
    ) async {
      await pump(
        tester,
        downloads: [_episode(1, 4), _episode(1, 6), _episode(2, 1)],
        width: width,
        height: height,
      );
      await open(tester);
      expect(find.byType(ErrorView), findsOneWidget);
      expect(find.text(offline), findsOneWidget);
      expect(find.byType(BulbLoader), findsNothing);
      expect(find.text('MORE LIKE THIS'), findsNothing);
      expect(find.text('ABOUT'), findsNothing); // Nothing to put in it
      expect(listed(tester), ['1004', '1006']);
      expect(find.byType(SeasonDownloadButton), findsNothing);
      // Never the first episode, which isn't here
      expect(find.text('Play · S1 E4'), findsOneWidget);

      await tester.ensureVisible(find.text('Season 2'));
      await tester.tap(find.text('Season 2'));
      await tester.pumpAndSettle();
      expect(listed(tester), ['2001']);
      await tester.ensureVisible(find.byType(EpisodeRow));
      await tester.tap(find.byType(EpisodeRow));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(PlayerScreen), findsOneWidget);
    });
  }

  testWidgets('the player offers a later episode, and waits', (tester) async {
    final engine = FakeEngine();
    await pump(
      tester,
      engine: engine,
      downloads: [_episode(1, 4), _episode(1, 6)],
      width: 1280,
      height: 900,
    );
    await open(tester);
    await tester.tap(find.text('Play · S1 E4'));
    await tester.pump();
    // The file is looked for on the real disk
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 500));
    expect(engine.opened.single.source.uri, startsWith('file:'));
    engine.emitReady(
      duration: const Duration(minutes: 22),
      at: const Duration(minutes: 21, seconds: 55),
    );
    await tester.pump();
    final card = find.byType(UpNextCard);
    // A downloaded episode has no picture of its own
    final shown = tester.widget<MediaImage>(
      find.descendant(of: card, matching: find.byType(MediaImage)),
    );
    expect(shown.url, contains('poster-'));
    for (final text in ['Next downloaded', 'Season 1 · Episode 6']) {
      expect(
        find.descendant(of: card, matching: find.text(text)),
        findsOneWidget,
      );
    }
    expect(find.text('Up next'), findsNothing);
    expect(find.text('Next episode'), findsNothing);
    engine.emitCompleted();
    await tester.pump(const Duration(seconds: 30));
    expect(engine.opened, hasLength(1));
  });

  testWidgets('back: the page fills, on the season it showed', (tester) async {
    await pump(tester, downloads: [_episode(2, 3)]);
    await open(tester);
    expect(listed(tester), ['2003']);
    reach.comeBack();
    await tester.pumpAndSettle();
    expect(find.byType(ErrorView), findsNothing);
    expect(listed(tester), [for (var n = 1; n <= 6; n++) '${2000 + n}']);
    expect(find.byType(SeasonDownloadButton), findsOneWidget);
  });

  testWidgets('gone while the page is open: nothing is taken away', (
    tester,
  ) async {
    await pump(tester, answers: true, downloads: [_episode(1, 4)]);
    await open(tester);
    expect(listed(tester), hasLength(6));
    reach.lose(network: false);
    await tester.pumpAndSettle();
    expect(find.byType(ErrorView), findsNothing);
    expect(listed(tester), hasLength(6));

    // What isn't here says why, and the player stays shut
    await tester.ensureVisible(find.byType(EpisodeRow).first);
    await tester.tap(find.byType(EpisodeRow).first);
    await tester.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsNothing);
    expect(find.text(offline), findsOneWidget);
  });

  testWidgets('a series without downloads: the message, no empty list', (
    tester,
  ) async {
    await pump(tester);
    await open(tester);
    expect(find.text(offline), findsOneWidget);
    expect(find.text('EPISODES'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
  });

  testWidgets('a movie: a download plays, another says why at once', (
    tester,
  ) async {
    await pump(tester, downloads: [_download('1')]);
    await open(tester, id: '2', kind: VideoKind.movies);
    expect(find.text(offline), findsOneWidget);
    for (final button in ['Play', 'Download']) {
      await tester.tap(find.text(button));
      await tester.pumpAndSettle();
      // The page's, and the snackbar's
      expect(find.text(offline), findsNWidgets(2));
      expect(find.byType(PlayerScreen), findsNothing);
      ScaffoldMessenger.of(tester.element(find.text(button)))
          .removeCurrentSnackBar();
      await tester.pumpAndSettle();
    }

    await open(tester, id: '1', kind: VideoKind.movies);
    await tester.tap(find.text('Play'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PlayerScreen), findsOneWidget);
  });

  testWidgets('Arabic at 2× text', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pump(
      tester,
      language: 'ar',
      downloads: [_episode(1, 4), _episode(2, 1)],
    );
    await open(tester);
    expect(find.byType(ErrorView), findsOneWidget);
    expect(find.byType(EpisodeRow), findsOneWidget);
  });

  group('Continue watching, after a finished episode', () {
    for (final (name, downloads, next) in [
      ('the next one is downloaded', [_episode(1, 5)], '1005'),
      ('so are both', [_episode(1, 4), _episode(1, 5)], '1005'),
      ('a later one is', [_episode(1, 4), _episode(1, 6)], null),
      ('the next season is', [_episode(2, 1)], null),
    ]) {
      testWidgets(name, (tester) async {
        await pump(
          tester,
          downloads: downloads,
          library: [_watched(1, 4, finished: true)],
        );
        final cards = [
          for (final e in find.byType(ContinueCard).evaluate())
            (e.widget as ContinueCard).entry.videoId,
        ];
        expect(cards, [?next]);
      });
    }
  });

  testWidgets('Search: recent searches stay, a search says why at once', (
    tester,
  ) async {
    await pump(tester);
    await tapTab(tester, 'Search');
    // The genres' built-in list, no error
    expect(find.byType(ErrorView), findsNothing);
    expect(find.byType(BulbLoader), findsNothing);
    await tester.enterText(find.byType(TextField), 'dark');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(ErrorView), findsOneWidget);
    expect(find.text(offline), findsOneWidget);
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    expect(find.text('dark'), findsOneWidget);
    expect(find.byType(ErrorView), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Action'),
      200,
      scrollable: pageScroll,
    );
    await tester.tap(find.text('Action'));
    await tester.pumpAndSettle();
    expect(find.text(offline), findsOneWidget);
    expect(find.byType(ErrorView), findsOneWidget);
  });
}
