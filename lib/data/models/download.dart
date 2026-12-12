import '../../core/network/api_endpoints.dart' show VideoKind;
import 'localized_text.dart';
import 'media_item.dart';
import 'playback_models.dart';
import 'playback_request.dart';

/// Where a download is. Live progress comes from the downloader
/// ([DownloadProgress]), not from here.
enum DownloadStatus {
  /// Waiting for a slot (at most two run at a time).
  queued,
  running,

  /// Downloaded; the file is being checked against the server's checksum
  /// (docs/DOWNLOADS.md §13.2 rule 12) before it counts as finished.
  checking,
  paused,

  /// Stopped by an error; [Download.problem] says which. "Try again"
  /// resumes it with a fresh URL.
  failed,
  complete;

  /// Still to finish: in the Downloading section.
  bool get isActive => this != complete;
}

/// Why a download failed (docs/DOWNLOADS.md §5.5).
enum DownloadProblem {
  /// No connection, or it dropped for too long.
  network,

  /// The signed link expired and failed again on refresh (HTTP 401/403).
  linkExpired,

  /// The server refused (HTTP 404/410) or the title has no stream any more.
  unavailable,

  /// Less than the reserve would be left on the disk.
  noSpace,

  /// The file can't be written (the folder was removed, no permission).
  storage,

  /// Interrupted by the OS or engine timeout, or lost while closed.
  interrupted,

  /// Server error (HTTP 5xx after retries).
  server,

  /// The finished file didn't match the server's size or checksum: it was
  /// deleted, and only the user's Download again fetches it (decision 11).
  damaged,
  unknown,
}

/// What checking a finished file found (docs/DOWNLOADS.md §13.2 rule 12).
/// A damaged file isn't kept: its row fails with [DownloadProblem.damaged].
enum DownloadCheck {
  /// The size and the checksum that applies match the server's.
  verified,

  /// The server gave nothing to check it against: kept, never "Damaged".
  unverifiable,
}

/// A subtitle file saved beside a download.
class DownloadedSubtitle {
  const DownloadedSubtitle({
    required this.language,
    required this.fileName,
    required this.format,
  });

  /// "ar" or "en".
  final String language;
  final String fileName;

  /// `SubtitleFormat.name`: "srt", "vtt" or "ass" (styled).
  final String format;

  Map<String, Object?> toJson() => {
    'lang': language,
    'file': fileName,
    'format': format,
  };

  static DownloadedSubtitle? fromJson(Object? json) {
    if (json is! Map) return null;
    final lang = json['lang'];
    final file = json['file'];
    final format = json['format'];
    if (lang is! String || file is! String || format is! String) return null;
    return DownloadedSubtitle(language: lang, fileName: file, format: format);
  }
}

/// A downloaded, or downloading, movie or episode: one row of `downloads`.
class Download {
  const Download({
    required this.videoId,
    required this.titleId,
    required this.title,
    required this.quality,
    required this.baseDirectory,
    required this.directory,
    required this.fileName,
    required this.status,
    required this.addedAt,
    this.season,
    this.episode,
    this.episodeLast,
    this.finale = false,
    this.posterUrl,
    this.kind,
    this.year,
    this.duration,
    this.subtitles = const [],
    this.totalBytes,
    this.downloadedBytes = 0,
    this.pausedByUser = false,
    this.startedOver = false,
    this.problem,
    this.problemDetail,
    this.updatedAt,
    this.completedAt,
    this.contentUri,
    this.etag,
    this.md5Checksum,
    this.checked,
  });

  /// The movie or episode, and the downloader's task ID.
  final String videoId;

  /// The movie, or the series.
  final String titleId;
  final LocalizedText title;
  final int? season;

  /// The server's `episodeNummer`.
  final int? episode;
  final int? episodeLast;
  final bool finale;
  final String? posterUrl;
  final VideoKind? kind;
  final int? year;
  final Duration? duration;

  /// e.g. "1080p".
  final String quality;

  /// Where the file is, as background_downloader names it.
  final String baseDirectory;
  final String directory;
  final String fileName;
  final List<DownloadedSubtitle> subtitles;
  final int? totalBytes;

  /// Bytes saved on disk so far (never dropped on pause or failure).
  final int downloadedBytes;
  final DownloadStatus status;

  /// True when the user asked to pause; false when paused by connectivity loss.
  final bool pausedByUser;

  /// True after Retry had to restart from 0; cleared on the next progress.
  final bool startedOver;
  final DownloadProblem? problem;

  /// The engine's own description of the failure, for Details and logs.
  final String? problemDetail;
  final DateTime addedAt;
  final DateTime? updatedAt;
  final DateTime? completedAt;
  final String? contentUri;

  /// The file's ETag when the download started, sent as `If-Match` (§13
  /// rule 13). `null` when the CDN sent none or couldn't be asked.
  final String? etag;

  /// `x-amz-meta-md5chksum` when the download started (base64), if sent.
  final String? md5Checksum;

  /// What checking the finished file found; `null` until then, and for
  /// files finished before checks existed.
  final DownloadCheck? checked;

  bool get isEpisode => season != null && episode != null;

  /// Paused automatically while waiting for network connectivity to return.
  bool get isWaitingForConnection =>
      status == DownloadStatus.paused && !pausedByUser;

  /// Failed because Android stopped the download's job ("Task was stopped
  /// by the system"): its network gone, or a timeout or quota with the
  /// network up (docs/DOWNLOADS.md §13.28).
  bool get stoppedBySystem =>
      status == DownloadStatus.failed &&
      problem == DownloadProblem.network &&
      (problemDetail?.contains('stopped by the system') ?? false);

  /// Saved progress as a 0–1 fraction (for paused/failed/idle rows).
  double get savedFraction {
    if (status == DownloadStatus.complete) return 1;
    final total = totalBytes;
    if (total == null || total <= 0) return 0;
    return (downloadedBytes / total).clamp(0.0, 1.0);
  }

  /// The movie or series, as a list item.
  MediaItem get item => MediaItem(
    id: titleId,
    title: title,
    posterUrl: posterUrl,
    kind: kind ?? (isEpisode ? VideoKind.series : VideoKind.movies),
    year: year,
  );

  /// This episode, for the player and the episode labels.
  Episode? get asEpisode => isEpisode
      ? Episode(
          id: videoId,
          season: season!,
          episode: episode!,
          numbering: numbering,
          duration: duration,
        )
      : null;

  /// The episode label's numbers, rebuilt from [episode] (the server's
  /// `episodeNummer`) and [episodeLast]. A file flagged "N − 1" (`0001`,
  /// `1001`) was saved with an [episodeLast] below [episode]: it is the
  /// single episode [episodeLast].
  EpisodeNumbering get numbering {
    final n = episode ?? 0;
    final last = episodeLast;
    return last != null && last < n
        ? EpisodeNumbering(last, isFinale: finale)
        : EpisodeNumbering(n, last: last, isFinale: finale);
  }

  /// What to play: the player finds the downloaded file by itself.
  PlaybackRequest get request =>
      PlaybackRequest(item: item, episode: asEpisode);

  Download copyWith({
    DownloadStatus? status,
    DownloadProblem? problem,
    bool clearProblem = false,
    String? problemDetail,
    bool clearProblemDetail = false,
    int? totalBytes,
    bool clearTotalBytes = false,
    int? downloadedBytes,
    bool? pausedByUser,
    bool? startedOver,
    DateTime? updatedAt,
    DateTime? completedAt,
    String? quality,
    String? baseDirectory,
    String? directory,
    String? fileName,
    List<DownloadedSubtitle>? subtitles,
    String? contentUri,
    bool clearContentUri = false,
    String? etag,
    bool clearEtag = false,
    String? md5Checksum,
    bool clearMd5Checksum = false,
    DownloadCheck? checked,
    bool clearChecked = false,
  }) => Download(
    videoId: videoId,
    titleId: titleId,
    title: title,
    season: season,
    episode: episode,
    episodeLast: episodeLast,
    finale: finale,
    posterUrl: posterUrl,
    kind: kind,
    year: year,
    duration: duration,
    quality: quality ?? this.quality,
    baseDirectory: baseDirectory ?? this.baseDirectory,
    directory: directory ?? this.directory,
    fileName: fileName ?? this.fileName,
    subtitles: subtitles ?? this.subtitles,
    totalBytes: clearTotalBytes ? null : (totalBytes ?? this.totalBytes),
    downloadedBytes: downloadedBytes ?? this.downloadedBytes,
    status: status ?? this.status,
    pausedByUser: pausedByUser ?? this.pausedByUser,
    startedOver: startedOver ?? this.startedOver,
    problem: clearProblem ? null : (problem ?? this.problem),
    problemDetail: (clearProblem || clearProblemDetail)
        ? null
        : (problemDetail ?? this.problemDetail),
    addedAt: addedAt,
    updatedAt: updatedAt ?? this.updatedAt,
    completedAt: completedAt ?? this.completedAt,
    contentUri: clearContentUri ? null : (contentUri ?? this.contentUri),
    etag: clearEtag ? null : (etag ?? this.etag),
    md5Checksum: clearMd5Checksum ? null : (md5Checksum ?? this.md5Checksum),
    checked: clearChecked ? null : (checked ?? this.checked),
  );

  @override
  String toString() => 'Download($videoId, $quality, ${status.name})';
}

/// A running download's progress, from the downloader.
class DownloadProgress {
  const DownloadProgress({
    required this.fraction,
    this.expectedBytes,
    this.bytesPerSecond,
    this.timeLeft,
  });

  /// 0–1.
  final double fraction;
  final int? expectedBytes;
  final double? bytesPerSecond;
  final Duration? timeLeft;
}
