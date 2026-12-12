import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/l10n/app_localizations.dart';
import '../../../app/theme/marquee_colors.dart';
import '../../../app/theme/marquee_text.dart';
import '../../../app/widgets/bulb_loader.dart';
import '../../../app/widgets/controls.dart';
import '../../../app/widgets/error_view.dart';
import '../../../app/widgets/media_text.dart';
import '../../../app/widgets/row_scroller.dart';
import '../../../app/widgets/section_header.dart';
import '../../../data/models/playback_models.dart';
import '../details_providers.dart';
import '../episode_view.dart';

export '../episode_view.dart' show episodeBlockSize;
import '../../../app/widgets/progress_line.dart';
import '../../../app/widgets/context_menu.dart';
import '../../../app/widgets/pressable.dart';
import '../../../app/widgets/reading_width.dart';
import '../../../data/models/watch_progress.dart';
import '../../../data/repositories/library_repository.dart';

/// A series' seasons and episodes (DESIGN.md §5): season chips, range chips
/// for a long season, then one row per episode labelled from its numbering
/// ("Episode 7", "Episodes 7 & 8", a Final badge), never from its title.
///
/// It opens on the season and block of [currentId], else of the episode
/// watched last.
class EpisodeList extends ConsumerStatefulWidget {
  const EpisodeList({
    super.key,
    required this.seriesId,
    required this.gutter,
    required this.onPlay,
    this.initialSeason,
    this.currentId,
    this.trailing,
    this.seasonAction,
    this.menu,
    this.centered = false,
  });

  final String seriesId;
  final double gutter;

  /// At most `readingWidth` in the middle of a wide window instead of at
  /// the start (Details, DESIGN.md §8).
  final bool centered;

  /// Plays an episode (opens the player).
  final ValueChanged<Episode> onPlay;

  /// The season to open on (the one of the episode the list showed).
  final int? initialSeason;

  /// The episode playing now, marked in `bulb` (the player's panel).
  final String? currentId;

  /// Shown at the end of each row (Details: the download button).
  final Widget Function(Episode episode)? trailing;

  /// A row's right-click menu on desktop (Details: Play and Download,
  /// docs/DESKTOP.md §5.7).
  final List<ContextMenuItem> Function(Episode episode)? menu;

  /// Shown above the rows, for the season on screen (Details: Download
  /// season).
  final Widget Function(List<Episode> season)? seasonAction;

  @override
  ConsumerState<EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends ConsumerState<EpisodeList> {
  int? _season;

  /// The picked block of the season; `null` follows the anchor episode.
  int? _block;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final gutter = widget.gutter;
    final episodes = ref.watch(episodesProvider(widget.seriesId));
    final all = episodes.value ?? const <Episode>[];
    final watched =
        ref.watch(seriesProgressProvider(widget.seriesId)).value ?? const {};

    final Widget body;
    if (all.isEmpty) {
      body = episodes.hasError && !episodes.isLoading
          ? ErrorView(
              error: episodes.error!,
              onRetry: () => ref.invalidate(episodesProvider(widget.seriesId)),
              compact: true,
            )
          : episodes.isLoading
          ? Padding(
              padding: const EdgeInsets.all(MarqueeSpace.xxl),
              child: Center(child: BulbLoader(semanticLabel: l10n.loading)),
            )
          : const SizedBox.shrink();
    } else {
      final view = EpisodeView(
        all,
        watched,
        currentId: widget.currentId,
        initialSeason: widget.initialSeason,
        season: _season,
        block: _block,
      );
      final seasons = view.seasons;
      final season = view.season;
      final blocks = view.blocks;
      final block = view.block;
      final shown = view.shown;
      final numeralWidth = episodeNumeralWidth(context, shown);
      String range(int b) {
        final (first, last) = view.range(b);
        return first == last ? '$first' : l10n.episodeRange(first, last);
      }

      body = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (seasons.length > 1)
            SeasonChips(
              seasons: seasons,
              selected: season,
              onSelect: (s) => setState(() {
                _season = s;
                _block = null;
              }),
            ),
          if (blocks > 1) ...[
            if (seasons.length > 1) const SizedBox(height: MarqueeSpace.s),
            BlockChips(
              key: ValueKey(season),
              count: blocks,
              selected: block,
              label: range,
              onSelect: (b) => setState(() => _block = b),
            ),
          ],
          if (widget.seasonAction case final action?) ...[
            const SizedBox(height: MarqueeSpace.m),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: action(view.inSeason),
            ),
          ],
          const SizedBox(height: MarqueeSpace.m),
          for (final e in shown)
            EpisodeRow(
              episode: e,
              progress: watched[e.id],
              current: e.id == widget.currentId,
              numeralWidth: numeralWidth,
              onTap: () => widget.onPlay(e),
              menu: switch (widget.menu) {
                final menu? => () => menu(e),
                null => null,
              },
              trailing: widget.trailing?.call(e),
            ),
        ],
      );
    }
    // At most readingWidth wide on a wide window (docs/DESKTOP.md §5.5).
    return ReadingWidth(
      gutter: gutter,
      centered: widget.centered,
      builder: (context, insets) => Padding(
        padding: insets.copyWith(top: MarqueeSpace.xxl),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(title: l10n.episodesHeading),
            const SizedBox(height: MarqueeSpace.s),
            body,
          ],
        ),
      ),
    );
  }
}

/// A series' seasons to pick from, here and on its downloads' page.
class SeasonChips extends StatelessWidget {
  const SeasonChips({
    super.key,
    required this.seasons,
    required this.selected,
    required this.onSelect,
  });

  final List<int> seasons;
  final int selected;
  final ValueChanged<int> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return SizedBox(
      height: 36,
      child: DesktopRowScroller(
        arrowInset: 0,
        backdrop: MarqueeColors.night,
        builder: (context, controller) => ListView.separated(
          controller: controller,
          scrollDirection: Axis.horizontal,
          itemCount: seasons.length,
          separatorBuilder: (_, _) => const SizedBox(width: MarqueeSpace.s),
          itemBuilder: (_, i) => FilterPill(
            label: l10n.seasonNumber(seasons[i]),
            selected: seasons[i] == selected,
            onTap: () => onSelect(seasons[i]),
          ),
        ),
      ),
    );
  }
}

/// The range chips of a long season, built at once (a few dozen at most) so
/// the picked one can be scrolled into view: it can be far along (episode
/// 1,100 of One Piece).
class BlockChips extends StatefulWidget {
  const BlockChips({
    super.key,
    required this.count,
    required this.selected,
    required this.label,
    required this.onSelect,
  });

  final int count;
  final int selected;
  final String Function(int block) label;
  final ValueChanged<int> onSelect;

  @override
  State<BlockChips> createState() => _BlockChipsState();
}

class _BlockChipsState extends State<BlockChips> {
  final _selected = GlobalKey();

  @override
  void initState() {
    super.initState();
    _reveal(animate: false);
  }

  @override
  void didUpdateWidget(BlockChips old) {
    super.didUpdateWidget(old);
    // The anchor can arrive after the first frame (watch progress loads).
    if (old.selected != widget.selected) _reveal(animate: true);
  }

  void _reveal({required bool animate}) =>
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final chip = _selected.currentContext;
        if (!mounted || chip == null) return;
        Scrollable.ensureVisible(
          chip,
          alignment: 0.5,
          duration: animate ? const Duration(milliseconds: 200) : Duration.zero,
        );
      });

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 36,
    child: DesktopRowScroller(
      arrowInset: 0,
      backdrop: MarqueeColors.night,
      builder: (context, controller) => SingleChildScrollView(
        controller: controller,
        scrollDirection: Axis.horizontal,
        child: Row(
          children: [
            for (var i = 0; i < widget.count; i++) ...[
              if (i > 0) const SizedBox(width: MarqueeSpace.s),
              FilterPill(
                key: i == widget.selected ? _selected : null,
                label: widget.label(i),
                selected: i == widget.selected,
                onTap: () => widget.onSelect(i),
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

/// An episode row's big number: "07", "112", "1179".
String _numeralText(Episode e) => '${e.numbering.first}'.padLeft(2, '0');

/// How wide the number column is: it fits the widest number in [shown], so
/// 3- and 4-digit numbers (One Piece) stay on one line and rows line up.
double episodeNumeralWidth(BuildContext context, List<Episode> shown) {
  // Merged like the row's Text merges it, or the measure comes up short.
  final style = DefaultTextStyle.of(context).style
      .merge(MarqueeText.of(context).numeral);
  final scaler = MediaQuery.textScalerOf(context);
  final direction = Directionality.of(context);
  return shown.fold<double>(52, (widest, e) {
    final painter = TextPainter(
      text: TextSpan(text: _numeralText(e), style: style),
      maxLines: 1,
      textDirection: direction,
      textScaler: scaler,
    )..layout();
    final width = painter.width.ceilToDouble();
    painter.dispose();
    return math.max(widest, width);
  });
}

/// One episode: its big number, its label and how far it was watched.
class EpisodeRow extends StatelessWidget {
  const EpisodeRow({
    super.key,
    required this.episode,
    required this.numeralWidth,
    required this.onTap,
    this.menu,
    this.progress,
    this.current = false,
    this.trailing,
    this.onMenu,
    this.file,
    this.problem,
  });

  final List<ContextMenuItem> Function()? menu;

  /// A long press (Downloads: the picker).
  final VoidCallback? onMenu;

  /// Downloads: the file ("1080p", "184 MB") in place of the length, with
  /// whether it was watched. In parts: joined twice, they swap in Arabic.
  final List<String>? file;

  /// Downloads: what's wrong with the file, in `ember`, instead.
  final String? problem;
  final Episode episode;
  final Widget? trailing;
  final WatchProgress? progress;
  final bool current;
  final double numeralWidth;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final numbering = episode.numbering;
    final duration = episode.duration;
    final progress = this.progress;
    final finished = progress?.isFinished ?? false;
    final started = progress != null && !finished;
    return Padding(
      padding: const EdgeInsetsDirectional.symmetric(vertical: 2),
      child: Pressable(
        onTap: onTap,
        onLongPress: onMenu,
        onSecondaryTap: onMenu,
        menu: menu,
        borderRadius: const BorderRadius.all(MarqueeRadius.card),
        builder: (context, s) => StateLayer(
          states: s,
          constraints: const BoxConstraints(minHeight: 64),
          child: Padding(
            padding: const EdgeInsetsDirectional.symmetric(
              horizontal: 14,
              vertical: 10,
            ),
            child: Row(
              children: [
                SizedBox(
                  width: numeralWidth,
                  child: Text(
                    _numeralText(episode),
                    maxLines: 1,
                    softWrap: false,
                    style: text.numeral.copyWith(
                      color: started
                          ? MarqueeColors.bulb
                          : finished
                          ? MarqueeColors.cream
                          : MarqueeColors.dustDim,
                    ),
                  ),
                ),
                const SizedBox(width: MarqueeSpace.s),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(
                              episodeLabel(l10n, numbering),
                              style: current
                                  ? text.label.copyWith(
                                      color: MarqueeColors.bulb,
                                    )
                                  : text.label,
                            ),
                          ),
                          if (numbering.isFinale) ...[
                            const SizedBox(width: MarqueeSpace.s),
                            _Badge(l10n.finalEpisode),
                          ],
                        ],
                      ),
                      if (problem case final problem?)
                        Text(
                          problem,
                          style: text.caption.copyWith(
                            color: MarqueeColors.ember,
                          ),
                        )
                      else if (file case final file?)
                        Text(
                          context.joinMeta([
                            ...file,
                            if (started) minutesLeft(l10n, progress.remaining),
                            if (finished) l10n.episodeWatched,
                          ]),
                          style: text.caption,
                        )
                      else if (started)
                        Text(
                          minutesLeft(l10n, progress.remaining),
                          style: text.caption,
                        )
                      else if (duration != null)
                        Text(
                          formatDuration(l10n, duration),
                          style: text.caption,
                        ),
                      if (started) ...[
                        const SizedBox(height: MarqueeSpace.xs),
                        ProgressLine(value: progress.fraction),
                      ],
                    ],
                  ),
                ),
                if (current)
                  const Icon(
                    Icons.play_arrow,
                    size: 22,
                    color: MarqueeColors.bulb,
                  ),
                ?trailing,
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final text = MarqueeText.of(context);
    return Container(
      padding: const EdgeInsetsDirectional.symmetric(
        horizontal: 5,
        vertical: 1,
      ),
      decoration: BoxDecoration(
        border: Border.all(color: MarqueeColors.velvetStrong),
        borderRadius: const BorderRadius.all(Radius.circular(4)),
      ),
      child: Text(
        text.arabic ? label : label.toUpperCase(),
        style: text.caption.copyWith(
          fontSize: 10,
          color: MarqueeColors.cream,
          letterSpacing: text.arabic ? 0 : 0.6,
        ),
      ),
    );
  }
}
