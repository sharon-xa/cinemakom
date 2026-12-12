import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/l10n/app_localizations.dart';
import '../../../app/theme/marquee_colors.dart';
import '../../../app/theme/marquee_text.dart';
import '../../../app/widgets/media_image.dart';
import '../../../app/widgets/media_text.dart';
import '../../../app/widgets/pressable.dart';
import '../../../app/widgets/progress_line.dart';
import '../continue_menu.dart';
import '../library_providers.dart';

/// A continue card (DESIGN.md §5): `booth` row (radius 12, padding 8), a
/// 56 × 84 poster, the title, "Season 2 · Episode 5", a progress bar and
/// "14 min left". A finished episode shows the next one instead: "Up next"
/// in `bulb`, its number and its length, without a bar.
///
/// A tap runs [onTap] (default: [playContinue]). "⋯" or a long press opens
/// [showContinueMenu]; on desktop a right-click offers the same at the
/// pointer (docs/DESKTOP.md §5.7).
class ContinueCard extends ConsumerWidget {
  const ContinueCard({
    super.key,
    required this.entry,
    this.onTap,
    this.trailing,
  });

  final ContinueEntry entry;
  final VoidCallback? onTap;

  static const _button = 44.0;

  /// The card's height for the user's text size ([scaler]): the padding and
  /// the focus ring's room, two lines of text (the title's, or its and the
  /// episode's) and the buttons beside the progress. An Arabic line comes out
  /// up to 8 % taller than its style says, so each has 10 % to spare.
  static double heightFor(TextScaler scaler) {
    final line = (scaler.scale(14) * 1.2 * 1.1).ceilToDouble();
    final left = (scaler.scale(12) * 1.35 * 1.1).ceilToDouble();
    return 2 * (MarqueeSpace.s + 2) +
        2 * line +
        math.max(_button, 3 + MarqueeSpace.xs + left);
  }

  /// Shown at the end edge (the Library's play button).
  final Widget? trailing;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final text = MarqueeText.of(context);
    final p = entry.progress;
    final next = entry.upNext;
    final item = p.item;
    final title = context.titleOf(item);

    void showMenu() => showContinueMenu(context, ref, entry);

    final Widget? where;
    final double? progress;
    final String? left;
    if (next != null) {
      where = Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: l10n.playerUpNext,
              style: const TextStyle(color: MarqueeColors.bulb),
            ),
            TextSpan(
              text:
                  ' · ${l10n.seasonNumber(next.season)}'
                  ' · ${episodeLabel(l10n, next.numbering)}',
            ),
          ],
        ),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: text.caption,
      );
      progress = null; // Not started: no bar.
      left = next.duration == null
          ? null
          : formatDuration(l10n, next.duration!);
    } else {
      final season = p.season;
      final episode = p.episode;
      where = season != null && episode != null
          ? Text(
              '${l10n.seasonNumber(season)} · ${l10n.episodeNumber(episode)}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: text.caption,
            )
          : null;
      progress = p.fraction;
      left = minutesLeft(l10n, p.remaining);
    }

    return Material(
      color: MarqueeColors.booth,
      borderRadius: const BorderRadius.all(MarqueeRadius.card),
      child: Pressable(
        borderRadius: const BorderRadius.all(MarqueeRadius.card),
        onTap: onTap ?? () => playContinue(context, entry),
        onLongPress: showMenu,
        onSecondaryTap: showMenu,
        // Desktop: the same at the pointer (docs/DESKTOP.md §5.7).
        menu: () => continueMenu(context, ref, entry, openLabel: l10n.menuOpen),
        builder: (context, s) => StateLayer(
          states: s,
          child: Padding(
            padding: const EdgeInsets.all(MarqueeSpace.s),
            child: Row(
              children: [
                SizedBox(
                  width: 56,
                  height: 84,
                  child: MediaImage(
                    url: item.posterUrl,
                    borderRadius: const BorderRadius.all(MarqueeRadius.thumb),
                  ),
                ),
                const SizedBox(width: MarqueeSpace.m),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      // The title has the whole width; the buttons sit
                      // under it, beside the progress.
                      Text(
                        title,
                        // The second line is the episode's, if any.
                        maxLines: where == null ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: text.label,
                      ),
                      ?where,
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (progress != null) ...[
                                  ProgressLine(
                                    value: progress,
                                    track: MarqueeColors.velvetStrong,
                                  ),
                                  const SizedBox(height: MarqueeSpace.xs),
                                ],
                                if (left != null)
                                  Text(
                                    left,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: text.caption,
                                  ),
                              ],
                            ),
                          ),
                          const SizedBox(width: MarqueeSpace.s),
                          IconButton(
                            tooltip: l10n.playerMore,
                            onPressed: showMenu,
                            style: IconButton.styleFrom(
                              fixedSize: const Size.square(_button),
                            ),
                            icon: const Icon(Icons.more_horiz_rounded),
                          ),
                          if (trailing case final trailing?) ...[
                            const SizedBox(width: MarqueeSpace.s),
                            trailing,
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
