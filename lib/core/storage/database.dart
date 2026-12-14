import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

import 'legacy_files.dart';

part 'database.g.dart';

/// How far each movie or episode was watched (PLAYER.md §7.6). Display
/// metadata only; never stream URLs.
class WatchHistory extends Table {
  /// The movie or episode.
  TextColumn get videoId => text()();

  /// The series (its first episode's ID); null for movies.
  TextColumn get seriesId => text().nullable()();
  IntColumn get season => integer().nullable()();
  IntColumn get episode => integer().nullable()();
  IntColumn get positionMs => integer()();
  IntColumn get durationMs => integer()();
  BoolColumn get finished => boolean()();
  DateTimeColumn get updatedAt => dateTime()();
  TextColumn get titleEn => text().nullable()();
  TextColumn get titleAr => text().nullable()();
  TextColumn get posterUrl => text().nullable()();

  /// `VideoKind.name`.
  TextColumn get kind => text().nullable()();

  @override
  Set<Column> get primaryKey => {videoId};
}

/// Saved titles (the Library's Favorites), with what a poster card shows.
/// The display fields are refreshed from the API (`getVideosByIds`).
@DataClassName('FavoriteRow')
class Favorites extends Table {
  /// The movie, or the series (its first episode's ID).
  TextColumn get titleId => text()();
  TextColumn get titleEn => text().nullable()();
  TextColumn get titleAr => text().nullable()();
  TextColumn get posterUrl => text().nullable()();

  /// `VideoKind.name`.
  TextColumn get kind => text().nullable()();
  IntColumn get year => integer().nullable()();

  /// The first genre, for the card's caption.
  TextColumn get genreEn => text().nullable()();
  TextColumn get genreAr => text().nullable()();
  DateTimeColumn get addedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {titleId};
}

/// Titles removed from Continue watching. A title stays hidden until it is
/// watched again (a history row newer than [hiddenAt]); its history is kept.
@DataClassName('HiddenContinueRow')
class ContinueHidden extends Table {
  /// The movie, or the series.
  TextColumn get titleId => text()();
  DateTimeColumn get hiddenAt => dateTime()();

  @override
  Set<Column> get primaryKey => {titleId};
}

/// A downloaded (or downloading) movie or episode (PLAN.md Phase 6,
/// docs/DOWNLOADS.md §5.3). The file's place is stored the way
/// background_downloader names it: a base directory, a folder in it, and a
/// file name, so it still resolves if the app's folders move.
/// Saved progress (`downloadedBytes`) is persisted here so paused and failed
/// rows never drop to 0; live speed and time left stay in memory.
@DataClassName('DownloadRow')
class Downloads extends Table {
  /// The movie or episode; also the downloader's task ID.
  TextColumn get videoId => text()();

  /// The movie, or the series (its first episode's ID).
  TextColumn get titleId => text()();
  IntColumn get season => integer().nullable()();

  /// The server's `episodeNummer`, and the last number of a double episode.
  IntColumn get episode => integer().nullable()();
  IntColumn get episodeLast => integer().nullable()();
  BoolColumn get finale => boolean().withDefault(const Constant(false))();
  TextColumn get titleEn => text().nullable()();
  TextColumn get titleAr => text().nullable()();
  TextColumn get posterUrl => text().nullable()();

  /// `VideoKind.name`.
  TextColumn get kind => text().nullable()();
  IntColumn get year => integer().nullable()();
  IntColumn get durationMs => integer().nullable()();

  /// The stream's resolution, e.g. "1080p".
  TextColumn get quality => text()();

  /// background_downloader's `BaseDirectory.name`, the folder and the file.
  TextColumn get baseDirectory => text()();
  TextColumn get directory => text()();
  TextColumn get fileName => text()();

  /// The subtitle files beside the video, as JSON:
  /// `[{"lang": "ar", "file": "….ar.srt", "format": "srt"}]`.
  TextColumn get subtitles => text().withDefault(const Constant('[]'))();
  IntColumn get totalBytes => integer().nullable()();

  /// Bytes downloaded so far, persisted at most every 2 s while running and
  /// on every pause, failure or completion.
  IntColumn get downloadedBytes => integer().withDefault(const Constant(0))();

  /// `DownloadStatus.name`.
  TextColumn get status => text()();

  /// Whether the user pressed Pause (vs. paused by connectivity loss).
  BoolColumn get pausedByUser => boolean().withDefault(const Constant(false))();

  /// True after a retry had to restart from 0; cleared on the next progress.
  BoolColumn get startedOver => boolean().withDefault(const Constant(false))();

  /// Why it failed (`DownloadProblem.name`), when it did.
  TextColumn get problem => text().nullable()();

  /// The engine's own error description, for logs and Details. Never parsed.
  TextColumn get problemDetail => text().nullable()();
  DateTimeColumn get addedAt => dateTime()();
  DateTimeColumn get updatedAt => dateTime().nullable()();
  DateTimeColumn get completedAt => dateTime().nullable()();

  /// MediaStore content URI on Android, if finishing used MediaStore.
  TextColumn get contentUri => text().nullable()();

  /// The file's ETag (quotes included) when its download started: every
  /// request sends it as `If-Match`, so a file that changed on the server is
  /// never glued to the old one (docs/DOWNLOADS.md §13.2 rule 13).
  TextColumn get etag => text().nullable()();

  /// `x-amz-meta-md5chksum` (the whole file's MD5, base64), when the CDN
  /// sent it: one of the checksums a finished file is checked against
  /// (docs/DOWNLOADS.md §13.2 rule 12).
  TextColumn get md5Checksum => text().nullable()();

  /// What checking the finished file found: `verified` or `unverifiable`
  /// (`DownloadCheck`); `null` for files finished before checks existed.
  TextColumn get checked => text().nullable()();

  @override
  Set<Column> get primaryKey => {videoId};
}

/// The app's database: watch history, favorites, titles hidden from
/// Continue watching, and downloads.
@DriftDatabase(tables: [WatchHistory, Favorites, ContinueHidden, Downloads])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(
        executor ??
            driftDatabase(
              name: 'cinemakom',
              // The data folder on desktop, not drift's default Documents
              // (docs/PACKAGING.md §2); Android unchanged.
              native: const DriftNativeOptions(
                databaseDirectory: appDatabaseDirectory,
              ),
            ),
      );

  /// 1: watch history (Phase 4). 2: favorites and hidden Continue titles.
  /// 3: downloads. 4: downloads reliability fields (DOWNLOADS.md §5.3).
  /// 5: the download's ETag (DOWNLOADS.md §13, F1).
  @override
  int get schemaVersion => 6;

  /// Adds [column] to the downloads table, unless it's there already. An
  /// older version of the app opens a newer database and marks it with its
  /// own version, but the newer columns stay. Without this check the next
  /// update would add them twice, fail, and never open the library.
  Future<void> _addToDownloads(Migrator m, GeneratedColumn column) async {
    final there = await customSelect(
      "SELECT 1 FROM pragma_table_info('downloads') WHERE name = ?",
      variables: [Variable.withString(column.name)],
    ).get();
    if (there.isEmpty) await m.addColumn(downloads, column);
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(favorites);
        await m.createTable(continueHidden);
      }
      if (from < 3) await m.createTable(downloads);
      if (from < 4 && from >= 3) {
        await _addToDownloads(m, downloads.downloadedBytes);
        await _addToDownloads(m, downloads.pausedByUser);
        await _addToDownloads(m, downloads.startedOver);
        await _addToDownloads(m, downloads.problemDetail);
        await _addToDownloads(m, downloads.updatedAt);
        await _addToDownloads(m, downloads.contentUri);
      }
      if (from < 5 && from >= 3) await _addToDownloads(m, downloads.etag);
      if (from < 6 && from >= 3) {
        await _addToDownloads(m, downloads.md5Checksum);
        await _addToDownloads(m, downloads.checked);
      }
    },
  );
}
