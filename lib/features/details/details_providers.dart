import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/api_exception.dart';
import '../../core/network/reachability_providers.dart';
import '../../data/models/download.dart';
import '../../data/models/media_details.dart';
import '../../data/models/media_item.dart';
import '../../data/models/playback_models.dart';
import '../../data/repositories/downloads_repository.dart';
import '../../data/repositories/media_repository.dart';
import '../downloads/download_flow.dart';

/// The full record of a title; `null` when the server has none.
final detailsProvider = FutureProvider.autoDispose
    .family<MediaDetails?, String>(
      (ref, id) =>
          ref.orWhenBack(() => ref.read(mediaRepositoryProvider).details(id)),
    );

/// Every episode of a series, by season then episode.
final episodesProvider = FutureProvider.autoDispose
    .family<List<Episode>, String>(
      (ref, seriesId) => ref.orWhenBack(
        () => ref.read(mediaRepositoryProvider).episodes(seriesId),
      ),
    );

/// A series' downloaded episodes whose files are there, in order.
final _savedEpisodesProvider = Provider.autoDispose
    .family<List<Episode>, String>(
      (ref, seriesId) => [
        for (final d
            in ref.watch(downloadsProvider).value ?? const <Download>[])
          if (d.titleId == seriesId &&
              ref.watch(isDownloadedProvider(d.videoId)))
            ?d.asEpisode,
      ]..sort(byEpisode),
    );

/// A series' episodes as its page lists them.
class SeriesEpisodes {
  const SeriesEpisodes(
    this.list, {
    this.savedOnly = false,
    this.loading = false,
    this.error,
  });

  final List<Episode> list;

  /// The list couldn't be loaded: these are the downloaded ones.
  final bool savedOnly;

  /// Nothing to show yet.
  final bool loading;

  /// Why the list couldn't be loaded.
  final Object? error;
}

/// [episodesProvider], or the downloaded episodes while it can't be loaded
/// (docs/OFFLINE.md §4.7).
final seriesEpisodesProvider = Provider.autoDispose
    .family<SeriesEpisodes, String>((ref, seriesId) {
      final loaded = ref.watch(episodesProvider(seriesId));
      if (loaded.value case final list?) return SeriesEpisodes(list);
      if (!loaded.hasError) return const SeriesEpisodes([], loading: true);
      final saved = ref.watch(_savedEpisodesProvider(seriesId));
      // Loading again: the saved ones stay. Cinemana has just answered, so
      // "You're offline" over them would be wrong, and gone in a moment.
      final error = loaded.error;
      final answering =
          loaded.isLoading &&
          saved.isNotEmpty &&
          error is ApiException &&
          error.isConnection;
      return SeriesEpisodes(
        saved,
        savedOnly: saved.isNotEmpty,
        loading: loaded.isLoading && saved.isEmpty,
        error: answering ? null : error,
      );
    });

/// Whether Cinemana has no record of a title its lists still show: no
/// [details], and for a series no [episodes] either (some broken records
/// still list them). Trying again can't help, so the page says so instead.
bool titleIsGone(AsyncValue<MediaDetails?> details, SeriesEpisodes? episodes) {
  if (!details.hasValue || details.hasError || details.value != null) {
    return false;
  }
  if (episodes == null) return true;
  final error = episodes.error;
  if (error != null) return error is ApiException && error.isNoRecord;
  return episodes.list.isEmpty && !episodes.loading;
}

/// "More like this" for the title [id].
final recommendationsProvider = FutureProvider.autoDispose
    .family<List<MediaItem>, String>((ref, id) async {
      final details = await ref.watch(detailsProvider(id).future);
      if (details == null) return const [];
      return ref.orWhenBack(
        () => ref.read(mediaRepositoryProvider).recommendations(details.item),
      );
    });
