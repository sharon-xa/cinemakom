import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cinemakom/core/diagnostics/event_log.dart';
import 'package:cinemakom/core/network/api_endpoints.dart';
import 'package:cinemakom/core/network/api_exception.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/tv/screens/details/tv_details_screen.dart';
import 'package:cinemakom/tv/tv_app.dart';
import 'package:cinemakom/tv/widgets/tv_keyboard.dart';
import 'package:cinemakom/tv/widgets/tv_poster_card.dart';
import 'package:cinemakom/tv/widgets/tv_text_entry.dart';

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
Finder _typed(String text) => find.descendant(
  of: find.byType(TvTextEntry),
  matching: find.text(text.replaceAll(' ', '\u00A0')),
);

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

  group('a real keyboard', () {
    Future<void> hand(
      WidgetTester tester,
      LogicalKeyboardKey key, [
      String? character,
    ]) async {
      await tester.sendKeyDownEvent(key, character: character);
      await tester.sendKeyUpEvent(key);
      await tester.pumpAndSettle();
    }

    testWidgets('a letter on the box opens the keyboard with it; Space, '
        'Backspace and Enter do what they say', (tester) async {
      final tv = await _search(tester);
      await hand(tester, LogicalKeyboardKey.space, ' ');
      expect(tvKeyboardOpen.value, isFalse); // a space starts nothing
      await hand(tester, LogicalKeyboardKey.keyE, 'e');
      expect(tvKeyboardOpen.value, isTrue);
      expect(_typed('e'), findsOneWidget);
      await hand(tester, LogicalKeyboardKey.keyV, 'v');
      await hand(tester, LogicalKeyboardKey.space, ' ');
      await hand(tester, LogicalKeyboardKey.keyX, 'x');
      expect(_typed('ev x'), findsOneWidget);
      await hand(tester, LogicalKeyboardKey.backspace);
      await hand(tester, LogicalKeyboardKey.backspace);
      await hand(tester, LogicalKeyboardKey.keyE, 'E');
      expect(_typed('evE'), findsOneWidget);
      // The focus is still on q: Enter searches, it doesn't type it.
      expect(tv.focused, 'q');
      await hand(tester, LogicalKeyboardKey.enter);
      expect(tvKeyboardOpen.value, isFalse);
      expect(tv.focused, _box);
      expect(find.text('evE'), findsOneWidget);
      expect(_history(tester), contains('evE'));
    });

    testWidgets('Enter is OK again after an arrow, and for a remote that '
        'sends it', (tester) async {
      final tv = await _search(tester);
      await hand(tester, LogicalKeyboardKey.enter);
      expect(tvKeyboardOpen.value, isTrue);
      await hand(tester, LogicalKeyboardKey.enter);
      expect(_typed('q'), findsOneWidget);
      await hand(tester, LogicalKeyboardKey.keyA, 'a');
      await tv.right();
      await hand(tester, LogicalKeyboardKey.enter);
      expect(_typed('qaw'), findsOneWidget);
      expect(tvKeyboardOpen.value, isTrue);
    });

    testWidgets('Backspace on an empty box closes nothing; held, it deletes '
        'on; Esc closes', (tester) async {
      final tv = await _search(tester);
      await tv.ok();
      await hand(tester, LogicalKeyboardKey.backspace);
      expect(tvKeyboardOpen.value, isTrue);
      for (final c in ['a', 'b', 'c', 'd']) {
        await hand(tester, LogicalKeyboardKey.keyA, c);
      }
      await tv.hold(LogicalKeyboardKey.backspace, repeats: 2);
      expect(_typed('a'), findsOneWidget);
      await tv.back();
      expect(tvKeyboardOpen.value, isFalse);
      expect(find.text('a'), findsWidgets);
    });

    testWidgets('Arabic letters; Ctrl with a letter types nothing', (
      tester,
    ) async {
      await _search(tester);
      await hand(tester, LogicalKeyboardKey.keyF, 'ب');
      expect(_typed('ب'), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await hand(tester, LogicalKeyboardKey.keyA, 'a');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(_typed('ب'), findsOneWidget);
    });

    testWidgets('with the TV\'s keyboard as the default, a letter opens that', (
      tester,
    ) async {
      await _search(tester, system: true);
      await hand(tester, LogicalKeyboardKey.keyE, 'e');
      expect(tvKeyboardOpen.value, isFalse);
      expect(find.widgetWithText(TextField, 'e'), findsOneWidget);
    });
  });

  testWidgets('the activity log never has what was typed or searched', (
    tester,
  ) async {
    final tv = await _search(tester);
    await tv.ok();
    await _type(tv, 'xvz');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyW, character: 'w');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyW);
    await _results(tester);
    await tv.press(LogicalKeyboardKey.enter); // searches: it's by hand
    expect(_history(tester), contains('xvzw'));
    // Over the recent searches, each row and its remove button.
    await tv.ok();
    await tv.focusLabel('Clear');
    await tv.ok();
    await _results(tester);
    await tv.back();
    await tv.down();
    await tv.down();
    expect(tv.focused, 'xvzw');
    await tv.right();
    await tv.left();
    await tv.ok();
    final keys = [
      for (final e in EventLog.instance.recent)
        if ('$e'.contains('Select') || '$e'.contains('Arrow')) '$e',
    ];
    expect(keys, isNotEmpty);
    expect(keys.where((l) => l.contains('a private item')), isNotEmpty);
    for (final e in EventLog.instance.recent) {
      expect('$e', isNot(contains('xv')));
      expect('$e', isNot(matches(RegExp(r"on '.'"))));
    }
  });
}
