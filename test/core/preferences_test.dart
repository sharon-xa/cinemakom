import 'package:cinemakom/core/downloads/downloader.dart';
import 'package:cinemakom/core/storage/preferences.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('readSettings', () {
    test('a fresh install has no language and the default playback', () {
      final settings = readSettings(MemoryPreferenceStore());
      expect(settings.language, isNull);
      expect(settings.hasChosenLanguage, isFalse);
      expect(settings.effectiveLanguage, AppLanguage.english);
      expect(settings.defaultQuality, PreferredQuality.p2160);
      expect(settings.defaultSubtitle, SubtitlePreference.arabic);
      expect(settings.subtitleSize, SubtitleSize.medium);
      expect(settings.screenRotation, ScreenRotation.auto);
      // Downloads show in the gallery until the user hides them.
      expect(settings.downloadsInGallery, DownloadsInGallery.show);
      expect(settings.downloadConnections, DownloadConnections.standard);
      expect(settings.tvKeyboard, TvKeyboardChoice.cinemakom);
    });

    test('every download speed stays in ranges, at most 6; 4 by default', () {
      expect(DownloadConnections.standard.count, 4);
      for (final c in DownloadConnections.values) {
        expect(c.count, inInclusiveRange(2, DownloadJob.maxRanges));
      }
    });

    test('reads stored values', () {
      final settings = readSettings(
        MemoryPreferenceStore({
          PreferenceKeys.language: 'ar',
          PreferenceKeys.defaultQuality: 1080,
          PreferenceKeys.defaultSubtitle: 'off',
          PreferenceKeys.subtitleSize: 'large',
          PreferenceKeys.screenRotation: 'portrait',
          PreferenceKeys.downloadsInGallery: 'hide',
          PreferenceKeys.downloadConnections: 'fast',
          PreferenceKeys.tvKeyboard: 'system',
        }),
      );
      expect(settings.downloadsInGallery, DownloadsInGallery.hide);
      expect(settings.downloadConnections, DownloadConnections.fast);
      expect(settings.tvKeyboard, TvKeyboardChoice.system);
      expect(settings.language, AppLanguage.arabic);
      expect(settings.defaultQuality, PreferredQuality.p1080);
      expect(settings.defaultSubtitle, SubtitlePreference.off);
      expect(settings.subtitleSize, SubtitleSize.large);
      expect(settings.screenRotation, ScreenRotation.portrait);
    });

    test('unknown or mistyped values fall back to the defaults', () {
      final settings = readSettings(
        MemoryPreferenceStore({
          PreferenceKeys.language: 'fr',
          PreferenceKeys.defaultQuality: 1440,
          PreferenceKeys.defaultSubtitle: 42,
          PreferenceKeys.subtitleSize: 'huge',
          PreferenceKeys.screenRotation: 'sideways',
          PreferenceKeys.downloadsInGallery: true,
          PreferenceKeys.downloadConnections: 8,
          PreferenceKeys.tvKeyboard: 'gboard',
        }),
      );
      expect(settings, const AppSettings());
    });
  });

  group('SettingsNotifier', () {
    late MemoryPreferenceStore store;
    late ProviderContainer container;

    setUp(() async {
      store = MemoryPreferenceStore();
      container = ProviderContainer(
        overrides: [preferenceStoreProvider.overrideWith((ref) => store)],
      );
      await container.read(appStartupProvider.future);
    });

    tearDown(() => container.dispose());

    test('saves each change and updates the state', () async {
      final notifier = container.read(settingsProvider.notifier);
      await notifier.setLanguage(AppLanguage.arabic);
      await notifier.setDefaultQuality(PreferredQuality.p720);
      await notifier.setDefaultSubtitle(SubtitlePreference.english);
      await notifier.setSubtitleSize(SubtitleSize.small);
      await notifier.setScreenRotation(ScreenRotation.portrait);
      await notifier.setDownloadsInGallery(DownloadsInGallery.hide);
      await notifier.setDownloadConnections(DownloadConnections.light);
      await notifier.setTvKeyboard(TvKeyboardChoice.system);

      expect(
        container.read(settingsProvider),
        const AppSettings(
          language: AppLanguage.arabic,
          defaultQuality: PreferredQuality.p720,
          defaultSubtitle: SubtitlePreference.english,
          subtitleSize: SubtitleSize.small,
          screenRotation: ScreenRotation.portrait,
          downloadsInGallery: DownloadsInGallery.hide,
          downloadConnections: DownloadConnections.light,
          tvKeyboard: TvKeyboardChoice.system,
        ),
      );
      expect(store.values, {
        PreferenceKeys.language: 'ar',
        PreferenceKeys.defaultQuality: 720,
        PreferenceKeys.defaultSubtitle: 'english',
        PreferenceKeys.subtitleSize: 'small',
        PreferenceKeys.screenRotation: 'portrait',
        PreferenceKeys.downloadsInGallery: 'hide',
        PreferenceKeys.downloadConnections: 'light',
        PreferenceKeys.tvKeyboard: 'system',
      });
      // A restart reads back the same settings.
      expect(readSettings(store), container.read(settingsProvider));
    });
  });
}
