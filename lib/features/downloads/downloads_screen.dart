import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/navigation.dart';
import '../../app/theme/marquee_colors.dart';
import '../../app/theme/marquee_text.dart';
import '../../app/widgets/button_pair.dart';
import '../../app/widgets/choice_picker.dart';
import '../../app/widgets/context_menu.dart';
import '../../app/widgets/media_image.dart';
import '../../app/widgets/media_text.dart';
import '../../app/widgets/pressable.dart';
import '../../app/widgets/progress_line.dart';
import '../../app/widgets/reading_width.dart';
import '../../app/widgets/section_header.dart';
import '../../app/widgets/sub_page.dart';
import '../../app/widgets/tab_page.dart';
import '../../data/models/download.dart';
import '../../data/models/playback_models.dart';
import '../../data/models/watch_progress.dart';
import '../../data/repositories/downloads_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../details/episode_view.dart';
import '../details/widgets/episode_list.dart';
import 'download_actions.dart';
import 'download_flow.dart';
import '../../app/widgets/page_end.dart';

/// The Downloads tab (DESIGN.md §8, DOWNLOADS.md §5.10): the space used, then
/// **Downloading** (saved progress, speed, time left, pause or resume, cancel)
/// and **On this device** (movies, and each series as one row with its episode
/// count). Everything here plays offline.
class DownloadsScreen extends ConsumerStatefulWidget {
  const DownloadsScreen({super.key});

  @override
  ConsumerState<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends ConsumerState<DownloadsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(ref.read(downloadsRepositoryProvider).reconcile());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final gutter = MarqueeSpace.pageGutter(MediaQuery.sizeOf(context).width);
    final all = ref.watch(downloadsProvider).value;
    return TabPage(
      title: l10n.navDownloads,
      // The lists are centred on a wide window; the title lines up.
      centeredWidth: MarqueeSpace.readingWidth,
      child: switch (all) {
        null => const SizedBox.shrink(),
        [] => _Empty(l10n.downloadsEmpty),
        final all => _Lists(all: all, gutter: gutter),
      },
    );
  }
}

class _Lists extends ConsumerWidget {
  const _Lists({required this.all, required this.gutter});

  final List<Download> all;
  final double gutter;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final active = all.where((d) => d.status.isActive).toList();
    final done = all.where((d) => !d.status.isActive).toList();
    // One row per movie or series, in the order they were last added to.
    final titles = <String, List<Download>>{};
    for (final d in done) {
      (titles[d.titleId] ??= []).add(d);
    }
    // Finished files, and what unfinished ones have saved on disk so far
    // (plus any engine temp files on disk, §5.7).
    final progress =
        ref.watch(downloadProgressProvider).value ??
        const <String, DownloadProgress>{};
    final storage = ref.watch(downloadStorageInfoProvider).value;
    final used = downloadUsedBytes(
      all,
      progress,
      missing: ref.watch(downloadMissingProvider).value ?? const {},
      tempBytes: storage?.tempBytes ?? 0,
    );
    final free = storage?.freeBytes;
    final storageLine = free != null
        ? l10n.downloadsStorageLine(
            context.isolate(formatBytes(l10n, used)),
            context.isolate(formatBytes(l10n, free)),
          )
        : used > 0
        ? l10n.downloadsUsed(context.isolate(formatBytes(l10n, used)))
        : null;
    return ReadingWidth(
      gutter: gutter,
      centered: true,
      builder: (context, insets) => ListView(
        padding: insets.copyWith(bottom: pageEndSpace(context)),
        children: [
          if (storageLine != null) Text(storageLine, style: text.caption),
          if (active.isNotEmpty) ...[
            const SizedBox(height: MarqueeSpace.l),
            SectionHeader(title: l10n.downloadsDownloading),
            const SizedBox(height: MarqueeSpace.s),
            for (final d in active) _ActiveRow(download: d),
          ],
          if (titles.isNotEmpty) ...[
            const SizedBox(height: MarqueeSpace.l),
            SectionHeader(title: l10n.downloadsOnDevice),
            const SizedBox(height: MarqueeSpace.s),
            for (final group in titles.values) _TitleRow(downloads: group),
          ],
        ],
      ),
    );
  }
}

/// A `booth` row (radius 12) with a 48 × 72 poster.
class _Row extends StatelessWidget {
  const _Row({
    required this.posterUrl,
    required this.children,
    this.onTap,
    this.onMenu,
    this.menu,
    this.trailing = const [],
    this.posterWidth = 48,
  });

  final double posterWidth;
  final String? posterUrl;
  final List<Widget> children;
  final VoidCallback? onTap;

  /// A long press (and a phone's right-click): the picker.
  final VoidCallback? onMenu;

  /// Desktop: the same choices at the pointer (decision 12).
  final List<ContextMenuItem> Function()? menu;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsetsDirectional.only(bottom: MarqueeSpace.s),
    child: Material(
      color: MarqueeColors.booth,
      borderRadius: const BorderRadius.all(MarqueeRadius.card),
      child: Pressable(
        borderRadius: const BorderRadius.all(MarqueeRadius.card),
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTap: onMenu,
        menu: menu,
        builder: (context, s) => StateLayer(
          states: s,
          child: Padding(
            padding: const EdgeInsets.all(MarqueeSpace.s),
            child: Row(
              children: [
                SizedBox(
                  width: posterWidth,
                  height: posterWidth * 1.5,
                  child: MediaImage(
                    url: posterUrl,
                    borderRadius: const BorderRadius.all(MarqueeRadius.thumb),
                  ),
                ),
                const SizedBox(width: MarqueeSpace.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: children,
                  ),
                ),
                ...trailing,
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

String _where(AppLocalizations l10n, Download d) => d.isEpisode
    ? '${l10n.seasonNumber(d.season!)} · ${episodeLabel(l10n, d.asEpisode!.numbering)}'
    : '';

class _ActiveRow extends ConsumerWidget {
  const _ActiveRow({required this.download});

  final Download download;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final d = download;
    final progress = ref.watch(progressOfProvider(d.videoId));
    final repo = ref.read(downloadsRepositoryProvider);
    final fraction = downloadFraction(d, progress);
    final sizes = downloadSizesLabel(l10n, d, progress);
    final retry = d.status == DownloadStatus.failed
        ? watchRetryKind(ref, d)
        : null;
    // Two caption lines: state + saved bytes, then live speed and time left.
    final status = switch (d.status) {
      DownloadStatus.running => context.joinMeta([
        if (d.startedOver) l10n.downloadStartedOver,
        ?sizes,
        if (sizes == null && !d.startedOver) l10n.downloadingStatus,
      ]),
      DownloadStatus.queued => context.joinMeta([
        if (d.startedOver) l10n.downloadStartedOver else l10n.downloadQueued,
        ?sizes,
      ]),
      DownloadStatus.paused => context.joinMeta([
        d.isWaitingForConnection
            ? l10n.downloadWaitingConnection
            : l10n.downloadPaused,
        ?sizes,
      ]),
      DownloadStatus.failed => context.joinMeta([
        downloadProblemText(l10n, d),
        // Its saved bytes can't be used: say so before Start over
        if (retry == RetryKind.startOver) l10n.downloadCantContinue else ?sizes,
      ]),
      DownloadStatus.checking =>
        progress == null
            ? l10n.downloadChecking
            : context.joinMeta(checkingParts(l10n, progress)),
      DownloadStatus.complete => '',
    };
    final pace = d.status == DownloadStatus.running
        ? context.joinMeta([
            if (progress?.bytesPerSecond case final speed? when speed > 0)
              l10n.downloadSpeed(formatBytes(l10n, speed.round())),
            if (progress?.timeLeft case final left? when left > Duration.zero)
              minutesLeft(l10n, left),
          ])
        : '';
    final where = _where(l10n, d);
    final running =
        d.status == DownloadStatus.running || d.status == DownloadStatus.queued;
    return _Row(
      posterUrl: d.posterUrl,
      onMenu: () => showDownloadMenu(context, ref, d),
      menu: () => downloadContextMenu(context, ref, d),
      trailing: [
        // Downloaded and being checked: nothing to pause or resume.
        if (d.status != DownloadStatus.checking)
          IconButton(
            tooltip: running
                ? l10n.downloadPause
                : retry != null
                ? retryLabel(l10n, retry)
                : l10n.downloadResume,
            onPressed: () => running
                ? repo.pause(d.videoId)
                : resumeDownload(context, ref, d),
            icon: Icon(
              running
                  ? Icons.pause_rounded
                  : switch (retry) {
                      // Download again fetches it from 0: not a retry (§2, 18)
                      RetryKind.downloadAgain => Icons.download_rounded,
                      RetryKind.startOver => Icons.restart_alt_rounded,
                      RetryKind.tryAgain => Icons.refresh_rounded,
                      // Continues from its bytes, like Resume
                      RetryKind.continueSaved ||
                      null => Icons.play_arrow_rounded,
                    },
              size: 22,
            ),
          ),
        IconButton(
          tooltip: l10n.downloadCancel,
          onPressed: () => confirmCancel(context, ref, d),
          icon: const Icon(Icons.close_rounded, size: 22),
        ),
      ],
      children: [
        Text(
          context.titleOf(d.item),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.label,
        ),
        if (where.isNotEmpty)
          Text(
            where,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.caption,
          ),
        const SizedBox(height: MarqueeSpace.s),
        // Full width, showing saved progress in every state (dimmed when idle).
        SizedBox(
          width: double.infinity,
          child: ProgressLine(
            value: fraction,
            track: MarqueeColors.velvetStrong,
            color:
                d.status == DownloadStatus.running ||
                    d.status == DownloadStatus.checking
                ? MarqueeColors.bulb
                : MarqueeColors.dust,
          ),
        ),
        const SizedBox(height: MarqueeSpace.xs),
        Text(
          status,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: d.status == DownloadStatus.failed
              ? text.caption.copyWith(color: MarqueeColors.ember)
              : text.caption,
        ),
        if (pace.isNotEmpty)
          Text(
            pace,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: text.caption,
          ),
      ],
    );
  }
}

/// A finished movie (plays on tap), or a series (opens its episodes).
class _TitleRow extends ConsumerWidget {
  const _TitleRow({required this.downloads});

  final List<Download> downloads;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final first = downloads.first;
    final bytes = first.totalBytes ?? 0;
    final series = first.isEpisode;
    final missingMovie =
        !series && ref.watch(isDownloadMissingProvider(first.videoId));
    final meta = missingMovie
        ? l10n.downloadFileRemoved
        : series
        ? downloadsSummary(context, downloads)
        : context.joinMeta([
            first.quality,
            if (bytes > 0) formatBytes(l10n, bytes),
          ]);
    return _Row(
      posterUrl: first.posterUrl,
      onTap: () => series
          ? context.push('/downloads/saved/${first.titleId}')
          : missingMovie
          ? showDownloadMenu(context, ref, first)
          : openPlayer(context, first.request),
      onMenu: series
          ? () => _seriesMenu(context, ref, first)
          : () => showDownloadMenu(context, ref, first),
      menu: series
          ? () => [
              ContextMenuItem(
                AppLocalizations.of(context).downloadGoToSeries,
                () {
                  if (context.mounted) openTitle(context, first.item);
                },
              ),
              ContextMenuItem(
                AppLocalizations.of(context).downloadDeleteAll,
                () {
                  if (!context.mounted) return;
                  confirmDeleteTitle(
                    context,
                    ref,
                    first.titleId,
                    context.titleOf(first.item),
                  );
                },
              ),
            ]
          : () => downloadContextMenu(context, ref, first),
      trailing: [
        if (series)
          const Padding(
            padding: EdgeInsetsDirectional.only(end: MarqueeSpace.s),
            // Mirrors in RTL (the icon matches the text direction).
            child: Icon(Icons.chevron_right_rounded, color: MarqueeColors.dust),
          )
        else if (missingMovie)
          IconButton(
            tooltip: l10n.downloadAgain,
            onPressed: () => redownloadMissing(context, ref, first),
            icon: const Icon(
              Icons.refresh_rounded,
              size: 22,
              color: MarqueeColors.ember,
            ),
          )
        else
          IconButton(
            tooltip: l10n.play,
            onPressed: () => openPlayer(context, first.request),
            icon: const Icon(
              Icons.play_arrow_rounded,
              size: 22,
              color: MarqueeColors.bulb,
            ),
          ),
      ],
      children: [
        Text(
          context.titleOf(first.item),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: text.label,
        ),
        const SizedBox(height: 2),
        Text(
          meta,
          style: missingMovie
              ? text.caption.copyWith(color: MarqueeColors.ember)
              : text.caption,
        ),
      ],
    );
  }
}

/// A downloaded series' row menu (a long press): its page, or delete all
/// its episodes.
Future<void> _seriesMenu(
  BuildContext context,
  WidgetRef ref,
  Download first,
) async {
  final l10n = AppLocalizations.of(context);
  final title = context.titleOf(first.item);
  final open = await showChoicePicker<bool?>(
    context,
    title: title,
    selected: null,
    choices: [
      Choice(true, l10n.downloadGoToSeries),
      Choice(false, l10n.downloadDeleteAll),
    ],
  );
  if (!context.mounted || open == null) return;
  if (open) {
    openTitle(context, first.item);
  } else {
    await confirmDeleteTitle(context, ref, first.titleId, title);
  }
}

/// One series' downloaded episodes, a season at a time like on its own page
/// (DESIGN.md §8), each playing offline. It opens on the season watched last.
class SavedSeriesScreen extends ConsumerStatefulWidget {
  const SavedSeriesScreen({super.key, required this.titleId});

  final String titleId;

  @override
  ConsumerState<SavedSeriesScreen> createState() => _SavedSeriesScreenState();
}

class _SavedSeriesScreenState extends ConsumerState<SavedSeriesScreen> {
  int? _season;

  /// The picked block of a long season; `null` follows the episode watched
  /// last.
  int? _block;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final titleId = widget.titleId;
    final gutter = MarqueeSpace.pageGutter(MediaQuery.sizeOf(context).width);
    final all = ref.watch(downloadsProvider).value ?? const <Download>[];
    final episodes =
        all
            .where(
              (d) =>
                  d.titleId == titleId &&
                  d.isEpisode &&
                  d.status == DownloadStatus.complete,
            )
            .toList()
          ..sort(
            (a, b) => a.season != b.season
                ? (a.season ?? 0).compareTo(b.season ?? 0)
                : (a.episode ?? 0).compareTo(b.episode ?? 0),
          );
    final title = episodes.isEmpty
        ? l10n.navDownloads
        : context.titleOf(episodes.first.item);
    final watched =
        ref.watch(seriesProgressProvider(titleId)).value ?? const {};
    final byId = {for (final d in episodes) d.videoId: d};
    final view = EpisodeView(
      [for (final d in episodes) d.asEpisode!],
      watched,
      // Also when the episode watched last isn't downloaded itself.
      initialSeason: watched.values
          .fold<WatchProgress?>(
            null,
            (a, b) => a == null || b.updatedAt.isAfter(a.updatedAt) ? b : a,
          )
          ?.season,
      season: _season,
      block: _block,
    );
    final inSeason = [for (final e in view.inSeason) byId[e.id]!];
    final shown = view.shown;
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: ReadingWidth(
          gutter: gutter,
          centered: true,
          builder: (context, insets) => CustomScrollView(
            slivers: [
              SubPageHeader(title: title, gutter: insets.start),
              if (episodes.isEmpty)
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _Empty(l10n.downloadsEmpty),
                )
              else ...[
                SliverPadding(
                  padding: insets,
                  sliver: SliverList.list(
                    children: [
                      if (view.seasons.length > 1) ...[
                        SeasonChips(
                          seasons: view.seasons,
                          selected: view.season,
                          onSelect: (s) => setState(() {
                            _season = s;
                            _block = null;
                          }),
                        ),
                        const SizedBox(height: MarqueeSpace.m),
                      ],
                      _SeasonCard(
                        episodes: inSeason,
                        // The only season: "Delete all" below is the same.
                        canDelete: view.seasons.length > 1,
                      ),
                      if (view.blocks > 1) ...[
                        const SizedBox(height: MarqueeSpace.xs),
                        BlockChips(
                          key: ValueKey(view.season),
                          count: view.blocks,
                          selected: view.block,
                          label: (b) {
                            final (first, last) = view.range(b);
                            return first == last
                                ? '$first'
                                : l10n.episodeRange(first, last);
                          },
                          onSelect: (b) => setState(() => _block = b),
                        ),
                        const SizedBox(height: MarqueeSpace.s),
                      ],
                    ],
                  ),
                ),
                SliverPadding(
                  padding: insets,
                  sliver: SliverToBoxAdapter(
                    child: Builder(
                      builder: (context) {
                        final numeralWidth = episodeNumeralWidth(
                          context,
                          shown,
                        );
                        return Column(
                          children: [
                            for (final e in shown)
                              _EpisodeFile(
                                key: ValueKey(e.id),
                                episode: e,
                                download: byId[e.id]!,
                                progress: watched[e.id],
                                numeralWidth: numeralWidth,
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: insets.copyWith(
                      top: MarqueeSpace.m,
                      bottom: pageEndSpace(context),
                    ),
                    child: LayoutBuilder(
                      builder: (context, box) => Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: ButtonPair(
                          width: math.min(box.maxWidth, ButtonPair.maxWidth),
                          hasIcons: true,
                          labels: [
                            l10n.downloadGoToSeries,
                            l10n.downloadDeleteAllShort,
                          ],
                          first: OutlinedButton.icon(
                            style: ButtonPair.style,
                            onPressed: () =>
                                openTitle(context, episodes.first.item),
                            icon: const Icon(
                              Icons.info_outline_rounded,
                              size: ButtonPair.iconSize,
                            ),
                            label: Text(l10n.downloadGoToSeries),
                          ),
                          second: OutlinedButton.icon(
                            style: ButtonPair.style,
                            onPressed: () async {
                              if (await confirmDeleteTitle(
                                    context,
                                    ref,
                                    titleId,
                                    title,
                                  ) &&
                                  context.mounted) {
                                context.pop();
                              }
                            },
                            icon: const Icon(
                              Icons.delete_outline_rounded,
                              size: ButtonPair.iconSize,
                            ),
                            label: Text(l10n.downloadDeleteAllShort),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// The season on screen: its poster, how much it holds, and its delete.
class _SeasonCard extends ConsumerWidget {
  const _SeasonCard({required this.episodes, required this.canDelete});

  final List<Download> episodes;
  final bool canDelete;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    void delete() => confirmDeleteSeason(context, ref, episodes);
    return _Row(
      posterUrl: episodes.first.posterUrl,
      posterWidth: 64,
      menu: canDelete
          ? () => [ContextMenuItem(l10n.downloadDeleteSeason, delete)]
          : null,
      trailing: [
        if (canDelete)
          IconButton(
            tooltip: l10n.downloadDeleteSeason,
            onPressed: delete,
            icon: const Icon(Icons.delete_outline_rounded, size: 22),
          ),
      ],
      children: [
        Text(l10n.seasonNumber(episodes.first.season!), style: text.title),
        const SizedBox(height: 2),
        Text(downloadsSummary(context, episodes), style: text.caption),
      ],
    );
  }
}

class _EpisodeFile extends ConsumerWidget {
  const _EpisodeFile({
    super.key,
    required this.episode,
    required this.download,
    required this.progress,
    required this.numeralWidth,
  });

  final Episode episode;
  final Download download;
  final WatchProgress? progress;
  final double numeralWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final d = download;
    final missing = ref.watch(isDownloadMissingProvider(d.videoId));
    void menu() => showDownloadMenu(context, ref, d, titleLink: false);
    return EpisodeRow(
      episode: episode,
      numeralWidth: numeralWidth,
      progress: progress,
      file: [
        d.quality,
        if (d.totalBytes case final b? when b > 0) formatBytes(l10n, b),
      ],
      problem: missing ? l10n.downloadFileRemoved : null,
      onTap: missing ? menu : () => openPlayer(context, d.request),
      onMenu: menu,
      menu: () => downloadContextMenu(context, ref, d, titleLink: false),
      trailing: IconButton(
        tooltip: l10n.playerMore,
        onPressed: menu,
        icon: const Icon(Icons.more_horiz_rounded),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => AboveBottomBar(
    child: Center(
      child: Padding(
        padding: const EdgeInsets.all(MarqueeSpace.xxl),
        child: Text(
          message,
          textAlign: TextAlign.center,
          style: MarqueeText.of(context).body,
        ),
      ),
    ),
  );
}
