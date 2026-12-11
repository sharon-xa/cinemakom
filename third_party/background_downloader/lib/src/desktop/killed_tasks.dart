// Cinemakom (docs/DOWNLOADS.md §13.12, patch F): a download running when the
// app was killed continues from its bytes on the next start.
//
// The engine writes resume data only on a pause or a failure, so a killed
// run left none, and `rescheduleKilledTasks` enqueued it again from 0 (and,
// in ranges, every chunk as well as the parent: each range twice). Since
// patch F a partial file is named after its task ([tempFilenameFor]), so
// here it is found again and its resume data rebuilt:
// - the bytes so far are the file's length (the engine only appends, and
//   F2's check reads the whole file at the end, so a damaged one is caught);
// - the ETag is the task's `If-Match` (F1: every request sends it), so a
//   file that changed on the server is refused (412), never mixed;
// - a download in ranges gets back the chunk list its parent stored when it
//   made them (chunks have no records of their own on desktop), and each
//   chunk its own resume data. Chunks aren't enqueued on their own: the
//   parent resumes them.

import 'dart:convert';
import 'dart:io';

import 'package:logging/logging.dart';
import 'package:path/path.dart' as p;

import '../base_downloader.dart';
import '../chunk.dart';
import '../database.dart';
import '../file_downloader.dart';
import '../models.dart';
import '../task.dart';
import '../utils.dart';
import 'desktop_downloader.dart';
import 'download_isolate.dart';

final _log = Logger('KilledTasks');

/// Of the [killed] tasks, resumes those whose bytes are found and returns
/// the rest, to be enqueued from 0. A chunk is never returned: its parent
/// resumes it, or it's dropped with a parent that's gone.
///
/// Partial files are looked for in [partialDir] (on Android, patch N: the
/// configured temp folder), else in desktop's.
Future<Set<Task>> continueKilled(
  BaseDownloader downloader,
  Set<Task> killed,
  List<TaskRecord> records, {
  String? partialDir,
}) async {
  final rest = <Task>{};
  final dir =
      partialDir ??
      DesktopDownloader.tempFilePath ??
      await defaultPrivateTempDirPath();
  final killedIds = {for (final t in killed) t.taskId};
  for (final task in killed) {
    try {
      if (task.group == BaseDownloader.chunkGroup) {
        final parentId = Chunk.getParentTaskId(task);
        if (!killedIds.contains(parentId)) {
          _log.fine('Chunk ${task.taskId} of a download that is gone: dropped');
          await FileDownloader().database.deleteRecordWithId(task.taskId);
        }
        continue;
      }
      final continued = switch (task) {
        ParallelDownloadTask() => await _continueRanges(downloader, task, dir),
        DownloadTask() => await _continueOne(downloader, task, dir),
        _ => false,
      };
      if (!continued) rest.add(task);
    } catch (e) {
      _log.warning('Could not continue ${task.taskId}: $e');
      rest.add(task);
    }
  }
  if (rest.any((t) => t is ParallelDownloadTask)) {
    // Starting a download in ranges over makes new chunks: the old ones'
    // records would be left running forever
    final over = {
      for (final t in rest)
        if (t is ParallelDownloadTask) t.taskId,
    };
    for (final r in records) {
      if (r.task.group == BaseDownloader.chunkGroup &&
          over.contains(Chunk.getParentTaskId(r.task))) {
        await FileDownloader().database.deleteRecordWithId(r.taskId);
      }
    }
  }
  return rest;
}

/// The value of the task's `If-Match` header, whatever its case.
String? _ifMatch(Task task) => task.headers.entries
    .where((e) => e.key.toLowerCase() == 'if-match')
    .map((e) => e.value)
    .firstOrNull;

/// The partial file of [task], beside the others or (the engine's fallback
/// when that folder can't be written) hidden beside the destination.
Future<File?> _partialFile(DownloadTask task, String dir) async {
  final name = tempFilenameFor(task.taskId);
  for (final path in [
    p.join(dir, name),
    p.join(p.dirname(await task.filePath()), '.$name'),
  ]) {
    final file = File(path);
    if (file.existsSync()) return file;
  }
  return null;
}

/// Resume data for [task] from its partial file, holding at most [maxBytes]
/// (a range's size: a full range would ask for nothing), or null.
Future<ResumeData?> _resumeDataFor(
  DownloadTask task,
  String dir, {
  int? maxBytes,
}) async {
  final eTag = _ifMatch(task);
  if (eTag == null) return null; // the engine's resume would refuse the ETag
  final file = await _partialFile(task, dir);
  if (file == null) return null;
  var length = await file.length();
  if (maxBytes != null && length >= maxBytes) {
    length = maxBytes - 1;
    final raf = await file.open(mode: FileMode.writeOnlyAppend);
    await raf.truncate(length);
    await raf.close();
  }
  if (length <= 0) return null;
  return ResumeData(task, file.path, length, eTag);
}

Future<bool> _continueOne(
  BaseDownloader downloader,
  DownloadTask task,
  String dir,
) async {
  final data = await _resumeDataFor(task, dir);
  if (data == null) return false;
  await downloader.setResumeData(data);
  final resumed = await downloader.resume(task);
  _log.info(
    'Killed task ${task.taskId}: '
    '${resumed ? 'continues from byte ${data.requiredStartByte}' : 'could not resume'}',
  );
  return resumed;
}

/// Whether the range [task] writes into its download's one file (patch O,
/// docs/DOWNLOADS.md §13.24: `inPlaceFile` in its metadata, Android only).
bool _writesInPlace(Task task) {
  try {
    final meta = jsonDecode(task.metaData);
    return meta is Map && (meta['inPlaceFile'] as String? ?? '').isNotEmpty;
  } on Object {
    return false;
  }
}

Future<bool> _continueRanges(
  BaseDownloader downloader,
  ParallelDownloadTask task,
  String dir,
) async {
  // The chunk list the parent stored when it made them (patch F, on
  // Android patch N), or at its last pause or failure. Desktop stores it
  // with -1 for its start byte, Android with 0: either is the list
  final stored = await downloader.getResumeData(task.taskId);
  if (stored == null) return false;
  final List<dynamic> chunks;
  try {
    chunks =
        jsonDecode(stored.data, reviver: Chunk.listReviver) as List<dynamic>;
  } on Object {
    return false;
  }
  if (chunks.isEmpty || chunks.any((c) => c is! Chunk)) return false;
  var saved = 0;
  final resumeData = <ResumeData>[];
  final total = chunks.cast<Chunk>().fold<int>(
    0,
    (sum, c) => sum + c.toByte - c.fromByte + 1,
  );
  // Killed after the join or the rename (docs/DOWNLOADS.md §13.24): the
  // file is whole at its destination, so every range is done and the
  // parent's resume finishes at once. Before, no range file was found and
  // the whole download started over
  final whole = File(await task.filePath());
  final isWhole = whole.existsSync() && await whole.length() == total;
  for (final chunk in chunks.cast<Chunk>()) {
    final size = chunk.toByte - chunk.fromByte + 1;
    if (isWhole) {
      chunk.status = TaskStatus.complete;
      chunk.progress = 1;
      saved += size;
      continue;
    }
    // A range is done once its file is whole beside the destination: the
    // engine writes it there only when the range finished. A range written
    // in place (patch O, §13.24) is done once its marker says all its
    // bytes, or the stored list says so (its bytes never move until the
    // rename, which checks the file's size; a finished range's marker may
    // be gone: the app's cleanup keeps only the unfinished ones)
    final inPlace = _writesInPlace(chunk.task);
    final done = inPlace
        ? await _partialFile(chunk.task, dir)
        : File(await chunk.task.filePath());
    if ((inPlace && chunk.status == TaskStatus.complete) ||
        (done != null && done.existsSync() && await done.length() == size)) {
      chunk.status = TaskStatus.complete;
      chunk.progress = 1;
      saved += size;
      continue;
    }
    chunk.status = TaskStatus.enqueued;
    chunk.progress = 0;
    final data = await _resumeDataFor(chunk.task, dir, maxBytes: size);
    if (data != null) {
      resumeData.add(data);
      chunk.progress = data.requiredStartByte / size;
      saved += data.requiredStartByte;
    } else {
      // No bytes to continue from: the range starts over
      await downloader.removeResumeData(chunk.task.taskId);
    }
  }
  if (!isWhole &&
      !_writesInPlace((chunks.first as Chunk).task) &&
      chunks.every((c) => (c as Chunk).status == TaskStatus.complete)) {
    // Killed while joining them: a resume with nothing to download would
    // wait forever, so the last range is fetched again (written in place,
    // the parent's resume just renames the file)
    final last = chunks.last as Chunk;
    last.status = TaskStatus.enqueued;
    last.progress = 0;
  }
  if (saved == 0) return false; // nothing to keep: start over
  for (final data in resumeData) {
    await downloader.setResumeData(data);
  }
  await downloader.setResumeData(
    ResumeData(task, jsonEncode(chunks), -1, null),
  );
  final resumed = await downloader.resume(task);
  _log.info(
    'Killed task ${task.taskId} in ${chunks.length} ranges: '
    '${resumed ? 'continues with $saved bytes saved' : 'could not resume'}',
  );
  return resumed;
}
