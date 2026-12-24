import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' show Locale;
import 'package:shared_preferences/shared_preferences.dart';

import '../diagnostics/event_log.dart';

/// The two UI languages. English is the default.
enum AppLanguage {
  english('en'),
  arabic('ar');

  const AppLanguage(this.code);

  final String code;

  Locale get locale => Locale(code);

  static AppLanguage? fromCode(String? code) {
    for (final l in values) {
      if (l.code == code) return l;
    }
    return null;
  }
}

/// The default stream quality. The player picks the closest one a title has.
enum PreferredQuality {
  p2160(2160),
  p1080(1080),
  p720(720),
  p480(480),
  p360(360);

  const PreferredQuality(this.height);

  /// The quality class in pixels, as `VideoSource.height` reports it.
  final int height;

  static PreferredQuality? fromHeight(int? height) {
    for (final q in values) {
      if (q.height == height) return q;
    }
    return null;
  }
}

/// The default subtitle language.
enum SubtitlePreference { arabic, english, off }

/// How big subtitles are drawn (PLAYER.md §7.2). [scale] sizes the Flutter
/// layer and libass (`sub-scale`) alike.
enum SubtitleSize {
  small(0.85),
  medium(1),
  large(1.2);

  const SubtitleSize(this.scale);

  final double scale;
}

/// Whether the browsing screens on phones and tablets may turn sideways.
/// Auto by default, so the device's own auto-rotate setting decides; with
/// [portrait], browsing stays upright. The player is always landscape.
enum ScreenRotation { portrait, auto }

/// Android phones and tablets: whether finished downloads (in
/// `Movies/Cinemakom`) show in the gallery, video apps and media pickers.
/// [hide] puts a `.nomedia` file in the folder; the files stay where they
/// are (docs/DOWNLOADS.md §5.6a).
enum DownloadsInGallery { show, hide }

/// How many connections a new download uses: its ranges
/// (docs/DOWNLOADS.md §13.31, decision 19). Never 1, which is another path
/// in the engine (two downloads at a time, nothing hashed while
/// downloading), and never over 6: Android runs at most 8 jobs an app, and
/// each range is one.
enum DownloadConnections {
  light(2),
  standard(4),
  fast(6);

  const DownloadConnections(this.count);

  final int count;
}

/// TV: the keyboard Search opens (docs/TV.md §7.6). [cinemakom] is our own,
/// moved with the remote like the rest of the app. [system] is the TV's: it
/// has voice typing, but on some TVs the arrows never reach it.
enum TvKeyboardChoice { cinemakom, system }

/// The user's settings. [language] is null until the first-launch picker
/// has been answered.
class AppSettings {
  const AppSettings({
    this.language,
    this.defaultQuality = PreferredQuality.p2160,
    this.defaultSubtitle = SubtitlePreference.arabic,
    this.subtitleSize = SubtitleSize.medium,
    this.screenRotation = ScreenRotation.auto,
    this.downloadFolder,
    this.downloadsInGallery = DownloadsInGallery.show,
    this.downloadConnections = DownloadConnections.standard,
    this.showFrameRate = false,
    this.checkForUpdates = true,
    this.tvKeyboard = TvKeyboardChoice.cinemakom,
  });

  final AppLanguage? language;
  final PreferredQuality defaultQuality;
  final SubtitlePreference defaultSubtitle;
  final SubtitleSize subtitleSize;
  final ScreenRotation screenRotation;

  /// Desktop: the folder downloads go to; `null` means the default
  /// (`~/Videos/Cinemakom`).
  final String? downloadFolder;

  /// Android phones and tablets: shown by default (the owner's choice,
  /// 2026-12-08), so an update hides nothing.
  final DownloadsInGallery downloadsInGallery;

  /// For downloads started from now on; the others keep the ranges they
  /// have. Phones, tablets and desktop: the TV doesn't offer it.
  final DownloadConnections downloadConnections;

  /// The frame rate, frame times and wheel events shown over every page
  /// (`FrameRateHud`, docs/DESKTOP.md §8.11), to check how smooth it is.
  final bool showFrameRate;

  /// Asks cinemakom.com once a day whether a newer version is out
  /// (`appUpdateProvider`).
  final bool checkForUpdates;

  /// TV only: which keyboard Search opens.
  final TvKeyboardChoice tvKeyboard;

  /// The language the UI shows: English until one has been chosen.
  AppLanguage get effectiveLanguage => language ?? AppLanguage.english;

  bool get hasChosenLanguage => language != null;

  AppSettings copyWith({
    AppLanguage? language,
    PreferredQuality? defaultQuality,
    SubtitlePreference? defaultSubtitle,
    SubtitleSize? subtitleSize,
    ScreenRotation? screenRotation,
    String? downloadFolder,
    DownloadsInGallery? downloadsInGallery,
    DownloadConnections? downloadConnections,
    bool? showFrameRate,
    bool? checkForUpdates,
    TvKeyboardChoice? tvKeyboard,
  }) => AppSettings(
    language: language ?? this.language,
    defaultQuality: defaultQuality ?? this.defaultQuality,
    defaultSubtitle: defaultSubtitle ?? this.defaultSubtitle,
    subtitleSize: subtitleSize ?? this.subtitleSize,
    screenRotation: screenRotation ?? this.screenRotation,
    downloadFolder: downloadFolder ?? this.downloadFolder,
    downloadsInGallery: downloadsInGallery ?? this.downloadsInGallery,
    downloadConnections: downloadConnections ?? this.downloadConnections,
    showFrameRate: showFrameRate ?? this.showFrameRate,
    checkForUpdates: checkForUpdates ?? this.checkForUpdates,
    tvKeyboard: tvKeyboard ?? this.tvKeyboard,
  );

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.language == language &&
      other.defaultQuality == defaultQuality &&
      other.defaultSubtitle == defaultSubtitle &&
      other.subtitleSize == subtitleSize &&
      other.screenRotation == screenRotation &&
      other.downloadFolder == downloadFolder &&
      other.downloadsInGallery == downloadsInGallery &&
      other.downloadConnections == downloadConnections &&
      other.showFrameRate == showFrameRate &&
      other.checkForUpdates == checkForUpdates &&
      other.tvKeyboard == tvKeyboard;

  @override
  int get hashCode => Object.hash(
    language,
    defaultQuality,
    defaultSubtitle,
    subtitleSize,
    screenRotation,
    downloadFolder,
    downloadsInGallery,
    downloadConnections,
    showFrameRate,
    checkForUpdates,
    tvKeyboard,
  );
}

/// Key-value storage for settings. Reads are synchronous (the values are
/// cached at startup); writes are persisted asynchronously.
abstract interface class PreferenceStore {
  String? getString(String key);
  int? getInt(String key);
  Future<void> setString(String key, String value);
  Future<void> setInt(String key, int value);
}

/// [PreferenceStore] backed by shared_preferences.
///
/// Never throws, unlike the package: a value of another type (an older
/// version's, or a file edited by hand) reads as missing, a key outside
/// [PreferenceKeys.all] reads as missing and isn't saved, and a write the
/// platform refuses keeps the value for this session. Each is logged.
/// [MemoryPreferenceStore] behaves the same
/// (`test/core/preference_store_contract_test.dart`).
class SharedPreferencesStore implements PreferenceStore {
  SharedPreferencesStore._(this._prefs);

  final SharedPreferencesWithCache _prefs;

  /// The saved settings, or, when they can't be read (a damaged settings
  /// file), a [MemoryPreferenceStore]: the app starts with the defaults
  /// instead of failing on every launch.
  static Future<PreferenceStore> open() async {
    try {
      return await create();
    } on Object catch (e) {
      logEvent('settings', "can't read the saved settings: $e", urgent: true);
      return MemoryPreferenceStore();
    }
  }

  static Future<SharedPreferencesStore> create() async =>
      SharedPreferencesStore._(
        await SharedPreferencesWithCache.create(
          cacheOptions: const SharedPreferencesWithCacheOptions(
            allowList: PreferenceKeys.all,
          ),
        ),
      );

  @override
  String? getString(String key) => _read<String>(key);

  @override
  int? getInt(String key) => _read<int>(key);

  T? _read<T extends Object>(String key) {
    if (!PreferenceKeys.all.contains(key)) {
      logEvent('settings', 'read of an unknown key: $key');
      return null;
    }
    final Object? value;
    try {
      value = _prefs.get(key);
    } on Object catch (e) {
      logEvent('settings', "can't read $key: $e");
      return null;
    }
    if (value == null || value is T) return value as T?;
    logEvent('settings', '$key is a ${value.runtimeType}, not a $T: ignored');
    return null;
  }

  @override
  Future<void> setString(String key, String value) =>
      _write(key, () => _prefs.setString(key, value));

  @override
  Future<void> setInt(String key, int value) =>
      _write(key, () => _prefs.setInt(key, value));

  Future<void> _write(String key, Future<void> Function() write) async {
    if (!PreferenceKeys.all.contains(key)) {
      logEvent('settings', 'write of an unknown key: $key');
      return;
    }
    try {
      // The cache takes the value first, so it holds for this session.
      await write();
    } on Object catch (e) {
      logEvent('settings', "can't save $key: $e", urgent: true);
    }
  }
}

/// In-memory [PreferenceStore] for tests, and for a session whose saved
/// settings couldn't be read. Behaves like [SharedPreferencesStore]: keys
/// outside [PreferenceKeys.all] are neither read nor kept.
class MemoryPreferenceStore implements PreferenceStore {
  MemoryPreferenceStore([Map<String, Object>? values])
    : values = {
        for (final MapEntry(:key, :value) in (values ?? const {}).entries)
          if (PreferenceKeys.all.contains(key)) key: value,
      };

  final Map<String, Object> values;

  @override
  String? getString(String key) => switch (values[key]) {
    final String s => s,
    _ => null,
  };

  @override
  int? getInt(String key) => switch (values[key]) {
    final int i => i,
    _ => null,
  };

  @override
  Future<void> setString(String key, String value) async {
    if (PreferenceKeys.all.contains(key)) values[key] = value;
  }

  @override
  Future<void> setInt(String key, int value) async {
    if (PreferenceKeys.all.contains(key)) values[key] = value;
  }
}

abstract final class PreferenceKeys {
  static const language = 'language';
  static const defaultQuality = 'defaultQuality';
  static const defaultSubtitle = 'defaultSubtitle';
  static const subtitleSize = 'subtitleSize';
  static const screenRotation = 'screenRotation';

  /// The player's own volume on desktop, 0–100 (PLAYER.md §9.2). Phones
  /// use the system volume.
  static const playerVolume = 'playerVolume';

  /// Recent searches, a JSON list of strings, newest first.
  static const searchHistory = 'searchHistory';

  /// Desktop: where downloads go (an absolute path).
  static const downloadFolder = 'downloadFolder';

  /// Android phones and tablets: `show` or `hide` ([DownloadsInGallery]).
  static const downloadsInGallery = 'downloadsInGallery';

  /// `light`, `standard` or `fast` ([DownloadConnections]).
  static const downloadConnections = 'downloadConnections';

  /// Desktop: the window's size, position and maximised state, JSON
  /// (`WindowPlacement`, docs/DESKTOP.md §5.6).
  static const window = 'window';

  /// 1 shows the frame rate over every page ([AppSettings.showFrameRate]).
  static const showFrameRate = 'showFrameRate';

  /// Android phones and tablets: `due` while Downloads suggests allowing
  /// background activity, `dismissed` once the user said no
  /// (docs/DOWNLOADS.md §13.44).
  static const backgroundHint = 'backgroundHint';

  /// The tab bar's liquid glass (`liquidGlassProvider`, DESIGN.md §5):
  /// `on`, `off` (Settings) or `slow` (it made frames late here). Missing
  /// is off: the bar is solid until the user turns the glass on.
  static const liquidGlass = 'liquidGlass';

  /// 0 turns the check for a new version off
  /// ([AppSettings.checkForUpdates]).
  static const checkForUpdates = 'checkForUpdates';

  /// TV: `cinemakom` or `system` ([TvKeyboardChoice]).
  static const tvKeyboard = 'tvKeyboard';

  /// The latest release the website named (`3.1.0`), when it was asked
  /// (milliseconds since 1970), and the one whose notice was closed
  /// (`appUpdateProvider`).
  static const latestVersion = 'latestVersion';
  static const versionCheckedAt = 'versionCheckedAt';
  static const hiddenVersion = 'hiddenVersion';

  static const all = {
    language,
    defaultQuality,
    defaultSubtitle,
    subtitleSize,
    screenRotation,
    playerVolume,
    searchHistory,
    downloadFolder,
    downloadsInGallery,
    downloadConnections,
    window,
    showFrameRate,
    liquidGlass,
    backgroundHint,
    checkForUpdates,
    latestVersion,
    versionCheckedAt,
    hiddenVersion,
    tvKeyboard,
  };
}

/// Reads [AppSettings] from [store]. Unknown or missing values fall back to
/// the defaults, so a bad stored value never breaks startup.
AppSettings readSettings(PreferenceStore store) {
  const defaults = AppSettings();
  final subtitle = store.getString(PreferenceKeys.defaultSubtitle);
  return AppSettings(
    language: AppLanguage.fromCode(store.getString(PreferenceKeys.language)),
    defaultQuality:
        PreferredQuality.fromHeight(
          store.getInt(PreferenceKeys.defaultQuality),
        ) ??
        defaults.defaultQuality,
    defaultSubtitle:
        SubtitlePreference.values.asNameMap()[subtitle] ??
        defaults.defaultSubtitle,
    subtitleSize:
        SubtitleSize.values.asNameMap()[store.getString(
          PreferenceKeys.subtitleSize,
        )] ??
        defaults.subtitleSize,
    screenRotation:
        ScreenRotation.values.asNameMap()[store.getString(
          PreferenceKeys.screenRotation,
        )] ??
        defaults.screenRotation,
    downloadFolder: switch (store.getString(PreferenceKeys.downloadFolder)) {
      final f? when f.trim().isNotEmpty => f,
      _ => null,
    },
    downloadsInGallery:
        DownloadsInGallery.values.asNameMap()[store.getString(
          PreferenceKeys.downloadsInGallery,
        )] ??
        defaults.downloadsInGallery,
    downloadConnections:
        DownloadConnections.values.asNameMap()[store.getString(
          PreferenceKeys.downloadConnections,
        )] ??
        defaults.downloadConnections,
    showFrameRate: store.getInt(PreferenceKeys.showFrameRate) == 1,
    checkForUpdates: store.getInt(PreferenceKeys.checkForUpdates) != 0,
    tvKeyboard:
        TvKeyboardChoice.values.asNameMap()[store.getString(
          PreferenceKeys.tvKeyboard,
        )] ??
        defaults.tvKeyboard,
  );
}

/// The settings store, opened once at startup ([appStartupProvider] waits
/// for it). Tests override it with a [MemoryPreferenceStore].
final preferenceStoreProvider = FutureProvider<PreferenceStore>(
  (ref) => SharedPreferencesStore.open(),
);

/// Everything the app needs before it can show its first real screen.
/// While it loads, the app shows the splash screen.
final appStartupProvider = FutureProvider<void>((ref) async {
  await ref.watch(preferenceStoreProvider.future);
});

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(
  SettingsNotifier.new,
);

class SettingsNotifier extends Notifier<AppSettings> {
  PreferenceStore get _store => ref.read(preferenceStoreProvider).requireValue;

  @override
  AppSettings build() =>
      readSettings(ref.watch(preferenceStoreProvider).requireValue);

  Future<void> setLanguage(AppLanguage language) async {
    state = state.copyWith(language: language);
    await _store.setString(PreferenceKeys.language, language.code);
  }

  Future<void> setShowFrameRate(bool show) async {
    state = state.copyWith(showFrameRate: show);
    await _store.setInt(PreferenceKeys.showFrameRate, show ? 1 : 0);
  }

  Future<void> setCheckForUpdates(bool check) async {
    state = state.copyWith(checkForUpdates: check);
    await _store.setInt(PreferenceKeys.checkForUpdates, check ? 1 : 0);
  }

  Future<void> setTvKeyboard(TvKeyboardChoice keyboard) async {
    state = state.copyWith(tvKeyboard: keyboard);
    await _store.setString(PreferenceKeys.tvKeyboard, keyboard.name);
  }

  Future<void> setDefaultQuality(PreferredQuality quality) async {
    state = state.copyWith(defaultQuality: quality);
    await _store.setInt(PreferenceKeys.defaultQuality, quality.height);
  }

  Future<void> setDefaultSubtitle(SubtitlePreference subtitle) async {
    state = state.copyWith(defaultSubtitle: subtitle);
    await _store.setString(PreferenceKeys.defaultSubtitle, subtitle.name);
  }

  Future<void> setSubtitleSize(SubtitleSize size) async {
    state = state.copyWith(subtitleSize: size);
    await _store.setString(PreferenceKeys.subtitleSize, size.name);
  }

  Future<void> setScreenRotation(ScreenRotation rotation) async {
    state = state.copyWith(screenRotation: rotation);
    await _store.setString(PreferenceKeys.screenRotation, rotation.name);
  }

  /// New downloads go to [folder]; the ones already saved stay where they
  /// are.
  Future<void> setDownloadFolder(String folder) async {
    state = state.copyWith(downloadFolder: folder);
    await _store.setString(PreferenceKeys.downloadFolder, folder);
  }

  /// The downloads repository hides or shows the folder when this changes.
  Future<void> setDownloadsInGallery(DownloadsInGallery value) async {
    state = state.copyWith(downloadsInGallery: value);
    await _store.setString(PreferenceKeys.downloadsInGallery, value.name);
  }

  /// Read when a download starts, so it never touches one already there.
  Future<void> setDownloadConnections(DownloadConnections value) async {
    state = state.copyWith(downloadConnections: value);
    await _store.setString(PreferenceKeys.downloadConnections, value.name);
  }
}
