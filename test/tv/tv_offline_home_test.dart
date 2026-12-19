import 'dart:async';
import 'dart:io';

import 'package:cinemakom/app/widgets/bulb_loader.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/tv/player/tv_player_screen.dart';
import 'package:cinemakom/tv/screens/downloads/tv_downloads_screen.dart';
import 'package:cinemakom/tv/screens/home/tv_home_hero.dart';
import 'package:cinemakom/tv/screens/home/tv_offline_home.dart';
import 'package:cinemakom/tv/widgets/tv_poster_card.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../helpers/app_harness.dart';
import '../helpers/fake_reachability.dart';
import '../repositories/fake_api_client.dart';
import 'reachability.dart';
import 'tv_driver.dart';

/// The Offline Home on TV (docs/OFFLINE.md §4.5): the message, the downloads,
/// Continue watching, and the focus through both changes of the network.
final _dir = Directory.systemTemp.createTempSync('tv-offline-home').path;
final _day = DateTime(2026, 12);

Download _saved(String id, String title, {String? series, int episode = 1}) {
  File(p.join(_dir, '$id.mp4')).writeAsBytesSync(const [0]);
  return Download(
    videoId: id,
    titleId: series ?? id,
    title: LocalizedText(en: title),
    season: series == null ? null : 1,
    episode: series == null ? null : episode,
    kind: series == null ? VideoKind.movies : VideoKind.series,
    year: 2020,
    quality: '1080p',
    baseDirectory: 'root',
    directory: _dir,
    fileName: '$id.mp4',
    totalBytes: 1,
    status: DownloadStatus.complete,
    addedAt: _day.add(Duration(days: int.parse(id))),
  );
}

// Last added first: A show, New movie, Old movie; with [_library], Old movie
// (watched) goes first.
MemoryDownloadStore _downloads() => MemoryDownloadStore([
  _saved('1', 'Old movie'),
  _saved('2', 'New movie'),
  _saved('31', 'A show', series: '3'),
  _saved('32', 'A show', series: '3', episode: 2),
]);

// 9 was watched last, but isn't downloaded.
MemoryLibraryRepository _library() => MemoryLibraryRepository([
  for (final (id, day) in [('9', 8), ('1', 5)])
    WatchProgress(
      videoId: id,
      position: const Duration(minutes: 20),
      duration: const Duration(minutes: 100),
      updatedAt: _day.add(Duration(days: day)),
      title: LocalizedText(en: 'Title $id'),
      kind: VideoKind.movies,
    ),
]);

final _exits = <String>[];

void main() {
  late FakeReachability reach;

  Future<TvDriver> pump(
    WidgetTester tester, {
    MemoryDownloadStore? downloads,
    MemoryLibraryRepository? library,
    FakeApiClient? api,
    bool network = false,
    bool answers = false,
    String language = 'en',
  }) async {
    _exits.clear();
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemNavigator.pop') _exits.add('exit');
        return null;
      },
    );
    await tester.pumpWidget(const SizedBox());
    reach = FakeReachability(answers: answers, online: network || answers);
    await pumpApp(
      tester,
      tv: true,
      reach: reach,
      api: gated(api ?? fixtureApi(), reach),
      downloads: downloads,
      library: library,
      store: MemoryPreferenceStore({PreferenceKeys.language: language}),
    );
    // The first check can take its 4 s.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    return TvDriver(tester);
  }

  Rect rectOf(WidgetTester tester, Finder f) => tester.getRect(f);

  testWidgets('opens on the first download, the message above it', (
    tester,
  ) async {
    final tv = await pump(tester, downloads: _downloads(), library: _library());
    expect(tv.focused, 'Old movie');
    expect(tv.focusPath, '1/2:0');
    expect(find.text('FEATURED'), findsNothing);
    expect(find.text('2 episodes'), findsOneWidget);
    expect(find.text('1080p'), findsNWidgets(2));
    // All of it inside the safe area, and the tab bar out of the way
    final headline = rectOf(tester, find.text("YOU'RE OFFLINE"));
    expect(headline.top, greaterThanOrEqualTo(27));
    expect(find.text('Your downloads still play.'), findsOneWidget);
    final card = rectOf(tester, find.byType(TvPosterCard).first);
    expect(card.bottom, lessThanOrEqualTo(540 - 27 + 0.5));

    await tv.right();
    expect(tv.focused, 'A show');
    await tv.up();
    expect(tv.focused, 'Try again');
    await tv.down();
    expect(tv.focused, 'A show');
    expect(rectOf(tester, find.text("YOU'RE OFFLINE")), headline);
    await tv.down();
    // What plays first, though 9 was watched after it
    expect(tv.focused, 'Title 1, 80 min left');
    await tv.right();
    expect(tv.focused, 'Title 9, Needs a connection');
  });

  testWidgets('nothing downloaded: Try again', (tester) async {
    for (final library in [null, _library()]) {
      final tv = await pump(tester, network: true, library: library);
      expect(tv.focused, 'Try again');
    }
    expect(find.text("CAN'T REACH CINEMANA"), findsOneWidget);
    expect(find.text('Your downloads still play.'), findsNothing);
    expect(find.byType(TvSavedRow), findsNothing);
  });

  testWidgets('a series opens its episodes, a movie plays, See all', (
    tester,
  ) async {
    final tv = await pump(tester, downloads: _downloads());
    await tv.ok();
    expect(find.byType(TvSavedSeriesScreen), findsOneWidget);
    expect(tv.focused, contains('Season 1'));
    await tv.back();
    expect(tv.focused, 'A show');

    await tv.press(LogicalKeyboardKey.arrowRight, times: 3);
    expect(tv.focused, 'See all');
    await tv.ok();
    expect(find.byType(TvDownloadsScreen), findsOneWidget);
    await tv.back();
    await tv.back();
    await tv.down();
    expect(tv.focusPath, startsWith('1/2:'));

    await tv.focusLabel('New movie');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TvPlayerScreen), findsOneWidget);
  });

  testWidgets("what isn't downloaded says why, on Home and in the Library", (
    tester,
  ) async {
    final tv = await pump(tester, library: _library());
    await tv.down();
    expect(tv.focused, contains('Needs a connection'));
    final asked = reach.checks;
    await tv.ok();
    expect(find.byType(TvPlayerScreen), findsNothing);
    // On Home, and the panel over it
    expect(find.text("YOU'RE OFFLINE"), findsNWidgets(2));
    expect(reach.checks, greaterThan(asked));
    expect(tv.focused, 'OK');
    await tv.ok();
    expect(tv.focused, contains('Needs a connection'));

    await tv.back();
    await tv.right();
    await tv.right();
    await tv.down();
    await tv.down();
    expect(tv.focused, contains('Needs a connection'));
    await tv.ok();
    expect(find.byType(TvPlayerScreen), findsNothing);
    expect(tv.focused, 'OK');
  });

  testWidgets('back, on a download: the focus stays on it, nothing moves', (
    tester,
  ) async {
    final tv = await pump(tester, downloads: _downloads(), library: _library());
    await tv.right();
    final card = rectOf(tester, find.byType(TvPosterCard).at(1));
    reach.comeBack();
    await tester.pumpAndSettle();
    expect(find.byType(TvOfflineNotice), findsNothing);
    expect(find.byType(TvHomeHero), findsOneWidget);
    expect(tv.focused, 'A show');
    expect(rectOf(tester, find.byType(TvPosterCard).at(1)), card);
    await tv.up();
    expect(tv.focused, 'Play');

    // Until Home is left
    await tv.up();
    await tv.right();
    await tv.left();
    expect(tv.focused, 'Home');
    expect(find.byType(TvSavedRow), findsNothing);
    await tv.down();
    expect(tv.focused, 'Play');
  });

  testWidgets('back, on a Continue card: the focus stays on it', (
    tester,
  ) async {
    final tv = await pump(tester, downloads: _downloads(), library: _library());
    await tv.down();
    await tv.right();
    expect(tv.focused, 'Title 9, Needs a connection');
    final card = rectOf(tester, find.text('Title 9'));
    reach.comeBack();
    await tester.pumpAndSettle();
    expect(tv.focused, 'Title 9, 80 min left');
    expect(rectOf(tester, find.text('Title 9')), card);
  });

  testWidgets('back, on Try again: it keeps the focus until the hero is in, '
      'then Play', (tester) async {
    final banners = Completer<Object?>();
    final fixtures = fixtureApi();
    final tv = await pump(
      tester,
      downloads: _downloads(),
      api: FakeApiClient([
        FakeApiClient.path('banner/', (ApiRequest _) => banners.future),
        ...fixtures.routes,
      ]),
    );
    await tv.up();
    final button = rectOf(tester, find.text('Try again'));
    reach.comeBack();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(TvOfflineNotice), findsOneWidget);
    expect(find.byType(BulbLoader), findsOneWidget);
    expect(find.text("YOU'RE OFFLINE").hitTestable(), findsNothing);
    expect(tv.focused, 'Try again');
    expect(rectOf(tester, find.text('Try again')), button);
    final real = await tester.runAsync(
      () => fixtures.fetch(const ApiRequest('banner/level/0')),
    );
    banners.complete(real);
    await tester.pumpAndSettle();
    expect(tv.focused, 'Play');
  });

  testWidgets('back, but the hero fails: its own Try again has the focus', (
    tester,
  ) async {
    final tv = await pump(
      tester,
      api: fixtureApi([
        FakeApiClient.path(
          'banner/',
          (ApiRequest _) => const ApiException(ApiErrorKind.http),
        ),
      ]),
    );
    expect(tv.focused, 'Try again');
    reach.comeBack();
    await tester.pumpAndSettle();
    expect(find.byType(TvOfflineNotice), findsNothing);
    expect(tv.focused, 'Try again');
  });

  testWidgets('Try again: busy while it asks, then Home', (tester) async {
    final tv = await pump(tester);
    final asked = reach.checks;
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    expect(find.byType(BulbLoader), findsOneWidget);
    expect(reach.checks, greaterThan(asked));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.byType(BulbLoader), findsNothing);
    expect(tv.focused, 'Try again');
    reach.answers = true;
    await tv.ok();
    expect(tv.focused, 'Play');
  });

  testWidgets('gone while Home is loaded: nothing changes', (tester) async {
    final tv = await pump(tester, downloads: _downloads(), answers: true);
    await tv.down();
    final (path, label) = (tv.focusPath, tv.focused);
    reach.lose();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byType(TvOfflineNotice), findsNothing);
    expect((tv.focusPath, tv.focused), (path, label));
  });

  for (final language in ['en', 'ar']) {
    for (final full in [true, false]) {
      testWidgets('no traps ${full ? 'with' : 'without'} downloads '
          '($language)', (tester) async {
        await expectNoTraps(
          tester,
          pumpScreen: () => pump(
            tester,
            network: true,
            downloads: full ? _downloads() : null,
            library: _library(),
            language: language,
          ),
          leftScreen: () => _exits.isNotEmpty,
          backChecks: 6,
        );
      });
    }
  }
}
