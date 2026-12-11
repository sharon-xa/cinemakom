package com.bbflight.background_downloader

import android.util.Log
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.InternalSerializationApi
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json
import kotlinx.serialization.encodeToString
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.HttpURLConnection
import kotlin.math.min

class ParallelDownloadTaskRunner(context: TaskJobContext) : TaskRunner(context) {

    private var parallelDownloadContentLength = -1L
    private var chunks: List<Chunk> = mutableListOf()
    private var chunksJsonString = ""
    private var parallelTaskStatusUpdateCompleter = CompletableDeferred<TaskStatus>()
    private var lastTaskStatus = TaskStatus.enqueued
    private val stateMutex = Mutex()

    /** Cinemakom (patch N): the ids of this run's chunks, see [ownsChunk] */
    @Volatile
    private var chunkTaskIds: Set<String> = emptySet()

    companion object {
        /**
         * Cinemakom (patch N, docs/DOWNLOADS.md §13.22): whether a run of the
         * [chunkTask] belongs to a parent run in this process that knows it
         *
         * WorkManager runs a chunk's work again by itself: after the app was
         * force-stopped, killed, or the device restarted, and after it stopped
         * the work. A parent that isn't running, or a parent run that made other
         * chunks, would never hear from it, and its parent's resume runs the same
         * chunk too: two copies on one file
         */
        fun ownsChunk(chunkTask: Task): Boolean {
            val parentId = try {
                bdJson.decodeFromString<ChunkTaskMetaData>(chunkTask.metaData).parentTaskId
            } catch (_: Exception) {
                return false
            }
            val parent = BDPlugin.parallelDownloadTaskWorkers[parentId] ?: return false
            return chunkTask.taskId in parent.chunkTaskIds
        }
    }

    override fun determineIfResume(): Boolean {
        chunksJsonString = context.getInputString(keyResumeDataData) ?: ""
        if (chunksJsonString.isNotEmpty()) {
            chunkTaskIds = try {
                bdJson.decodeFromString<List<Chunk>>(chunksJsonString).map { it.task.taskId }.toSet()
            } catch (_: Exception) {
                emptySet()
            }
        }
        return chunksJsonString.isNotEmpty()
    }

    override suspend fun connectAndProcess(connection: HttpURLConnection): TaskStatus {
        // Register this runner with BDPlugin so it can receive chunk updates
        BDPlugin.parallelDownloadTaskWorkers[task.taskId] = this 
        
        canRunInForeground = true
        runInForeground = notificationConfig?.running != null
        // Cinemakom (docs/DOWNLOADS.md §13.10 patch 1): the CDN refuses HEAD
        // (403) and never sends Accept-Ranges: ask for one byte by GET, with
        // the task's headers (If-Match too), and read its headers
        connection.requestMethod = "GET"
        connection.setRequestProperty("Range", "bytes=0-0")
        val result = super.connectAndProcess(connection)
        BDPlugin.parallelDownloadTaskWorkers.remove(task.taskId)
        return result
    }

    override suspend fun process(
        connection: HttpURLConnection,
    ): TaskStatus {
        return withContext(Dispatchers.Default) {
            var enqueueJob: Job? = null
            var testerJob: Job? = null
            try {
                enqueueJob = launch {
                    if (!isResume) {
                        // start the download by creating [Chunk]s and enqueuing chunk tasks
                        if (connection.responseCode in listOf(200, 201, 202, 203, 204, 205, 206)) {
                            // if no filename is set, get from headers or url, update task
                            if (!task.hasFilename()) {
                                task = task.withSuggestedFilenameFromResponseHeaders(
                                    context.appContext,
                                    connection.headerFields,
                                    unique = true
                                )
                                Log.d(
                                    TAG,
                                    "Suggested filename for taskId ${task.taskId}: ${task.filename}"
                                )
                            }
                            extractResponseHeaders(connection.headerFields)
                            responseStatusCode = connection.responseCode
                            extractContentType(connection.headerFields)
                            val createdChunks = stateMutex.withLock {
                                createChunks(task, connection.headerFields).also {
                                    chunks = it
                                    chunkTaskIds = it.map { chunk -> chunk.task.taskId }.toSet()
                                }
                            }
                            // Cinemakom (patch O, §13.24): a start from 0 writes a
                            // new shared file: one left by an earlier attempt (a
                            // file changed on the server, a start over) would keep
                            // its old length
                            createdChunks.firstOrNull()?.let { first ->
                                val name = inPlaceFileOf(first)
                                if (name.isNotEmpty()) {
                                    withContext(Dispatchers.IO) {
                                        val dir = File(first.task.filePath(context.appContext)).parentFile
                                        File(dir, name).delete()
                                        // and the part MD5s of an earlier attempt (patch P)
                                        for (temp in InPlaceTarget.markerDirs(context.appContext)) {
                                            InPlaceTarget.partsDir(temp, task.taskId).deleteRecursively()
                                            InPlaceTarget.partsFile(temp, task.taskId).delete()
                                        }
                                    }
                                }
                            }
                            // Cinemakom (patch N, docs/DOWNLOADS.md §13.22): the chunk
                            // list is the parent's resume data from the start, as on
                            // desktop (patch F), so the next start finds the chunks of
                            // a download killed while running; a pause, a failure or a
                            // stop replaces it
                            postOnBackgroundChannel(
                                "resumeData",
                                task,
                                bdJson.encodeToString<List<Chunk>>(createdChunks)
                            )
                            for (chunk in createdChunks) {
                                // Ask Dart side to enqueue the child task. Updates related to the child
                                // will be sent to this (parent) task (the child's metaData is the parent taskId).
                                postOnBackgroundChannel(
                                    "enqueueChild",
                                    task,
                                    bdJson.encodeToString<Task>(chunk.task),
                                    onFail =
                                    {
                                        // failed to enqueue child
                                        cancelAllChunkTasks()
                                        Log.i(
                                            TAG,
                                            "Failed to enqueue chunk task with id ${chunk.task.taskId}"
                                        )
                                        taskException = TaskException(
                                            ExceptionType.general,
                                            description = "Failed to enqueue chunk task with id ${chunk.task.taskId}"
                                        )
                                        parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                                    })
                            }
                        } else {
                            // HTTP response code not OK
                            Log.i(
                                TAG,
                                "Response code ${connection.responseCode} for taskId ${task.taskId}"
                            )
                            val errorContent = responseErrorContent(connection)
                            taskException = TaskException(
                                ExceptionType.httpResponse,
                                httpResponseCode = connection.responseCode,
                                description = if (errorContent?.isNotEmpty() == true) errorContent else connection.responseMessage
                            )
                            if (connection.responseCode == 404) {
                                responseBody = errorContent
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.notFound)
                            } else {
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            }
                        }
                    } else {
                        // resume: reconstruct [chunks] and wait for all chunk tasks to complete.
                        // The Dart side will resume each chunk task, so we just wait for the
                        // completer to complete
                        val decoded = bdJson.decodeFromString<List<Chunk>>(chunksJsonString)
                        // Cinemakom (docs/DOWNLOADS.md §13.12): a chunk saved as failed,
                        // paused or running is running again, or the first update after
                        // the resume would find the old failure and fail the download
                        decoded.forEach {
                            if (it.status != TaskStatus.complete) it.status = TaskStatus.enqueued
                        }
                        stateMutex.withLock {
                            chunks = decoded
                            parallelDownloadContentLength = decoded.fold(0L) { acc, chunk ->
                                acc + chunk.toByte - chunk.fromByte + 1
                            }
                        }
                        // Cinemakom (patch O, §13.24): every range done, the run
                        // stopped while finishing (the system stops it when the
                        // app leaves the screen): no chunk runs to say so, so it
                        // finishes now (desktop does too). Before, it waited
                        // forever at 100%
                        if (decoded.all { it.status == TaskStatus.complete }) {
                            Log.i(TAG, "Task ${task.taskId}: every range done, finishing")
                            parallelTaskStatusUpdateCompleter.complete(stitchChunks())
                        }
                    }
                }
                testerJob = launch {
                    while (isActive) {
                        // check if task is stopped (canceled), paused or timed out
                        if (context.isTaskStopped) {
                            withContext(NonCancellable) {
                                if (isTaskCanceled()) {
                                    cancelAllChunkTasks()
                                } else {
                                    keepChunksAfterStop()
                                }
                                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                            }
                            break
                        }
                        // 'pause' is signalled by adding the taskId to a static list
                        if (BDPlugin.pausedTaskIds.remove(task.taskId)) {
                            pauseAllChunkTasks()
                            awaitChunksStopped()
                            val chunksSnapshot = stateMutex.withLock { chunks.toList() }
                            postOnBackgroundChannel(
                                "resumeData",
                                task,
                                bdJson.encodeToString<List<Chunk>>(chunksSnapshot)
                            )
                            parallelTaskStatusUpdateCompleter.complete(TaskStatus.paused)
                            break
                        }
                        delay(200)
                    }
                }
                // wait for all chunks to finish
                return@withContext parallelTaskStatusUpdateCompleter.await()
            } catch (e: Exception) {
                // Cinemakom (patch M): a stop by the system cancels this
                // coroutine, so it ends here, mostly before the tester sees it
                if (context.isTaskStopped && !isTaskCanceled()) {
                    withContext(NonCancellable) { keepChunksAfterStop() }
                    return@withContext TaskStatus.failed
                }
                Log.i(TAG, "Exception for taskId ${task.taskId}: $e")
                taskException = TaskException(
                    ExceptionType.general,
                    description = "Exception for taskId ${task.taskId}: $e"
                )
                return@withContext TaskStatus.failed
            } finally {
                // Cinemakom (patch M, §13.21): this run has stopped, however
                // it ended (the catch above too: a stop by the system), so no
                // chunk retry waiting in [chunkStatusUpdate] runs after it
                // (patch I's check). Before, a stop's retries were enqueued
                // 2 s later, ran when the network came back, and the app's
                // resume ran the same chunks again: two copies on one file
                parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                enqueueJob?.cancelAndJoin()
                testerJob?.cancelAndJoin()
            }
        }
    }

    /**
     * Process incoming [status] update for a chunk with [chunkTaskId]
     *
     * If status is failure, may include [taskException] and [responseBody]
     */
    suspend fun chunkStatusUpdate(
        chunkTaskId: String,
        status: TaskStatus,
        taskException: TaskException?,
        responseBody: String?
    ) {
        val chunk = stateMutex.withLock {
            chunks.firstOrNull { it.task.taskId == chunkTaskId }
        } ?: return // chunk is not part of this parent task
        val chunkTask = chunk.task
        // Cinemakom (§13.12): no retries for an answer a retry can't change
        // (F1's rule, as in TaskRunner, for chunks too: their retries are here)
        val code = taskException?.httpResponseCode ?: -1
        if (status == TaskStatus.failed &&
            taskException?.type == ExceptionType.httpResponse &&
            ((code in 400..499 && code != 408 && code != 429) || code == 503)
        ) {
            chunkTask.retriesRemaining = 0
        }
        // first check for fail -> retry
        if (status == TaskStatus.failed && chunkTask.retriesRemaining > 0) {
            // Cinemakom (patch L, §13.19): no runner while it waits, so
            // nothing answers a pause: not running, or a pause waits for it
            stateMutex.withLock { chunk.status = TaskStatus.waitingToRetry }
            chunkTask.retriesRemaining--
            val waitTimeSeconds = 2 shl (min(chunkTask.retries - chunkTask.retriesRemaining - 1, 8))
            Log.i(
                TAG,
                "Chunk task with taskId ${chunkTask.taskId} failed, waiting $waitTimeSeconds seconds before retrying. ${chunkTask.retriesRemaining} retries remaining"
            )
            delay(waitTimeSeconds * 1000L)
            // Cinemakom (patch I, docs/DOWNLOADS.md §13.15): not once this run of
            // the download has stopped (paused, failed or done). Its chunks were
            // paused with it and a resume runs them again itself; a retry
            // waiting here ran a second copy of the chunk beside the resumed
            // one, and the two moved each other's partial file away
            if (parallelTaskStatusUpdateCompleter.isCompleted) {
                Log.i(TAG, "Chunk task ${chunkTask.taskId}: no retry, task ${task.taskId} has stopped")
                return
            }
            // Cinemakom (§13.12): from its bytes, as a single download's retry
            // does (before, the chunk was enqueued again and started over)
            postOnBackgroundChannel(
                "retryChild",
                task,
                bdJson.encodeToString<Task>(chunk.task),
                onFail = {
                    chunkStatusUpdate(chunkTaskId, TaskStatus.failed, taskException, responseBody)
                })
        } else {
            // no retry
            // Cinemakom (patch K, docs/DOWNLOADS.md §13.17): a finished chunk
            // counts as all its bytes, and the parent says so at once: its own
            // last progress (below 1, throttled) left the bar short of 100%
            // until the join was done
            if (status == TaskStatus.complete) {
                val update = stateMutex.withLock {
                    if (chunk.progress < 1.0) {
                        Pair(updateChunkProgress(chunk, 1.0), parallelDownloadContentLength)
                    } else null
                }
                if (update != null) {
                    updateProgressAndNotify(update.first, update.second, task)
                }
            }
            val newStatusUpdate = stateMutex.withLock { updateChunkStatus(chunk, status) }
            if (newStatusUpdate != null) {
                when (newStatusUpdate) {
                    TaskStatus.complete -> {
                        val stitchResult = stitchChunks()
                        parallelTaskStatusUpdateCompleter.complete(stitchResult)
                    }

                    TaskStatus.failed -> {
                        this.taskException = taskException
                        // Cinemakom (§13.12): the others pause and the parent keeps
                        // the chunk list as its resume data, so a Retry continues
                        // every chunk from its bytes; before, every chunk was
                        // canceled and its bytes deleted
                        pauseAllChunkTasks()
                        awaitChunksStopped()
                        val chunksSnapshot = stateMutex.withLock { chunks.toList() }
                        postOnBackgroundChannel(
                            "resumeData",
                            task,
                            bdJson.encodeToString<List<Chunk>>(chunksSnapshot)
                        )
                        parallelTaskStatusUpdateCompleter.complete(TaskStatus.failed)
                    }

                    TaskStatus.notFound -> {
                        this.taskException = taskException
                        this.responseBody = responseBody
                        cancelAllChunkTasks()
                        parallelTaskStatusUpdateCompleter.complete(TaskStatus.notFound)
                    }

                    else -> {
                        // ignore all other status updates
                    }
                }
            }
        }
    }


    /**
     * Process incoming [progress] update for a chunk with [chunkTaskId].
     *
     * Recalculates overall task progress (based on the average of the chunk
     * task progress) and sends an update to the Dart side and updates the
     * notification at the appropriate interval
     */
    suspend fun chunkProgressUpdate(chunkTaskId: String, progress: Double) {
        if (progress > 0 && progress < 1) {
            val updateData = stateMutex.withLock {
                val chunk = chunks.firstOrNull { it.task.taskId == chunkTaskId } ?: return@withLock null
                Pair(updateChunkProgress(chunk, progress), parallelDownloadContentLength)
            } ?: return
            val (parentProgress, contentLen) = updateData
            if (shouldSendProgressUpdate(parentProgress, System.currentTimeMillis())) {
                updateProgressAndNotify(parentProgress, contentLen, task)
            }
        }
    }

    /**
     * Update the status for this chunk, and return the status for the parent task
     * as derived from the sum of the child tasks, or null if undefined
     *
     * The updates are received from the NativeDownloader, which intercepts
     * status updates for the chunkGroup
     */
    private fun updateChunkStatus(chunk: Chunk, status: TaskStatus): TaskStatus? {
        chunk.status = status
        val parentStatus = parentTaskStatus()
        if (parentStatus != null && parentStatus != lastTaskStatus) {
            lastTaskStatus = parentStatus
            return parentStatus
        }
        return null
    }

    /**
     * Returns the [TaskStatus] for the parent of this chunk, as derived from
     * the 'sum' of the child tasks, or null if undetermined
     *
     * The updates are received from the NativeDownloader, which intercepts
     * status updates for the chunkGroup
     */
    private fun parentTaskStatus(): TaskStatus? {
        val failed = chunks.firstOrNull { it.status == TaskStatus.failed }
        if (failed != null) {
            return TaskStatus.failed
        }

        val notFound = chunks.firstOrNull { it.status == TaskStatus.notFound }
        if (notFound != null) {
            return TaskStatus.notFound
        }

        val allComplete = chunks.all { it.status == TaskStatus.complete }
        if (allComplete) {
            return TaskStatus.complete
        }
        return null
    }


    /**
     * Updates the chunk's progress and returns the average progress
     *
     * Returns the [progress] for the parent of this chunk, as derived from
     * its children by averaging
     */
    private fun updateChunkProgress(chunk: Chunk, progress: Double): Double {
        chunk.progress = progress
        return chunks.fold(
            0.0
        ) { previousValue, c ->
            previousValue + c.progress
        } / chunks.size
    }

    /**
     * Cancel the tasks associated with each chunk
     *
     * Accomplished by sending list of taskIds to cancel to the NativeDownloader
     */
    suspend fun cancelAllChunkTasks() {
        val chunkIds = stateMutex.withLock { chunks.map { it.task.taskId } }
        postOnBackgroundChannel(
            "cancelTasksWithId",
            task,
            bdJson.encodeToString<List<String>>(chunkIds)
        )
    }

    /**
     * Pause the tasks associated with each chunk
     *
     * Accomplished by sending a json decoded list of tasks to cancel
     * to the NativeDownloader
     */
    private suspend fun pauseAllChunkTasks() {
        val chunkTasks = stateMutex.withLock { chunks.map { it.task } }
        postOnBackgroundChannel("pauseTasks", task, bdJson.encodeToString<List<Task>>(chunkTasks))
    }

    /**
     * Cinemakom (patch M, docs/DOWNLOADS.md §13.21): stopped by the system
     * (the network gone: the job's constraint), not canceled. Keeps the
     * chunks as a failure does, so the download continues from their bytes;
     * before, they were canceled, their resume data dropped, and the app's
     * cleanup deleted their files. Once only.
     */
    private var keptAfterStop = false

    private suspend fun keepChunksAfterStop() {
        if (keptAfterStop) return
        keptAfterStop = true
        Log.i(TAG, "Task ${task.taskId} stopped by the system: keeping its chunks")
        pauseAllChunkTasks()
        awaitChunksStopped()
        val chunksSnapshot = stateMutex.withLock { chunks.toList() }
        postOnBackgroundChannel(
            "resumeData",
            task,
            bdJson.encodeToString<List<Chunk>>(chunksSnapshot)
        )
        taskException = TaskException(
            ExceptionType.general,
            description = "Task was stopped by the system"
        )
    }

    /**
     * Cinemakom (patch L, docs/DOWNLOADS.md §13.19): waits, up to 10 s, until
     * no chunk is still running or about to run, after [pauseAllChunkTasks].
     * A chunk's resume data is stored before its paused status reaches here
     * (the Dart side passes statuses on 100 ms later), so a resume right
     * after the parent's paused or failed finds every chunk's resume data.
     * Before, the parent said paused at once: a resume within that time found
     * none for some chunks, and enqueued them from 0, losing their bytes.
     */
    private suspend fun awaitChunksStopped() {
        val started = System.currentTimeMillis()
        val stopped = withTimeoutOrNull(10_000L) {
            while (stateMutex.withLock {
                    chunks.any { it.status == TaskStatus.running || it.status == TaskStatus.enqueued }
                }) {
                delay(50)
            }
            true
        }
        Log.i(
            TAG,
            "Task ${task.taskId}: chunks ${if (stopped == true) "stopped" else "still running after 10 s"} " +
                    "in ${System.currentTimeMillis() - started} ms"
        )
    }

    /**
     * Stitch all chunks together into one file
     *
     * Cinemakom (docs/DOWNLOADS.md §13.10 patch 3): the chunks are beside the
     * destination, so the first is the file: the others are appended to it,
     * each deleted once appended, and it's renamed into place. Finishing
     * needs the file's size plus one chunk, never twice the file.
     */
    private suspend fun stitchChunks(): TaskStatus {
        val chunksSnapshot = stateMutex.withLock { chunks.toList() }
        val inPlaceFile = chunksSnapshot.firstOrNull()?.let { inPlaceFileOf(it) } ?: ""
        if (inPlaceFile.isNotEmpty()) return finishInPlace(chunksSnapshot, inPlaceFile)
        return withContext(Dispatchers.IO) {
            val outFile = File(task.filePath(context.appContext))
            // Cinemakom (§13.24): joined already by a run stopped before it
            // could say so: no range file left, the file whole
            val total = stateMutex.withLock { parallelDownloadContentLength }
            if (total > 0 && outFile.length() == total && chunksSnapshot.none {
                    File(it.task.filePath(context.appContext)).exists()
                }) {
                Log.i(TAG, "Task ${task.taskId}: joined already")
                return@withContext TaskStatus.complete
            }
            var completed = false
            try {
                val dataBuffer = ByteArray(bufferSize)
                var numBytes: Int
                if (task.baseDirectory != BaseDirectory.root) {
                    val baseDir = baseDirPath(context.appContext, task.baseDirectory)
                        ?: throw IllegalStateException("External storage is requested but not available")
                    if (!isFileWithinDirectory(outFile, File(baseDir))) {
                        throw SecurityException("Destination path escapes base directory: ${outFile.path}")
                    }
                }
                outFile.parentFile?.mkdirs()
                val sorted = chunksSnapshot.sortedBy { it.fromByte }
                val first = File(sorted.first().task.filePath(context.appContext))
                if (!first.exists()) {
                    throw java.io.FileNotFoundException("Missing chunk file: ${first.path}")
                }
                FileOutputStream(first, true).use { outStream ->
                    for (chunk in sorted.drop(1)) {
                        val inFile = File(chunk.task.filePath(context.appContext))
                        if (!inFile.exists()) {
                            throw java.io.FileNotFoundException("Missing chunk file: ${inFile.path}")
                        }
                        FileInputStream(inFile).use { inStream ->
                            while (inStream.read(dataBuffer, 0, bufferSize)
                                    .also { numBytes = it } != -1
                            ) {
                                outStream.write(dataBuffer, 0, numBytes)
                            }
                        }
                        outStream.flush()
                        inFile.delete()
                    }
                }
                if (outFile.exists()) {
                    outFile.delete()
                }
                if (!first.renameTo(outFile)) {
                    throw java.io.IOException("Could not rename ${first.path} to ${outFile.path}")
                }
                completed = true
            } catch (e: Exception) {
                Log.i(TAG, "Error stitching chunks: $e\n${e.stackTraceToString()}")
                taskException = TaskException(
                    ExceptionType.fileSystem,
                    description = "Error stitching chunks: $e"
                )
                return@withContext TaskStatus.failed
            } finally {
                if (!completed) {
                    for (chunk in chunksSnapshot) {
                        try {
                            File(chunk.task.filePath(context.appContext)).delete()
                        } catch (_: Exception) {
                            // ignore
                        }
                    }
                }
            }
            return@withContext TaskStatus.complete
        }
    }


    /**
     * Cinemakom (patch P, docs/DOWNLOADS.md §13.25): the ranges' part MD5s,
     * merged into one file for the app's check (`.partial/md5/<task>.parts`),
     * which then reads only the parts that aren't in it
     */
    private fun mergePartDigests(chunksSnapshot: List<Chunk>) {
        val meta = try {
            bdJson.decodeFromString<ChunkTaskMetaData>(chunksSnapshot.first().task.metaData)
        } catch (_: Exception) {
            return
        }
        for (temp in InPlaceTarget.markerDirs(context.appContext)) {
            val dir = InPlaceTarget.partsDir(temp, task.taskId)
            if (!dir.exists()) continue
            val into = InPlaceTarget.partsFile(temp, task.taskId)
            if (meta.partSize > 0 && PartHasher.merge(dir, meta.partSize, meta.fileSize, into)) {
                Log.i(TAG, "Task ${task.taskId}: part MD5s in ${into.name}")
            } else {
                dir.deleteRecursively()
            }
        }
    }

    /** Cinemakom (patch O): the shared file's name of [chunk], or "" */
    private fun inPlaceFileOf(chunk: Chunk): String = try {
        bdJson.decodeFromString<ChunkTaskMetaData>(chunk.task.metaData).inPlaceFile
    } catch (_: Exception) {
        ""
    }

    /**
     * Cinemakom (patch O, docs/DOWNLOADS.md §13.24): every range wrote into
     * [inPlaceFile] beside the destination: when it holds every byte, it's
     * renamed into place and the ranges' markers go. A rename in one folder,
     * so nothing is left for the system to stop.
     *
     * Already renamed (a run stopped before it could say so): complete. Any
     * other size means the ranges' bookkeeping went wrong, so the bytes can't
     * be trusted: the file and markers go and the download fails (the app
     * starts it over).
     */
    private suspend fun finishInPlace(chunksSnapshot: List<Chunk>, inPlaceFile: String): TaskStatus {
        val total = stateMutex.withLock { parallelDownloadContentLength }
        return withContext(Dispatchers.IO) {
            val outFile = File(task.filePath(context.appContext))
            val dir = File(chunksSnapshot.first().task.filePath(context.appContext)).parentFile
            val shared = File(dir, inPlaceFile)
            val markers = chunksSnapshot.map { it.task.taskId }
            try {
                if (task.baseDirectory != BaseDirectory.root) {
                    val baseDir = baseDirPath(context.appContext, task.baseDirectory)
                        ?: throw IllegalStateException("External storage is requested but not available")
                    if (!isFileWithinDirectory(outFile, File(baseDir))) {
                        throw SecurityException("Destination path escapes base directory: ${outFile.path}")
                    }
                }
                if (!shared.exists() && outFile.length() == total) {
                    Log.i(TAG, "Task ${task.taskId}: in place, renamed already")
                } else {
                    val length = shared.length()
                    if (length != total) {
                        throw java.io.IOException("${shared.name} holds $length of $total bytes")
                    }
                    if (outFile.exists()) outFile.delete()
                    if (!shared.renameTo(outFile)) {
                        throw java.io.IOException("Could not rename ${shared.path} to ${outFile.path}")
                    }
                    Log.i(TAG, "Task ${task.taskId}: in place, renamed to ${outFile.name}")
                }
                InPlaceTarget.deleteMarkers(context.appContext, markers)
                mergePartDigests(chunksSnapshot)
                TaskStatus.complete
            } catch (e: Exception) {
                Log.i(TAG, "Error finishing in place: $e")
                taskException = TaskException(
                    ExceptionType.fileSystem,
                    description = "Error finishing in place: $e"
                )
                try {
                    shared.delete()
                } catch (_: Exception) {
                    // ignore
                }
                InPlaceTarget.deleteMarkers(context.appContext, markers)
                for (temp in InPlaceTarget.markerDirs(context.appContext)) {
                    InPlaceTarget.partsDir(temp, task.taskId).deleteRecursively()
                }
                TaskStatus.failed
            }
        }
    }

    /**
     * Returns a list of chunk information for this task, and sets
     * [parallelDownloadContentLength] to the total length of the download
     *
     * Throws a IllegalStateException if any information is missing, which should lead
     * to a failure of the ParallelDownloadTask
     */
    private fun createChunks(
        task: Task,
        headers: MutableMap<String, MutableList<String>>
    ): List<Chunk> {
        val requestedChunks = task.urls.size * task.chunks
        if (requestedChunks <= 0) {
            throw IllegalStateException("Number of chunks must be greater than 0")
        }
        try {
            // Cinemakom (§13.10 patch 1): the size is the Content-Range total of
            // the one-byte probe, and a 206 with it means ranges work
            val contentRange = headers.entries
                .firstOrNull { it.key?.equals("content-range", ignoreCase = true) == true }
                ?.value?.firstOrNull()
                ?.let { Regex("bytes \\d+-\\d+/(\\d+)").find(it)?.groupValues?.get(1)?.toLongOrNull() }
            val contentLength = contentRange ?: getContentLength(headers, task)
            if (contentLength <= 0) {
                throw IllegalStateException("Server does not provide content length - cannot chunk download. If you know the length, set Range or Known-Content-Length header")
            }
            parallelDownloadContentLength = contentLength
            context.updateEstimatedNetworkBytes(contentLength, 0L)
            if (contentRange == null) {
                try {
                    headers.entries
                        .first { it.key.equals("accept-ranges", ignoreCase = true) && it.value.firstOrNull()?.equals("bytes", ignoreCase = true) == true }
                } catch (_: NoSuchElementException) {
                    throw IllegalStateException("Server does not accept ranges - cannot chunk download")
                }
            }
            val actualChunks = min(requestedChunks.toLong(), contentLength).toInt()
            val baseSize = contentLength / actualChunks
            val remainder = contentLength % actualChunks
            // Cinemakom (patch P, §13.25): with a multipart ETag, ranges start
            // on its parts' boundaries, so each range holds whole parts and
            // hashes them as it writes them (with fewer parts than ranges,
            // the parts across a boundary are left to the app's check)
            val eTag = headers.entries
                .firstOrNull { it.key?.equals("etag", ignoreCase = true) == true }
                ?.value?.firstOrNull()
            val partSize = InPlaceTarget.partSizeOf(eTag, contentLength)
            val partCount = if (partSize > 0) (contentLength + partSize - 1) / partSize else 0
            val aligned = partSize > 0 && partCount >= actualChunks
            var offset = 0L
            // Cinemakom (§13.10 patch 3): beside the destination, hidden.
            // Patch J (docs/DOWNLOADS.md §13.16): ending in the video's own
            // extension, or Android refuses the file in Movies/ (EPERM: a
            // shared folder takes only its own media types)
            val ext = task.filename.substringAfterLast('.', "").let { if (it.isEmpty()) "" else ".$it" }
            fun chunkName(i: Int) = ".${task.filename}.$i.chunk$ext"
            return (0 until actualChunks).map { i ->
                val size = if (aligned) {
                    val parts = partCount / actualChunks + if (i < partCount % actualChunks) 1 else 0
                    min(parts * partSize, contentLength - offset)
                } else baseSize + if (i < remainder) 1L else 0L
                val from = offset
                val to = offset + size - 1L
                offset += size
                Chunk(
                    parentTask = task,
                    url = task.urls[i % task.urls.size],
                    filename = chunkName(i),
                    from = from,
                    to = to,
                    // Cinemakom (patch O, §13.24): every range writes into the
                    // first one's file, so finishing is a rename
                    inPlaceFile = chunkName(0),
                    partSize = partSize,
                    fileSize = contentLength
                )
            }
        } catch (_: NoSuchElementException) {
            throw IllegalStateException("Server does not provide content length - cannot chunk download. If you know the length, set Range or Known-Content-Length header")
        }
    }
}

@Suppress("unused")
@OptIn(InternalSerializationApi::class)
@Serializable
class Chunk private constructor(
    private val parentTaskId: String,
    private val url: String,
    private val filename: String,
    val task: Task,
    val fromByte: Long,
    val toByte: Long,
    var status: TaskStatus = TaskStatus.enqueued,
    var progress: Double = 0.0
) {
    companion object {
        /**
         * Returns [Updates] that is based on the [parentTask]
         */
        fun updatesBasedOnParent(parentTask: Task): Updates {
            return when (parentTask.updates) {
                Updates.none, Updates.status -> Updates.status
                Updates.progress, Updates.statusAndProgress -> Updates.statusAndProgress
            }
        }
    }

    /**
     * Constructor that also creates the [Task] associated with this [Chunk]
     */
    constructor(
        parentTask: Task,
        url: String,
        filename: String,
        from: Long,
        to: Long,
        inPlaceFile: String = "",
        partSize: Long = 0,
        fileSize: Long = 0
    ) : this(
        parentTaskId = parentTask.taskId,
        url,
        filename,
        task = Task(
            url = url,
            filename = filename,
            headers = parentTask.headers + mapOf("Range" to "bytes=$from-$to"),
            httpRequestMethod = "GET",
            chunks = 1,
            post = null,
            fileField = "",
            mimeType = "",
            // Cinemakom (§13.10 patches 3 and 4): beside the parent's file,
            // with the parent's options (the app's URL refresh) and metadata
            baseDirectory = parentTask.baseDirectory,
            directory = parentTask.directory,
            options = parentTask.options,
            group = TaskRunner.chunkGroup,
            updates = updatesBasedOnParent(parentTask),
            retries = parentTask.retries,
            retriesRemaining = parentTask.retries,
            requiresWiFi = parentTask.requiresWiFi,
            allowPause = parentTask.allowPause,
            priority = parentTask.priority,
            metaData = bdJson.encodeToString<ChunkTaskMetaData>(ChunkTaskMetaData(parentTask.taskId, from, to, parentTask.metaData, inPlaceFile, partSize, fileSize)),
            taskType = "DownloadTask"
        ),
        from,
        to
    )
}

@Serializable
@OptIn(InternalSerializationApi::class)
/// Holder for metaData for [Task] related to a [Chunk]
data class ChunkTaskMetaData(
    val parentTaskId: String,
    val from: Long,
    val to: Long,
    val parentMetaData: String = "", // Cinemakom (§13.10 patch 4): the quality
    // Cinemakom (patch O, §13.24): the file in the chunk's folder that every
    // range writes into at its own offset; empty for a download made before,
    // whose ranges write files of their own that the join puts together
    val inPlaceFile: String = "",
    // Cinemakom (patch P, §13.25): the ETag's part size (0: not multipart)
    // and the file's size, for the part MD5s made while downloading
    val partSize: Long = 0,
    val fileSize: Long = 0
)
