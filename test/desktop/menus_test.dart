// Right-click menus on desktop (docs/DESKTOP.md §5.7, K5, decisions
// 10–14): posters, the hero, episode rows, Continue cards and download
// rows, at the pointer, in English and Arabic, by mouse and keyboard.
// Phones keep their long press.

import 'dart:io';

import 'package:cinemakom/app/app.dart';
import 'package:cinemakom/app/router.dart';
import 'package:cinemakom/app/theme/marquee_colors.dart';
import 'package:cinemakom/app/widgets/context_menu.dart';
import 'package:cinemakom/app/widgets/poster_card.dart';
import 'package:cinemakom/app/widgets/pressable.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/data/models/download.dart';
import 'package:cinemakom/data/models/localized_text.dart';
import 'package:cinemakom/data/models/media_item.dart';
import 'package:cinemakom/data/models/watch_progress.dart';
import 'package:cinemakom/data/repositories/download_store.dart';
import 'package:cinemakom/data/repositories/library_repository.dart';
import 'package:cinemakom/features/details/details_screen.dart';
import 'package:cinemakom/features/home/home_providers.dart';
import 'package:cinemakom/features/home/widgets/home_hero.dart'
    show heroPlayRequest;
import 'package:cinemakom/features/library/widgets/continue_card.dart';
import 'package:cinemakom/features/player/player_screen.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/app_harness.dart';

final _desktop = TargetPlatformVariant({
  TargetPlatform.linux,
  TargetPlatform.windows,
});

const _min = Duration(minutes: 1);

/// Fixture titles: a movie, and a series whose episodes come from the
/// `series_episodes` fixture.
const _movie = MediaItem(
  id: '3119279',
  title: LocalizedText(en: 'Eve of Destruction', ar: 'عشية الدمار'),
  kind: VideoKind.movies,
);
const _series = MediaItem(
  id: '1119119',
  title: LocalizedText(en: 'Mehmed', ar: 'محمد'),
  kind: VideoKind.series,
);

/// Mehmed's Season 2 Episode 1 (fixture episode 4401) watched to the end:
/// Play goes on with Season 3 Episode 1 (5834).
WatchProgress _finished() => WatchProgress(
  videoId: '4401',
  seriesId: '1119119',
  season: 2,
  episode: 1,
  position: _min * 99,
  duration: _min * 100,
  updatedAt: DateTime(2026, 11, 19, 12),
  title: const LocalizedText(en: 'Mehmed'),
  kind: VideoKind.series,
);

WatchProgress _movieProgress() => WatchProgress(
  videoId: '3119279',
  position: _min * 86,
  duration: _min * 100,
  updatedAt: DateTime(2026, 11, 19, 13),
  title: const LocalizedText(en: 'Eve of Destruction'),
  kind: VideoKind.movies,
);

Future<void> _app(
  WidgetTester tester, {
  String language = 'en',
  MemoryLibraryRepository? library,
  MemoryDownloadStore? downloads,
}) => pumpApp(
  tester,
  store: MemoryPreferenceStore({PreferenceKeys.language: language}),
  library: library,
  downloads: downloads,
  width: 1280,
  height: 800,
  devicePixelRatio: 1,
);

Future<void> _push(WidgetTester tester, String location) async {
  ProviderScope.containerOf(tester.element(find.byType(CinemakomApp)))
      .read(routerProvider)
      .push(location);
  await tester.pumpAndSettle();
}

/// The Library's Favorites shelf.
Future<void> _favorites(WidgetTester tester, {String tab = 'Library'}) async {
  await tester.tap(findTab(tab));
  await tester.pumpAndSettle();
  await tester.tap(find.text(tab == 'Library' ? 'Favorites' : 'المفضلة'));
  await tester.pumpAndSettle();
}

Future<void> _rightClick(WidgetTester tester, Finder at) async {
  await tester.tap(
    at,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
}

Future<void> _rightClickAt(WidgetTester tester, Offset at) async {
  await tester.tapAt(
    at,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await tester.pumpAndSettle();
}

/// The open menu.
Finder get _menu => find.byWidgetPredicate(
  (w) => w is CustomSingleChildLayout && w.delegate is ContextMenuLayout,
);

/// Its panel.
Finder get _panel =>
    find.descendant(of: _menu, matching: find.byType(DecoratedBox)).first;

/// The labels of the open menu's rows, top to bottom.
List<String> _rows(WidgetTester tester) => [
  for (final t in tester.widgetList<Text>(
    find.descendant(of: _panel.first, matching: find.byType(Text)),
  ))
    t.data!,
];

Future<void> _choose(WidgetTester tester, String label) async {
  await tester.tap(
    find.descendant(of: _panel.first, matching: find.text(label)),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('a movie poster offers Open, Play, Favorite and Download', (
    tester,
  ) async {
    final library = MemoryLibraryRepository(const [], const [_movie]);
    await _app(tester, library: library);
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    expect(_rows(tester), [
      'Open',
      'Play',
      'Remove from favorites',
      'Download',
    ]);
    await _choose(tester, 'Remove from favorites');
    await tester.pumpAndSettle();
    expect(library.favorites, isEmpty);
  }, variant: _desktop);

  testWidgets('a series poster has no Download (decision 11)', (tester) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_series]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    expect(_rows(tester), ['Open', 'Play', 'Remove from favorites']);
  }, variant: _desktop);

  testWidgets('Add to favorites on a poster that is not saved', (tester) async {
    final library = MemoryLibraryRepository();
    await _app(tester, library: library);
    final poster = find.byType(PosterCard).first;
    await tester.ensureVisible(poster);
    await tester.pumpAndSettle();
    final item = tester.widget<PosterCard>(poster).item;
    await _rightClick(tester, poster);
    expect(_rows(tester), contains('Add to favorites'));
    await _choose(tester, 'Add to favorites');
    await tester.pumpAndSettle();
    expect(library.favorites.keys, [item.seriesId]);
  }, variant: _desktop);

  testWidgets('Open does what a click does', (tester) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    await _choose(tester, 'Open');
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);
  }, variant: _desktop);

  testWidgets("a movie's Play plays it; a series' plays as Details' Play "
      'does (decision 10)', (tester) async {
    await _app(
      tester,
      library: MemoryLibraryRepository([_finished()], const [_movie, _series]),
    );
    await _favorites(tester);
    // Favorites: the last added first.
    await _rightClick(tester, find.byType(PosterCard).first);
    await _choose(tester, 'Play');
    var player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.item.id, '1119119');
    expect(player.request.episode?.id, '5834', reason: 'after S2 E1, S3 E1');

    Navigator.of(tester.element(find.byType(PlayerScreen))).pop();
    await tester.pumpAndSettle();
    await _rightClick(tester, find.byType(PosterCard).last);
    await _choose(tester, 'Play');
    player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.item.id, '3119279');
    expect(player.request.episode, isNull);
  }, variant: _desktop);

  testWidgets('a series never watched plays from its start', (tester) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_series]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    await _choose(tester, 'Play');
    final player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.item.id, '1119119');
    expect(player.request.episode, isNull);
  }, variant: _desktop);

  testWidgets("Download asks for a quality, as Details' button does", (
    tester,
  ) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    await _choose(tester, 'Download');
    await tester.pumpAndSettle();
    expect(find.text('Download quality'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('the menu opens at the pointer, the other way near an edge', (
    tester,
  ) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    final poster = tester.getRect(find.byType(PosterCard));
    final at = poster.topLeft + const Offset(40, 60);
    await _rightClickAt(tester, at);
    final menu = tester.getRect(_panel.first);
    expect(menu.topLeft, at);
    expect(menu.width, inInclusiveRange(200, 320.01));
    // Esc closes it, and nothing happens.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_menu, findsNothing);
    expect(find.byType(DetailsScreen), findsNothing);

    // Near the bottom: it opens upwards, its bottom at the pointer.
    final low = Offset(poster.center.dx, poster.bottom - 4);
    await _rightClickAt(tester, low);
    final up = tester.getRect(_panel.first);
    if (low.dy + up.height > 800 - 8) {
      expect(up.bottom, low.dy);
    } else {
      expect(up.top, low.dy);
    }
    // A click outside closes it.
    await tester.tapAt(const Offset(1200, 40));
    await tester.pumpAndSettle();
    expect(_menu, findsNothing);
  }, variant: _desktop);

  testWidgets('in Arabic it opens towards the start, and reads in Arabic', (
    tester,
  ) async {
    await _app(
      tester,
      language: 'ar',
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester, tab: 'مكتبتي');
    final poster = tester.getRect(find.byType(PosterCard));
    final at = poster.topRight + const Offset(-40, 60);
    await _rightClickAt(tester, at);
    final menu = tester.getRect(_panel.first);
    expect(menu.topRight, at);
    expect(_rows(tester), ['افتح', 'تشغيل', 'أزل من المفضلة', 'تنزيل']);
  }, variant: _desktop);

  testWidgets('the rows look like list rows: the hand, hover and press', (
    tester,
  ) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryButton,
    );
    final poster = tester.getCenter(find.byType(PosterCard));
    await mouse.addPointer(location: poster);
    await mouse.down(poster);
    await mouse.up();
    await tester.pumpAndSettle();
    final row = find.descendant(of: _panel.first, matching: find.text('Play'));
    await mouse.moveTo(tester.getCenter(row));
    await tester.pumpAndSettle();
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.click,
    );
    BoxDecoration layer() =>
        tester
                .widget<AnimatedContainer>(
                  find
                      .ancestor(
                        of: row,
                        matching: find.byType(AnimatedContainer),
                      )
                      .first,
                )
                .decoration!
            as BoxDecoration;
    expect(layer().color, MarqueeColors.boothRaised);
    await mouse.removePointer();
    final press = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await press.addPointer(location: tester.getCenter(row));
    await press.down(tester.getCenter(row));
    await tester.pumpAndSettle();
    expect(layer().color, MarqueeColors.velvet);
    await press.up();
    await press.removePointer();
    await tester.pumpAndSettle();
    expect(find.byType(PlayerScreen), findsOneWidget);
  }, variant: _desktop);

  testWidgets('the Menu key and Shift+F10 open it on the focused poster', (
    tester,
  ) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    final poster = find.byType(PosterCard);
    final node = Focus.of(
      tester.element(
        find.descendant(of: poster, matching: find.text('Eve of Destruction')),
      ),
    );
    for (final keys in [
      [LogicalKeyboardKey.contextMenu],
      [LogicalKeyboardKey.shift, LogicalKeyboardKey.f10],
    ]) {
      node.requestFocus();
      await tester.pump();
      for (final k in keys) {
        await tester.sendKeyDownEvent(k);
      }
      for (final k in keys.reversed) {
        await tester.sendKeyUpEvent(k);
      }
      await tester.pumpAndSettle();
      expect(_menu, findsOneWidget, reason: '$keys');
      // Over the poster, and its first row focused, with the ring.
      expect(
        tester.getRect(poster).contains(tester.getRect(_panel.first).topLeft),
        isTrue,
      );
      expect(_focusedLabel(tester), 'Open');
      expect(_ring(tester, 'Open'), MarqueeColors.bulb);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(_focusedLabel(tester), 'Play');
      // Esc closes it, and the focus goes back to the poster.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_menu, findsNothing);
      expect(node.hasPrimaryFocus, isTrue);
    }
    // Enter picks a row.
    await tester.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a mouse-opened menu shows no ring', (tester) async {
    await _app(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    // No row is focused: ↓ or Tab starts at its first row.
    final focused = FocusManager.instance.primaryFocus;
    expect(focused, isA<FocusScopeNode>(), reason: '$focused');
    for (final label in _rows(tester)) {
      expect(_ring(tester, label), isNot(MarqueeColors.bulb), reason: label);
    }
  }, variant: _desktop);

  testWidgets("the hero offers the poster menu; Play is the banner's "
      '(decision 14)', (tester) async {
    await _app(tester);
    // A series banner, whose Play is its linked episode.
    final pages = tester.widget<PageView>(find.byType(PageView).first);
    final banners = ProviderScope.containerOf(
      tester.element(find.byType(PageView).first),
    ).read(bannersProvider).value!;
    Finder hero() => find
        .descendant(
          of: find.byType(PageView).first,
          matching: find.byType(Pressable),
        )
        .hitTestable(at: Alignment.center)
        .first;
    MediaItem shown() => banners.firstWhere(
      (b) => b.title.en == tester.widget<Pressable>(hero()).label,
    );
    for (
      var i = 0;
      i < banners.length && shown().linkedEpisodeId == null;
      i++
    ) {
      pages.controller!.jumpToPage(pages.controller!.page!.round() + 1);
      await tester.pumpAndSettle();
    }
    final item = shown();
    final banner = tester.getCenter(hero());
    await _rightClickAt(tester, banner);
    final rows = _rows(tester);
    expect(rows.take(3), ['Open', 'Play', 'Add to favorites']);
    expect(item.linkedEpisodeId, isNotNull);
    expect(rows.length, 3, reason: 'a series: no Download');
    await _choose(tester, 'Play');
    final player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.videoId, item.linkedEpisodeId);
    expect(player.request.videoId, heroPlayRequest(item).videoId);
  }, variant: _desktop);

  testWidgets('an episode row offers Play and Download', (tester) async {
    await _app(tester);
    await _push(tester, '/home/title/4328');
    final row = find.text('Episode 1').first;
    await tester.scrollUntilVisible(row, 300, scrollable: pageScroll);
    await tester.pumpAndSettle();
    await _rightClick(tester, row);
    expect(_rows(tester), ['Play', 'Download']);
    await _choose(tester, 'Play');
    final player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.episode, isNotNull);

    Navigator.of(tester.element(find.byType(PlayerScreen))).pop();
    await tester.pumpAndSettle();
    await _rightClick(tester, row);
    await _choose(tester, 'Download');
    await tester.pumpAndSettle();
    expect(find.text('Download quality'), findsOneWidget);
  }, variant: _desktop);

  testWidgets('a Continue card offers its menu at the pointer (decision 13)', (
    tester,
  ) async {
    final library = MemoryLibraryRepository([_movieProgress()]);
    await _app(tester, library: library);
    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    final card = find.byType(ContinueCard);
    await _rightClick(tester, card);
    expect(_rows(tester), [
      'Play',
      'Open',
      'Mark as watched',
      'Download',
      'Remove from Continue watching',
    ]);
    await _choose(tester, 'Open');
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);

    await tester.tap(find.text('Library'));
    await tester.pumpAndSettle();
    await _rightClick(tester, card);
    await _choose(tester, 'Play');
    final player = tester.widget<PlayerScreen>(find.byType(PlayerScreen));
    expect(player.request.item.id, '3119279');
    Navigator.of(tester.element(find.byType(PlayerScreen))).pop();
    await tester.pumpAndSettle();

    await _rightClick(tester, card);
    await _choose(tester, 'Remove from Continue watching');
    await tester.pumpAndSettle();
    // At once: picking it in the menu is the confirmation.
    expect(find.byType(Dialog), findsNothing);
    expect(find.byType(ContinueCard), findsNothing);
    expect(library.hidden.keys, ['3119279']);
  }, variant: _desktop);

  testWidgets("a download row shows its dialog's actions at the pointer "
      '(decision 12)', (tester) async {
    final dir = Directory.systemTemp.createTempSync('k5-dl').path;
    addTearDown(() => Directory(dir).deleteSync(recursive: true));
    File('$dir/a.mp4').writeAsBytesSync(const [0]);
    final downloads = MemoryDownloadStore([
      Download(
        videoId: '3119279',
        titleId: '3119279',
        title: const LocalizedText(en: 'Eve of Destruction'),
        kind: VideoKind.movies,
        quality: '1080p',
        baseDirectory: 'root',
        directory: dir,
        fileName: 'a.mp4',
        status: DownloadStatus.complete,
        totalBytes: 1,
        addedAt: DateTime(2026, 11, 19),
      ),
    ]);
    await _app(tester, downloads: downloads);
    await tester.tap(find.text('Downloads'));
    await tester.pumpAndSettle();
    await _rightClick(tester, find.text('Eve of Destruction'));
    expect(find.byType(Dialog), findsNothing);
    expect(_rows(tester), [
      'Play',
      'Show in folder',
      'Details',
      'Go to movie',
      'Delete download',
    ]);
    await _choose(tester, 'Delete download');
    await tester.pumpAndSettle();
    // Delete still asks.
    expect(find.byType(Dialog), findsOneWidget);
  }, variant: _desktop);

  testWidgets("Open on a search result remembers the search, as a click "
      'does', (tester) async {
    final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
    await pumpApp(tester, store: store, width: 1280, height: 800);
    await tapTab(tester, 'Search');
    await tester.enterText(find.byType(TextField), 'batman');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('The Batman'));
    await tester.pumpAndSettle();
    await _rightClick(tester, find.text('The Batman'));
    await _choose(tester, 'Open');
    await tester.pumpAndSettle();
    expect(find.byType(DetailsScreen), findsOneWidget);
    expect(store.getString(PreferenceKeys.searchHistory), '["batman"]');
  }, variant: _desktop);

  group('the layout', () {
    const window = Size(1000, 600);
    Offset place(
      Offset at,
      TextDirection dir, [
      Size menu = const Size(250, 180),
    ]) => ContextMenuLayout(
      position: at,
      textDirection: dir,
    ).getPositionForChild(window, menu);

    test('the start corner at the pointer', () {
      expect(
        place(const Offset(100, 100), TextDirection.ltr),
        const Offset(100, 100),
      );
      // Arabic: the top-right corner.
      expect(
        place(const Offset(600, 100), TextDirection.rtl),
        const Offset(350, 100),
      );
    });

    test('the other side where it would leave the window', () {
      // Too close to the end edge: to the pointer's other side.
      expect(
        place(const Offset(900, 100), TextDirection.ltr),
        const Offset(650, 100),
      );
      expect(
        place(const Offset(100, 100), TextDirection.rtl),
        const Offset(100, 100),
      );
      // Too low: upwards, its bottom at the pointer.
      expect(
        place(const Offset(100, 500), TextDirection.ltr),
        const Offset(100, 320),
      );
    });

    test('never out of the window, even when neither side fits', () {
      final p = place(
        const Offset(500, 300),
        TextDirection.ltr,
        const Size(900, 590),
      );
      expect(p, const Offset(8, 8));
      final c = ContextMenuLayout(
        position: Offset.zero,
        textDirection: TextDirection.ltr,
      ).getConstraintsForChild(BoxConstraints.loose(const Size(150, 100)));
      expect(c.maxWidth, 134);
      expect(c.maxHeight, 84);
    });
  });

  testWidgets('phones: no menu on a right-click or a long press', (
    tester,
  ) async {
    await pumpApp(
      tester,
      library: MemoryLibraryRepository(const [], const [_movie]),
    );
    await _favorites(tester);
    await _rightClick(tester, find.byType(PosterCard));
    expect(_menu, findsNothing);
    await tester.longPress(find.byType(PosterCard));
    await tester.pumpAndSettle();
    expect(_menu, findsNothing);
    expect(find.byType(Dialog), findsNothing);
  });
}

/// The ring colour of the menu row labelled [label].
Color? _ring(WidgetTester tester, String label) {
  final layer = tester.widget<AnimatedContainer>(
    find
        .ancestor(
          of: find.descendant(of: _panel.first, matching: find.text(label)),
          matching: find.byType(AnimatedContainer),
        )
        .first,
  );
  final border = (layer.foregroundDecoration! as BoxDecoration).border!;
  final color = (border as Border).top.color;
  return color.a == 0 ? null : color;
}

/// The label of the focused menu row.
String? _focusedLabel(WidgetTester tester) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return null;
  final texts = find.descendant(
    of: find.byElementPredicate((e) => e == focused),
    matching: find.byType(Text),
  );
  return tester.widgetList<Text>(texts).firstOrNull?.data;
}
