import 'dart:async';

import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/features/settings/widgets/settings_group.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_harness.dart';

// The installed version in the harness is 1.0.0.
void main() {
  testWidgets('Home says a newer version is out; ✕ hides it, Settings keeps '
      'it', (tester) async {
    await pumpApp(tester, latestTag: () async => 'v1.1.0');
    expect(find.text('Cinemakom 1.1.0 is out'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide until the next version'));
    await tester.pumpAndSettle();
    expect(find.text('Cinemakom 1.1.0 is out'), findsNothing);
    await tapTab(tester, 'Settings');
    await tester.scrollUntilVisible(
      find.text('Check every day'),
      200,
      scrollable: pageScroll,
    );
    expect(find.text('New version'), findsOneWidget);
    expect(find.text('1.1.0'), findsOneWidget);
    await tester.ensureVisible(find.text('Check every day'));
    await tester.pumpAndSettle();
    // The row's own element, so the keyboard's focus stays on it.
    final row = find.widgetWithText(SettingsRow, 'Check every day');
    final element = tester.element(row);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('New version'), findsNothing);
    expect(tester.element(row), same(element));
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.text('New version'), findsOneWidget);
    expect(tester.element(row), same(element));
  });

  testWidgets('Settings says the version installed and checks when pressed', (
    tester,
  ) async {
    var answer = Completer<String?>();
    await pumpApp(
      tester,
      store: MemoryPreferenceStore({
        PreferenceKeys.language: 'en',
        PreferenceKeys.checkForUpdates: 0,
      }),
      latestTag: () => answer.future,
    );
    await tapTab(tester, 'Settings');
    await tester.scrollUntilVisible(
      find.text('Check for updates'),
      200,
      scrollable: pageScroll,
    );
    await tester.ensureVisible(find.text('Check every day'));
    await tester.pumpAndSettle();
    expect(find.text('Version 1.0.0'), findsOneWidget);

    Future<void> press(String? tag) async {
      answer = Completer();
      await tester.tap(find.text('Check for updates'));
      await tester.pump();
      expect(find.text('Checking…'), findsOneWidget);
      answer.complete(tag);
      await tester.pumpAndSettle();
    }

    await press(null);
    expect(find.text("Couldn't check"), findsOneWidget);
    await press('v1.0.0');
    expect(find.text('Up to date'), findsOneWidget);
    await press('v1.1.0');
    expect(find.text('New version'), findsOneWidget);
    expect(find.text('1.1.0'), findsOneWidget);
    expect(find.text('Check for updates'), findsNothing);
    await tester.scrollUntilVisible(
      find.text('Cinemakom 1.0.0'),
      200,
      scrollable: pageScroll,
    );
    // The daily check is off: Home doesn't bring it up.
    await tapTab(tester, 'Home');
    expect(find.textContaining('is out'), findsNothing);
  });

  testWidgets('nothing when up to date', (tester) async {
    await pumpApp(tester, latestTag: () async => 'v1.0.0');
    expect(find.textContaining('is out'), findsNothing);
  });

  testWidgets('Update opens the website; without a browser it says the '
      'address', (tester) async {
    final opened = <String>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
      call,
    ) async {
      opened.add((call.arguments as Map)['url'] as String);
      return false;
    });
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        null,
      ),
    );
    await pumpApp(tester, latestTag: () async => 'v1.1.0');
    await tester.tap(find.text('Update'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(opened.single, startsWith('https://cinemakom.com/en/'));
    expect(find.textContaining('cinemakom.com'), findsOneWidget);
    await tester.pumpAndSettle();
  });

  for (final (name, width, height) in [
    ('a small phone at 2× text', 320.0, 640.0),
    ('a desktop window', 1280.0, 800.0),
  ]) {
    testWidgets('fits $name, in Arabic', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = width < 600 ? 2 : 1;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pumpApp(
        tester,
        store: MemoryPreferenceStore({PreferenceKeys.language: 'ar'}),
        width: width,
        height: height,
        latestTag: () async => 'v1.1.0',
      );
      expect(find.text('صدر Cinemakom 1.1.0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
