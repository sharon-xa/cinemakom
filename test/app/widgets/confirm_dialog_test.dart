import 'package:cinemakom/app/l10n/app_localizations.dart';
import 'package:cinemakom/app/theme/marquee_colors.dart';
import 'package:cinemakom/app/widgets/choice_picker.dart';
import 'package:cinemakom/app/widgets/confirm_dialog.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/app_harness.dart';

void main() {
  BuildContext page(WidgetTester tester) =>
      tester.element(find.byType(Scaffold).last);

  Future<bool> ask(WidgetTester tester) {
    final context = page(tester);
    final l10n = AppLocalizations.of(context);
    return showConfirm(
      context,
      title: 'Friends',
      message: l10n.downloadDeleteAllQuestion,
      action: l10n.downloadDeleteAll,
      keep: l10n.keepIt,
    );
  }

  testWidgets('only the action button says yes', (tester) async {
    await pumpApp(tester);
    Future<bool> answer(Future<void> Function() how) async {
      final answer = ask(tester);
      await tester.pumpAndSettle();
      await how();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      return answer;
    }

    final action = find.widgetWithText(FilledButton, 'Delete all episodes');
    expect(await answer(() => tester.tap(action)), isTrue);
    expect(await answer(() => tester.tap(find.text('Keep it'))), isFalse);
    expect(await answer(() => tester.tapAt(const Offset(5, 5))), isFalse);
  });

  for (final language in ['en', 'ar']) {
    testWidgets('fits a phone at 2× text ($language)', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(
        tester,
        store: MemoryPreferenceStore({PreferenceKeys.language: language}),
      );
      ask(tester);
      await tester.pumpAndSettle();
      expect(find.byType(FilledButton).hitTestable(), findsOneWidget);
    });
  }

  // The owner couldn't tell a popup's title from its rows (2026-12-11).
  testWidgets("a menu's title is smaller and dimmer than its rows", (
    tester,
  ) async {
    await pumpApp(tester);
    showChoicePicker<bool?>(
      page(tester),
      title: 'A title',
      selected: null,
      choices: const [Choice(true, 'A row')],
    );
    await tester.pumpAndSettle();
    final title = tester.widget<Text>(find.text('A title')).style!;
    final row = tester.widget<Text>(find.text('A row')).style!;
    expect(title.fontSize, lessThan(row.fontSize!));
    expect(title.color, MarqueeColors.dust);
    expect(row.color, MarqueeColors.cream);
  });
}
