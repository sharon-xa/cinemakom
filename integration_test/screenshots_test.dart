// Drives the real app (real fonts, real rendering) through the shell
// screens and saves a PNG of each, for design review:
//
//   fvm flutter test integration_test/screenshots_test.dart -d linux
//
// On desktop the PNGs go to $SCREENSHOT_DIR (default build/screenshots).
// On Android they go to the app's cache folder; pull them with
//   adb exec-out run-as io.github.sharon_xa.cinemakom \
//     tar -C cache/screenshots -c . | tar -x -C <folder>
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cinemakom/core/player/media_kit_engine.dart';
import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/router.dart';
import 'package:cinemakom/app/widgets/media_image.dart';
import 'package:cinemakom/app/widgets/controls.dart';
import 'package:cinemakom/app/widgets/poster_card.dart';
import 'package:cinemakom/app/widgets/row_scroller.dart';
import 'package:cinemakom/app/widgets/pressable.dart';
import 'package:cinemakom/features/details/widgets/poster_viewer.dart';
import 'package:cinemakom/features/library/widgets/favorite_button.dart';
import 'package:cinemakom/features/settings/widgets/settings_group.dart';
import 'package:cinemakom/features/staff/widgets/person_photo.dart';
import 'package:cinemakom/features/updates/update_providers.dart';
import 'package:flutter/gestures.dart'
    show
        PointerDeviceKind,
        PointerDownEvent,
        PointerEvent,
        PointerMoveEvent,
        PointerUpEvent,
        kPrimaryButton,
        kSecondaryButton;
import 'package:cinemakom/features/home/widgets/home_hero.dart';
import 'package:cinemakom/core/network/api_endpoints.dart' show VideoKind;
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/downloads_repository.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:material_ui/material_ui.dart'
    show
        CustomSingleChildLayout,
        FocusManager,
        Icons,
        Scrollable,
        SizedBox,
        SliverGrid,
        TextField,
        Tooltip,
        ValueKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';

import '../test/helpers/fake_downloader.dart';
import '../test/helpers/fake_file_check.dart';

final _dir = Directory(
  Platform.isAndroid
      ? '${Directory.systemTemp.path}/screenshots'
      : Platform.environment['SCREENSHOT_DIR'] ?? 'build/screenshots',
)..createSync(recursive: true);

/// Lets real time pass (live API calls, images) while pumping frames.
/// pumpAndSettle can't be used: the bulb loader animates while loading.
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
    // The root layer already scales by the device pixel ratio, so capture
    // its physical-pixel bounds at ratio 1.
    final image = await layer.toImage(
      Offset.zero & (view.size * tester.view.devicePixelRatio),
    );
    final png = await image.toByteData(format: ui.ImageByteFormat.png);
    File('${_dir.path}/$name.png').writeAsBytesSync(png!.buffer.asUint8List());
  });
}

Future<void> _pump(
  WidgetTester tester,
  MemoryPreferenceStore store,
  Size size, {
  LibraryRepository? library,
  DownloadStore? downloads,
  Downloader? downloader,
  String? latestTag,
}) async {
  tester.view
    ..physicalSize = size * 2
    ..devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      retry: noRetry,
      overrides: [
        preferenceStoreProvider.overrideWith((ref) => store),
        latestTagProvider.overrideWithValue(() async => latestTag),
        // Always in memory: the real database would carry watch progress
        // from one run to the next ("Resume" instead of "Play"), and the
        // real downloader can't be started again in each test.
        libraryRepositoryProvider.overrideWithValue(
          library ?? MemoryLibraryRepository(),
        ),
        downloadStoreProvider.overrideWithValue(
          downloads ?? MemoryDownloadStore(),
        ),
        downloaderProvider.overrideWithValue(downloader ?? FakeDownloader()),
        // A check that never answers: a "Checking" row stays checking
        fileCheckProvider.overrideWithValue(
          (FakeFileChecks()..hold = true).start,
        ),
      ],
      child: const CinemakomApp(),
    ),
  );
  await _wait(tester, 500);
}

/// Pushes [location] on the current tab, as tapping a list item would.
Future<void> _push(WidgetTester tester, String location) async {
  ProviderScope.containerOf(tester.element(find.byType(CinemakomApp)))
      .read(routerProvider)
      .push(location);
  await _wait(tester, 500);
}

/// Sends [event] as if the mouse sent it, so the test binding doesn't draw
/// its crosshair for a held pointer into the screenshot.
void _fromDevice(WidgetTester tester, PointerEvent event) {
  final binding = tester.binding as LiveTestWidgetsFlutterBinding;
  final was = binding.shouldPropagateDevicePointerEvents;
  binding.shouldPropagateDevicePointerEvents = true;
  binding.handlePointerEventForSource(event);
  binding.shouldPropagateDevicePointerEvents = was;
}

/// Hovers [target] with the mouse and saves `<name>-hover`, then holds the
/// button down and saves `<name>-press`. The pointer leaves before it lets
/// go, so nothing opens (docs/DESKTOP.md §6).
Future<void> _hoverAndPress(
  WidgetTester tester,
  TestGesture mouse,
  Finder target,
  String name,
) async {
  final at = tester.getCenter(target.first);
  await mouse.moveTo(at);
  await _shot(tester, '$name-hover', wait: 500);
  const away = Offset(1, 799);
  const pointer = 900;
  _fromDevice(
    tester,
    PointerDownEvent(
      pointer: pointer,
      device: 1,
      kind: PointerDeviceKind.mouse,
      position: at,
    ),
  );
  await _shot(tester, '$name-press', wait: 500);
  _fromDevice(
    tester,
    PointerMoveEvent(
      pointer: pointer,
      device: 1,
      kind: PointerDeviceKind.mouse,
      position: away,
      delta: away - at,
      buttons: kPrimaryButton,
    ),
  );
  _fromDevice(
    tester,
    const PointerUpEvent(
      pointer: pointer,
      device: 1,
      kind: PointerDeviceKind.mouse,
      position: away,
    ),
  );
  await mouse.moveTo(away);
  await _wait(tester, 300);
}

/// The mouse's hover and press looks (docs/DESKTOP.md K1) on Home, Details
/// and Settings, in [language].
Future<void> _desktopStates(WidgetTester tester, String language) async {
  final tag = language == 'ar' ? '-ar' : '';
  await _pump(
    tester,
    MemoryPreferenceStore({PreferenceKeys.language: language}),
    const Size(1280, 800),
  );
  await _wait(tester, 6000);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(1, 799));
  await _shot(tester, '80-desktop-states-home$tag', wait: 500);
  await _hoverAndPress(
    tester,
    mouse,
    find.byType(PosterCard),
    '81-desktop-poster$tag',
  );
  await _hoverAndPress(
    tester,
    mouse,
    find.text(language == 'ar' ? 'تشغيل' : 'Play'),
    '82-desktop-play$tag',
  );
  await _hoverAndPress(
    tester,
    mouse,
    find.byType(FavoriteIconButton),
    '83-desktop-icon-button$tag',
  );
  await _push(tester, '/home/title/191463');
  await _wait(tester, 4000);
  await _hoverAndPress(
    tester,
    mouse,
    find.byType(FavoritePill),
    '84-desktop-outlined$tag',
  );
  // A genre chip under the synopsis (a chip's StateLayer leaves the focus
  // ring to the chip's border).
  await _hoverAndPress(
    tester,
    mouse,
    find.byWidgetPredicate((w) => w is StateLayer && !w.focusRing),
    '87-desktop-genre-chip$tag',
  );
  await tester.tap(_tab(language == 'ar' ? 'البحث' : 'Search'));
  await _wait(tester, 3000);
  await _hoverAndPress(
    tester,
    mouse,
    find.descendant(
      of: find.byType(SliverGrid),
      matching: find.byType(StateLayer),
    ),
    '88-desktop-genre-tile$tag',
  );
  await _hoverAndPress(
    tester,
    mouse,
    find.byType(FilterPill).at(1),
    '89-desktop-filter-chip$tag',
  );
  await tester.tap(_tab(language == 'ar' ? 'الإعدادات' : 'Settings'));
  await _wait(tester, 800);
  await _hoverAndPress(
    tester,
    mouse,
    find.byType(SettingsRow).at(1),
    '85-desktop-settings-row$tag',
  );
  // The keyboard's rings, for comparison: Tab (through the bar) to the
  // first settings row.
  await mouse.moveTo(const Offset(1, 799));
  for (var i = 0; i < 20; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    final focused = FocusManager.instance.primaryFocus?.context;
    if (focused?.findAncestorWidgetOfExactType<SettingsRow>() != null) break;
  }
  await _shot(tester, '86-desktop-keyboard-focus$tag', wait: 500);
  await mouse.removePointer();
}

/// Clicks [target] with the mouse that is already over the page.
Future<void> _click(
  WidgetTester tester,
  TestGesture mouse,
  Finder target,
) async {
  final at = tester.getCenter(target);
  await mouse.moveTo(at);
  await _wait(tester, 300);
  await mouse.down(at);
  await mouse.up();
  await _wait(tester, 800);
}

/// The rows' arrows with a mouse over them (docs/DESKTOP.md K3), at
/// 1280 × 800 in [language].
Future<void> _desktopRows(WidgetTester tester, String language) async {
  final tag = language == 'ar' ? '-ar' : '';
  await _pump(
    tester,
    MemoryPreferenceStore({PreferenceKeys.language: language}),
    const Size(1280, 800),
  );
  await _wait(tester, 6000);
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(1, 799));
  // The first row past the hero, with the mouse on its third poster.
  final row = find.byType(DesktopRowScroller).first;
  await mouse.moveTo(
    tester.getCenter(
      find.descendant(of: row, matching: find.byType(PosterCard)).at(2),
    ),
  );
  await _shot(tester, '90-desktop-row-arrows$tag', wait: 800);
  await _click(
    tester,
    mouse,
    find.descendant(of: row, matching: find.byIcon(Icons.chevron_right)),
  );
  await _shot(tester, '91-desktop-row-next-page$tag', wait: 500);
  await mouse.moveTo(const Offset(1, 799));

  // A series: its season chips (on a band of the page's colour) and cast.
  await _push(tester, '/home/title/4328');
  await _wait(tester, 4000);
  await tester.drag(_pageScroll, const Offset(0, -330));
  await _wait(tester, 1500);
  final season = find.text(language == 'ar' ? 'الموسم 1' : 'Season 1');
  await mouse.moveTo(tester.getCenter(season) + const Offset(0, 0));
  await _shot(tester, '92-desktop-season-chips$tag', wait: 800);
  final chips = find.ancestor(
    of: season,
    matching: find.byType(DesktopRowScroller),
  );
  await _click(
    tester,
    mouse,
    find.descendant(of: chips, matching: find.byIcon(Icons.chevron_right)),
  );
  await _shot(tester, '93-desktop-season-chips-next$tag', wait: 500);
  await mouse.moveTo(const Offset(1, 799));
  final cast = find.text(language == 'ar' ? 'طاقم العمل' : 'CAST AND CREW');
  await tester.scrollUntilVisible(cast, 300, scrollable: _pageScroll);
  await tester.drag(_pageScroll, const Offset(0, -150));
  await _wait(tester, 1500);
  final credits = find.ancestor(
    of: find.byType(PersonPhoto).first,
    matching: find.byType(DesktopRowScroller),
  );
  await mouse.moveTo(tester.getCenter(credits));
  await _shot(tester, '94-desktop-credits-arrows$tag', wait: 800);
  await mouse.removePointer();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  // Flutter's screenshots can't see the video layer: the texture instead.
  MediaKitEngine.videoLayerAllowed = false;
  const phone = Size(390, 844);

  testWidgets('phone: first launch, tabs, settings, Arabic', (tester) async {
    await _pump(tester, MemoryPreferenceStore(), phone);
    await _shot(tester, '01-phone-language-en');

    await tester.tap(find.text('العربية'));
    await _shot(tester, '02-phone-language-ar-preview');
    await tester.tap(find.text('English'));
    await _wait(tester, 500);
    await tester.tap(find.text('Continue'));
    await _shot(tester, '03-phone-home');

    await tester.tap(_tab('Library'));
    await _shot(tester, '04-phone-library');
    await tester.tap(_tab('Settings'));
    await _shot(tester, '05-phone-settings');

    // Settings → Help → Activity log, with what a session leaves in it.
    EventLog.instance
      ..record('player', 'open 3119279 at 10:00 (MediaKitEngine)')
      ..record('player', 'phase loading → ready · length 1:52:10 @ 10:00')
      ..record('net', 'GET banner/level/0 failed after 30012 ms: timeout')
      ..record('freeze', 'a frame took 912 ms (build 880, raster 32)')
      ..record('error', 'Bad state: no element\n#0 List.first')
      ..record('player', 'buffering false → true @ 12:31');
    await _push(tester, AppRoutes.activityLog);
    await _shot(tester, '05b-phone-activity-log');
    ProviderScope.containerOf(tester.element(find.byType(CinemakomApp)))
        .read(routerProvider)
        .pop();
    await _wait(tester, 500);

    await tester.tap(find.text('Default quality'));
    await _shot(tester, '06-phone-quality-sheet');
    // The sheet's choice, not the row's value behind it.
    await tester.tap(find.text('2160p · 4K').last);
    await _wait(tester, 500);

    await tester.tap(find.text('Language'));
    await _wait(tester, 500);
    await tester.tap(find.text('العربية').last);
    await _shot(tester, '07-phone-settings-ar');
    await tester.tap(_tab('الرئيسية'));
    await _shot(tester, '08-phone-home-ar');
  });

  // A newer version is out: Home's notice and Settings → Help.
  testWidgets('update notice', (tester) async {
    for (final (name, size) in [
      ('phone', phone),
      ('desktop', const Size(1280, 800)),
    ]) {
      for (final lang in ['en', 'ar']) {
        await tester.pumpWidget(const SizedBox());
        await _pump(
          tester,
          MemoryPreferenceStore({PreferenceKeys.language: lang}),
          size,
          latestTag: 'v99.1.0',
        );
        await _shot(tester, 'update-$name-home-$lang', wait: 5000);
        await tester.tap(_tab(lang == 'en' ? 'Settings' : 'الإعدادات'));
        await _wait(tester, 500);
        await tester.ensureVisible(
          find.text(lang == 'en' ? 'Check every day' : 'التحقق كل يوم'),
        );
        await _shot(tester, 'update-$name-settings-$lang', wait: 1000);
        // Up to date: the version installed, then a check.
        await tester.pumpWidget(const SizedBox());
        await _pump(
          tester,
          MemoryPreferenceStore({PreferenceKeys.language: lang}),
          size,
          latestTag: 'v1.0.0',
        );
        await tester.tap(_tab(lang == 'en' ? 'Settings' : 'الإعدادات'));
        await _wait(tester, 500);
        final check = find.text(
          lang == 'en' ? 'Check for updates' : 'التحقق من التحديثات',
        );
        await tester.ensureVisible(check);
        await _shot(tester, 'version-$name-settings-$lang', wait: 1000);
        await tester.tap(check);
        await _shot(tester, 'version-$name-checked-$lang', wait: 1000);
      }
    }
  });

  testWidgets('tablet: top bar', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      const Size(900, 700),
    );
    await tester.tap(_tab('Settings'));
    await _shot(tester, '09-tablet-settings');
  });

  testWidgets('desktop: top bar, dialog picker, Arabic', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      const Size(1280, 800),
    );
    await _shot(tester, '10-desktop-home');
    await tester.tap(_tab('Settings'));
    await _shot(tester, '11-desktop-settings');
    await tester.tap(find.text('Default subtitles'));
    await _shot(tester, '12-desktop-subtitle-dialog');
    await tester.tapAt(const Offset(20, 20));
    await _wait(tester, 500);
    await tester.tap(find.text('Language'));
    await _wait(tester, 500);
    await tester.tap(find.text('العربية').last);
    await _shot(tester, '13-desktop-settings-ar');
  });

  testWidgets('phone: browsing with live data', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      phone,
    );
    await _shot(tester, '20-phone-home-live', wait: 6000);
    await tester.drag(_pageScroll, const Offset(0, -700));
    await _shot(tester, '21-phone-home-rows', wait: 4000);

    // Details of the first banner: tapping the banner opens them (Play
    // starts the player, which this test must not leave open).
    await tester.drag(_pageScroll, const Offset(0, 2000));
    await _wait(tester, 500);
    await tester.tap(
      find
          .descendant(
            of: find.byType(HomeHero),
            matching: find.byType(MediaImage),
          )
          .hitTestable()
          .first,
    );
    await _shot(tester, '22-phone-details-hero', wait: 5000);
    await tester.tap(find.byTooltip('Back'));
    await _wait(tester, 500);

    await _push(tester, '/home/title/4328'); // Friends
    await _shot(tester, '23-phone-details-series', wait: 5000);
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -600));
    await _shot(tester, '24-phone-details-episodes', wait: 3000);
    await _push(tester, '/home/person/627'); // Jennifer Aniston
    await _shot(tester, '28-phone-person', wait: 5000);

    await tester.tap(_tab('Search'));
    await _wait(tester, 2000);
    await _shot(tester, '25-phone-search-empty');
    await tester.enterText(find.byType(TextField), 'batman');
    await _shot(tester, '26-phone-search-results', wait: 6000);
    await tester.tap(find.byTooltip('Clear search'));
    await _wait(tester, 2000);
    await tester.tap(find.text('Action').first);
    await _shot(tester, '27-phone-genre', wait: 6000);
  });

  // A library in memory (never the real database), refreshed from the API.
  MemoryLibraryRepository savedLibrary() {
    const min = Duration(minutes: 1);
    final now = DateTime.now();
    return MemoryLibraryRepository(
      [
        // Friends S1E1 finished: Up next is S1E2.
        WatchProgress(
          videoId: '4328',
          seriesId: '4328',
          season: 1,
          episode: 1,
          position: min * 22,
          duration: min * 22,
          updatedAt: now,
          title: const LocalizedText(en: 'Friends'),
          kind: VideoKind.series,
        ),
        WatchProgress(
          videoId: '3119279',
          position: min * 86,
          duration: min * 100,
          updatedAt: now.subtract(const Duration(hours: 1)),
          title: const LocalizedText(en: 'Eve of Destruction'),
          kind: VideoKind.movies,
        ),
      ],
      const [
        MediaItem(id: '3157703'),
        MediaItem(id: '4328', kind: VideoKind.series),
        MediaItem(id: '3119279'),
      ],
    );
  }

  testWidgets('phone: library with saved titles', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      phone,
      library: savedLibrary(),
    );
    await _wait(tester, 2000);
    await tester.tap(_tab('Library'));
    await _shot(tester, '60-phone-library-continue', wait: 5000);
    await tester.tap(find.text('Favorites'));
    await _shot(tester, '61-phone-library-favorites', wait: 4000);
    await tester.tap(_tab('Home'));
    await _wait(tester, 1000);
    await tester.drag(_pageScroll, const Offset(0, -500));
    await _shot(tester, '62-phone-home-continue', wait: 3000);
  });

  testWidgets('desktop: library', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      const Size(1280, 800),
      library: savedLibrary(),
    );
    await _wait(tester, 2000);
    await tester.tap(_tab('Library'));
    await _shot(tester, '65-desktop-library-continue', wait: 5000);
    await tester.tap(find.text('Favorites'));
    await _shot(tester, '66-desktop-library-favorites', wait: 4000);
  });

  testWidgets('phone: library in Arabic', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
      phone,
      library: savedLibrary(),
    );
    await _wait(tester, 2000);
    await tester.tap(_tab('مكتبتي'));
    await _shot(tester, '63-phone-library-continue-ar', wait: 5000);
    await _push(tester, '/library/title/3119279');
    await _shot(tester, '64-phone-details-favorite-ar', wait: 4000);
  });

  // Downloads in memory, with a fake engine that reports progress.
  (MemoryDownloadStore, FakeDownloader) savedDownloads() {
    const gb = 1024 * 1024 * 1024;
    const poster = 'https://cnth2.shabakaty.com/vascin-poster-images/';
    Download row(
      String id,
      String title,
      String image, {
      String? titleId,
      DownloadStatus status = DownloadStatus.complete,
      int? season,
      int? episode,
      int bytes = 2 * gb,
      DownloadProblem? problem,
      String quality = '1080p',
      bool startedOver = false,
    }) => Download(
      videoId: id,
      titleId: titleId ?? id,
      title: LocalizedText(en: title),
      posterUrl: '$poster$image',
      season: season,
      episode: episode,
      kind: season == null ? VideoKind.movies : VideoKind.series,
      quality: quality,
      baseDirectory: 'root',
      directory: Directory.systemTemp.path,
      fileName: '$id.mp4',
      status: status,
      problem: problem,
      startedOver: startedOver,
      totalBytes: bytes,
      addedAt: DateTime(2026, 11, 19),
    );
    const friends =
        '571730E3-AF79-2C62-E85F-968A41836EAC_poster_medium_thumb.jpg';
    final store = MemoryDownloadStore([
      row(
        '3157703',
        'The Beast',
        'EC21480E-8A60-E47C-05A8-1C2FC08888DC_poster_medium_thumb.jpg',
        status: DownloadStatus.running,
        bytes: 3 * gb,
      ),
      row(
        '3158531',
        'Heartland',
        '5F822ED6-2C66-ADCB-8B9C-12AE905FAAAE_poster_medium_thumb.jpg',
        status: DownloadStatus.failed,
        problem: DownloadProblem.noSpace,
      ),
      // docs/DOWNLOADS.md §13 (F5): a file being checked, one that came out
      // damaged (Download again), and one whose bytes were lost
      row(
        '301561',
        'Avengers: Endgame',
        '730ACA64-4DF2-55D8-1F93-82D5FC797DF1_poster_medium_thumb.jpg',
        status: DownloadStatus.checking,
        quality: '2160p',
        bytes: 16 * gb,
      ),
      row(
        '3158525',
        'Other Mommy',
        '688F6978-E550-3DC6-54C9-399FD85B4ADF_poster_medium_thumb.jpg',
        status: DownloadStatus.failed,
        problem: DownloadProblem.damaged,
      ),
      row(
        '3158537',
        'Never Surrender',
        '99A25CF4-2214-DDAF-797A-DB73DB8E21D8_poster_medium_thumb.jpg',
        // restarted from 0, no bytes yet: "Started over" until they come
        status: DownloadStatus.running,
        startedOver: true,
      ),
      row(
        '3119279',
        'Eve of Destruction',
        '4E5E5E90-65C3-D435-FEF5-F40D6D3A7BE4_poster_medium_thumb.jpg',
        quality: '720p',
        bytes: 283327732,
      ),
      for (var e = 1; e <= 3; e++)
        row(
          'f$e',
          'Friends',
          friends,
          titleId: '4328',
          season: 1,
          episode: e,
          bytes: 94415700,
          quality: '360p',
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
    return (store, downloader);
  }

  const beastProgress = DownloaderProgress(
    '3157703',
    fraction: 0.42,
    bytesPerSecond: 4.3 * 1024 * 1024,
    timeLeft: Duration(minutes: 7),
  );

  testWidgets('phone: downloads', (tester) async {
    final (store, downloader) = savedDownloads();
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      phone,
      downloads: store,
      downloader: downloader,
    );
    await _wait(tester, 1500);
    downloader.send(beastProgress);
    await tester.tap(_tab('Downloads'));
    await _shot(tester, '70-phone-downloads', wait: 4000);
    // A menu, then a question: the title never looks like a row.
    // TODO: fails since 2026-12-12: the floating tab bar covers this row, so
    // the press misses it and no menu opens. Scroll it up first.
    await tester.longPress(find.text('Friends'));
    await _shot(tester, '75-phone-downloads-menu', wait: 800);
    await tester.tap(find.text('Delete all episodes'));
    await _shot(tester, '76-phone-downloads-confirm', wait: 800);
    await tester.tap(find.text('Keep it'));
    await _wait(tester, 500);
    await tester.tap(find.text('Friends'));
    await _shot(tester, '71-phone-downloads-series', wait: 3000);
    await _push(tester, '/downloads/title/4328');
    await _wait(tester, 4000);
    await tester.drag(_pageScroll, const Offset(0, -700));
    await _shot(tester, '72-phone-details-episodes-download', wait: 3000);
    await _push(tester, '/downloads/title/3158531');
    await _shot(tester, '73-phone-details-movie-download', wait: 4000);
  });

  testWidgets('phone: downloads in Arabic', (tester) async {
    final (store, downloader) = savedDownloads();
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
      phone,
      downloads: store,
      downloader: downloader,
    );
    await _wait(tester, 1500);
    downloader.send(beastProgress);
    await tester.tap(_tab('التنزيلات'));
    await _shot(tester, '74-phone-downloads-ar', wait: 4000);
    await tester.tap(find.byTooltip('إلغاء التنزيل').first);
    await _shot(tester, '77-phone-downloads-confirm-ar', wait: 800);
  });

  testWidgets('desktop: browsing with live data', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      const Size(1280, 800),
    );
    await _shot(tester, '30-desktop-home-live', wait: 6000);
    await _push(tester, '/home/title/4328');
    await _shot(tester, '31-desktop-details-series', wait: 5000);
  });

  testWidgets('phone: Arabic browsing', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
      phone,
    );
    await _shot(tester, '40-phone-home-ar-live', wait: 6000);
    await _push(tester, '/home/title/4328');
    await _shot(tester, '41-phone-details-ar', wait: 5000);
    await _push(tester, '/home/person/627');
    await _shot(tester, '42-phone-person-ar', wait: 5000);
  });

  testWidgets('desktop: player with live data', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      const Size(1280, 720),
    );
    await _push(tester, '/home/title/191463');
    await _wait(tester, 4000);
    await tester.tap(find.text('Play').first);
    await _shot(tester, '50-desktop-player', wait: 2000);
    // Jump to 10% (about 15 minutes in, dialogue) with the player's own
    // shortcut: a tap on the seek bar would miss once the controls fade.
    // Then pause, so the controls stay.
    // Wait until it plays: before the duration is known, 10% is nothing.
    for (var i = 0; i < 40 && find.text('0:00').evaluate().isNotEmpty; i++) {
      await _wait(tester, 250);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.digit1);
    await _wait(tester, 6000);
    if (find.byTooltip('Pause').evaluate().isEmpty) {
      await tester.tapAt(const Offset(640, 200)); // show the controls
      await _wait(tester, 300);
    }
    if (find.byTooltip('Pause').evaluate().isNotEmpty) {
      await tester.tap(find.byTooltip('Pause'));
    }
    await _shot(tester, '51-desktop-player-paused', wait: 1500);

    // K5: the controls hover like the app's buttons (DESIGN.md §5).
    final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await hover.addPointer(location: const Offset(640, 300));
    await hover.moveTo(tester.getCenter(find.byTooltip('Back').last));
    await _shot(tester, '56-desktop-player-hover-back', wait: 500);
    await hover.moveTo(tester.getCenter(find.byTooltip('Quality')));
    await _shot(tester, '57-desktop-player-hover-chip', wait: 500);
    await hover.moveTo(tester.getCenter(find.byTooltip('Play')));
    await _shot(tester, '58-desktop-player-hover-play', wait: 500);
    await hover.removePointer();

    // The chip menus are popovers on wide screens (PLAYER.md §8).
    await tester.tap(find.byIcon(Icons.subtitles_outlined));
    await _wait(tester, 500);
    await tester.tap(find.byTooltip('Show subtitles later'));
    await tester.pump();
    await tester.tap(find.byTooltip('Show subtitles later'));
    await _shot(tester, '52-desktop-subtitle-menu', wait: 800);
    await tester.tapAt(const Offset(200, 650));
    await _wait(tester, 500);
    await tester.tap(find.byTooltip('Quality'));
    await _shot(tester, '53-desktop-quality-menu', wait: 800);
  });

  testWidgets('desktop: row arrows', (tester) async {
    await _desktopRows(tester, 'en');
  });

  testWidgets('desktop: row arrows in Arabic', (tester) async {
    await _desktopRows(tester, 'ar');
  });

  for (final language in ['en', 'ar']) {
    testWidgets('desktop 1920: reading width ($language)', (tester) async {
      final tag = language == 'ar' ? '-ar' : '';
      final (store, downloader) = savedDownloads();
      await _pump(
        tester,
        MemoryPreferenceStore({PreferenceKeys.language: language}),
        const Size(1920, 1080),
        downloads: store,
        downloader: downloader,
      );
      await _wait(tester, 4000);
      downloader.send(beastProgress);
      // Every page at most pageWidth wide, centred, the top bar's contents
      // on the same column (DESIGN.md §3).
      await _shot(tester, '90-wide-home$tag', wait: 2000);
      await _push(tester, '/home/title/4328');
      await _shot(tester, '95-wide-details-series$tag', wait: 5000);
      await tester.drag(_pageScroll, const Offset(0, -400));
      await _shot(tester, '96-wide-details-episodes$tag', wait: 2000);
      await _push(tester, '/home/title/191463');
      await _shot(tester, '97-wide-details-movie$tag', wait: 5000);
      // The poster full size (DESIGN.md §8 Details), then back.
      await tester.tap(
        find.byWidgetPredicate(
          (w) =>
              w is Pressable &&
              w.label == (language == 'ar' ? 'فتح الملصق' : 'Open the poster'),
        ),
      );
      await _shot(tester, '94-wide-poster$tag', wait: 5000);
      await tester.binding.handlePopRoute();
      await _wait(tester, 500);
      expect(find.byType(PosterViewer), findsNothing);
      await tester.tap(find.byType(PersonPhoto).first);
      await _shot(tester, '93-wide-person$tag', wait: 5000);
      await tester.tap(_tab(language == 'ar' ? 'مكتبتي' : 'Library'));
      await _shot(tester, '91-wide-library$tag', wait: 2000);
      await tester.tap(_tab(language == 'ar' ? 'البحث' : 'Search'));
      await _wait(tester, 500);
      await tester.enterText(
        find.byKey(const ValueKey('top-bar-search')),
        'Friends',
      );
      await _shot(tester, '92-wide-search$tag', wait: 5000);
      await tester.tap(_tab(language == 'ar' ? 'التنزيلات' : 'Downloads'));
      await _shot(tester, '98-wide-downloads$tag', wait: 3000);
      await tester.tap(_tab(language == 'ar' ? 'الإعدادات' : 'Settings'));
      await _shot(tester, '99-wide-settings$tag', wait: 1000);
    });
  }

  // K5: right-click menus at the pointer (docs/DESKTOP.md §5.7).
  for (final language in ['en', 'ar']) {
    testWidgets('desktop: right-click menus ($language)', (tester) async {
      final tag = language == 'ar' ? '-ar' : '';
      final (store, downloader) = savedDownloads();
      await _pump(
        tester,
        MemoryPreferenceStore({PreferenceKeys.language: language}),
        const Size(1280, 800),
        downloads: store,
        downloader: downloader,
      );
      await _wait(tester, 6000);
      Future<void> rightClick(Offset at) async {
        final right = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
          buttons: kSecondaryButton,
        );
        await right.addPointer(location: at);
        await right.down(at);
        await right.up();
        await right.removePointer();
        await _wait(tester, 400);
      }

      Future<TestGesture> hoverRow(int i) async {
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        final rows = find.descendant(
          of: find.byWidgetPredicate((w) => w is CustomSingleChildLayout).last,
          matching: find.byType(StateLayer),
        );
        await mouse.addPointer(location: tester.getCenter(rows.at(i)));
        await _wait(tester, 400);
        return mouse;
      }

      Future<void> close() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await _wait(tester, 400);
      }

      final row = find.byType(DesktopRowScroller).first;
      final poster = find
          .descendant(of: row, matching: find.byType(PosterCard))
          .at(2);
      await rightClick(tester.getCenter(poster));
      final hovering = await hoverRow(1);
      await _shot(tester, '100-desktop-menu-poster$tag', wait: 300);
      await hovering.removePointer();
      await close();

      await _push(tester, '/home/title/4328');
      await _wait(tester, 4000);
      await tester.drag(_pageScroll, const Offset(0, -400));
      await _wait(tester, 1500);
      final episode = find.text(language == 'ar' ? 'الحلقة 2' : 'Episode 2');
      await rightClick(tester.getCenter(episode));
      await _shot(tester, '101-desktop-menu-episode$tag', wait: 300);
      await close();

      await tester.tap(_tab(language == 'ar' ? 'التنزيلات' : 'Downloads'));
      await _wait(tester, 2000);
      final download = find
          .descendant(of: _pageScroll, matching: find.byType(StateLayer))
          .first;
      // Near the window's end edge: it opens towards the other side.
      await rightClick(
        Offset(
          tester.getRect(download).right - 60,
          tester.getCenter(download).dy,
        ),
      );
      await _shot(tester, '102-desktop-menu-download$tag', wait: 300);
      await close();
    });
  }

  testWidgets('desktop: hover and press', (tester) async {
    await _desktopStates(tester, 'en');
  });

  testWidgets('desktop: hover and press in Arabic', (tester) async {
    await _desktopStates(tester, 'ar');
  });

  testWidgets('phone landscape: player menus in Arabic', (tester) async {
    await _pump(
      tester,
      MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
      const Size(844, 390),
    );
    await _push(tester, '/home/title/191463');
    await _wait(tester, 4000);
    await tester.tap(find.byIcon(Icons.play_arrow_rounded).first);
    await _wait(tester, 4000);
    await tester.tapAt(const Offset(422, 195));
    await _wait(tester, 300);
    if (find.byIcon(Icons.pause).evaluate().isNotEmpty) {
      await tester.tap(find.byIcon(Icons.pause));
    }
    await _shot(tester, '54-phone-player-ar', wait: 1000);
    await tester.tap(find.byIcon(Icons.subtitles_outlined));
    await _shot(tester, '55-phone-subtitle-menu-ar', wait: 800);
  });
}

/// The navigation tab named [label]: on the phone's floating bar an icon
/// with its name as a tooltip; on the top bar a text tab, a round button
/// with a tooltip (Settings, and Search in a narrow window) or, for Search,
/// the field.
Finder _tab(String label) {
  final tip = find.byWidgetPredicate((w) => w is Tooltip && w.message == label);
  if (tip.evaluate().isNotEmpty) return tip.first;
  final field = find.byKey(const ValueKey('top-bar-search'));
  if ((label == 'Search' || label == 'البحث') && field.evaluate().isNotEmpty) {
    return field;
  }
  return find.text(label).first;
}

/// The page's own scroll view: the first vertical one (on desktop the top
/// bar's search field, a horizontal one, comes before the page).
Finder get _pageScroll => find
    .byWidgetPredicate(
      (w) =>
          w is Scrollable &&
          axisDirectionToAxis(w.axisDirection) == Axis.vertical,
    )
    .first;
