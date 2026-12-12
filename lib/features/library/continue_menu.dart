import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/l10n/app_localizations.dart';
import '../../app/navigation.dart';
import '../../app/widgets/choice_picker.dart';
import '../../app/widgets/context_menu.dart';
import '../../app/widgets/error_view.dart';
import '../../app/widgets/media_text.dart';
import '../../data/models/watch_progress.dart';
import '../../data/repositories/library_repository.dart';
import '../../data/repositories/media_repository.dart';
import '../downloads/download_actions.dart';
import '../downloads/download_flow.dart';
import 'library_providers.dart';

/// Plays [entry]: the next episode when it offers one, otherwise the movie
/// or episode where it was left (the player resumes by itself).
void playContinue(BuildContext context, ContinueEntry entry) =>
    openPlayer(context, continueRequest(entry));

/// What can be done with a Continue card (DESIGN.md §5): play it, open its
/// title's page ([openLabel]), mark it as watched, download it (or what its
/// download is doing) and take it off the list. Up next has nothing to mark:
/// that episode hasn't been started. [context] and [ref] are the card's.
List<ContextMenuItem> continueMenu(
  BuildContext context,
  WidgetRef ref,
  ContinueEntry entry, {
  required String openLabel,
}) {
  final l10n = AppLocalizations.of(context);
  final p = entry.progress;
  final videoId = entry.upNext?.id ?? p.videoId;
  return [
    ContextMenuItem(l10n.play, () {
      if (context.mounted) playContinue(context, entry);
    }),
    ContextMenuItem(openLabel, () {
      if (context.mounted) openTitle(context, p.item);
    }),
    if (entry.upNext == null)
      ContextMenuItem(l10n.markWatched, () {
        if (context.mounted) _markWatched(context, ref, p);
      }),
    ContextMenuItem(
      downloadStateLabel(
        context,
        ref.read(downloadOfProvider(videoId)),
        ref.read(progressOfProvider(videoId)),
        missing: ref.read(isDownloadMissingProvider(videoId)),
      ),
      () {
        if (context.mounted) _download(context, ref, entry, videoId);
      },
    ),
    ContextMenuItem(l10n.removeFromContinue, () {
      if (context.mounted) _remove(context, ref, p);
    }),
  ];
}

/// [continueMenu] in a picker: a long press, or the card's "⋯".
Future<void> showContinueMenu(
  BuildContext context,
  WidgetRef ref,
  ContinueEntry entry,
) async {
  final l10n = AppLocalizations.of(context);
  final item = entry.progress.item;
  final picked = await showChoicePicker<ContextMenuItem?>(
    context,
    title: context.titleOf(item),
    selected: null,
    choices: [
      for (final a in continueMenu(
        context,
        ref,
        entry,
        openLabel: item.isSeries
            ? l10n.downloadGoToSeries
            : l10n.downloadGoToMovie,
      ))
        Choice(a, a.label),
    ],
  );
  picked?.onSelected();
}

/// Takes the title off Continue watching until it is watched again, with
/// Undo.
Future<void> _remove(
  BuildContext context,
  WidgetRef ref,
  WatchProgress p,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final library = ref.read(libraryRepositoryProvider);
  await library.hideFromContinue(p.titleId);
  _sayWithUndo(
    messenger,
    l10n,
    l10n.removedFromContinue,
    () => library.showInContinue(p.titleId),
  );
}

/// Marks [p] as watched to the end, with Undo: a movie leaves the list, a
/// series goes on to its next episode.
Future<void> _markWatched(
  BuildContext context,
  WidgetRef ref,
  WatchProgress p,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final library = ref.read(libraryRepositoryProvider);
  await library.save(p.asWatched());
  _sayWithUndo(messenger, l10n, l10n.markedWatched, () => library.save(p));
}

/// The card may be gone by now, so this takes what it needs from it.
void _sayWithUndo(
  ScaffoldMessengerState messenger,
  AppLocalizations l10n,
  String message,
  VoidCallback undo,
) {
  if (!messenger.mounted) return;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        // One with an action stays until it's dismissed, unless told not to.
        persist: false,
        action: SnackBarAction(label: l10n.undo, onPressed: undo),
      ),
    );
}

/// Downloads the movie or episode the card plays; a started one opens its
/// own menu.
Future<void> _download(
  BuildContext context,
  WidgetRef ref,
  ContinueEntry entry,
  String videoId,
) async {
  final started = ref.read(downloadOfProvider(videoId));
  if (started != null) return showDownloadMenu(context, ref, started);
  final p = entry.progress;
  final series = p.seriesId;
  if (series == null) return startDownload(context, ref, p.item);
  var episode = entry.upNext;
  if (episode == null) {
    // The history knows the episode's number, the download needs all of it.
    final l10n = AppLocalizations.of(context);
    String? problem;
    try {
      final episodes = await ref.read(mediaRepositoryProvider).episodes(series);
      episode = episodes.where((e) => e.id == videoId).firstOrNull;
      if (episode == null) problem = l10n.downloadProblemUnavailable;
    } on Object catch (e) {
      problem = errorMessage(l10n, e);
    }
    if (!context.mounted) return;
    if (problem != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
  }
  await startDownload(context, ref, p.item, episode: episode);
}
