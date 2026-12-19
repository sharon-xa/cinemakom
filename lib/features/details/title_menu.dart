import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/navigation.dart';
import '../../app/widgets/context_menu.dart';
import '../../app/widgets/error_view.dart';
import '../../core/diagnostics/event_log.dart';
import '../../core/network/api_exception.dart';
import '../../data/models/media_item.dart';
import '../../data/models/playback_models.dart';
import '../../data/models/playback_request.dart';
import '../../data/models/watch_progress.dart';
import '../../data/repositories/downloads_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/media_repository.dart';
import '../downloads/download_actions.dart';
import '../downloads/download_flow.dart';
import '../downloads/play_or_say.dart';
import '../library/clear_progress.dart';
import 'play_target.dart';

/// A poster's or the hero's right-click menu on desktop (docs/DESKTOP.md
/// §5.7, decisions 10, 11 and 14): Open, Play, Add to or Remove from
/// favorites, and Download for a movie (a series has no one file).
///
/// [onOpen] is what Open does, the card's own tap (by default
/// [openTitle]); [play] is what Play plays (the hero's linked episode), by
/// default [playTitle]. [context] and [ref] must outlive the menu: the
/// card's.
Future<List<ContextMenuItem>> titleMenu(
  BuildContext context,
  WidgetRef ref,
  MediaItem item, {
  VoidCallback? onOpen,
  PlaybackRequest? play,
}) async {
  final l10n = AppLocalizations.of(context);
  final library = ref.read(libraryRepositoryProvider);
  bool saved;
  try {
    saved = await library.watchIsFavorite(item.seriesId).first;
  } on Object catch (e) {
    logEvent('menu', "can't read the favorite: $e");
    saved = false;
  }
  if (!context.mounted) return const [];
  final d = item.isSeries ? null : ref.read(downloadOfProvider(item.id));
  return [
    ContextMenuItem(l10n.menuOpen, () {
      if (!context.mounted) return;
      onOpen == null ? openTitle(context, item) : onOpen();
    }),
    ContextMenuItem(l10n.play, () {
      if (!context.mounted) return;
      play == null
          ? playTitle(context, ref, item)
          : playOrSay(context, ref, play);
    }),
    ContextMenuItem(
      saved ? l10n.removeFromFavorites : l10n.addToFavorites,
      () => saved
          ? library.removeFavorite(item.seriesId)
          : library.addFavorite(item),
    ),
    if (!item.isSeries)
      ContextMenuItem(
        downloadStateLabel(
          context,
          d,
          ref.read(progressOfProvider(item.id)),
          missing: ref.read(isDownloadMissingProvider(item.id)),
        ),
        () {
          if (!context.mounted) return;
          d == null
              ? startDownload(context, ref, item)
              : showDownloadMenu(context, ref, d);
        },
      ),
  ];
}

/// Plays [item] as Details' Play does (decision 10): a movie where it was
/// left; a series' episode you were on, or the one after a finished
/// episode, else its first. A series loads its episode list first.
Future<void> playTitle(
  BuildContext context,
  WidgetRef ref,
  MediaItem item,
) async {
  if (!item.isSeries) {
    playOrSay(context, ref, PlaybackRequest(item: item));
    return;
  }
  var episodes = const <Episode>[];
  var savedOnly = false;
  final Map<String, WatchProgress> watched;
  try {
    try {
      episodes = await ref
          .read(mediaRepositoryProvider)
          .episodes(item.seriesId);
    } on Object {
      // Without the list, the downloaded ones (docs/OFFLINE.md §4.7)
      episodes = await ref
          .read(downloadsRepositoryProvider)
          .downloadedEpisodes(item.seriesId);
      if (episodes.isEmpty) rethrow;
      savedOnly = true;
    }
    watched = await ref
        .read(libraryRepositoryProvider)
        .watchSeries(item.seriesId)
        .first;
  } on Object catch (e) {
    if (context.mounted) {
      final l10n = AppLocalizations.of(context);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              e is ApiException && e.isNoRecord
                  ? l10n.seriesGone
                  : errorMessage(l10n, e),
            ),
          ),
        );
    }
    return;
  }
  if (!context.mounted) return;
  playOrSay(
    context,
    ref,
    playTarget(
      item,
      watched: watched,
      episodes: episodes,
      savedOnly: savedOnly,
    ).request,
  );
}

/// An episode row's menu: a right-click on desktop (docs/DESKTOP.md §5.7), a
/// long press on a phone. Play, Download (or what its download is doing),
/// and Clear progress once it was watched, even partly. The page's episode
/// list keeps the series' progress loaded.
List<ContextMenuItem> episodeMenu(
  BuildContext context,
  WidgetRef ref, {
  required MediaItem series,
  required Episode episode,
  required VoidCallback onPlay,
}) {
  final l10n = AppLocalizations.of(context);
  final d = ref.read(downloadOfProvider(episode.id));
  final progress = ref
      .read(seriesProgressProvider(series.seriesId))
      .value?[episode.id];
  return [
    ContextMenuItem(l10n.play, onPlay),
    ContextMenuItem(
      downloadStateLabel(
        context,
        d,
        ref.read(progressOfProvider(episode.id)),
        missing: ref.read(isDownloadMissingProvider(episode.id)),
      ),
      () {
        if (!context.mounted) return;
        d == null
            ? startDownload(context, ref, series, episode: episode)
            : showDownloadMenu(context, ref, d);
      },
    ),
    if (progress != null)
      ContextMenuItem(l10n.clearProgress, () {
        if (context.mounted) clearProgress(context, ref, progress);
      }),
  ];
}
