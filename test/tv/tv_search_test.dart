import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/tv/screens/details/tv_details_screen.dart';
import 'package:cinemakom/tv/tv_app.dart';
import 'package:cinemakom/tv/widgets/tv_keyboard.dart';
import 'package:cinemakom/tv/widgets/tv_poster_card.dart';

import '../helpers/app_harness.dart';
import '../repositories/fake_api_client.dart';
import 'tv_driver.dart';

// Typing a search on TV with our keyboard (docs/TV.md §7.6), in the whole
// app by remote. The keyboard by itself is in tv_keyboard_test.

const _box = 'Titles, actors, directors';

Future<TvDriver> _search(
  WidgetTester tester, {
  bool arabic = false,
  bool system = false,
  FakeApiClient? api,
}) async {
  await tester.pumpWidget(const SizedBox());
  await pumpApp(
    tester,
    tv: true,
    api: api,
    store: MemoryPreferenceStore({
      PreferenceKeys.language: arabic ? 'ar' : 'en',
      if (system) PreferenceKeys.tvKeyboard: 'system',
    }),
  );
  final tv = TvDriver(tester);
  await tv.up();
  arabic ? await tv.left() : await tv.right();
  await tv.down();
  return tv;
}

Future<void> _type(TvDriver tv, String text) async {
  for (final c in text.split('')) {
    await tv.focusLabel(c == ' ' ? 'Space' : c);
    await tv.ok();
  }
}

/// Past the 400 ms after the last letter, when the results follow.
Future<void> _results(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 500));
  await tester.pumpAndSettle();
}

String? _history(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(TvApp)))
        .read(preferenceStoreProvider)
        .requireValue
        .getString(PreferenceKeys.searchHistory);

/// The box's text as it's drawn while typing (its spaces can't break).
Finder _typed(String text) => find.text(text.replaceAll(' ', '\u00A0'));

void main() {
  testWidgets('OK opens our keyboard, never the TV\'s; results follow the '
      'letters, above it', (tester) async {
    final tv = await _search(tester);
    expect(tv.focused, _box);
    await tv.ok();
    expect(tvKeyboardOpen.value, isTrue);
    expect(tv.focused, 'q');
    expect(tester.testTextInput.hasAnyClients, isFalse);
    expect(find.byType(EditableText), findsNothing);

    await _type(tv, 'the b');
    expect(_typed('the b'), findsOneWidget);
    await _results(tester);
    final poster = tester.getRect(find.byType(TvPosterCard).first);
    final keys = tester.getRect(find.text('q'));
    // The tab bar is away, so much of the posters shows over the keyboard.
    expect(keys.top - poster.top, greaterThan(80));
    // Focus stays on the keyboard while results come in.
    expect(tv.focused, 'b');
    // The box is inside the safe area.
    expect(tester.getRect(_typed('the b')).top, greaterThan(27));
  });

  testWidgets('Search closes it, remembers the search; down to a result, '
      'open it, and Back comes back to it', (tester) async {
    final tv = await _search(tester);
    await tv.ok();
    await _type(tv, 'eve');
    expect(_history(tester), isNull);
    await tv.press(LogicalKeyboardKey.arrowDown, times: 3);
    await tv.press(LogicalKeyboardKey.arrowRight, times: 3);
    expect(tv.focusPath, '1:6');
    expect(tv.focused, 'Search');
    await tv.ok();
    expect(tvKeyboardOpen.value, isFalse);
    expect(tv.focused, _box);
    expect(find.text('eve'), findsOneWidget);
    expect(_history(tester), contains('eve'));
    await tv.down();
    await tv.down();
    await tv.right();
    final result = tv.focused;
    await tv.ok();
    expect(find.byType(TvDetailsScreen), findsOneWidget);
    await tv.back();
    expect(tv.focused, result);
  });

  testWidgets('Back keeps the text and the results; OK goes on from there', (
    tester,
  ) async {
    final tv = await _search(tester);
    await tv.ok();
    await _type(tv, 'ev');
    await tv.back();
    expect(tv.focused, _box);
    expect(find.text('ev'), findsOneWidget);
    await _results(tester);
    expect(find.byType(TvPosterCard), findsWidgets);
    expect(_history(tester), isNull);
    await tv.ok();
    await _type(tv, 'e');
    expect(_typed('eve'), findsOneWidget);
    // Emptied: the genres are back.
    await tv.focusLabel('Clear');
    await tv.ok();
    await _results(tester);
    await tv.back();
    expect(find.byType(TvPosterCard), findsNothing);
    expect(find.text('BROWSE GENRES'), findsOneWidget);
    // Back again is the ladder's next rung: the tabs.
    await tv.back();
    expect(tv.focused, 'Search');
  });

  testWidgets('a search that fails while typing leaves the keyboard alone', (
    tester,
  ) async {
    var down = true;
    final tv = await _search(
      tester,
      api: fixtureApi([
        (
          (ApiRequest r) => down && r.path.contains('video_title_search'),
          (_) => const ApiException(ApiErrorKind.http),
        ),
      ]),
    );
    await tv.ok();
    await _type(tv, 'ev');
    await _results(tester);
    expect(tv.focused, 'v');
    down = false;
    await _type(tv, 'e');
    await _results(tester);
    expect(tv.focused, 'e');
    expect(find.byType(TvPosterCard), findsWidgets);
    await tv.back();
    expect(tv.focused, _box);
  });

  testWidgets('Arabic: opens on the Arabic letters and remembers the last '
      'ones used', (tester) async {
    final tv = await _search(tester, arabic: true);
    await tv.ok();
    expect(tv.focused, 'ض');
    await _type(tv, 'بغداد');
    expect(_typed('بغداد'), findsOneWidget);
    await tv.focusLabel('English');
    await tv.ok();
    await tv.back();
    await tv.ok();
    expect(tv.focused, 'q');
  });

  testWidgets('a long text shows its end, where the typing is', (tester) async {
    for (final (arabic, letter) in [(false, 'w'), (true, 'س')]) {
      final tv = await _search(tester, arabic: arabic);
      await tv.ok();
      await tv.focusLabel(letter);
      for (var i = 0; i < tvKeyboardMaxLength; i++) {
        await tv.ok();
      }
      final text = tester.getRect(_typed(letter * tvKeyboardMaxLength));
      final screen = Offset.zero & const Size(960, 540);
      final end = arabic ? text.left : text.right;
      final start = arabic ? text.right : text.left;
      expect(end, inInclusiveRange(48, 912), reason: letter);
      if (!arabic) expect(screen.contains(Offset(start, 50)), isFalse);
    }
  });

  testWidgets('its TV keyboard key opens the TV\'s, on the same text', (
    tester,
  ) async {
    final tv = await _search(tester);
    await tv.ok();
    await _type(tv, 'ev');
    await tv.focusLabel('TV keyboard');
    await tv.ok();
    expect(tvKeyboardOpen.value, isFalse);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.widgetWithText(TextField, 'ev'), findsOneWidget);
    await tv.back();
    expect(tv.focused, _box);
    expect(find.text('ev'), findsOneWidget);
    // The next OK is ours again: the setting didn't change.
    await tv.ok();
    expect(tvKeyboardOpen.value, isTrue);
  });

  testWidgets('Settings can make the TV\'s the default', (tester) async {
    final tv = await _search(tester, system: true);
    await tv.ok();
    expect(tvKeyboardOpen.value, isFalse);
    expect(tester.testTextInput.isVisible, isTrue);
    expect(find.byType(TextField), findsOneWidget);
  });
}
