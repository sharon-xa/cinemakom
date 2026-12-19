import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/navigation_args.dart';
import 'package:cinemakom/app/router.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/repositories/media_repository.dart';
import 'package:cinemakom/tv/tv_app.dart';
import 'package:cinemakom/tv/tv_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/app_harness.dart';
import '../repositories/fake_api_client.dart';
import '../tv/tv_driver.dart';

// A title search still lists but Cinemana has no record of (257179,
// Detectorists, 2026-12-20; docs/API.md §2).

const _gone = ApiException(ApiErrorKind.http, statusCode: 400);
const _broken = ApiException(ApiErrorKind.http, statusCode: 500);

MediaItem _item(VideoKind kind) => MediaItem(
  id: '257179',
  title: const LocalizedText(en: 'Detectorists'),
  kind: kind,
);

const _series =
    "Cinemana no longer lists this series, so its episodes can't be shown.";
const _movie = 'Cinemana no longer lists this title, so it may not play.';

void main() {
  Future<void> open(
    WidgetTester tester, {
    VideoKind kind = VideoKind.series,
    bool fromList = true,
    bool tv = false,
    String lang = 'en',
    Object? details = _gone,
    Object? episodes = _gone,
  }) async {
    await tester.pumpWidget(const SizedBox());
    await pumpApp(
      tester,
      tv: tv,
      store: MemoryPreferenceStore({PreferenceKeys.language: lang}),
      api: fixtureApi([
        FakeApiClient.path('allVideoInfo/', details),
        if (episodes != null) FakeApiClient.path('videoSeason/', episodes),
      ]),
    );
    final c = ProviderScope.containerOf(
      tester.element(find.byType(tv ? TvApp : CinemakomApp)),
    );
    final router = tv ? c.read(tvRouterProvider) : c.read(routerProvider);
    router.push(
      '/home/title/257179',
      extra: fromList ? TitleArgs(_item(kind)) : null,
    );
    await tester.pumpAndSettle();
  }

  test('400 is no record; other failures are still failures', () async {
    Future<Object?> details(ApiException e) =>
        MediaRepository(FakeApiClient([FakeApiClient.path('allVideoInfo/', e)]))
            .details('1');
    expect(await details(_gone), isNull);
    await expectLater(details(_broken), throwsA(isA<ApiException>()));
  });

  for (final tv in [false, true]) {
    final where = tv ? 'TV' : 'phone';

    testWidgets('$where: a series says so once, without Try again, and keeps '
        'Play', (tester) async {
      await open(tester, tv: tv);
      expect(find.text(_series), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      expect(find.textContaining('Something went wrong'), findsNothing);
      expect(find.text('Play'), findsOneWidget);
      if (tv) expect(TvDriver(tester).focused, 'Play');
    });

    testWidgets('$where: a movie', (tester) async {
      await open(tester, tv: tv, kind: VideoKind.movies);
      expect(find.text(_movie), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('$where: in Arabic', (tester) async {
      await open(tester, tv: tv, lang: 'ar');
      expect(
        find.text('لم يعد سينمانا يعرض هذا المسلسل، لذلك لا يمكن عرض حلقاته.'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('$where: without a record but with its episodes, no message', (
      tester,
    ) async {
      await open(tester, tv: tv, episodes: null);
      expect(find.text(_series), findsNothing);
      expect(find.textContaining('Something went wrong'), findsNothing);
    });

    testWidgets("$where: Cinemana's own trouble still says so", (tester) async {
      await open(tester, tv: tv, details: _broken, episodes: _broken);
      expect(find.text(_series), findsNothing);
      expect(
        find.text("Something went wrong on Cinemana's side."),
        findsOneWidget,
      );
    });

    testWidgets('$where: opened by its address', (tester) async {
      await open(tester, tv: tv, fromList: false);
      expect(
        find.text("This title isn't available on Cinemana."),
        findsOneWidget,
      );
      expect(find.text('Try again'), findsNothing);
    });
  }
}
