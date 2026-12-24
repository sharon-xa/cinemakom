import 'package:cupertino_ui/cupertino_ui.dart'
    show GlobalCupertinoLocalizations;
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    show GlobalWidgetsLocalizations;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:cinemakom/app/l10n/app_localizations.dart';
import 'package:cinemakom/tv/focus/tv_back.dart';
import 'package:cinemakom/tv/focus/tv_focus_watchdog.dart';
import 'package:cinemakom/tv/focus/tv_focusable.dart';
import 'package:cinemakom/tv/focus/tv_screen.dart';
import 'package:cinemakom/tv/focus/tv_zone.dart';
import 'package:cinemakom/tv/theme/tv_text.dart';
import 'package:cinemakom/tv/tv_keys.dart';
import 'package:cinemakom/tv/widgets/tv_button.dart';
import 'package:cinemakom/tv/widgets/tv_keyboard.dart';

import 'reachability.dart';
import 'tv_driver.dart';

// Our on-screen keyboard by itself (docs/TV.md §7.6), at the TV's 960 × 540,
// moved only by remote keys. The search box around it is in tv_search_test.

class _Host {
  final field = TextEditingController();
  final changes = <String>[];
  final closed = <TvKeyboardClosed>[];
  final letters = <TvKeyboardLetters>[];
}

Future<(TvDriver, _Host)> _open(
  WidgetTester tester, {
  bool arabic = false,
  TvKeyboardLetters? letters,
  String text = '',
}) async {
  tester.view.physicalSize = const Size(1920, 1080);
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  final host = _Host()..field.text = text;
  await tester.pumpWidget(
    MaterialApp(
      key: UniqueKey(),
      locale: Locale(arabic ? 'ar' : 'en'),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: buildMarqueeTvTheme(arabic: arabic),
      shortcuts: tvShortcuts,
      actions: {
        ...WidgetsApp.defaultActions,
        TvBackIntent: CallbackAction<TvBackIntent>(
          onInvoke: (_) => tvHandleBack(),
        ),
      },
      builder: (context, child) => TvFocusWatchdog(child: child!),
      home: Scaffold(
        body: TvScreen(
          builder: (context, _) => TvZone.row(
            order: 0,
            initial: true,
            child: Padding(
              padding: const EdgeInsets.all(48),
              child: TvButton(
                index: 0,
                label: 'Opener',
                onSelect: () async => host.closed.add(
                  await showTvKeyboard(
                    context,
                    controller: host.field,
                    letters:
                        letters ??
                        (arabic
                            ? TvKeyboardLetters.arabic
                            : TvKeyboardLetters.english),
                    onChanged: host.changes.add,
                    onLetters: host.letters.add,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final tv = TvDriver(tester);
  await tv.ok();
  return (tv, host);
}

/// Focuses the key [label] and presses OK. (That the arrows reach every key
/// is its own test.)
Future<void> _press(TvDriver tv, String label) async {
  if (tv.focused != label) await tv.focusLabel(label);
  await tv.ok();
}

void main() {
  test('every row is as wide as the keyboard, without a key twice', () {
    for (final letters in TvKeyboardLetters.values) {
      expect(letters.rows, hasLength(3));
      for (final row in letters.rows) {
        expect(row.length, tvKeyColumns, reason: row);
      }
      final keys = letters.rows.join().split('');
      expect(keys.toSet(), hasLength(keys.length), reason: letters.name);
    }
    for (final row in tvKeyboardNumbers) {
      expect(row.length, tvKeyColumns, reason: row);
    }
  });

  test('every letter and digit is there', () {
    final english = TvKeyboardLetters.english.rows.join();
    for (final c in 'abcdefghijklmnopqrstuvwxyz'.split('')) {
      expect(english, contains(c));
    }
    final arabic = TvKeyboardLetters.arabic.rows.join();
    for (final c in 'ابتثجحخدذرزسشصضطظعغفقكلمنهويءأإآؤئىة'.split('')) {
      expect(arabic, contains(c));
    }
    for (final c in '0123456789'.split('')) {
      expect(tvKeyboardNumbers.join(), contains(c));
    }
  });

  for (final arabic in [false, true]) {
    final name = arabic ? 'Arabic' : 'English';

    testWidgets('$name: every key is reached and left with the arrows, its '
        'ring whole, and Back closes from each', (tester) async {
      late _Host host;
      final reached = await expectNoTraps(
        tester,
        pumpScreen: () async => (_, host) = await _open(tester, arabic: arabic),
        leftScreen: () => host.closed.isNotEmpty,
        maxBack: 1,
        backChecks: 8,
      );
      final keys =
          (arabic ? TvKeyboardLetters.arabic : TvKeyboardLetters.english).rows
              .join()
              .split('');
      expect(reached, containsAll(keys));
      // The opener is behind it: the arrows never leave the keyboard.
      expect(reached, isNot(contains('Opener')));
      expect(reached, hasLength(keys.length + 7));
    });

    testWidgets('$name: the 123 page too', (tester) async {
      Future<void> pump() async {
        final (tv, _) = await _open(tester, arabic: arabic);
        await tv.focusLabel('123');
        await tv.ok();
      }

      final reached = await expectNoTraps(
        tester,
        pumpScreen: pump,
        leftScreen: () => tvKeyboardOpen.value == false,
        maxBack: 1,
        backChecks: 4,
      );
      expect(reached, containsAll(tvKeyboardNumbers.join().split('')));
    });

    testWidgets('$name: moves go where they look, never mirrored', (
      tester,
    ) async {
      final (tv, _) = await _open(tester, arabic: arabic);
      final rows =
          (arabic ? TvKeyboardLetters.arabic : TvKeyboardLetters.english).rows;
      expect(tv.focused, rows[0][0]);
      double x(String key) => tester.getCenter(find.text(key)).dx;
      expect(x(rows[0][0]), lessThan(x(rows[0][1])));
      await tv.right();
      expect(tv.focused, rows[0][1]);
      await tv.down();
      expect(tv.focused, rows[1][1]);
      await tv.left();
      await tv.left(); // the edge
      expect(tv.focused, rows[1][0]);
      await tv.down();
      await tv.down();
      expect(tv.focusPath, '1:3', reason: 'space');
      await tv.up(); // back to the letter
      expect(tv.focused, rows[2][0]);
    });
  }

  testWidgets('types, deletes, clears; every change is told', (tester) async {
    final (tv, host) = await _open(tester);
    for (final key in ['d', 'u', 'n', 'e', 'Space']) {
      await _press(tv, key);
    }
    await _press(tv, '123');
    await _press(tv, '2');
    expect(host.field.text, 'dune 2');
    expect(host.field.selection.baseOffset, 6);
    await _press(tv, 'Delete letter');
    expect(host.field.text, 'dune ');
    await _press(tv, 'Clear');
    expect(host.field.text, '');
    expect(host.changes, [
      'd', 'du', 'dun', 'dune', 'dune ', 'dune 2', 'dune ', '', //
    ]);
    // Nothing to delete or clear: nothing happens.
    await _press(tv, 'Delete letter');
    await _press(tv, 'Clear');
    expect(host.changes, hasLength(8));
    expect(host.closed, isEmpty);
  });

  testWidgets('goes on from the text already there; Arabic and English mix', (
    tester,
  ) async {
    final (tv, host) = await _open(tester, text: 'dune ');
    await _press(tv, 'العربية');
    expect(host.letters, [TvKeyboardLetters.arabic]);
    expect(tv.focused, 'English'); // the same key, now the way back
    await _press(tv, 'ل');
    await _press(tv, 'ا');
    expect(host.field.text, 'dune لا');
    await _press(tv, 'English');
    await _press(tv, 'x');
    expect(host.field.text, 'dune لاx');
    expect(host.letters.last, TvKeyboardLetters.english);
  });

  testWidgets('delete takes a whole character, whatever it is made of', (
    tester,
  ) async {
    final (tv, host) = await _open(tester, text: 'aبِ👨‍👩‍👧');
    await _press(tv, 'Delete letter');
    expect(host.field.text, 'aبِ');
    await _press(tv, 'Delete letter');
    expect(host.field.text, 'a');
  });

  testWidgets('OK held on delete deletes until it comes up, and no more', (
    tester,
  ) async {
    final (tv, host) = await _open(tester, text: 'abcdefgh');
    await tv.focusLabel('Delete letter');
    await tv.hold(LogicalKeyboardKey.select, repeats: 3);
    expect(host.field.text, 'abcde');
    await tv.ok(); // a press after it still counts once
    expect(host.field.text, 'abcd');
    await tv.hold(LogicalKeyboardKey.select, repeats: 20);
    expect(host.field.text, '');
  });

  testWidgets('OK held on a letter types it once', (tester) async {
    final (tv, host) = await _open(tester);
    await tv.hold(LogicalKeyboardKey.select, repeats: 10);
    expect(host.field.text, 'q');
  });

  testWidgets('a held arrow stops at the edge', (tester) async {
    final (tv, _) = await _open(tester);
    await tv.hold(LogicalKeyboardKey.arrowRight, repeats: 40);
    expect(tv.focused, "'");
    await tv.hold(LogicalKeyboardKey.arrowDown, repeats: 40);
    expect(tv.focused, 'Space');
    await tv.hold(LogicalKeyboardKey.arrowUp, repeats: 40);
    expect(tv.focused, "'");
    await tv.hold(LogicalKeyboardKey.arrowLeft, repeats: 40);
    expect(tv.focused, 'q');
  });

  testWidgets('presses faster than the frames are all typed', (tester) async {
    final (_, host) = await _open(tester);
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    }
    await tester.pumpAndSettle();
    expect(host.field.text, 'qwert');
  });

  testWidgets('the text stops at its longest', (tester) async {
    final (tv, host) = await _open(
      tester,
      text: 'x' * (tvKeyboardMaxLength - 1),
    );
    await tv.ok();
    await tv.ok();
    expect(host.field.text, hasLength(tvKeyboardMaxLength));
  });

  testWidgets('Search, TV keyboard and Back say why it closed and give the '
      'focus back', (tester) async {
    for (final (key, how) in [
      ('Search', TvKeyboardClosed.submitted),
      ('TV keyboard', TvKeyboardClosed.systemKeyboard),
      (null, TvKeyboardClosed.back),
    ]) {
      final (tv, host) = await _open(tester, text: 'dune');
      expect(tvKeyboardOpen.value, isTrue);
      key == null ? await tv.back() : await _press(tv, key);
      expect(host.closed, [how]);
      expect(tv.focused, 'Opener');
      expect(host.field.text, 'dune');
      expect(tvKeyboardOpen.value, isFalse);
      // It never asks for the TV's keyboard itself.
      expect(tester.testTextInput.isVisible, isFalse);
    }
  });

  testWidgets('taken away without closing, it no longer counts as open', (
    tester,
  ) async {
    await _open(tester);
    expect(tvKeyboardOpen.value, isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(tvKeyboardOpen.value, isFalse);
  });

  testWidgets('Search pressed twice at once closes only the keyboard', (
    tester,
  ) async {
    final (tv, host) = await _open(tester, text: 'dune');
    await tv.focusLabel('Search');
    final search = tester.widget<TvFocusable>(
      find.byWidgetPredicate((w) => w is TvFocusable && w.label == 'Search'),
    );
    search.onSelect!();
    search.onSelect!();
    await tester.pumpAndSettle();
    expect(host.closed, [TvKeyboardClosed.submitted]);
    expect(find.text('Opener'), findsOneWidget);
    expect(tv.focused, 'Opener');
  });

  testWidgets('switching the page keeps the focus and the height', (
    tester,
  ) async {
    final (tv, _) = await _open(tester);
    final top = tester.getTopLeft(find.text('q')).dy;
    final space = tester.getTopLeft(find.byIcon(Icons.space_bar)).dy;
    // From the last row, which the 123 page doesn't have.
    await tv.focusLabel('z');
    await tv.focusLabel('123');
    await tv.ok();
    expect(tv.focused, 'abc');
    expect(tester.getTopLeft(find.text('1')).dy, top);
    expect(tester.getTopLeft(find.byIcon(Icons.space_bar)).dy, space);
    await tv.up();
    expect(tvKeyboardNumbers[1], contains(tv.focused));
    await tv.down();
    expect(tv.focused, 'Space');
  });
}
