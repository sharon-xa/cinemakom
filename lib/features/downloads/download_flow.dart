import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/l10n/app_localizations.dart';
import '../../core/network/api_exception.dart';
import '../../core/network/reachability_providers.dart';
import '../../core/downloads/downloader.dart';
import '../../core/platform/platform_info.dart';
import '../../core/platform/storage_space.dart';
import '../../core/storage/preferences.dart';
import '../../data/models/download.dart';
import '../../data/models/media_item.dart';
import '../../data/models/playback_models.dart';
import '../../data/repositories/downloads_repository.dart';
import '../../data/repositories/library_repository.dart';
import '../player/quality.dart';

// The download steps without any UI, shared by the phone and desktop
// sheets (download_actions.dart) and the TV panels (docs/TV.md §7.4). Each UI
// asks for the quality its own way, then queues the pick here.

/// [videoId]'s download, or `null` when it was never downloaded.
final downloadOfProvider = Provider.autoDispose.family<Download?, String>((
  ref,
  videoId,
) {
  final all = ref.watch(downloadsProvider).value ?? const <Download>[];
  return all.where((d) => d.videoId == videoId).firstOrNull;
});

/// [videoId]'s live progress while it runs.
final progressOfProvider = Provider.autoDispose
    .family<DownloadProgress?, String>(
      (ref, videoId) => ref.watch(downloadProgressProvider).value?[videoId],
    );

/// The downloads the navigation shows as busy: running or waiting their
/// turn (DESIGN.md §5: the phone's dot, the top bar's ring).
bool isActiveDownload(Download d) =>
    d.status == DownloadStatus.running || d.status == DownloadStatus.queued;

/// Whether anything is downloading or waiting to.
final downloadingProvider = Provider<bool>(
  (ref) => ref.watch(
    downloadsProvider.select(
      (all) => all.value?.any(isActiveDownload) ?? false,
    ),
  ),
);

/// How far the active downloads are, together, 0–1, by bytes; `null` when
/// none is active. A download whose size isn't known yet counts by its
/// fraction alone, as if it were the average size of the others.
@visibleForTesting
double? activeDownloadsFraction(
  Iterable<Download> all,
  Map<String, DownloadProgress> progress,
) {
  final active = all.where(isActiveDownload).toList();
  if (active.isEmpty) return null;
  final sized = <(double done, double total)>[];
  final unsized = <double>[];
  for (final d in active) {
    final live = progress[d.videoId];
    final total = d.totalBytes ?? live?.expectedBytes;
    final fraction = live?.fraction ?? d.savedFraction;
    if (total == null || total <= 0) {
      unsized.add(fraction.clamp(0.0, 1.0));
    } else {
      sized.add((fraction.clamp(0.0, 1.0) * total, total.toDouble()));
    }
  }
  final average = sized.isEmpty
      ? 1.0
      : sized.fold(0.0, (a, s) => a + s.$2) / sized.length;
  var done = 0.0;
  var total = 0.0;
  for (final (d, t) in sized) {
    done += d;
    total += t;
  }
  for (final f in unsized) {
    done += f * average;
    total += average;
  }
  return total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// [activeDownloadsFraction] of the downloads now, in whole percent, so a
/// watcher rebuilds once a percent instead of on every progress event.
final downloadingPercentProvider = Provider<int?>((ref) {
  final all = ref.watch(downloadsProvider).value ?? const <Download>[];
  final progress =
      ref.watch(downloadProgressProvider).value ??
      const <String, DownloadProgress>{};
  final f = activeDownloadsFraction(all, progress);
  return f == null ? null : (f * 100).floor();
});

/// Whether [videoId] is a finished download whose file was removed outside
/// the app (docs/DOWNLOADS.md §5.8).
final isDownloadMissingProvider = Provider.autoDispose.family<bool, String>(
  (ref, videoId) =>
      ref.watch(downloadMissingProvider).value?.contains(videoId) ?? false,
);

/// Whether [videoId] is on this device and plays without Cinemana.
final isDownloadedProvider = Provider.autoDispose.family<bool, String>(
  (ref, videoId) =>
      ref.watch(downloadOfProvider(videoId))?.status ==
          DownloadStatus.complete &&
      !ref.watch(isDownloadMissingProvider(videoId)),
);

/// Whether [videoId] can't play now: Cinemana can't be reached and it isn't
/// on this device (docs/OFFLINE.md §4.5).
final needsConnectionProvider = Provider.autoDispose.family<bool, String>(
  (ref, videoId) =>
      ref.watch(reachProvider.select((r) => r.isAway)) &&
      !ref.watch(isDownloadedProvider(videoId)),
);

/// A movie, or a series with its episodes, that is on this device.
class SavedTitle {
  const SavedTitle(this.downloads);

  /// The movie, or the series' episodes, the last added first.
  final List<Download> downloads;

  Download get first => downloads.first;
  bool get isSeries => first.isEpisode;
}

/// What plays without Cinemana (docs/OFFLINE.md §4.5): one per movie or
/// series, the last watched first, then the last added. `null` until it's
/// known.
final savedTitlesProvider = Provider.autoDispose<List<SavedTitle>?>((ref) {
  final all = ref.watch(downloadsProvider).value;
  if (all == null) return null;
  final titles = <String, List<Download>>{};
  for (final d in all) {
    if (d.status == DownloadStatus.complete &&
        !ref.watch(isDownloadMissingProvider(d.videoId))) {
      (titles[d.titleId] ??= []).add(d);
    }
  }
  final saved = <(SavedTitle, DateTime?, DateTime)>[];
  for (final MapEntry(key: id, value: downloads) in titles.entries) {
    downloads.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    final title = SavedTitle(downloads);
    final DateTime? watched;
    if (title.isSeries) {
      final progress = ref.watch(seriesProgressProvider(id));
      if (progress.isLoading && !progress.hasValue) return null;
      watched = progress.value?.values
          .map((p) => p.updatedAt)
          .fold<DateTime?>(null, (a, b) => a == null || b.isAfter(a) ? b : a);
    } else {
      final progress = ref.watch(
        watchProgressProvider(downloads.first.videoId),
      );
      if (progress.isLoading && !progress.hasValue) return null;
      watched = progress.value?.updatedAt;
    }
    saved.add((title, watched, downloads.first.addedAt));
  }
  saved.sort((a, b) {
    final (_, aSeen, aAdded) = a;
    final (_, bSeen, bAdded) = b;
    if (aSeen != null && bSeen != null) return bSeen.compareTo(aSeen);
    if (aSeen != null) return -1;
    if (bSeen != null) return 1;
    return bAdded.compareTo(aAdded);
  });
  return [for (final (title, _, _) in saved) title];
});

/// Builds localized [DownloadNotices] for both global and per-task system
/// notifications (docs/DOWNLOADS.md §5.9).
DownloadNotices buildDownloadNotices(AppLocalizations l10n) => DownloadNotices(
  running: l10n.noticeDownloading,
  complete: l10n.noticeDownloaded,
  failed: l10n.noticeFailed,
  paused: l10n.noticePaused,
  damaged: l10n.noticeDamaged,
  formatSize: (bytes) => formatBytes(l10n, bytes),
  downloadedFolder: l10n.noticeDownloadedFolder,
  downloadedSize: l10n.noticeDownloadedSize,
);

/// Reads the free bytes where downloads go, or `null` where that can't be
/// read ([freeBytes]; docs/TV.md §7.4). Tests override it.
final downloadFreeSpaceProvider = Provider<Future<int?> Function()>(
  (ref) => () async {
    final root = await ref.read(downloadRootProvider)();
    return freeBytes(root.directory);
  },
);

/// Free space and engine temp-file bytes, refreshed whenever downloads change
/// and when a deleted one's files are gone.
final downloadStorageInfoProvider =
    FutureProvider.autoDispose<({int? freeBytes, int tempBytes})>((ref) async {
      ref.watch(downloadsProvider);
      ref.watch(downloadFilesDeletedProvider);
      // Another folder can be on another drive
      ref.watch(settingsProvider.select((s) => s.downloadFolder));
      final free = await ref.read(downloadFreeSpaceProvider)();
      final temp = await ref.read(downloadsRepositoryProvider).tempBytes();
      return (freeBytes: free, tempBytes: temp);
    });

/// Bytes required to finish a download of [bytes] (accounting for already
/// saved [downloadedBytes], the engine reserve, and the [joinBytes] needed
/// at the end — Rule 10, docs/DOWNLOADS.md §5.1).
int downloadRequiredBytes(
  int bytes, {
  int downloadedBytes = 0,
  int joinBytes = 0,
}) {
  final remaining = (bytes - downloadedBytes).clamp(0, bytes);
  return remaining + downloadSpaceReserveMb * 1024 * 1024 + joinBytes;
}

/// What finishing a download of [bytes] takes beyond its size on desktop:
/// the join holds one range twice (docs/DOWNLOADS.md §13.56). Elsewhere the
/// ranges write into one file.
int downloadJoinBytes(WidgetRef ref, int? bytes) => isDesktop
    ? (bytes ?? 0) ~/ ref.read(settingsProvider).downloadConnections.count
    : 0;

/// How many additional bytes are needed when a download does not fit in [free],
/// or `0` when it fits (or when size / free space is unknown).
int downloadSpaceDeficit(
  int? bytes,
  int? free, {
  int downloadedBytes = 0,
  int joinBytes = 0,
}) {
  if (bytes == null || free == null) return 0;
  final needed = downloadRequiredBytes(
    bytes,
    downloadedBytes: downloadedBytes,
    joinBytes: joinBytes,
  );
  return needed > free ? needed - free : 0;
}

/// Whether a download of [bytes] fits in [free] and still leaves the
/// engine's reserve (plus [joinBytes]). Unknown sizes and unknown
/// free space count as fitting: the engine still stops at its reserve.
bool downloadFits(
  int? bytes,
  int? free, {
  int downloadedBytes = 0,
  int joinBytes = 0,
}) =>
    downloadSpaceDeficit(
      bytes,
      free,
      downloadedBytes: downloadedBytes,
      joinBytes: joinBytes,
    ) ==
    0;

/// "2.9 GB", "640 MB", "0 MB". Never rounds 0 up to "1 MB" (DOWNLOADS.md §3.2).
String formatBytes(AppLocalizations l10n, int bytes) {
  if (bytes <= 0) return l10n.sizeMb('0');
  const mb = 1024 * 1024;
  const gb = 1024 * mb;
  if (bytes >= gb) {
    final value = bytes / gb;
    return l10n.sizeGb(value.toStringAsFixed(value >= 10 ? 0 : 1));
  }
  return l10n.sizeMb((bytes / mb).clamp(1, 1023).toStringAsFixed(0));
}

/// Total bytes of [d], preferring live progress when known.
int? downloadTotalBytes(Download d, DownloadProgress? progress) =>
    progress?.expectedBytes ?? d.totalBytes;

/// Downloaded bytes of [d], falling back to the persisted row value when
/// paused, failed, or idle (never drops to 0: DOWNLOADS.md §5.3).
int downloadDoneBytes(Download d, DownloadProgress? progress) {
  if (d.status == DownloadStatus.complete) {
    return d.totalBytes ?? d.downloadedBytes;
  }
  final total = downloadTotalBytes(d, progress);
  if (progress != null && total != null && total > 0) {
    return (total * progress.fraction).round().clamp(0, total);
  }
  return d.downloadedBytes;
}

/// 0–1 progress fraction for [d], using live progress when running and saved
/// bytes otherwise (DOWNLOADS.md §5.10).
/// The parts of "Checking", then "Checking · 45%" while the check reads
/// the file (docs/DOWNLOADS.md §13.26; the check's own fraction is a
/// checking row's progress). Join them with `context.joinMeta`.
List<String> checkingParts(
  AppLocalizations l10n,
  DownloadProgress? progress,
) => [
  l10n.downloadChecking,
  if (progress != null) '${(progress.fraction.clamp(0.0, 1.0) * 100).floor()}%',
];

double downloadFraction(Download d, DownloadProgress? progress) {
  if (d.status == DownloadStatus.complete) return 1;
  if (progress != null) return progress.fraction.clamp(0.0, 1.0);
  return d.savedFraction;
}

/// "3.6 GB of 27 GB" when bytes are saved and total is known, or "3.6 GB"
/// when total is unknown. Returns `null` when nothing has been saved yet so
/// "1 MB of 27 GB" can never appear.
String? downloadSizesLabel(
  AppLocalizations l10n,
  Download d,
  DownloadProgress? progress,
) {
  final done = downloadDoneBytes(d, progress);
  final total = downloadTotalBytes(d, progress);
  if (done <= 0) {
    return total != null && d.status == DownloadStatus.running
        ? l10n.downloadOf(formatBytes(l10n, 0), formatBytes(l10n, total))
        : null;
  }
  if (total == null) return formatBytes(l10n, done);
  return l10n.downloadOf(formatBytes(l10n, done), formatBytes(l10n, total));
}

/// Details' size line: the file's size once [d] is finished ("110 MB"),
/// otherwise what is saved of what ("12 MB of 110 MB", [downloadSizesLabel]).
String? downloadDetailSize(
  AppLocalizations l10n,
  Download d,
  DownloadProgress? progress,
) {
  if (d.status != DownloadStatus.complete) {
    return downloadSizesLabel(l10n, d, progress);
  }
  final total = downloadDoneBytes(d, progress);
  return total > 0 ? formatBytes(l10n, total) : null;
}

/// What downloads take on disk (§5.7): finished files (not those removed
/// outside the app, in [missing]) and what unfinished ones saved, or the
/// engine's temp files ([tempBytes]) when those say more.
int downloadUsedBytes(
  List<Download> all,
  Map<String, DownloadProgress> progress, {
  Set<String> missing = const {},
  int tempBytes = 0,
}) {
  var finished = 0;
  var saved = 0;
  for (final d in all) {
    if (d.status == DownloadStatus.complete) {
      if (!missing.contains(d.videoId)) finished += d.totalBytes ?? 0;
    } else if (d.status == DownloadStatus.checking) {
      // Whole already: its progress is the check's
      finished += d.totalBytes ?? d.downloadedBytes;
    } else {
      saved += downloadDoneBytes(d, progress[d.videoId]);
    }
  }
  return finished + (tempBytes > saved ? tempBytes : saved);
}

/// The free space a download of [d] still needs and doesn't have (rule 10),
/// or 0 when it fits or a size is unknown. A resume needs only the rest;
/// [bytes] overrides the size (another quality, which starts over).
Future<int> downloadSpaceShortfall(
  WidgetRef ref,
  Download d, {
  int? bytes,
}) async {
  final free = await ref.read(downloadFreeSpaceProvider)();
  return downloadSpaceDeficit(
    bytes ?? d.totalBytes,
    free,
    joinBytes: downloadJoinBytes(ref, bytes ?? d.totalBytes),
    downloadedBytes: bytes == null && d.status != DownloadStatus.complete
        ? d.downloadedBytes
        : 0,
  );
}

/// How many of [season] a season download would queue: those not on the
/// device or on their way (a failed one is tried again).
int seasonEpisodesToQueue(WidgetRef ref, List<Episode> season) {
  final all = ref.read(downloadsProvider).value ?? const <Download>[];
  final have = {
    for (final d in all)
      if (d.status != DownloadStatus.failed) d.videoId,
  };
  return season.where((e) => !have.contains(e.id)).length;
}

/// What a stopped download's button does: the owner's rule (2026-12-10) is
/// that "Try again" never hides whether the saved bytes are kept.
enum RetryKind {
  /// Nothing saved yet: "Try again".
  tryAgain,

  /// Continues from the bytes it saved: "Continue".
  continueSaved,

  /// Its saved bytes can't be used (no resume data): "Start over", and the
  /// row says it can't continue.
  startOver,

  /// The file came out damaged: "Download again" (decision 18).
  downloadAgain,
}

/// [RetryKind] of a failed download, asking the engine whether its bytes can
/// be continued. Keyed by the row's id, saved bytes and last change, so it
/// asks again when the row changes.
final retryKindProvider = FutureProvider.autoDispose
    .family<RetryKind, (String, int, DateTime?, DownloadProblem?)>((
      ref,
      key,
    ) async {
      final (videoId, saved, _, problem) = key;
      if (problem == DownloadProblem.damaged) return RetryKind.downloadAgain;
      if (saved <= 0) return RetryKind.tryAgain;
      return await ref.read(downloaderProvider).canResume(videoId)
          ? RetryKind.continueSaved
          : RetryKind.startOver;
    });

(String, int, DateTime?, DownloadProblem?) _retryKey(Download d) =>
    (d.videoId, d.downloadedBytes, d.updatedAt, d.problem);

/// Until the engine has answered: the bytes are there unless it says
/// otherwise.
RetryKind _retryGuess(Download d) => d.problem == DownloadProblem.damaged
    ? RetryKind.downloadAgain
    : d.downloadedBytes <= 0
    ? RetryKind.tryAgain
    : RetryKind.continueSaved;

/// [retryKindProvider] of [d], watched (a row).
RetryKind watchRetryKind(WidgetRef ref, Download d) =>
    ref.watch(retryKindProvider(_retryKey(d))).value ?? _retryGuess(d);

/// [retryKindProvider] of [d] now (a menu as it opens).
RetryKind readRetryKind(WidgetRef ref, Download d) =>
    ref.read(retryKindProvider(_retryKey(d))).value ?? _retryGuess(d);

/// The button label of a stopped download of [kind].
String retryLabel(AppLocalizations l10n, RetryKind kind) => switch (kind) {
  RetryKind.tryAgain => l10n.retry,
  RetryKind.continueSaved => l10n.downloadContinue,
  RetryKind.startOver => l10n.downloadStartOver,
  RetryKind.downloadAgain => l10n.downloadAgain,
};

/// What stopped [d], as its row says it: a stop by Android isn't "no
/// connection" (docs/DOWNLOADS.md §13.28).
String downloadProblemText(AppLocalizations l10n, Download d) =>
    d.stoppedBySystem
    ? l10n.downloadProblemSystemStop
    : problemText(l10n, d.problem);

String problemText(AppLocalizations l10n, DownloadProblem? problem) =>
    switch (problem) {
      DownloadProblem.network => l10n.downloadProblemNetwork,
      DownloadProblem.linkExpired => l10n.downloadProblemLinkExpired,
      DownloadProblem.noSpace => l10n.downloadProblemSpace,
      DownloadProblem.unavailable => l10n.downloadProblemUnavailable,
      DownloadProblem.storage => l10n.downloadProblemStorage,
      DownloadProblem.interrupted => l10n.downloadProblemInterrupted,
      DownloadProblem.server => l10n.downloadProblemServer,
      DownloadProblem.damaged => l10n.downloadProblemDamaged,
      DownloadProblem.unknown || null => l10n.downloadProblemUnknown,
    };

/// The qualities [videoId] can be downloaded in, with their sizes, and the
/// one to preselect (the Settings quality, else the nearest one).
class DownloadOffer {
  const DownloadOffer(this.choices, this.preferred);

  final List<DownloadChoice> choices;
  final DownloadChoice preferred;
}

/// What a download of [videoId] can be: `null` when there's nothing to
/// download. Throws when the request fails (show it with `errorMessage`).
/// For a season, pass its first episode: the others are about the same size.
Future<DownloadOffer?> downloadOffer(WidgetRef ref, String videoId) async {
  final height = ref.read(settingsProvider).defaultQuality.height;
  // The downloads' own requests aren't gated (docs/OFFLINE.md O7), but a
  // person is waiting for this one.
  final reach = ref.read(reachProvider).state;
  if (reach.isAway) {
    throw ApiException(
      reach == ReachState.noNetwork
          ? ApiErrorKind.offline
          : ApiErrorKind.unreachable,
    );
  }
  final choices = await ref.read(downloadsRepositoryProvider).choices(videoId);
  if (choices.isEmpty) return null;
  final preferred = pickQuality([for (final c in choices) c.source], height);
  return DownloadOffer(
    choices,
    choices.firstWhere((c) => c.source == preferred),
  );
}

/// Queues [item], or its [episode], in the [picked] quality. Throws when it
/// can't be queued.
Future<void> queueDownload(
  WidgetRef ref,
  MediaItem item,
  DownloadChoice picked, {
  Episode? episode,
}) => ref
    .read(downloadsRepositoryProvider)
    .download(
      item,
      episode: episode,
      source: picked.source,
      bytes: picked.bytes,
    );

/// Queues every episode of [season] that isn't on the device yet, in the
/// [picked] quality. Returns how many were queued.
Future<int> queueSeason(
  WidgetRef ref,
  MediaItem series,
  List<Episode> season,
  DownloadChoice picked,
) => ref
    .read(downloadsRepositoryProvider)
    .downloadEpisodes(
      series,
      season,
      picked.source.height ?? ref.read(settingsProvider).defaultQuality.height,
    );
