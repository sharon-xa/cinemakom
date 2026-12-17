import 'package:cinemakom/app/shell/floating_tab_bar.dart';
import 'package:cinemakom/app/shell/top_bar.dart';
import 'package:cinemakom/app/brand/cinemakom_mark.dart';
import 'package:cinemakom/app/l10n/app_localizations.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:cinemakom/features/home/home_screen.dart';
import 'package:cinemakom/features/onboarding/language_screen.dart';
import 'package:cinemakom/features/settings/settings_screen.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'helpers/app_harness.dart';
import 'helpers/fake_no_media_folder.dart';

void main() {
  test('Arabic and English are both supported', () {
    expect(
      AppLocalizations.supportedLocales.map((l) => l.languageCode),
      containsAll(['en', 'ar']),
    );
  });

  group('first launch', () {
    testWidgets('asks for the language before showing Home', (tester) async {
      await pumpApp(tester, store: MemoryPreferenceStore());

      expect(find.byType(LanguageScreen), findsOneWidget);
      expect(find.byType(HomeScreen), findsNothing);
      expect(find.byType(CinemakomLogo), findsOneWidget);
      // The heading is shown in both languages.
      expect(find.text('Choose your language'), findsOneWidget);
      expect(find.text('اختر لغتك'), findsOneWidget);
    });

    testWidgets('picking Arabic previews RTL, Continue saves it', (
      tester,
    ) async {
      final store = MemoryPreferenceStore();
      await pumpApp(tester, store: store);
      expect(directionAt(tester, find.text('Continue')), TextDirection.ltr);

      await tester.tap(find.text('العربية'));
      await tester.pumpAndSettle();
      expect(find.text('متابعة'), findsOneWidget);
      expect(directionAt(tester, find.text('متابعة')), TextDirection.rtl);
      expect(store.values, isEmpty, reason: 'nothing is saved before Continue');

      await tester.tap(find.text('متابعة'));
      await tester.pumpAndSettle();

      expect(store.values[PreferenceKeys.language], 'ar');
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(findTab('الرئيسية'), findsOneWidget);
      expect(directionAt(tester, find.byType(HomeScreen)), TextDirection.rtl);
    });

    testWidgets('a returning user goes straight to Home', (tester) async {
      await pumpApp(
        tester,
        store: MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      );
      expect(find.byType(LanguageScreen), findsNothing);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(directionAt(tester, find.byType(HomeScreen)), TextDirection.ltr);
    });
  });

  group('tabs', () {
    testWidgets('switch between the five tabs', (tester) async {
      await pumpApp(
        tester,
        store: MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
      );
      for (final (label, title) in [
        ('Search', 'SEARCH'),
        ('Library', 'LIBRARY'),
        ('Downloads', 'DOWNLOADS'),
        ('Settings', 'SETTINGS'),
      ]) {
        await tester.tap(findTab(label));
        await tester.pumpAndSettle();
        expect(find.text(title), findsOneWidget, reason: label);
      }
      await tester.tap(findTab('Home'));
      await tester.pumpAndSettle();
      expect(find.byType(HomeScreen), findsOneWidget);
    });

    for (final (width, top) in [
      (390.0, false),
      (800.0, true),
      (1300.0, true),
    ]) {
      testWidgets('uses the ${top ? 'top bar' : 'floating bar'} at $width dp', (
        tester,
      ) async {
        await pumpApp(
          tester,
          store: MemoryPreferenceStore({PreferenceKeys.language: 'en'}),
          width: width,
        );
        expect(
          find.byType(FloatingTabBar),
          top ? findsNothing : findsOneWidget,
        );
        expect(find.byType(TopBar), top ? findsOneWidget : findsNothing);
        expect(find.byType(NavigationRail), findsNothing);
      });
    }
  });

  group('settings', () {
    Future<void> openSettings(WidgetTester tester) async {
      await tester.tap(findTab('Settings'));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsScreen), findsOneWidget);
    }

    testWidgets('changing the language switches the app live', (tester) async {
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      await openSettings(tester);

      await tester.tap(find.text('Language'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('العربية').last);
      await tester.pumpAndSettle();

      expect(store.values[PreferenceKeys.language], 'ar');
      expect(find.text('الإعدادات'), findsWidgets);
      expect(find.text('الجودة الافتراضية'), findsOneWidget);
      expect(
        directionAt(tester, find.byType(SettingsScreen)),
        TextDirection.rtl,
      );
      // The Settings tab is still the one showing.
      expect(find.byType(SettingsScreen), findsOneWidget);
    });

    testWidgets('quality and subtitle choices are saved', (tester) async {
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      await openSettings(tester);
      expect(find.text('2160p · 4K'), findsOneWidget);
      expect(find.text('Arabic'), findsOneWidget);

      await tester.tap(find.text('Default quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1080p'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Default subtitles'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Off'));
      await tester.pumpAndSettle();

      expect(find.text('1080p'), findsOneWidget);
      expect(find.text('Off'), findsOneWidget);
      expect(store.values[PreferenceKeys.defaultQuality], 1080);
      expect(store.values[PreferenceKeys.defaultSubtitle], 'off');

      await tester.tap(find.text('Subtitle size'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Large'));
      await tester.pumpAndSettle();
      expect(find.text('Large'), findsOneWidget);
      expect(store.values[PreferenceKeys.subtitleSize], 'large');
    });

    // docs/DOWNLOADS.md §13.31.
    testWidgets('the download speed: Standard until another is picked', (
      tester,
    ) async {
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      await openSettings(tester);
      await tester.scrollUntilVisible(find.text('Download speed'), 200);
      expect(find.text('Standard'), findsOneWidget);

      await tester.tap(find.text('Download speed'));
      await tester.pumpAndSettle();
      expect(find.text('Light (2 connections)'), findsOneWidget);
      await tester.tap(find.text('Fast (6 connections)'));
      await tester.pumpAndSettle();
      expect(find.text('Fast'), findsOneWidget);
      expect(store.values[PreferenceKeys.downloadConnections], 'fast');
    });

    testWidgets('screen rotation follows the device until locked to portrait', (
      tester,
    ) async {
      final calls = <Object?>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'SystemChrome.setPreferredOrientations') {
            calls.add(call.arguments);
          }
          return null;
        },
      );
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      // No preference: the system's auto-rotate decides.
      expect(calls.last, isEmpty);
      await openSettings(tester);
      expect(find.text('Rotate with device'), findsOneWidget);

      await tester.tap(find.text('Screen rotation'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Portrait only'));
      await tester.pumpAndSettle();

      expect(find.text('Portrait only'), findsOneWidget);
      expect(store.values[PreferenceKeys.screenRotation], 'portrait');
      expect(calls.last, ['DeviceOrientation.portraitUp']);
    });

    // docs/DOWNLOADS.md §5.6a: Android phones and tablets only.
    group('Gallery and video apps', () {
      Future<void> choose(WidgetTester tester, String choice) async {
        await tester.tap(find.text('Gallery and video apps'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(choice).last);
        await tester.pumpAndSettle();
      }

      Future<(MemoryPreferenceStore, FakeNoMediaFolder)> open(
        WidgetTester tester, {
        bool granted = true,
      }) async {
        final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
        final noMedia = FakeNoMediaFolder()..granted = granted;
        await pumpApp(tester, store: store, noMedia: noMedia);
        await openSettings(tester);
        await tester.scrollUntilVisible(find.text('Show downloads'), 200);
        return (store, noMedia);
      }

      testWidgets('shown by default; hidden, then shown again', (tester) async {
        final (store, noMedia) = await open(tester);
        expect(find.text('Gallery and video apps'), findsOneWidget);
        expect(find.textContaining('Movies/Cinemakom'), findsOneWidget);

        await choose(tester, 'Hide downloads');
        expect(find.text('Hide downloads'), findsOneWidget);
        expect(store.values[PreferenceKeys.downloadsInGallery], 'hide');
        // Allowed already (or Android 10 and older): no dialog.
        expect(find.text('Allow the download folder'), findsNothing);
        expect(noMedia.calls.map((c) => c.$2), [true]);

        await choose(tester, 'Show downloads');
        expect(store.values[PreferenceKeys.downloadsInGallery], 'show');
        expect(noMedia.calls.map((c) => c.$2), [true, false]);
      });

      testWidgets('Android 11+: says why, then asks for the folder; saved '
          'only once allowed', (tester) async {
        final (store, noMedia) = await open(tester, granted: false);

        await choose(tester, 'Hide downloads');
        expect(find.text('Allow the download folder'), findsOneWidget);
        // The three steps, with Android's buttons as Android shows them.
        expect(find.text("Don't open any folder."), findsOneWidget);
        expect(find.text('USE THIS FOLDER'), findsOneWidget);
        expect(find.text('ALLOW'), findsOneWidget);
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();
        expect(noMedia.asked, 0);
        expect(store.values[PreferenceKeys.downloadsInGallery], isNull);
        expect(find.text('Show downloads'), findsOneWidget);

        noMedia.answer = 'cancelled';
        await choose(tester, 'Hide downloads');
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(noMedia.asked, 1);
        expect(
          find.text(
            "Downloads still show in the gallery: the folder wasn't allowed.",
          ),
          findsOneWidget,
        );
        expect(store.values[PreferenceKeys.downloadsInGallery], isNull);
        // Try again walks through the steps once more.
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(find.text('Allow the download folder'), findsOneWidget);
        await tester.tap(find.text('Not now'));
        await tester.pumpAndSettle();

        noMedia.answer = 'wrong-folder';
        await choose(tester, 'Hide downloads');
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(
          find.text('That was another folder. Allow Movies/Cinemakom instead.'),
          findsOneWidget,
        );
        expect(store.values[PreferenceKeys.downloadsInGallery], isNull);

        noMedia.answer = 'granted';
        await choose(tester, 'Hide downloads');
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(noMedia.asked, 3);
        expect(store.values[PreferenceKeys.downloadsInGallery], 'hide');
        expect(find.text('Hide downloads'), findsOneWidget);

        // Allowed now: showing and hiding again need no dialog.
        await choose(tester, 'Show downloads');
        await choose(tester, 'Hide downloads');
        expect(find.text('Allow the download folder'), findsNothing);
        expect(noMedia.asked, 3);
        expect(store.values[PreferenceKeys.downloadsInGallery], 'hide');
      });
    });

    // A reinstall: Auto Backup brought Hide back, not the folder grant.
    testWidgets('Show without the grant asks for the folder too', (
      tester,
    ) async {
      final store = MemoryPreferenceStore({
        PreferenceKeys.language: 'en',
        PreferenceKeys.downloadsInGallery: 'hide',
      });
      final noMedia = FakeNoMediaFolder()..granted = false;
      await pumpApp(tester, store: store, noMedia: noMedia);
      await openSettings(tester);
      await tester.scrollUntilVisible(find.text('Hide downloads'), 200);

      noMedia.answer = 'cancelled';
      await tester.tap(find.text('Gallery and video apps'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show downloads'));
      await tester.pumpAndSettle();
      expect(find.text('Allow the download folder'), findsOneWidget);
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(
        find.text("Downloads are still hidden: the folder wasn't allowed."),
        findsOneWidget,
      );
      expect(store.values[PreferenceKeys.downloadsInGallery], 'hide');

      noMedia.answer = 'granted';
      await tester.tap(find.text('Gallery and video apps'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Show downloads'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(noMedia.asked, 2);
      expect(store.values[PreferenceKeys.downloadsInGallery], 'show');
    });

    testWidgets('the folder note and dialog fit in Arabic at 2× text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'ar'});
      final noMedia = FakeNoMediaFolder()..granted = false;
      await pumpApp(tester, store: store, noMedia: noMedia);
      await tester.tap(find.byIcon(Icons.settings_outlined).first);
      await tester.pumpAndSettle();
      final row = find.text('المعرض وتطبيقات الفيديو');
      await tester.scrollUntilVisible(row, 200);
      await tester.pumpAndSettle();
      expect(find.textContaining('Movies/Cinemakom'), findsOneWidget);

      await tester.tap(row);
      await tester.pumpAndSettle();
      await tester.tap(find.text('إخفاء التنزيلات'));
      await tester.pumpAndSettle();
      expect(find.text('السماح بمجلد التنزيلات'), findsOneWidget);
      // The buttons stay on screen and work, however long the text.
      await tester.tap(find.text('متابعة'));
      await tester.pumpAndSettle();
      expect(noMedia.asked, 1);
      expect(store.values[PreferenceKeys.downloadsInGallery], 'hide');
    });

    testWidgets('computers have no gallery setting', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.linux;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await pumpApp(tester, width: 1280, height: 800);
      await openSettings(tester);
      expect(find.text('Gallery and video apps'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('the end of the page credits Earthlink, in both languages', (
      tester,
    ) async {
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      await openSettings(tester);
      const credit = 'Films and series from Cinemana, by Earthlink.';
      await tester.scrollUntilVisible(find.text(credit), 200);
      expect(find.text(credit), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      store.values[PreferenceKeys.language] = 'ar';
      await pumpApp(tester, store: store);
      await tester.tap(findTab('الإعدادات'));
      await tester.pumpAndSettle();
      const arabic = 'الأفلام والمسلسلات من سينمانا، التابع لإيرثلنك.';
      await tester.scrollUntilVisible(find.text(arabic), 200);
      expect(find.text(arabic), findsOneWidget);
    });

    testWidgets('settings survive a restart', (tester) async {
      final store = MemoryPreferenceStore({PreferenceKeys.language: 'en'});
      await pumpApp(tester, store: store);
      await openSettings(tester);
      await tester.tap(find.text('Default quality'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('720p'));
      await tester.pumpAndSettle();

      // A new app (new ProviderScope) on the same storage.
      await tester.pumpWidget(const SizedBox());
      await pumpApp(tester, store: store);
      await openSettings(tester);
      expect(find.text('720p'), findsOneWidget);
    });
  });
}
