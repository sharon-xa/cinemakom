import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:collection/collection.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import '../chunk.dart';
import '../exceptions.dart';
import '../models.dart';
import '../task.dart';
import '../utils.dart';
import 'busy_file.dart';
import 'desktop_downloader.dart';
import 'download_isolate.dart';
import 'hidden_file.dart';
import 'isolate.dart';

/// A [ParallelDownloadTask] pings the server to get the content-length of the
/// download, then creates a list of [Chunk]s, each representing a portion
/// of the download.  Each chunk-task has its group set to 'chunk' and
/// has the taskId of the parent [ParallelDownloadTask] in its
/// [Task.metaData] field.
/// The isolate sends 'enqueue' messages back to the [DesktopDownloader] to
/// start each chunk-task, just like any other download task.
/// Messages with group 'chunk' are intercepted in the [DesktopDownloader],
/// where the sendPort for the isolate running the parent task is
/// looked up, and the update is sent to the isolate via that sendPort.
/// In the isolate, the update is processed and the new status/progress
/// of the [ParallelDownloadTask] is determined. If the status/progress has
/// changed, an update is sent and the status is processed (e.g., a complete
/// status triggers the piecing together of the downloaded file from
/// its chunk pieces).
///
/// Similarly, pause and cancel commands are sent to all chunk tasks before
/// updating the status of the parent [ParallelDownloadTask]

late ParallelDownloadTask parentTask;
var chunks = <Chunk>[]; // chunks associated with this download
var lastTaskStatus = TaskStatus.running;
Completer<TaskStatusUpdate> parallelTaskStatusUpdateCompleter = Completer();
var parallelDownloadContentLength = -1;

/// Execute the parallel download task
///
/// Sends updates via the [sendPort] and can be commanded to cancel/pause via
/// the [messagesToIsolate] queue.
///
/// If [isResume] is false, we create [Chunk]s and enqueue each of its tasks
/// by sending a message to the [DesktopDownloader], then wait for the
/// completion of [parallelTaskStatusUpdateCompleter]
///
/// If [isResume] is true, [resumeData] contains the json encoded [chunks] list,
/// and the associated chunk [DownloadTask] tasks will be started by the
/// [DesktopDownloader], so we just wait for completion of
/// [parallelTaskStatusUpdateCompleter]
///
/// Incoming messages from the [DesktopDownloader] are received in the
/// [listenToIncomingMessages] function
Future<void> doParallelDownloadTask(
  ParallelDownloadTask task,
  ResumeData? resumeData,
  bool isResume,
  Duration requestTimeout,
  SendPort sendPort,
) async {
  parentTask = task;
  if (isCanceled) {
    await processStatusUpdateInIsolate(task, TaskStatus.canceled, sendPort);
    return;
  }
  if (!isResume) {
    try {
      // start the download by creating [Chunk]s and enqueuing chunk tasks
      // Cinemakom (docs/DOWNLOADS.md §13.10 patch 1): the CDN refuses HEAD
      // (403) and never sends Accept-Ranges, so ask for one byte by GET,
      // with the task's headers (If-Match too), and read its headers.
      final probe = http.Request('GET', Uri.parse(task.url))
        ..headers.addAll(task.headers)
        ..headers['Range'] = 'bytes=0-0';
      final streamed = await DesktopDownloader.httpClientForUrl(task.url)
          .send(probe)
          .timeout(requestTimeout);
      final response = await http.Response.fromStream(streamed)
          .timeout(requestTimeout);
      if (isCanceled) {
        await processStatusUpdateInIsolate(task, TaskStatus.canceled, sendPort);
        return;
      }
      responseHeaders = response.headers;
      responseStatusCode = response.statusCode;
      if ([200, 201, 202, 203, 204, 205, 206].contains(response.statusCode)) {
        // get suggested filename if needed, and change task and parentTask
        if (!task.hasFilename) {
          task = (await taskWithSuggestedFilename(
            task,
            response.headers,
            true,
          )) as ParallelDownloadTask;
          parentTask = task;
          log.finest(
            'Suggested filename for taskId ${task.taskId}: ${task.filename}',
          );
        }
        extractContentType(response.headers);
        chunks = createChunks(task, response.headers);
        // Cinemakom (docs/DOWNLOADS.md §13.12, patch F): the chunk list is
        // the parent's resume data from the start, so the next start finds
        // the chunks of a download killed while running (chunks have no
        // records of their own on desktop); a pause or a failure replaces it
        sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
        // Cinemakom (patch X, docs/DOWNLOADS.md §13.33): a Pause that came
        // before the server's answer: the ranges are saved, none starts.
        if (isPaused) {
          await processStatusUpdateInIsolate(task, TaskStatus.paused, sendPort);
          return;
        }
        for (final chunk in chunks) {
          // Ask main isolate to enqueue the child task. Updates related to the child
          // will be sent to this isolate (the child's metaData contains the parent taskId).
          sendPort.send(('enqueueChild', chunk.task));
        }
        // wait for all chunk tasks to complete
        final statusUpdate = await parallelTaskStatusUpdateCompleter.future;
        await processStatusUpdateInIsolate(task, statusUpdate.status, sendPort);
      } else {
        log.fine(
          'TaskId ${task.taskId}: Invalid server response code ${response.statusCode}',
        );
        // not an OK response
        responseBody = response.body;
        if (response.statusCode == 404) {
          await processStatusUpdateInIsolate(
            task,
            TaskStatus.notFound,
            sendPort,
          );
        } else {
          taskException = TaskHttpException(
            responseBody?.isNotEmpty == true
                ? responseBody!
                : response.reasonPhrase ?? 'Invalid HTTP Request',
            response.statusCode,
          );
          await processStatusUpdateInIsolate(task, TaskStatus.failed, sendPort);
        }
      }
    } catch (e) {
      if (isPaused && chunks.isEmpty) {
        // Cinemakom (patch X): paused while asking, and no answer came: there
        // is nothing to save, so its Resume starts it.
        await processStatusUpdateInIsolate(task, TaskStatus.paused, sendPort);
        return;
      }
      logError(task, e.toString());
      setTaskError(e);
      await processStatusUpdateInIsolate(task, TaskStatus.failed, sendPort);
    }
  } else {
    // resume: reconstruct [chunks], resume unfinished chunks, and wait for completion
    chunks = List.from(
      jsonDecode(resumeData!.data, reviver: Chunk.listReviver),
    );
    // Cinemakom (§13.12): a chunk saved as failed, paused or running is
    // running again, or the first update after the resume would find the
    // old failure and fail the whole download.
    for (final chunk in chunks) {
      if (chunk.status != TaskStatus.complete) {
        chunk.status = TaskStatus.enqueued;
      }
    }
    await _recheckRanges(); // Cinemakom (patch AL)
    // Cinemakom (patch AJ, docs/DOWNLOADS.md §13.53): starting this run took
    // the list from the storage, so it's stored again, as a first start does
    // (patch F). Before, an app killed after any resume found no list at the
    // next start, and the download started over
    sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
    parallelDownloadContentLength = chunks.fold(
      0,
      (previousValue, chunk) =>
          previousValue + chunk.toByte - chunk.fromByte + 1,
    );
    if (chunks.every((chunk) => chunk.status == TaskStatus.complete)) {
      final result = await stitchChunks();
      _completeParallelTask(
        TaskStatusUpdate(
          task,
          result,
          null,
          responseBody,
          responseHeaders,
          responseStatusCode,
        ),
      );
    } else if (isPaused) {
      // Cinemakom (patch X): paused before its ranges resumed
      pauseParallelDownloadTask(task, sendPort);
    } else {
      for (final chunk in chunks) {
        if (chunk.status != TaskStatus.complete) {
          sendPort.send(('resumeChild', chunk));
        }
      }
    }
    final statusUpdate = await parallelTaskStatusUpdateCompleter.future;
    await processStatusUpdateInIsolate(task, statusUpdate.status, sendPort);
  }
}

/// Process incoming [update] for a chunk, within the [ParallelDownloadTask]
/// represented by [task]
Future<void> chunkStatusUpdate(
  Task task,
  TaskStatusUpdate update,
  SendPort sendPort,
) async {
  final chunkTask = update.task;
  // Cinemakom (patch AE, docs/DOWNLOADS.md §13.46): every try again for a
  // chunk that moved on since it last failed
  if (update.status == TaskStatus.failed) {
    final chunk = chunks.firstWhereOrNull((c) => c.task == chunkTask);
    if (chunk != null) {
      chunkTask.retriesRemaining = retriesAfterProgress(
        chunkTask,
        chunk.progress,
        chunk.progressAtFailure,
      );
      chunk.progressAtFailure = chunk.progress;
    }
  }
  // Cinemakom (docs/DOWNLOADS.md §13.12): no retries for an answer a retry
  // can't change (F1's rule, for chunks too: their retries are here).
  if (update.status == TaskStatus.failed && retryCantChange(update.exception)) {
    chunkTask.retriesRemaining = 0;
  }
  // first check for fail -> retry
  if (update.status == TaskStatus.failed && chunkTask.retriesRemaining > 0) {
    chunkTask.decreaseRetriesRemaining();
    final waitTime = Duration(
      seconds: 2 << min(chunkTask.retries - chunkTask.retriesRemaining - 1, 8),
    );
    log.finer(
      'Chunk task with taskId ${chunkTask.taskId} failed, waiting ${waitTime.inSeconds}'
      ' seconds before retrying. ${chunkTask.retriesRemaining}'
      ' retries remaining',
    );
    Future.delayed(waitTime, () async {
      // Cinemakom (docs/DOWNLOADS.md §13.12): from its bytes, as a single
      // download's retry does (before, the chunk was enqueued again and
      // started its range over), and not once the download has stopped.
      if (parallelTaskStatusUpdateCompleter.isCompleted) return;
      sendPort.send(('retryChild', chunkTask));
    });
  } else {
    // no retry
    // Cinemakom (patch K, docs/DOWNLOADS.md §13.17): a finished chunk counts
    // as all its bytes, and the parent says so at once: its own last
    // progress (below 1, throttled) left the bar short of 100% until the
    // join was done
    if (update.status == TaskStatus.complete) {
      final chunk = chunks.firstWhereOrNull((c) => c.task == chunkTask);
      if (chunk != null && chunk.progress < 1) {
        chunk.progress = 1;
        final parentProgress = parentTaskProgress();
        processProgressUpdateInIsolate(
          task,
          parentProgress,
          sendPort,
          parallelDownloadContentLength,
        );
        lastProgressUpdate = parentProgress;
      }
    }
    final newStatusUpdate = updateChunkStatus(update);
    switch (newStatusUpdate) {
      case TaskStatus.complete:
        // Cinemakom (patch AL): every range is here, so a try again after a
        // join that failed only joins them
        sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
        final result = await stitchChunks();
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            result,
            null,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      case TaskStatus.failed:
        taskException = update.exception;
        responseBody = update.responseBody;
        // Cinemakom (§13.12): the others pause and the parent keeps the
        // chunk list as its resume data, so a Retry continues every chunk
        // from its bytes (the failed one from its own resume data), as a
        // single download does; before, every chunk was canceled and its
        // bytes deleted.
        pauseAllChunkTasks(sendPort);
        sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            TaskStatus.failed,
            taskException,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      case TaskStatus.notFound:
        responseBody = update.responseBody;
        cancelAllChunkTasks(sendPort);
        _completeParallelTask(
          TaskStatusUpdate(
            task,
            TaskStatus.notFound,
            null,
            responseBody,
            responseHeaders,
            responseStatusCode,
          ),
        );

      default:
        // ignore all other status updates, including null
        break;
    }
  }
}

/// Update the status for this chunk, and return the status for the parent task
/// as derived from the sum of the child tasks, or null if undefined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// status updates for the [chunkGroup]. Not all regular statuses are passed on
TaskStatus? updateChunkStatus(TaskStatusUpdate update) {
  final chunk = chunks.firstWhereOrNull((chunk) => chunk.task == update.task);
  if (chunk == null) {
    return null; // chunk is not part of this parent task
  }
  chunk.status = update.status;
  final newStatusUpdate = parentTaskStatus();
  if ((newStatusUpdate != null && newStatusUpdate != lastTaskStatus)) {
    lastTaskStatus = newStatusUpdate;
    return newStatusUpdate;
  }
  return null;
}

/// Returns the [TaskStatus] for the parent of this chunk, as derived from
/// the 'sum' of the child tasks, or null if undetermined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// status updates for the [chunkGroup]
TaskStatus? parentTaskStatus() {
  final failed = chunks.firstWhereOrNull(
    (chunk) => chunk.status == TaskStatus.failed,
  );
  if (failed != null) {
    return TaskStatus.failed;
  }
  final notFound = chunks.firstWhereOrNull(
    (chunk) => chunk.status == TaskStatus.notFound,
  );
  if (notFound != null) {
    return TaskStatus.notFound;
  }
  final allComplete = chunks.every(
    (chunk) => chunk.status == TaskStatus.complete,
  );
  if (allComplete) {
    return TaskStatus.complete;
  }
  return null;
}

/// Process incoming [update] for a chunk, within the [ParallelDownloadTask]
/// represented by [task]
void chunkProgressUpdate(
  Task task,
  TaskProgressUpdate update,
  SendPort sendPort,
) {
  // update of child task of a [ParallelDownloadTask], only for regular
  // progress updates
  final now = DateTime.now();
  if (update.progress > 0 && update.progress < 1) {
    final parentProgressUpdate = updateChunkProgress(update);
    if (parentProgressUpdate != null &&
        shouldSendProgressUpdate(parentProgressUpdate, now)) {
      processProgressUpdateInIsolate(
        task,
        parentProgressUpdate,
        sendPort,
        parallelDownloadContentLength,
      );
      lastProgressUpdate = parentProgressUpdate;
      nextProgressUpdateTime = now.add(const Duration(milliseconds: 500));
    }
  }
}

/// Update the progress for this chunk, and return the progress for the parent
/// task as derived from the sum of the child tasks, or null if undefined
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// progress updates for the [chunkGroup].
/// Only true progress updates (in range 0-1) are passed on to this method
double? updateChunkProgress(TaskProgressUpdate update) {
  final chunk = chunks.firstWhereOrNull((chunk) => chunk.task == update.task);
  if (chunk == null) {
    return null; // chunk is not part of this parent task
  }
  chunk.progress = update.progress;
  return parentTaskProgress();
}

/// Returns the progress for the parent of this chunk, as derived
/// from the 'sum' of the child tasks
///
/// The updates are received from the [DeskTopDownloader], which intercepts
/// progress updates for the [chunkGroup].
/// Only true progress updates (in range 0-1) are passed on to this method.
/// Cinemakom (patch AA, docs/DOWNLOADS.md §13.38): each chunk counts by its
/// size, not all the same
double parentTaskProgress() {
  var total = 0;
  var done = 0.0;
  for (final chunk in chunks) {
    final size = chunk.toByte - chunk.fromByte + 1;
    total += size;
    done += size * chunk.progress;
  }
  return total <= 0 ? 0 : done / total;
}

void _completeParallelTask(TaskStatusUpdate update) {
  if (!parallelTaskStatusUpdateCompleter.isCompleted) {
    lastTaskStatus = update.status;
    parallelTaskStatusUpdateCompleter.complete(update);
  }
}

/// Cancel this [ParallelDownloadTask]
void cancelParallelDownloadTask(ParallelDownloadTask task, SendPort sendPort) {
  cancelAllChunkTasks(sendPort);
  _completeParallelTask(TaskStatusUpdate(task, TaskStatus.canceled));
}

/// Cancel the tasks associated with each chunk
///
/// Accomplished by sending list of taskIds to cancel to the
/// [DesktopDownloader]
void cancelAllChunkTasks(SendPort sendPort) {
  sendPort.send((
    'cancelTasksWithId',
    chunks.map((e) => e.task.taskId).toList(),
  ));
}

/// Pause this [ParallelDownloadTask]
///
/// Because each [Chunk] is a [DownloadTask], each is paused
/// and generates its own [ResumeData].
/// [ResumeData] for a [ParallelDownloadTask] is the list of [Chunk]s,
/// including their status and progress, json encoded.
/// To resume, we need to recreate the list of [Chunk]s and pass this with
/// the resumed [ParallelDownloadTask], then resume each of the
/// [DownloadTask]s. This is done in [DesktopDownloader.resume]
///
/// Cinemakom (patch W, docs/DOWNLOADS.md §13.32): with every chunk complete
/// the join is running, and says how the download ended; before, "paused"
/// could win with the file whole.
///
/// Cinemakom (patch X, §13.33): with no chunks yet (the server hasn't
/// answered) the run pauses itself once it has them; before, an empty list
/// was saved, and the download could never continue.
void pauseParallelDownloadTask(ParallelDownloadTask task, SendPort sendPort) {
  if (chunks.isEmpty) return;
  if (chunks.every((chunk) => chunk.status == TaskStatus.complete)) return;
  pauseAllChunkTasks(sendPort);
  sendPort.send(('resumeData', jsonEncode(chunks), -1, null));
  _completeParallelTask(TaskStatusUpdate(task, TaskStatus.paused));
}

/// Pause the tasks associated with each chunk
///
/// Accomplished by sending list of tasks to pause to the
/// [DesktopDownloader]
void pauseAllChunkTasks(SendPort sendPort) {
  sendPort.send(('pauseTasks', chunks.map((e) => e.task).toList()));
}

/// Stitch all chunks together into one file, per the [parentTask]
///
/// Cinemakom (docs/DOWNLOADS.md §13.10 patch 3): the chunks are beside the
/// destination, so the first is the file: the others are appended to it,
/// each deleted once appended, and it's renamed into place. Finishing needs
/// the file's size plus one chunk, never twice the file.
///
/// Cinemakom (patch AI, docs/DOWNLOADS.md §13.50): a file another program
/// has open for a moment (Windows) is waited for. Before, it failed the join,
/// which deletes every range: the whole download was lost at its last step.
///
/// Cinemakom (patch AL, docs/DOWNLOADS.md §13.56): a join that fails (the
/// disk is full) deletes nothing, and the next one goes on where it stopped:
/// the first file's length says which ranges it holds already.
Future<TaskStatus> stitchChunks() async {
  IOSink? outStream;
  try {
    final destPath = await parentTask.filePath();
    await verifyTaskDestinationPath(parentTask, destPath);
    await Directory(p.dirname(destPath)).create(recursive: true);
    final sorted = chunks.sorted((a, b) => a.fromByte - b.fromByte);
    final first = File(await sorted.first.task.filePath());
    // Cinemakom (docs/DOWNLOADS.md §13.24): joined already by a run killed
    // before it could say so (the killed task's continue resumes it with
    // every range done): no range file left, the file whole
    final total = chunks.fold<int>(
      0,
      (sum, c) => sum + c.toByte - c.fromByte + 1,
    );
    final done = File(destPath);
    if (await done.exists() && await done.length() == total) {
      var left = false;
      for (final chunk in chunks) {
        if (await File(await chunk.task.filePath()).exists()) left = true;
      }
      if (!left) return TaskStatus.complete;
    }
    if (!await first.exists()) {
      throw const FileSystemException('Missing chunk file');
    }
    final (:bytes, :ranges) = _joined(sorted, await first.length());
    if (ranges == 0) {
      throw const FileSystemException('Incomplete chunk file');
    }
    // Writable now: the stream below can't be opened again once it failed.
    // What a failed join wrote of its last range goes
    await whileBusy(() async {
      final raf = await first.open(mode: FileMode.append);
      try {
        await raf.truncate(bytes);
      } finally {
        await raf.close();
      }
    });
    outStream = first.openWrite(mode: FileMode.append);
    final held = <File>[];
    for (final (i, chunk) in sorted.indexed.skip(1)) {
      final inFile = File(await chunk.task.filePath());
      if (i < ranges) {
        held.add(inFile); // in already; gone, unless it was busy then
        continue;
      }
      if (!await inFile.exists()) {
        throw const FileSystemException('Missing chunk file');
      }
      await whileBusy(() async => (await inFile.open()).close());
      await outStream.addStream(inFile.openRead());
      await outStream.flush();
      try {
        await whileBusy(inFile.delete, limit: const Duration(seconds: 2));
      } on FileSystemException {
        held.add(inFile); // its bytes are in: never a reason to fail
      }
    }
    await outStream.close();
    outStream = null;
    final outFile = File(destPath);
    if (await outFile.exists()) {
      await whileBusy(outFile.delete);
    }
    // Cinemakom (patch AH, docs/DOWNLOADS.md §13.49): shown before it has
    // its name, so an app killed here can't leave the user's video hidden.
    // The rename keeps the attribute, so if it couldn't be shown, again
    if (!setHiddenOnWindows(first.path, false)) {
      log.warning('Could not show ${first.path}');
    }
    try {
      await whileBusy(() => first.rename(destPath));
    } on FileSystemException catch (e) {
      // Open for longer than that, but still readable: a copy finishes
      log.warning('Could not rename ${first.path} ($e): copying it');
      await first.copy(destPath);
      held.add(first);
    }
    setHiddenOnWindows(destPath, false);
    for (final file in held) {
      if (!file.existsSync()) continue;
      try {
        await whileBusy(file.delete, limit: const Duration(seconds: 2));
      } on FileSystemException {
        // The app's cleanup removes a range file no download owns
      }
    }
  } catch (e) {
    logError(parentTask, e.toString());
    setTaskError(e);
    return TaskStatus.failed;
  } finally {
    try {
      await outStream?.close();
    } on Object {
      // It says again what failed above
    }
  }
  return TaskStatus.complete;
}

/// Cinemakom (patch AL): how many of the [sorted] ranges the joined file
/// holds from its start, going by its [length] (the join only appends), and
/// how many bytes those are. 0 when not even the first is whole.
({int bytes, int ranges}) _joined(List<Chunk> sorted, int length) {
  var bytes = 0;
  for (final (i, chunk) in sorted.indexed) {
    final size = chunk.toByte - chunk.fromByte + 1;
    if (bytes + size > length) return (bytes: bytes, ranges: i);
    bytes += size;
  }
  return (bytes: bytes, ranges: sorted.length);
}

/// Cinemakom (patch AL): a range the list calls complete but whose file is
/// gone or short is downloaded again; without it the join would fail at
/// every try.
Future<void> _recheckRanges() async {
  Future<int> lengthOf(String path) async {
    final file = File(path);
    return await file.exists() ? await file.length() : -1;
  }

  final sorted = chunks.sorted((a, b) => a.fromByte - b.fromByte);
  if (sorted.isEmpty) return;
  final total = sorted.last.toByte + 1;
  if (await lengthOf(await parentTask.filePath()) == total) return;
  final (bytes: _, :ranges) = _joined(
    sorted,
    await lengthOf(await sorted.first.task.filePath()),
  );
  for (final chunk in sorted.skip(ranges)) {
    if (chunk.status != TaskStatus.complete) continue;
    final size = chunk.toByte - chunk.fromByte + 1;
    if (await lengthOf(await chunk.task.filePath()) == size) continue;
    chunk.status = TaskStatus.enqueued;
    chunk.progress = 0;
  }
}

/// Returns a list of chunk information for this task, and sets
/// [parallelDownloadContentLength] to the total length of the download
///
/// Throws a StateError if any information is missing, which should lead
/// to a failure of the [ParallelDownloadTask]
List<Chunk> createChunks(
  ParallelDownloadTask task,
  Map<String, String> headers,
) {
  final requestedChunks = task.urls.length * task.chunks;
  if (requestedChunks <= 0) {
    throw StateError('Number of chunks must be greater than 0');
  }
  // Cinemakom (§13.10 patch 1): the probe asked for one byte, so the size is
  // the Content-Range total, and a 206 with it means ranges work.
  final contentRange = RegExp(r'bytes \d+-\d+/(\d+)')
      .firstMatch(headers['content-range'] ?? '');
  final int contentLength;
  try {
    contentLength = contentRange != null
        ? int.parse(contentRange.group(1)!)
        : getContentLength(headers, task);
  } on StateError {
    throw StateError(
      'Server does not provide content length - cannot chunk download. '
      'If you know the length, set Range or Known-Content-Length header',
    );
  }
  if (contentLength <= 0) {
    throw StateError(
      'Server does not provide content length - cannot chunk download. '
      'If you know the length, set Range or Known-Content-Length header',
    );
  }
  parallelDownloadContentLength = contentLength;
  final acceptsRanges =
      contentRange != null ||
      headers.entries.any(
        (element) =>
            element.key.toLowerCase() == 'accept-ranges' &&
            element.value.toLowerCase() == 'bytes',
      );
  if (!acceptsRanges) {
    throw StateError('Server does not accept ranges - cannot chunk download');
  }
  final actualChunks = min(requestedChunks, contentLength);
  final baseSize = contentLength ~/ actualChunks;
  final remainder = contentLength % actualChunks;
  var offset = 0;
  return [
    for (var i = 0; i < actualChunks; i++)
      () {
        final size = baseSize + (i < remainder ? 1 : 0);
        final from = offset;
        final to = offset + size - 1;
        offset += size;
        return Chunk(
          parentTask: task,
          url: task.urls[i % task.urls.length],
          // Cinemakom (§13.10 patch 3): beside the destination, hidden.
          // Patch J (docs/DOWNLOADS.md §13.16): ending in the video's own
          // extension, the same name as on Android, which refuses any other
          // in Movies/.
          filename: '.${task.filename}.$i.chunk${p.extension(task.filename)}',
          fromByte: from,
          toByte: to,
        );
      }(),
  ];
}
