import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/features/settings/report_flow.dart';
import 'package:cinemakom/features/updates/update_providers.dart';
import 'package:cinemakom/main.dart' show noRetry;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MemoryPreferenceStore store;
  late int asked;
  String? tag;

  setUp(() {
    store = MemoryPreferenceStore();
    asked = 0;
    tag = 'v3.1.0';
  });

  /// The app opened with [installed]; what it says once it has asked.
  Future<ProviderContainer> open({String installed = '3.0.2 (9)'}) async {
    final c = ProviderContainer(
      retry: noRetry,
      overrides: [
        preferenceStoreProvider.overrideWith((ref) => store),
        bugReportInfoProvider.overrideWith(
          (ref) async => (version: installed, device: 'Test'),
        ),
        latestTagProvider.overrideWithValue(() async {
          asked++;
          return tag;
        }),
      ],
    );
    addTearDown(c.dispose);
    await c.read(preferenceStoreProvider.future);
    c.listen(appUpdateProvider, (_, _) {});
    await c.read(bugReportInfoProvider.future);
    await pumpEventQueue();
    return c;
  }

  Future<void> hoursAgo(int hours) => store.setInt(
    PreferenceKeys.versionCheckedAt,
    DateTime.now().subtract(Duration(hours: hours)).millisecondsSinceEpoch,
  );

  test('a newer version is told; the same or an older one is not', () async {
    expect((await open()).read(appUpdateProvider), (
      version: '3.1.0',
      hidden: false,
    ));
    for (final installed in ['3.1.0 (10)', '3.2.0 (11)', '10.0.0']) {
      store = MemoryPreferenceStore();
      expect((await open(installed: installed)).read(appUpdateProvider), null);
    }
  });

  test('an unreadable answer or version says nothing', () async {
    for (final bad in [null, '', 'v3.1', 'v3.1.0-rc.1', 'latest', '3.1.0<b>']) {
      store = MemoryPreferenceStore();
      tag = bad;
      expect((await open()).read(appUpdateProvider), null, reason: '$bad');
      expect(store.getInt(PreferenceKeys.versionCheckedAt), null);
    }
    tag = 'v3.1.0';
    asked = 0;
    expect((await open(installed: '?')).read(appUpdateProvider), null);
    expect(asked, 0);
  });

  test('asked once a day; between, the last answer is kept', () async {
    await open();
    expect(asked, 1);
    expect((await open()).read(appUpdateProvider)?.version, '3.1.0');
    expect(asked, 1);
    await hoursAgo(25);
    await open();
    expect(asked, 2);
    // The clock was set back since.
    await hoursAgo(-48);
    await open();
    expect(asked, 3);
  });

  test('no answer: asked again, but not at every return to the app', () async {
    tag = null;
    final c = await open();
    await c.read(appUpdateProvider.notifier).check();
    expect(asked, 1);
    await open();
    expect(asked, 2);
  });

  test('hidden until the next version', () async {
    final c = await open();
    await c.read(appUpdateProvider.notifier).hide();
    expect(c.read(appUpdateProvider)?.hidden, true);
    expect((await open()).read(appUpdateProvider)?.hidden, true);
    await hoursAgo(25);
    tag = 'v3.2.0';
    expect((await open()).read(appUpdateProvider), (
      version: '3.2.0',
      hidden: false,
    ));
  });

  test('gone once the new version is installed', () async {
    await open();
    expect((await open(installed: '3.1.0')).read(appUpdateProvider), null);
  });

  test(
    'asked by the user: at once, whatever the time and the switch',
    () async {
      final c = await open();
      expect(asked, 1);
      tag = 'v3.2.0';
      expect(await c.read(appUpdateProvider.notifier).checkNow(), true);
      expect(asked, 2);
      expect(c.read(appUpdateProvider)?.version, '3.2.0');
      tag = null;
      expect(await c.read(appUpdateProvider.notifier).checkNow(), false);
      expect(c.read(appUpdateProvider)?.version, '3.2.0');

      await c.read(settingsProvider.notifier).setCheckForUpdates(false);
      tag = 'v3.2.0';
      expect(await c.read(appUpdateProvider.notifier).checkNow(), true);
      // Settings has it; Home doesn't bring it up.
      expect(c.read(appUpdateProvider), (version: '3.2.0', hidden: true));
    },
  );

  test('off: never asked, nothing said; on again: at once', () async {
    await store.setInt(PreferenceKeys.checkForUpdates, 0);
    final c = await open();
    expect(asked, 0);
    expect(c.read(appUpdateProvider), null);
    await c.read(settingsProvider.notifier).setCheckForUpdates(true);
    await pumpEventQueue();
    expect(c.read(appUpdateProvider)?.version, '3.1.0');
    await c.read(settingsProvider.notifier).setCheckForUpdates(false);
    expect(c.read(appUpdateProvider), null);
    expect(asked, 1);
  });
}
