import 'package:cinemakom/features/details/widgets/poster_viewer.dart';
import 'package:cinemakom/features/settings/activity_log_flow.dart';
import 'package:cinemakom/features/settings/report_flow.dart';
import 'package:cinemakom/features/updates/update_providers.dart';

import 'dart:io';

import 'package:cinemakom/core/downloads/connectivity_monitor.dart';
import 'package:cinemakom/data/repositories/status_repository.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/features/downloads/download_flow.dart';
import 'package:cinemakom/tv/tv_app.dart';
import 'package:cinemakom/core/platform/background_activity.dart';
import 'package:cinemakom/core/platform/full_screen.dart';
import 'package:cinemakom/core/platform/storage_space.dart';
import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/shell/top_bar.dart';
import 'package:cinemakom/app/widgets/pressable.dart';
import 'package:cinemakom/app/shell/floating_tab_bar.dart';
import 'package:cinemakom/app/widgets/media_image.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_providers.dart';
import 'package:cinemakom/core/network/reachability_providers.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/core/storage/saved_posters.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/features/player/player_controller.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../fixture.dart';
import 'fake_log_actions.dart';
import '../features/player/fake_engine.dart';
import '../repositories/fake_api_client.dart';
import 'fake_downloader.dart';
import 'fake_poster_files.dart';
import 'fake_file_check.dart';
import 'fake_no_media_folder.dart';
import 'fake_reachability.dart';
import 'fake_saved_posters.dart';

typedef Route = (bool Function(ApiRequest), Object? Function(ApiRequest));

/// The 0-based page or offset a request asks for (path or query).
int requestedPage(ApiRequest r) {
  final path = RegExp(r'/(?:page|pageNumber|offset)/(\d+)').firstMatch(r.path);
  if (path != null) return int.parse(path[1]!);
  final q = r.query['page'] ?? r.query['offset'];
  return q == null ? 0 : int.parse('$q');
}

/// Answers with fixture [name] for the first page and nothing after it.
Route firstPage(String prefix, String name, {Object? empty = const []}) =>
    FakeApiClient.path(
      prefix,
      (ApiRequest r) => requestedPage(r) == 0 ? fixture(name) : empty,
    );

/// Every endpoint the app calls, answered from the captured fixtures.
/// Put [overrides] first to change one endpoint.
FakeApiClient fixtureApi([List<Route> overrides = const []]) => FakeApiClient([
  ...overrides,
  FakeApiClient.fixtureAt('banner/', 'banners'),
  FakeApiClient.fixtureAt('videoGroups/', 'video_groups_en'),
  firstPage('featuredMovies/', 'featured'),
  firstPage('latestMovies/', 'latest_movies'),
  firstPage('latestSeries/', 'latest_series'),
  FakeApiClient.path(
    'video/V/2/',
    (ApiRequest r) => requestedPage(r) != 0
        ? const []
        : r.path.contains('video_title_search')
        ? fixture('title_search')
        : fixture('catalog_movies_most_viewed'),
  ),
  FakeApiClient.fixtureAt('mainCategories', 'main_categories_ar'),
  FakeApiClient.fixtureAt('subCategories', 'sub_categories_en'),
  FakeApiClient.fixtureAt('categoryLangFreqVideo', 'category_languages'),
  firstPage(
    'videosByCategoryAndLanguage',
    'videos_by_category_and_language',
    empty: const {'info': [], 'offset': 60},
  ),
  firstPage(
    'videosByCategory',
    'videos_by_category',
    empty: const {'info': [], 'offset': 60},
  ),
  firstPage('AdvancedSearch', 'advanced_search_series'),
  FakeApiClient.path(
    'allVideoInfo/',
    (ApiRequest r) => r.path.contains('/4328')
        ? fixture('video_info_series')
        : fixture('video_info_movie'),
  ),
  FakeApiClient.fixtureAt('videoSeason/', 'series_episodes'),
  FakeApiClient.fixtureAt('transcoddedFiles/', 'streams_movie'),
  FakeApiClient.fixtureAt('translationFiles/', 'subtitles_movie'),
  FakeApiClient.fixtureAt('video_thumbnails/', 'thumbnails_none'),
  FakeApiClient.fixtureAt('https://recommend', 'recommendations'),
  FakeApiClient.fixtureAt('relatedVideos/', 'related_movie'),
  FakeApiClient.fixtureAt('staff/actorID/', 'staff'),
  FakeApiClient.fixtureAt('getVideosByIds', 'videos_by_ids'),
  FakeApiClient.fixtureAt('https://6b1m6vnfz2jk', 'service_status'),
]);

/// Pumps the whole app at [width]×[height] dp on [store] (English chosen by
/// default) with [api] behind every repository, no network images, and
/// [engine] (a [FakeEngine]) instead of media_kit. [noMedia] stands in for
/// the download folder's `.nomedia` (docs/DOWNLOADS.md §5.6a).
Future<void> pumpApp(
  WidgetTester tester, {
  MemoryPreferenceStore? store,
  FakeApiClient? api,

  /// Whether Cinemana can be reached; by default it can.
  FakeReachability? reach,

  /// Whether a host's name is found; by default it isn't (a status page that
  /// can't be read then means no internet).
  HostLookup? hostLookup,
  FakeEngine? engine,
  MemoryLibraryRepository? library,
  MemoryDownloadStore? downloads,
  FakeDownloader? downloader,

  /// Finished-file checks; by default each passes at once.
  FakeFileChecks? fileChecks,
  FakeFullScreen? fullScreen,
  double width = 390,
  double height = 844,
  double? devicePixelRatio,
  bool tv = false,
  int? freeSpace,
  FakeLogActions? logActions,
  NoMediaFolder? noMedia,
  FakePosterFiles? posterFiles,
  BackgroundActivity? background,

  /// The latest release's tag on the website; by default it can't be read.
  Future<String?> Function()? latestTag,
}) async {
  // The TV UI draws at 960 × 540 dp, ratio 2 (docs/TV.md §6.1, the TCL).
  if (tv) {
    width = 960;
    height = 540;
  }
  final ratio = devicePixelRatio ?? (tv ? 2.0 : 3.0);
  tester.view
    ..physicalSize = Size(width, height) * ratio
    ..devicePixelRatio = ratio;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      retry: noRetry,
      overrides: [
        preferenceStoreProvider.overrideWith(
          (ref) =>
              store ?? MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
        ),
        apiClientProvider.overrideWithValue(api ?? fixtureApi()),
        reachabilityProvider.overrideWith((ref) {
          final r = reach ?? FakeReachability();
          ref.onDispose(r.dispose);
          return r;
        }),
        networkImagesProvider.overrideWithValue(false),
        hostLookupProvider.overrideWithValue(hostLookup ?? (_) async => false),
        playerEngineFactoryProvider.overrideWithValue(
          () => engine ?? FakeEngine(),
        ),
        libraryRepositoryProvider.overrideWithValue(
          library ?? MemoryLibraryRepository(),
        ),
        fullScreenProvider.overrideWithValue(fullScreen ?? FakeFullScreen()),
        downloadStoreProvider.overrideWithValue(
          downloads ?? MemoryDownloadStore(),
        ),
        downloaderProvider.overrideWithValue(downloader ?? FakeDownloader()),
        // A fake clock never lets a check's isolate answer.
        fileCheckProvider.overrideWithValue(
          (fileChecks ?? FakeFileChecks()).start,
        ),
        connectivityMonitorProvider.overrideWithValue(
          const AlwaysOnlineConnectivity(),
        ),
        downloadFreeSpaceProvider.overrideWithValue(() async => freeSpace),
        activityLogActionsProvider.overrideWithValue(
          logActions ?? FakeLogActions(),
        ),
        bugReportInfoProvider.overrideWith(
          (ref) async => (version: '1.0.0 (1)', device: 'Test device'),
        ),
        latestTagProvider.overrideWithValue(latestTag ?? () async => null),
        savedPostersProvider.overrideWithValue(FakeSavedPosters()),
        noMediaFolderProvider.overrideWithValue(noMedia ?? FakeNoMediaFolder()),
        backgroundActivityProvider.overrideWithValue(
          background ?? FakeBackgroundActivity(),
        ),
        posterFilesProvider.overrideWithValue(posterFiles ?? FakePosterFiles()),
        downloadRootProvider.overrideWithValue(
          () async => (
            baseDirectory: 'root',
            directory: Directory.systemTemp.createTempSync('dl-root').path,
          ),
        ),
      ],
      child: tv ? const TvApp() : const CinemakomApp(),
    ),
  );
  await tester.pumpAndSettle();
}

/// Android's background setting, allowed unless a test says.
class FakeBackgroundActivity implements BackgroundActivity {
  FakeBackgroundActivity({this.isAllowed = true});

  bool isAllowed;
  var opened = 0;

  @override
  Future<bool> allowed() async => isAllowed;

  @override
  Future<void> openAppInfo() async => opened++;
}

/// The desktop window's full screen, without a window.
class FakeFullScreen implements FullScreen {
  @override
  bool isOn = false;

  @override
  void set(bool on) => isOn = on;
}

TextDirection directionAt(WidgetTester tester, Finder finder) =>
    Directionality.of(tester.element(finder));

/// The navigation tab named [label], whatever the layout: on the phone's
/// floating bar a tab is an icon with its name as a tooltip; on the top bar
/// a text tab or a round button (Settings, and Search in a narrow window)
/// whose spoken label starts with its name. Search in a wide top bar is its
/// field. Evaluated when called, so call it where the tap happens.
Finder findTab(String label) {
  final floating = find.descendant(
    of: find.byType(FloatingTabBar),
    // material_ui's Tooltip, which flutter_test's find.byTooltip doesn't
    // know.
    matching: find.byWidgetPredicate((w) => w is Tooltip && w.message == label),
  );
  if (floating.evaluate().isNotEmpty) return floating;
  final top = find.descendant(
    of: find.byType(TopBar),
    matching: find.byWidgetPredicate(
      (w) =>
          w is Pressable &&
          (w.label?.startsWith('$label\n') == true ||
              w.label?.startsWith('$label, ') == true),
    ),
  );
  if (top.evaluate().isNotEmpty) return top;
  final field = find.byKey(const ValueKey('top-bar-search'));
  if (field.evaluate().isNotEmpty && _isSearch(label)) return field;
  return find.text(label);
}

bool _isSearch(String label) => label == 'Search' || label == 'البحث';

/// The page's own scroll view: the first vertical one (on desktop the top
/// bar's search field, a horizontal one, comes before the page).
Finder get pageScroll => find
    .byWidgetPredicate(
      (w) =>
          w is Scrollable &&
          axisDirectionToAxis(w.axisDirection) == Axis.vertical,
    )
    .first;

/// Taps the navigation tab named [label] ([findTab]) and settles.
Future<void> tapTab(WidgetTester tester, String label) async {
  await tester.tap(findTab(label));
  await tester.pumpAndSettle();
}
