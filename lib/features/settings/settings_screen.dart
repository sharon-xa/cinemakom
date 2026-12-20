import 'package:file_selector/file_selector.dart' show getDirectoryPath;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../app/brand/cinemakom_mark.dart';
import '../../app/l10n/app_localizations.dart';
import '../../app/router.dart';
import '../../app/shell/nav_layout.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/theme/marquee_text.dart';
import '../../app/widgets/choice_picker.dart';
import '../../app/widgets/liquid_glass.dart';
import '../../app/widgets/media_text.dart';
import '../../app/widgets/reading_width.dart';
import '../../app/widgets/tab_page.dart';
import '../../core/platform/platform_info.dart';
import '../../core/storage/preferences.dart';
import '../../data/repositories/downloads_repository.dart'
    show defaultDesktopFolder;
import '../updates/update_flow.dart';
import '../updates/update_providers.dart';
import 'gallery_flow.dart';
import 'report_flow.dart';
import 'settings_labels.dart';
import 'widgets/settings_group.dart';
import '../../app/widgets/page_end.dart';

/// Settings: language, screen rotation (phones and tablets), default
/// quality, subtitles and subtitle size, downloads (the folder on desktop,
/// the gallery on Android phones and tablets), help, then the mark, the
/// app's name and the credit to Earthlink (DESIGN.md §8).
/// Changes apply at once and are saved.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  /// How wide the groups get on a wide window, centred with the title
  /// (DESIGN.md §8): rows stay short enough to read across.
  static const maxWidth = 640.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final settings = ref.watch(settingsProvider);
    final glass = ref.watch(liquidGlassProvider);
    final update = ref.watch(appUpdateProvider);
    final installed = ref.watch(installedVersionProvider);
    final check = ref.watch(updateCheckProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final gutter = MarqueeSpace.pageGutter(MediaQuery.sizeOf(context).width);

    Future<void> pick<T>(
      String title,
      List<Choice<T>> choices,
      T selected,
      Future<void> Function(T) save,
    ) async {
      final value = await showChoicePicker(
        context,
        title: title,
        choices: choices,
        selected: selected,
      );
      if (value != null && value != selected) await save(value);
    }

    final languages = [
      Choice(
        AppLanguage.english,
        l10n.languageEnglish,
        labelStyle: const MarqueeText(arabic: false).title,
      ),
      Choice(
        AppLanguage.arabic,
        l10n.languageArabic,
        labelStyle: const MarqueeText(arabic: true).title,
      ),
    ];
    final qualities = [
      for (final q in PreferredQuality.values) Choice(q, qualityLabel(l10n, q)),
    ];
    final subtitles = [
      for (final s in SubtitlePreference.values)
        Choice(s, subtitleLabel(l10n, s)),
    ];
    final rotations = [
      for (final r in ScreenRotation.values) Choice(r, rotationLabel(l10n, r)),
    ];
    final galleryChoices = [
      for (final g in DownloadsInGallery.values)
        Choice(g, galleryLabel(l10n, g)),
    ];
    // Phones, tablets and desktop (docs/DOWNLOADS.md §13.31).
    final speedRow = SettingsRow(
      label: l10n.settingsDownloadSpeed,
      value: connectionsName(l10n, settings.downloadConnections),
      onTap: () => pick(
        l10n.settingsDownloadSpeed,
        [
          for (final c in DownloadConnections.values)
            Choice(c, connectionsLabel(l10n, c)),
        ],
        settings.downloadConnections,
        notifier.setDownloadConnections,
      ),
    );
    final speedNote = Padding(
      padding: const EdgeInsetsDirectional.only(
        top: MarqueeSpace.s,
        start: MarqueeSpace.xs,
      ),
      child: Text(l10n.settingsDownloadSpeedNote, style: text.caption),
    );
    final sizes = [
      for (final s in SubtitleSize.values)
        Choice(s, subtitleSizeLabel(l10n, s)),
    ];

    return TabPage(
      title: l10n.navSettings,
      centeredWidth: SettingsScreen.maxWidth,
      // The scroll view stays full width, so the wheel works beside it.
      child: ReadingWidth(
        gutter: gutter,
        max: SettingsScreen.maxWidth,
        centered: true,
        builder: (context, insets) => ListView(
          padding: insets.copyWith(
            top: MarqueeSpace.s,
            bottom: pageEndSpace(context),
          ),
          children: [
            SettingsGroup(
              title: l10n.settingsGeneral,
              rows: [
                SettingsRow(
                  label: l10n.settingsLanguage,
                  value: settings.effectiveLanguage == AppLanguage.arabic
                      ? l10n.languageArabic
                      : l10n.languageEnglish,
                  onTap: () => pick(
                    l10n.settingsLanguage,
                    languages,
                    settings.effectiveLanguage,
                    notifier.setLanguage,
                  ),
                ),
                if (isTouchMobile)
                  SettingsRow(
                    label: l10n.settingsScreenRotation,
                    value: rotationLabel(l10n, settings.screenRotation),
                    onTap: () => pick(
                      l10n.settingsScreenRotation,
                      rotations,
                      settings.screenRotation,
                      notifier.setScreenRotation,
                    ),
                  ),
                // Only where the floating bar is shown and can be glass.
                if (glass != LiquidGlassMode.unsupported &&
                    navLayoutOf(context) == NavLayout.floating)
                  SettingsRow(
                    label: l10n.settingsLiquidGlass,
                    value: switch (glass) {
                      LiquidGlassMode.on => l10n.settingsLiquidGlassOn,
                      LiquidGlassMode.slow => l10n.settingsLiquidGlassSlow,
                      _ => l10n.settingsLiquidGlassOff,
                    },
                    onTap: () => ref
                        .read(liquidGlassProvider.notifier)
                        .setOn(glass != LiquidGlassMode.on),
                  ),
              ],
            ),
            const SizedBox(height: MarqueeSpace.xxl),
            SettingsGroup(
              title: l10n.settingsPlayback,
              rows: [
                SettingsRow(
                  label: l10n.settingsDefaultQuality,
                  value: qualityLabel(l10n, settings.defaultQuality),
                  onTap: () => pick(
                    l10n.settingsDefaultQuality,
                    qualities,
                    settings.defaultQuality,
                    notifier.setDefaultQuality,
                  ),
                ),
                SettingsRow(
                  label: l10n.settingsDefaultSubtitles,
                  value: subtitleLabel(l10n, settings.defaultSubtitle),
                  onTap: () => pick(
                    l10n.settingsDefaultSubtitles,
                    subtitles,
                    settings.defaultSubtitle,
                    notifier.setDefaultSubtitle,
                  ),
                ),
                SettingsRow(
                  label: l10n.settingsSubtitleSize,
                  value: subtitleSizeLabel(l10n, settings.subtitleSize),
                  onTap: () => pick(
                    l10n.settingsSubtitleSize,
                    sizes,
                    settings.subtitleSize,
                    notifier.setSubtitleSize,
                  ),
                ),
              ],
            ),
            if (isDesktop) ...[
              const SizedBox(height: MarqueeSpace.xxl),
              SettingsGroup(
                title: l10n.settingsDownloads,
                rows: [
                  speedRow,
                  SettingsRow(
                    label: l10n.settingsDownloadFolder,
                    value: settings.downloadFolder ?? defaultDesktopFolder(),
                    onTap: () async {
                      final folder = await getDirectoryPath(
                        initialDirectory:
                            settings.downloadFolder ?? defaultDesktopFolder(),
                        confirmButtonText: l10n.settingsDownloadFolder,
                      );
                      if (folder != null) {
                        await notifier.setDownloadFolder(folder);
                      }
                    },
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  top: MarqueeSpace.s,
                  start: MarqueeSpace.xs,
                ),
                child: Text(
                  l10n.settingsDownloadFolderNote,
                  style: text.caption,
                ),
              ),
              speedNote,
            ],
            // Android phones and tablets: downloads go to Movies/Cinemakom,
            // which the gallery lists (docs/DOWNLOADS.md §5.6a).
            if (isTouchMobile) ...[
              const SizedBox(height: MarqueeSpace.xxl),
              SettingsGroup(
                title: l10n.settingsDownloads,
                rows: [
                  speedRow,
                  SettingsRow(
                    label: l10n.settingsDownloadsInGallery,
                    value: galleryLabel(l10n, settings.downloadsInGallery),
                    onTap: () => pick(
                      l10n.settingsDownloadsInGallery,
                      galleryChoices,
                      settings.downloadsInGallery,
                      (value) => changeDownloadsInGallery(context, ref, value),
                    ),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(
                  top: MarqueeSpace.s,
                  start: MarqueeSpace.xs,
                ),
                child: Text(
                  l10n.settingsDownloadsInGalleryNote(
                    context.isolate(downloadFolderLabel),
                  ),
                  style: text.caption,
                ),
              ),
              speedNote,
            ],
            const SizedBox(height: MarqueeSpace.xxl),
            SettingsGroup(
              title: l10n.settingsHelp,
              rows: [
                // One row, so the keyboard's focus stays on it when a check
                // finds a version.
                SettingsRow(
                  label: update == null
                      ? l10n.settingsCheckNow
                      : l10n.settingsNewVersion,
                  value:
                      update?.version ??
                      updateCheckLabel(l10n, check, installed),
                  onTap: () => update == null
                      ? ref.read(updateCheckProvider.notifier).run()
                      : openUpdatePage(context),
                ),
                SettingsRow(
                  label: l10n.settingsCheckUpdates,
                  value: settings.checkForUpdates
                      ? l10n.settingsCheckUpdatesOn
                      : l10n.settingsCheckUpdatesOff,
                  onTap: () =>
                      notifier.setCheckForUpdates(!settings.checkForUpdates),
                ),
                SettingsRow(
                  label: l10n.settingsReportBug,
                  onTap: () => _reportBug(context, ref),
                ),
                SettingsRow(
                  label: l10n.settingsActivityLog,
                  onTap: () => context.go(AppRoutes.activityLog),
                ),
                SettingsRow(
                  label: l10n.settingsFrameRate,
                  value: settings.showFrameRate
                      ? l10n.settingsFrameRateOn
                      : l10n.settingsFrameRateOff,
                  onTap: () => ref
                      .read(settingsProvider.notifier)
                      .setShowFrameRate(!settings.showFrameRate),
                ),
                SettingsRow(
                  label: l10n.settingsGithub,
                  onTap: () => _open(context, Uri.parse(projectUrl)),
                ),
                SettingsRow(
                  label: l10n.settingsAbout,
                  onTap: () => showLicensePage(
                    context: context,
                    applicationName: l10n.appTitle,
                    applicationVersion: installed,
                    applicationIcon: const Padding(
                      padding: EdgeInsets.all(MarqueeSpace.l),
                      child: CinemakomMark(size: 64),
                    ),
                  ),
                ),
              ],
            ),
            if (kDebugMode) ...[
              const SizedBox(height: MarqueeSpace.xxl),
              // Developer tools: debug builds only, so not localized.
              SettingsGroup(
                title: 'Developer',
                rows: [
                  SettingsRow(
                    label: 'API check',
                    onTap: () => context.go(AppRoutes.debug),
                  ),
                ],
              ),
            ],
            const SizedBox(height: MarqueeSpace.huge),
            Column(
              children: [
                const CinemakomMark(size: 40, semanticLabel: null),
                const SizedBox(height: MarqueeSpace.s),
                Text(appNameAndVersion(l10n, installed), style: text.caption),
                const SizedBox(height: MarqueeSpace.xs),
                // The credit: every title comes from Earthlink's Cinemana.
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    maxWidth: MarqueeSpace.measure,
                  ),
                  child: Text(
                    l10n.settingsCredit,
                    textAlign: TextAlign.center,
                    style: text.caption,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

enum _ReportWay { email, github }

/// Report a bug: by email (first: most users have no GitHub account) or on
/// GitHub, either way filled in with the version and the device.
Future<void> _reportBug(BuildContext context, WidgetRef ref) async {
  final l10n = AppLocalizations.of(context);
  final way = await showChoicePicker<_ReportWay?>(
    context,
    title: l10n.settingsReportBug,
    selected: null,
    choices: [
      Choice(_ReportWay.email, l10n.bugReportByEmail),
      Choice(_ReportWay.github, l10n.bugReportOnGithub),
    ],
  );
  if (way == null || !context.mounted) return;
  final info = await ref.read(bugReportInfoProvider.future);
  if (!context.mounted) return;
  await _open(
    context,
    way == _ReportWay.email
        ? bugReportEmailUri(l10n, info)
        : bugReportGithubUri(info),
  );
}

/// Opens [uri] in another app; if none can, says where to write instead.
Future<void> _open(BuildContext context, Uri uri) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final fallback = l10n.bugReportNoApp(context.isolate(bugReportEmail));
  var opened = false;
  try {
    opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    opened = false;
  }
  if (!opened) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(fallback)));
  }
}
