import '../../app/l10n/app_localizations.dart';
import '../../core/storage/preferences.dart';
import '../updates/update_providers.dart';

// The settings' value labels, shared by the phone and TV Settings (no
// layout).

String qualityLabel(AppLocalizations l10n, PreferredQuality q) =>
    q == PreferredQuality.p2160
    ? l10n.quality4k(q.height)
    : l10n.qualityHeight(q.height);

String subtitleLabel(AppLocalizations l10n, SubtitlePreference s) =>
    switch (s) {
      SubtitlePreference.arabic => l10n.subtitleArabic,
      SubtitlePreference.english => l10n.subtitleEnglish,
      SubtitlePreference.off => l10n.subtitleOff,
    };

String subtitleSizeLabel(AppLocalizations l10n, SubtitleSize s) => switch (s) {
  SubtitleSize.small => l10n.subtitleSizeSmall,
  SubtitleSize.medium => l10n.subtitleSizeMedium,
  SubtitleSize.large => l10n.subtitleSizeLarge,
};

String tvKeyboardLabel(AppLocalizations l10n, TvKeyboardChoice k) =>
    switch (k) {
      TvKeyboardChoice.cinemakom => l10n.tvKeyboardOurs,
      TvKeyboardChoice.system => l10n.tvKeyboardSystem,
    };

String rotationLabel(AppLocalizations l10n, ScreenRotation r) => switch (r) {
  ScreenRotation.portrait => l10n.rotationPortrait,
  ScreenRotation.auto => l10n.rotationAuto,
};

/// The row's value; the choices add the connections ([connectionsLabel]).
String connectionsName(AppLocalizations l10n, DownloadConnections c) =>
    switch (c) {
      DownloadConnections.light => l10n.downloadSpeedLightName,
      DownloadConnections.standard => l10n.downloadSpeedStandardName,
      DownloadConnections.fast => l10n.downloadSpeedFastName,
    };

String connectionsLabel(AppLocalizations l10n, DownloadConnections c) =>
    switch (c) {
      DownloadConnections.light => l10n.downloadSpeedLight(c.count),
      DownloadConnections.standard => l10n.downloadSpeedStandard(c.count),
      DownloadConnections.fast => l10n.downloadSpeedFast(c.count),
    };

String galleryLabel(AppLocalizations l10n, DownloadsInGallery g) => switch (g) {
  DownloadsInGallery.show => l10n.galleryShowDownloads,
  DownloadsInGallery.hide => l10n.galleryHideDownloads,
};

/// The value of Settings' Check for updates: the version installed, then how
/// the check went.
String? updateCheckLabel(
  AppLocalizations l10n,
  UpdateCheck check,
  String? installed,
) => switch (check) {
  UpdateCheck.checking => l10n.settingsChecking,
  UpdateCheck.failed => l10n.settingsCheckFailed,
  UpdateCheck.latest => l10n.settingsIsLatest,
  UpdateCheck.idle =>
    installed == null ? null : l10n.settingsVersion(installed),
};

/// "Cinemakom 3.1.0", at the end of Settings.
String appNameAndVersion(AppLocalizations l10n, String? installed) =>
    installed == null ? l10n.appTitle : '${l10n.appTitle} $installed';
