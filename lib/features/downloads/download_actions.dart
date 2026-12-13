import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/navigation.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/theme/marquee_text.dart';
import '../../app/widgets/choice_picker.dart';
import '../../app/widgets/confirm_dialog.dart';
import '../../app/widgets/context_menu.dart';
import '../../app/widgets/error_view.dart';
import '../../app/widgets/media_text.dart';
import '../../core/diagnostics/event_log.dart';
import '../../core/network/reachability_providers.dart';
import '../../core/platform/platform_info.dart';
import '../../core/storage/preferences.dart';
import '../../data/models/download.dart';
import '../../data/models/media_item.dart';
import '../../data/models/playback_models.dart';
import '../../data/models/watch_progress.dart';
import '../../data/repositories/downloads_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../library/clear_progress.dart';
import '../player/quality.dart';
import 'download_flow.dart';
import 'play_or_say.dart';

void _say(BuildContext context, String message) {
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

/// Says why [stayed] downloads are still there after a delete: Windows
/// doesn't delete a video that another program has open.
void _sayStayed(BuildContext context, int stayed) {
  if (stayed == 0 || !context.mounted) return;
  _say(context, AppLocalizations.of(context).downloadDeleteBusy(stayed));
}

/// Asks for a quality (with file sizes, the Settings quality preselected)
/// and downloads [item], or its [episode]. Returns when it is queued.
Future<void> startDownload(
  BuildContext context,
  WidgetRef ref,
  MediaItem item, {
  Episode? episode,
}) async {
  final l10n = AppLocalizations.of(context);
  final DownloadOffer? offer;
  try {
    offer = await downloadOffer(ref, episode?.id ?? item.id);
  } on Object catch (e) {
    if (context.mounted) _say(context, errorMessage(l10n, e));
    return;
  }
  if (!context.mounted) return;
  if (offer == null) {
    _say(context, l10n.downloadProblemUnavailable);
    return;
  }
  final picked = await showChoicePicker<DownloadChoice>(
    context,
    title: l10n.downloadQualityTitle,
    selected: offer.preferred,
    choices: [
      for (final c in offer.choices)
        Choice(
          c,
          c.bytes == null
              ? qualityChipLabel(c.source)
              : l10n.downloadChoice(
                  context.isolate(qualityChipLabel(c.source)),
                  context.isolate(formatBytes(l10n, c.bytes!)),
                ),
        ),
    ],
  );
  if (picked == null || !context.mounted) return;
  final free = await ref.read(downloadFreeSpaceProvider)();
  if (!context.mounted) return;
  final deficit = downloadSpaceDeficit(
    picked.bytes,
    free,
    joinBytes: downloadJoinBytes(ref, picked.bytes),
  );
  if (deficit > 0) {
    _say(context, l10n.downloadSpaceNeeded(formatBytes(l10n, deficit)));
    return;
  }
  try {
    await queueDownload(ref, item, picked, episode: episode);
    if (context.mounted) _say(context, l10n.downloadAdded);
  } on Object {
    if (context.mounted) _say(context, l10n.downloadStartFailed);
  }
}

/// Downloads every episode of [season] that isn't on the device yet, in a
/// quality picked once (sizes from its first episode).
Future<void> startSeasonDownload(
  BuildContext context,
  WidgetRef ref,
  MediaItem series,
  List<Episode> season,
) async {
  if (season.isEmpty) return;
  final l10n = AppLocalizations.of(context);
  final DownloadOffer? offer;
  try {
    offer = await downloadOffer(ref, season.first.id);
  } on Object catch (e) {
    if (context.mounted) _say(context, errorMessage(l10n, e));
    return;
  }
  if (!context.mounted || offer == null) return;
  final picked = await showChoicePicker<DownloadChoice>(
    context,
    title: l10n.downloadQualityTitle,
    selected: offer.preferred,
    choices: [
      for (final c in offer.choices)
        Choice(
          c,
          c.bytes == null
              ? qualityChipLabel(c.source)
              : l10n.downloadChoiceEach(
                  context.isolate(qualityChipLabel(c.source)),
                  context.isolate(formatBytes(l10n, c.bytes!)),
                ),
        ),
    ],
  );
  if (picked == null || !context.mounted) return;
  // Rule 10 for the whole season: every episode still to download, at about
  // the first one's size.
  final count = seasonEpisodesToQueue(ref, season);
  final free = await ref.read(downloadFreeSpaceProvider)();
  if (!context.mounted) return;
  final deficit = downloadSpaceDeficit(
    picked.bytes == null ? null : picked.bytes! * count,
    free,
    joinBytes: downloadJoinBytes(ref, picked.bytes),
  );
  if (deficit > 0) {
    _say(context, l10n.downloadSpaceNeeded(formatBytes(l10n, deficit)));
    return;
  }
  final queued = await queueSeason(ref, series, season, picked);
  if (context.mounted) _say(context, l10n.downloadSeasonQueued(queued));
}

enum _Action {
  play,
  redownload,
  pause,
  resume,
  showInFolder,
  openWith,
  details,
  clearProgress,
  goToTitle,
  cancel,
  delete,
  remove,
}

/// Opens the folder containing [filePath] in the desktop file manager
/// (docs/DOWNLOADS.md §5.6, §5.10).
Future<void> showInFolder(String filePath) async {
  try {
    await launchUrl(Uri.directory(p.dirname(filePath)));
  } on Object {
    // Best effort on desktop.
  }
}

/// What can be done with [d]: play, show in folder (desktop) or open with
/// another app (Android), details, its title's page, clear its progress once
/// it was [watched] (even partly), or delete a finished one; Download again or Remove when its file was removed outside the app;
/// pause, resume or try again, details, its title's page, and cancel an
/// unfinished one. Without [titleLink] (a series' own screen, which has one
/// "Go to series" for all its episodes) there's no link to the title's page.
List<Choice<_Action>> _downloadChoices(
  BuildContext context,
  WidgetRef ref,
  Download d, {
  bool titleLink = true,
  bool watched = false,
}) {
  final l10n = AppLocalizations.of(context);
  final missing = ref.read(isDownloadMissingProvider(d.videoId));
  final goToTitle = Choice(
    _Action.goToTitle,
    d.isEpisode ? l10n.downloadGoToSeries : l10n.downloadGoToMovie,
  );
  return [
    if (d.status == DownloadStatus.complete && missing) ...[
      Choice(_Action.redownload, l10n.downloadAgain),
      Choice(_Action.details, l10n.downloadDetails),
      if (titleLink) goToTitle,
      Choice(_Action.remove, l10n.downloadRemove),
    ] else if (d.status == DownloadStatus.complete) ...[
      Choice(_Action.play, l10n.play),
      if (isDesktop) Choice(_Action.showInFolder, l10n.downloadShowInFolder),
      if (isTouchMobile) Choice(_Action.openWith, l10n.downloadOpenWith),
      Choice(_Action.details, l10n.downloadDetails),
      if (titleLink) goToTitle,
      if (watched) Choice(_Action.clearProgress, l10n.clearProgress),
      Choice(_Action.delete, l10n.downloadDelete),
    ] else ...[
      if (d.status == DownloadStatus.running ||
          d.status == DownloadStatus.queued)
        Choice(_Action.pause, l10n.downloadPause)
      // Downloaded and being checked: nothing to pause or resume.
      else if (d.status != DownloadStatus.checking)
        Choice(
          _Action.resume,
          d.status == DownloadStatus.failed
              ? retryLabel(l10n, readRetryKind(ref, d))
              : l10n.downloadResume,
        ),
      Choice(_Action.details, l10n.downloadDetails),
      if (titleLink) goToTitle,
      Choice(_Action.cancel, l10n.downloadCancel),
    ],
  ];
}

/// How far [d]'s video was watched; unreadable counts as not watched.
Future<WatchProgress?> _progressOf(WidgetRef ref, Download d) async {
  try {
    return await ref.read(libraryRepositoryProvider).progress(d.videoId);
  } on Object catch (e) {
    logEvent('menu', "can't read the progress: $e");
    return null;
  }
}

/// "Friends · S1 E4", or a movie's title.
String _nameOf(BuildContext context, Download d) => d.isEpisode
    ? context.joinMeta([
        context.titleOf(d.item),
        AppLocalizations.of(context).seasonEpisodeShort(d.season!, d.episode!),
      ])
    : context.titleOf(d.item);

/// [_downloadChoices] in a picker (a long press, the "…" button, a tap on
/// a started download).
Future<void> showDownloadMenu(
  BuildContext context,
  WidgetRef ref,
  Download d, {
  bool titleLink = true,
}) async {
  final watched = await _progressOf(ref, d) != null;
  if (!context.mounted) return;
  final action = await showChoicePicker<_Action?>(
    context,
    title: _nameOf(context, d),
    selected: null,
    choices: _downloadChoices(
      context,
      ref,
      d,
      titleLink: titleLink,
      watched: watched,
    ),
  );
  if (!context.mounted || action == null) return;
  await _runDownloadAction(context, ref, d, action);
}

/// The same choices as [showDownloadMenu], for a right-click on desktop
/// (docs/DESKTOP.md §5.7, decision 12).
Future<List<ContextMenuItem>> downloadContextMenu(
  BuildContext context,
  WidgetRef ref,
  Download d, {
  bool titleLink = true,
}) async {
  final watched = await _progressOf(ref, d) != null;
  if (!context.mounted) return const [];
  return [
    for (final c in _downloadChoices(
      context,
      ref,
      d,
      titleLink: titleLink,
      watched: watched,
    ))
      ContextMenuItem(c.label, () {
        if (context.mounted) _runDownloadAction(context, ref, d, c.value);
      }),
  ];
}

Future<void> _runDownloadAction(
  BuildContext context,
  WidgetRef ref,
  Download d,
  _Action action,
) async {
  final l10n = AppLocalizations.of(context);
  final repo = ref.read(downloadsRepositoryProvider);
  switch (action) {
    case _Action.play:
      openPlayer(context, d.request);
    case _Action.redownload:
      await redownloadMissing(context, ref, d);
    case _Action.pause:
      await repo.pause(d.videoId);
    case _Action.resume:
      await resumeDownload(context, ref, d);
    case _Action.showInFolder:
      await showInFolder(await repo.filePath(d));
    case _Action.openWith:
      await _openWith(context, ref, d);
    case _Action.details:
      await showDownloadDetails(context, ref, d);
    case _Action.clearProgress:
      final progress = await _progressOf(ref, d);
      if (progress != null && context.mounted) {
        await clearProgress(context, ref, progress);
      }
    case _Action.goToTitle:
      openTitle(context, d.item);
    case _Action.cancel:
    case _Action.remove:
      final deleted = await repo.delete(d.videoId);
      if (!deleted && context.mounted) _sayStayed(context, 1);
    case _Action.delete:
      final sure = await showConfirm(
        context,
        title: l10n.downloadDeleteConfirm,
        subject: _nameOf(context, d),
        message: l10n.downloadDeleteFile,
        action: l10n.deleteAction,
        keep: l10n.keepIt,
      );
      if (!sure) return;
      // Also when its row went away meanwhile: the user said yes
      final deleted = await repo.delete(d.videoId);
      if (!deleted && context.mounted) _sayStayed(context, 1);
  }
}

/// Resumes or retries [d], when the rest of it fits (rule 10). If the
/// stored quality is no longer offered by the server, asks the user before
/// switching quality and starting over (docs/DOWNLOADS.md §5.5).
Future<void> resumeDownload(
  BuildContext context,
  WidgetRef ref,
  Download d,
) async {
  final l10n = AppLocalizations.of(context);
  final repo = ref.read(downloadsRepositoryProvider);
  if (!await _fits(context, ref, d)) return;
  final outcome = await repo.resume(d.videoId);
  if (!context.mounted) return;
  switch (outcome) {
    case ResumeQualityGone(:final previousQuality, :final fallback):
      if (await _confirmSwitch(context, ref, d, previousQuality, fallback) &&
          context.mounted) {
        await repo.resume(d.videoId, switchTo: fallback);
      }
    case ResumeStarted(startedOver: true):
      _say(context, l10n.downloadStartedOver);
    // It waits, and goes on by itself when Cinemana is back
    case ResumeFailed() when ref.read(reachProvider).isAway:
      sayAway(context, ref);
    case ResumeStarted() || ResumeFailed():
      break;
  }
}

/// Downloads again a finished download whose file was removed outside the
/// app (§5.8), asking first when its quality is gone. Until it starts, the
/// row stays as it was.
Future<void> redownloadMissing(
  BuildContext context,
  WidgetRef ref,
  Download d,
) async {
  final l10n = AppLocalizations.of(context);
  final repo = ref.read(downloadsRepositoryProvider);
  if (!await _fits(context, ref, d)) return;
  final outcome = await repo.redownload(d.videoId);
  if (!context.mounted) return;
  switch (outcome) {
    case ResumeQualityGone(:final previousQuality, :final fallback):
      if (await _confirmSwitch(context, ref, d, previousQuality, fallback) &&
          context.mounted) {
        await repo.redownload(d.videoId, switchTo: fallback);
      }
    case ResumeFailed() when ref.read(reachProvider).isAway:
      sayAway(context, ref);
    case ResumeFailed(:final problem?):
      _say(context, problemText(l10n, problem));
    case ResumeStarted() || ResumeFailed():
      break;
  }
}

/// Whether what [d] still needs fits on the disk (another quality's
/// [bytes] when given); says how much is missing when it doesn't.
Future<bool> _fits(
  BuildContext context,
  WidgetRef ref,
  Download d, {
  int? bytes,
}) async {
  final deficit = await downloadSpaceShortfall(ref, d, bytes: bytes);
  if (deficit <= 0) return true;
  if (context.mounted) {
    final l10n = AppLocalizations.of(context);
    _say(context, l10n.downloadSpaceNeeded(formatBytes(l10n, deficit)));
  }
  return false;
}

/// Asks before switching [d] to [fallback] (starting over), and checks the
/// new quality fits.
Future<bool> _confirmSwitch(
  BuildContext context,
  WidgetRef ref,
  Download d,
  String previousQuality,
  VideoSource fallback,
) async {
  final l10n = AppLocalizations.of(context);
  final sure = await showConfirm(
    context,
    title: l10n.downloadQualityGoneTitle(previousQuality),
    subject: _nameOf(context, d),
    action: l10n.downloadSwitchQuality(qualityChipLabel(fallback)),
    keep: l10n.keepIt,
  );
  if (!sure || !context.mounted) return false;
  final bytes = await ref.read(downloadsRepositoryProvider).sizeOf(fallback);
  if (!context.mounted) return false;
  return _fits(context, ref, d, bytes: bytes);
}

/// Hands [d]'s finished file to another app (Android's "Open with"), and
/// says so when no app can open it.
Future<void> _openWith(BuildContext context, WidgetRef ref, Download d) async {
  final l10n = AppLocalizations.of(context);
  final opened = await ref
      .read(downloadsRepositoryProvider)
      .openWith(
        d,
        title: _nameOf(context, d),
        preferred: switch (ref.read(settingsProvider).defaultSubtitle) {
          SubtitlePreference.arabic => 'ar',
          SubtitlePreference.english => 'en',
          SubtitlePreference.off => null,
        },
        nameOf: (language) =>
            language == 'ar' ? l10n.subtitleArabic : l10n.subtitleEnglish,
      );
  if (!opened && context.mounted) {
    _say(context, AppLocalizations.of(context).downloadOpenWithFailed);
  }
}

/// Shows a download's reason, engine message, quality, size (or saved
/// progress while unfinished) and file path (docs/DOWNLOADS.md §5.10).
Future<void> showDownloadDetails(
  BuildContext context,
  WidgetRef ref,
  Download d,
) async {
  final l10n = AppLocalizations.of(context);
  final text = MarqueeText.of(context);
  final repo = ref.read(downloadsRepositoryProvider);
  final progress = ref.read(progressOfProvider(d.videoId));
  final path = await repo.filePath(d);
  if (!context.mounted) return;
  final sizes = downloadDetailSize(l10n, d, progress);
  final finished = d.status == DownloadStatus.complete;
  final missing = ref.read(isDownloadMissingProvider(d.videoId));
  await showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: MarqueeColors.booth,
      title: Text(l10n.downloadDetails, style: text.title),
      // Long engine messages and paths scroll rather than overflow.
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (d.status == DownloadStatus.failed) ...[
              Text(l10n.downloadDetailReason, style: text.caption),
              const SizedBox(height: 2),
              Text(
                downloadProblemText(l10n, d),
                style: text.body.copyWith(color: MarqueeColors.ember),
              ),
              const SizedBox(height: MarqueeSpace.m),
            ],
            if (d.problemDetail case final detail? when detail.isNotEmpty) ...[
              Text(l10n.downloadDetailEngine, style: text.caption),
              const SizedBox(height: 2),
              Text(detail, style: text.caption),
              const SizedBox(height: MarqueeSpace.m),
            ],
            Text(l10n.downloadDetailQuality, style: text.caption),
            const SizedBox(height: 2),
            Text(d.quality, style: text.body),
            const SizedBox(height: MarqueeSpace.m),
            if (sizes != null) ...[
              Text(
                finished
                    ? l10n.downloadDetailSize
                    : l10n.downloadDetailProgress,
                style: text.caption,
              ),
              const SizedBox(height: 2),
              Text(sizes, style: text.body),
              const SizedBox(height: MarqueeSpace.m),
            ],
            Text(l10n.downloadDetailPath, style: text.caption),
            const SizedBox(height: 2),
            // A path reads left to right in Arabic too: in RTL its leading
            // "/" moved to the end.
            SelectableText(
              path,
              textDirection: TextDirection.ltr,
              style: text.caption,
            ),
          ],
        ),
      ),
      actions: [
        if (isDesktop && finished && !missing)
          TextButton(
            onPressed: () => showInFolder(path),
            child: Text(l10n.downloadShowInFolder),
          ),
        if (isTouchMobile && finished && !missing)
          TextButton(
            onPressed: () => _openWith(context, ref, d),
            child: Text(l10n.downloadOpenWith),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.downloadClose),
        ),
      ],
    ),
  );
}

/// A determinate ring for a running download (not a loading spinner:
/// DESIGN.md §4 keeps those out), with [child] in the middle.
class DownloadRing extends StatelessWidget {
  const DownloadRing({
    super.key,
    required this.fraction,
    required this.child,
    this.size = 22,
  });

  final double fraction;
  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: size,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Positioned.fill(
          child: CircularProgressIndicator(
            value: fraction.clamp(0.02, 1),
            strokeWidth: 2,
            color: MarqueeColors.bulb,
            backgroundColor: MarqueeColors.velvet,
          ),
        ),
        child,
      ],
    ),
  );
}

/// The icon a download shows in its state.
Widget downloadIcon(
  Download? d,
  DownloadProgress? progress, {
  double size = 20,
  bool missing = false,
}) => switch (d?.status) {
  null => Icon(Icons.download_rounded, size: size),
  DownloadStatus.complete when missing => Icon(
    Icons.error_outline_rounded,
    size: size,
    color: MarqueeColors.ember,
  ),
  DownloadStatus.complete => Icon(
    Icons.download_done_rounded,
    size: size,
    color: MarqueeColors.bulb,
  ),
  DownloadStatus.failed => Icon(
    Icons.error_outline_rounded,
    size: size,
    color: MarqueeColors.ember,
  ),
  DownloadStatus.paused => Icon(Icons.pause_rounded, size: size),
  DownloadStatus.checking => DownloadRing(
    fraction: 1,
    size: size + 2,
    child: Icon(Icons.hourglass_top_rounded, size: size * 0.6),
  ),
  DownloadStatus.queued || DownloadStatus.running => DownloadRing(
    fraction: downloadFraction(d!, progress),
    size: size + 2,
    child: Icon(Icons.arrow_downward_rounded, size: size * 0.6),
  ),
};

/// Details' Download button for a movie (DESIGN.md §8 secondary pill):
/// "Download", then its progress, then "Downloaded". A started one opens
/// [showDownloadMenu].
class DownloadPill extends ConsumerWidget {
  const DownloadPill({super.key, required this.item});

  final MediaItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final d = ref.watch(downloadOfProvider(item.id));
    final progress = ref.watch(progressOfProvider(item.id));
    final missing = ref.watch(isDownloadMissingProvider(item.id));
    return OutlinedButton.icon(
      onPressed: () => d == null
          ? startDownload(context, ref, item)
          : showDownloadMenu(context, ref, d),
      icon: downloadIcon(d, progress, size: 18, missing: missing),
      label: Text(downloadStateLabel(context, d, progress, missing: missing)),
    );
  }
}

/// What a movie's download is doing, in a few words: "Download", then its
/// progress, then "Downloaded" (Details' pill and the right-click menu).
String downloadStateLabel(
  BuildContext context,
  Download? d,
  DownloadProgress? progress, {
  bool missing = false,
}) {
  final l10n = AppLocalizations.of(context);
  return switch (d?.status) {
    null => l10n.download,
    DownloadStatus.complete when missing => l10n.downloadFileRemoved,
    DownloadStatus.complete => l10n.downloaded,
    DownloadStatus.paused =>
      d!.isWaitingForConnection
          ? l10n.downloadWaitingConnection
          : l10n.downloadPaused,
    DownloadStatus.failed => downloadProblemText(l10n, d!),
    DownloadStatus.queued => l10n.downloadQueued,
    DownloadStatus.checking =>
      progress == null
          ? l10n.downloadChecking
          : context.joinMeta(checkingParts(l10n, progress)),
    DownloadStatus.running =>
      progress == null && d!.downloadedBytes == 0
          ? l10n.downloadingStatus
          : context.joinMeta([
              l10n.downloadingStatus,
              '${(downloadFraction(d!, progress) * 100).floor()}%',
            ]),
  };
}

/// An episode row's download button (40 px): the state's icon; a tap
/// downloads, or opens [showDownloadMenu].
class EpisodeDownloadButton extends ConsumerWidget {
  const EpisodeDownloadButton({
    super.key,
    required this.series,
    required this.episode,
  });

  final MediaItem series;
  final Episode episode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final d = ref.watch(downloadOfProvider(episode.id));
    final progress = ref.watch(progressOfProvider(episode.id));
    final missing = ref.watch(isDownloadMissingProvider(episode.id));
    return IconButton(
      tooltip: d == null
          ? l10n.downloadEpisode
          : d.status == DownloadStatus.complete
          ? (missing ? l10n.downloadFileRemoved : l10n.downloaded)
          : d.status == DownloadStatus.failed
          ? downloadProblemText(l10n, d)
          : d.status == DownloadStatus.checking
          ? l10n.downloadChecking
          : l10n.downloadingStatus,
      onPressed: () => d == null
          ? startDownload(context, ref, series, episode: episode)
          : showDownloadMenu(context, ref, d),
      style: IconButton.styleFrom(fixedSize: const Size.square(40)),
      icon: downloadIcon(d, progress, missing: missing),
    );
  }
}

/// Details' "Download season" (a secondary pill above the episode rows).
class SeasonDownloadButton extends ConsumerWidget {
  const SeasonDownloadButton({
    super.key,
    required this.series,
    required this.season,
  });

  final MediaItem series;
  final List<Episode> season;

  @override
  Widget build(BuildContext context, WidgetRef ref) => OutlinedButton.icon(
    onPressed: () => startSeasonDownload(context, ref, series, season),
    icon: const Icon(Icons.download_rounded, size: 18),
    label: Text(AppLocalizations.of(context).downloadSeason),
  );
}

/// Asks before throwing away an unfinished download, then cancels it.
Future<void> confirmCancel(
  BuildContext context,
  WidgetRef ref,
  Download d,
) async {
  final l10n = AppLocalizations.of(context);
  final repo = ref.read(downloadsRepositoryProvider);
  final sure = await showConfirm(
    context,
    title: l10n.downloadCancelQuestion,
    subject: _nameOf(context, d),
    message: l10n.downloadCancelLost,
    action: l10n.downloadCancel,
    keep: l10n.keepDownloading,
  );
  if (!sure) return;
  final deleted = await repo.cancel(d.videoId);
  if (!deleted && context.mounted) _sayStayed(context, 1);
}

/// Asks, then deletes every downloaded episode of [titleId]. True when
/// none is left.
Future<bool> confirmDeleteTitle(
  BuildContext context,
  WidgetRef ref,
  String titleId,
  String title,
) async {
  final l10n = AppLocalizations.of(context);
  final sure = await showConfirm(
    context,
    title: l10n.downloadDeleteAllQuestion,
    subject: title,
    action: l10n.deleteAction,
    keep: l10n.keepIt,
  );
  if (!sure) return false;
  final stayed = await ref
      .read(downloadsRepositoryProvider)
      .deleteTitle(titleId);
  if (context.mounted) _sayStayed(context, stayed);
  return stayed == 0;
}

/// Asks, then deletes [episodes], one season's finished downloads.
Future<void> confirmDeleteSeason(
  BuildContext context,
  WidgetRef ref,
  List<Download> episodes,
) async {
  final l10n = AppLocalizations.of(context);
  final first = episodes.first;
  final sure = await showConfirm(
    context,
    title: l10n.downloadDeleteSeasonQuestion(first.season!),
    subject: context.titleOf(first.item),
    message: downloadsSummary(context, episodes),
    action: l10n.deleteAction,
    keep: l10n.keepIt,
  );
  if (!sure) return;
  final stayed = await ref.read(downloadsRepositoryProvider).deleteEach([
    for (final d in episodes) d.videoId,
  ]);
  if (context.mounted) _sayStayed(context, stayed);
}

/// What can be done with a downloaded series' row or poster, all its
/// episodes together: open its page, or delete them.
List<ContextMenuItem> savedSeriesMenu(
  BuildContext context,
  WidgetRef ref,
  Download first,
) {
  final l10n = AppLocalizations.of(context);
  return [
    ContextMenuItem(l10n.downloadGoToSeries, () {
      if (context.mounted) openTitle(context, first.item);
    }),
    ContextMenuItem(l10n.downloadDeleteAll, () {
      if (!context.mounted) return;
      confirmDeleteTitle(
        context,
        ref,
        first.titleId,
        context.titleOf(first.item),
      );
    }),
  ];
}

/// [savedSeriesMenu] in a picker: a long press.
Future<void> showSavedSeriesMenu(
  BuildContext context,
  WidgetRef ref,
  Download first,
) => showMenuPicker(
  context,
  title: context.titleOf(first.item),
  items: savedSeriesMenu(context, ref, first),
);

/// "9 episodes · 2.2 GB".
String downloadsSummary(BuildContext context, List<Download> episodes) {
  final l10n = AppLocalizations.of(context);
  final bytes = episodes.fold<int>(0, (a, d) => a + (d.totalBytes ?? 0));
  return context.joinMeta([
    l10n.downloadEpisodeCount(episodes.length),
    if (bytes > 0) formatBytes(l10n, bytes),
  ]);
}
