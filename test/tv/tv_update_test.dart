import 'package:cinemakom/core/storage/preferences.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/app_harness.dart';
import 'tv_driver.dart';

// The installed version in the harness is 1.0.0.
void main() {
  for (final arabic in [false, true]) {
    testWidgets('Home opens on Play; the notice is one Down away '
        '(${arabic ? 'ar' : 'en'})', (tester) async {
      await tester.pumpWidget(const SizedBox());
      await pumpApp(
        tester,
        tv: true,
        store: MemoryPreferenceStore({
          PreferenceKeys.language: arabic ? 'ar' : 'en',
        }),
        latestTag: () async => 'v1.1.0',
      );
      final tv = TvDriver(tester);
      final update = arabic ? 'تحديث' : 'Update';
      expect(tv.focused, arabic ? 'تشغيل' : 'Play');
      await tv.down();
      expect(tv.focused, update);
      await tv.ok();
      expect(find.textContaining('cinemakom.com/tv'), findsOneWidget);
      await tv.back();
      expect(tv.focused, update);
      // Hidden: the focus isn't lost, and Down goes on to the rows.
      await (arabic ? tv.left() : tv.right());
      expect(tv.focused, arabic ? 'إخفاء' : 'Hide');
      await tv.ok();
      expect(find.textContaining('1.1.0'), findsNothing);
      expect(tv.focused, isNot(startsWith('not a TV item')));
      await tv.up();
      await tv.down();
      expect(tv.focused, isNot(startsWith('not a TV item')));
    });
  }

  testWidgets('Settings shows the new version and how to get it', (
    tester,
  ) async {
    await pumpApp(tester, tv: true, latestTag: () async => 'v1.1.0');
    final tv = TvDriver(tester);
    await tv.up();
    for (var i = 0; i < 4; i++) {
      await tv.right();
    }
    expect(tv.focused, 'Settings');
    await tv.down();
    for (var i = 0; i < 20 && !tv.focused.startsWith('New version'); i++) {
      await tv.down();
    }
    expect(tv.focused, 'New version, 1.1.0');
    await tv.ok();
    expect(find.textContaining('cinemakom.com/tv'), findsOneWidget);
    await tv.ok();
    expect(tv.focused, 'New version, 1.1.0');
    await tv.down();
    expect(tv.focused, 'Check every day, On');
    await tv.ok();
    expect(find.text('New version'), findsNothing);
    expect(tv.focused, 'Check every day, Off');
    await tv.ok();
    expect(find.text('New version'), findsOneWidget);
    expect(tv.focused, 'Check every day, On');
    await tv.up();
    expect(tv.focused, 'New version, 1.1.0');
  });

  testWidgets('Settings checks when pressed, the focus staying on the row', (
    tester,
  ) async {
    String? tag = 'v1.0.0';
    await pumpApp(tester, tv: true, latestTag: () async => tag);
    final tv = TvDriver(tester);
    await tv.up();
    for (var i = 0; i < 4; i++) {
      await tv.right();
    }
    await tv.down();
    for (var i = 0; i < 20 && !tv.focused.startsWith('Check for'); i++) {
      await tv.down();
    }
    expect(tv.focused, 'Check for updates, Version 1.0.0');
    await tv.ok();
    expect(tv.focused, 'Check for updates, Up to date');
    tag = null;
    await tv.ok();
    expect(tv.focused, "Check for updates, Couldn't check");
    tag = 'v1.1.0';
    await tv.ok();
    expect(tv.focused, 'New version, 1.1.0');
    await tv.ok();
    expect(find.textContaining('cinemakom.com/tv'), findsOneWidget);
  });
}
