import 'dart:async';

import 'package:cinemakom/app/catalog_providers.dart';
import 'package:cinemakom/app/widgets/error_view.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/network/api_providers.dart';
import 'package:cinemakom/core/network/reachability_providers.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/paging/media_sources.dart';
import 'package:cinemakom/data/paging/paged_media.dart';
import 'package:cinemakom/data/parsers/category_parser.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_harness.dart';
import '../helpers/fake_reachability.dart';
import '../repositories/fake_api_client.dart';
import '../tv/tv_driver.dart';

/// What the app says while Cinemana can't be reached, and that it loads by
/// itself when it's back (docs/OFFLINE.md §4.4, §4.6).
void main() {
  // Home's headline, and the line under it
  const offlineText = "YOU'RE OFFLINE";
  const wrongNetwork =
      'It only works on Earthlink. If you use a VPN, turn it off.';
  const noInternet = "You're connected, but nothing is getting through.";
  const down = 'CINEMANA IS DOWN';

  /// Lets an away check run out (it tries for 4 s with the network up).
  Future<void> settle(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  }

  testWidgets('opened without a network: says so, then Home fills by itself', (
    tester,
  ) async {
    final reach = FakeReachability(answers: false, online: false);
    await pumpApp(tester, reach: reach, api: gated(fixtureApi(), reach));
    expect(find.text(offlineText), findsWidgets);
    expect(find.text('TENET'), findsNothing);

    reach.comeBack();
    await tester.pumpAndSettle();
    expect(find.text(offlineText), findsNothing);
    expect(find.byType(ErrorView), findsNothing);
    expect(find.text('TENET'), findsOneWidget);
  });

  testWidgets('opened on mobile data: names Earthlink', (tester) async {
    final reach = FakeReachability(answers: false);
    await pumpApp(tester, reach: reach, api: gated(fixtureApi(), reach));
    await settle(tester);
    expect(find.text(wrongNetwork), findsWidgets);
    expect(find.text(offlineText), findsNothing);
  });

  testWidgets('names Earthlink before the status page has answered', (
    tester,
  ) async {
    final reach = FakeReachability(answers: false);
    final page = Completer<Object?>();
    await pumpApp(
      tester,
      reach: reach,
      api: FakeApiClient([
        ((r) => r.path.contains('statuspage.io'), (_) => page.future),
        ...gated(fixtureApi(), reach).routes,
      ]),
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pump();
    expect(find.text(wrongNetwork), findsWidgets);
    page.complete(const {
      'components': [
        {'id': '1', 'name': 'Cinemana', 'status': 'major_outage'},
      ],
    });
    await tester.pumpAndSettle();
    expect(find.text(down), findsWidgets);
    expect(find.text(wrongNetwork), findsNothing);
  });

  testWidgets('Wi-Fi without internet: the status page is silent too', (
    tester,
  ) async {
    final reach = FakeReachability(answers: false);
    await pumpApp(
      tester,
      reach: reach,
      api: gated(fixtureApi(), reach, statusPage: () => false),
    );
    await settle(tester);
    expect(find.text(noInternet), findsWidgets);
    expect(find.text(wrongNetwork), findsNothing);
  });

  // Seen on the phone just after its switch to mobile data
  testWidgets('a status page that is only slow says nothing about the '
      'internet', (tester) async {
    final reach = FakeReachability(answers: false);
    await pumpApp(
      tester,
      reach: reach,
      hostLookup: (_) async => true,
      api: gated(fixtureApi(), reach, statusPage: () => false),
    );
    await settle(tester);
    expect(find.text(wrongNetwork), findsWidgets);
    expect(find.text(noInternet), findsNothing);
  });

  testWidgets('no internet is asked about again', (tester) async {
    final reach = FakeReachability(answers: false);
    var found = false;
    await pumpApp(
      tester,
      reach: reach,
      hostLookup: (_) async => found,
      api: gated(fixtureApi(), reach, statusPage: () => false),
    );
    await settle(tester);
    expect(find.text(noInternet), findsWidgets);
    found = true;
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(find.text(wrongNetwork), findsWidgets);
    expect(find.text(noInternet), findsNothing);
  });

  testWidgets('the status page says it is down: that is the reason', (
    tester,
  ) async {
    final reach = FakeReachability(answers: false);
    await pumpApp(
      tester,
      reach: reach,
      api: FakeApiClient([
        FakeApiClient.path('https://6b1m6vnfz2jk', const {
          'components': [
            {'id': '1', 'name': 'Cinemana', 'status': 'major_outage'},
          ],
        }),
        ...gated(fixtureApi(), reach).routes,
      ]),
    );
    await settle(tester);
    expect(find.text(down), findsWidgets);
  });

  testWidgets('Try again asks Cinemana at once', (tester) async {
    final reach = FakeReachability(answers: false, online: false);
    await pumpApp(tester, reach: reach, api: gated(fixtureApi(), reach));
    // It answers now, and the app hasn't heard
    reach.answers = true;
    await tester.tap(find.text('Try again').first);
    await tester.pumpAndSettle();
    expect(find.text('TENET'), findsOneWidget);
    expect(find.byType(ErrorView), findsNothing);
  });

  testWidgets('what is on screen stays when the connection goes', (
    tester,
  ) async {
    final reach = FakeReachability();
    await pumpApp(tester, reach: reach, api: gated(fixtureApi(), reach));
    reach.lose(network: false);
    await settle(tester);
    expect(find.text('TENET'), findsOneWidget);
    expect(find.text(offlineText), findsNothing);
  });

  testWidgets('a tab that is hidden loads when it is shown', (tester) async {
    final reach = FakeReachability(answers: false, online: false);
    final api = gated(fixtureApi(), reach);
    await pumpApp(tester, reach: reach, api: api);
    await tapTab(tester, 'Settings');
    reach.comeBack();
    await tester.pumpAndSettle();
    await tapTab(tester, 'Home');
    expect(find.text('TENET'), findsOneWidget);
    expect(find.byType(ErrorView), findsNothing);
  });

  testWidgets('the same in Arabic, on a desktop window', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    final reach = FakeReachability(answers: false);
    await pumpApp(
      tester,
      reach: reach,
      api: gated(fixtureApi(), reach),
      store: MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
      width: 1280,
      height: 800,
      devicePixelRatio: 1,
    );
    await settle(tester);
    expect(find.textContaining('إيرثلنك'), findsWidgets);
    reach.comeBack();
    await tester.pumpAndSettle();
    expect(find.byType(ErrorView), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  group('TV', () {
    testWidgets('Home says why, and fills by itself with focus on Play', (
      tester,
    ) async {
      final reach = FakeReachability(answers: false);
      await pumpApp(
        tester,
        tv: true,
        reach: reach,
        api: gated(fixtureApi(), reach),
      );
      await settle(tester);
      final tv = TvDriver(tester);
      expect(find.text(wrongNetwork), findsWidgets);
      expect(tv.focused, 'Try again');

      reach.comeBack();
      await tester.pumpAndSettle();
      expect(find.byType(ErrorText), findsNothing);
      expect(tv.focused, 'Play');
    });

    testWidgets('Try again asks at once', (tester) async {
      final reach = FakeReachability(answers: false, online: false);
      await pumpApp(
        tester,
        tv: true,
        reach: reach,
        api: gated(fixtureApi(), reach),
      );
      final tv = TvDriver(tester);
      expect(tv.focused, 'Try again');
      reach.answers = true;
      await tv.ok();
      expect(find.byType(ErrorText), findsNothing);
      expect(tv.focused, 'Play');
    });
  });

  group('providers', () {
    (ProviderContainer, FakeReachability, FakeApiClient) container({
      bool answers = true,
    }) {
      final reach = FakeReachability(answers: answers, online: answers);
      final api = gated(fixtureApi(), reach);
      final c = ProviderContainer(
        retry: noRetry,
        overrides: [
          preferenceStoreProvider.overrideWith(
            (ref) => MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
          ),
          apiClientProvider.overrideWithValue(api),
          reachabilityProvider.overrideWithValue(reach),
        ],
      );
      addTearDown(c.dispose);
      addTearDown(reach.dispose);
      return (c, reach, api);
    }

    test('the built-in genres give way to the real ones', () async {
      final (c, reach, _) = container(answers: false);
      await c.read(preferenceStoreProvider.future);
      reach.start();
      await pumpEventQueue();
      c.listen(genresProvider, (_, _) {});
      expect(await c.read(genresProvider.future), same(fallbackGenres));
      reach.comeBack();
      await pumpEventQueue();
      expect(c.read(genresProvider).value, isNot(same(fallbackGenres)));
    });

    test('a list cut half way keeps its titles and goes on', () async {
      final (c, reach, api) = container();
      await c.read(preferenceStoreProvider.future);
      reach.start();
      await pumpEventQueue();
      const source = CatalogSource(VideoKind.movies, SortOrder.mostViewed);
      final provider = pagedMediaProvider(source);
      c.listen(provider, (_, _) {});
      await pumpEventQueue();
      final shown = c.read(provider).items.length;
      expect(shown, greaterThan(0));

      reach.lose(network: false);
      await pumpEventQueue();
      await c.read(provider.notifier).loadMore();
      expect(c.read(provider).error, isA<ApiException>());
      expect(c.read(provider).items, hasLength(shown));

      final asked = api.requests.length;
      reach.comeBack();
      await pumpEventQueue();
      expect(c.read(provider).error, isNull);
      expect(api.requests, hasLength(asked + 1), reason: 'that page, once');
    });

    test('an error Cinemana sent itself is not tried again', () async {
      final (c, reach, _) = container();
      reach.start();
      await pumpEventQueue();
      var asked = 0;
      final provider = FutureProvider<void>(
        (ref) => ref.orWhenBack(() async {
          asked++;
          throw const ApiException(ApiErrorKind.http, statusCode: 500);
        }),
      );
      c.listen(provider, (_, _) {}, onError: (_, _) {});
      await pumpEventQueue();
      reach.lose(network: false);
      await pumpEventQueue();
      reach.comeBack();
      await pumpEventQueue();
      expect(asked, 1);
    });

    test('back while the request was still failing: asked again', () async {
      final (c, reach, _) = container(answers: false);
      reach.start();
      await pumpEventQueue();
      var asked = 0;
      final provider = FutureProvider<int>(
        (ref) => ref.orWhenBack(() async {
          if (++asked > 1) return asked;
          reach.comeBack();
          await pumpEventQueue();
          throw const ApiException(ApiErrorKind.timeout);
        }),
      );
      c.listen(provider, (_, _) {}, onError: (_, _) {});
      await pumpEventQueue();
      expect(c.read(provider).value, 2);
    });
  });
}
