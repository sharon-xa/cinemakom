package com.bbflight.background_downloader

import android.content.Context
import androidx.preference.PreferenceManager
import kotlinx.serialization.InternalSerializationApi
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.nio.file.StandardOpenOption
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.min

/**
 * Cinemakom (patch O, docs/DOWNLOADS.md §13.24): a download in ranges whose
 * ranges write straight into one file beside the destination, at their own
 * offsets, so finishing is a rename.
 *
 * Before, each range wrote its own partial file in the temp folder
 * (`Android/data/<pkg>/files/.partial`), which was copied into `Movies/`
 * when it finished (another mount: `Files.move` fails with EXDEV), and the
 * join then copied three of the four ranges again into the first: about
 * 1.75 times the file written after the last byte, an hour of a hot, slow
 * phone for a 28 GB film, killed by the system when the app left the screen.
 *
 * The shared file is the first range's file (`.<file name>.0.chunk<.ext>`),
 * so the app's rules for range files (kept while the download can continue,
 * deleted with it) hold as they are. Each range keeps its partial file in
 * the temp folder as a marker: an empty, sparse file whose length is the
 * count of bytes the range has written into the shared file. So everything
 * that reads a partial file's length (a resume's check, the app killed and
 * started again: `continueKilled`, the app's kept resume data) reads the
 * range's progress, unchanged. The marker trails the bytes written, never
 * leads them.
 */
internal class InPlaceTarget(
    val file: File,
    val from: Long,
    /** Patch P: the range's last byte, the file's size and its ETag's part size (0: none) */
    val to: Long = 0,
    val fileSize: Long = 0,
    val partSize: Long = 0,
    val parentTaskId: String = "",
) {
    companion object {
        /** The shared file a range [task] writes into, or null for any other task */
        @OptIn(InternalSerializationApi::class)
        fun of(task: Task, appContext: Context): InPlaceTarget? {
            if (task.group != TaskRunner.chunkGroup) return null
            val meta = try {
                bdJson.decodeFromString<ChunkTaskMetaData>(task.metaData)
            } catch (_: Exception) {
                return null
            }
            if (meta.inPlaceFile.isEmpty()) return null
            val dir = File(task.filePath(appContext)).parentFile ?: return null
            return InPlaceTarget(
                File(dir, meta.inPlaceFile), meta.from,
                meta.to, meta.fileSize, meta.partSize, meta.parentTaskId
            )
        }

        /**
         * Patch P: the folder of the part MD5s of the download [parentTaskId],
         * under the temp folder [tempDir] (a folder, so the app's cleanup,
         * which looks at the temp folder's files, leaves it alone)
         */
        fun partsDir(tempDir: File, parentTaskId: String) =
            File(File(tempDir, "md5"), tempFilenameFor(parentTaskId))

        /** Patch P: the merged part MD5s of [parentTaskId], for the app's check */
        fun partsFile(tempDir: File, parentTaskId: String) =
            File(File(tempDir, "md5"), tempFilenameFor(parentTaskId) + ".parts")

        /**
         * Patch P: the part size of a multipart [eTag] for a file of [size]
         * bytes: S3's `<md5>-<parts>`, at the one of the CDN's two part sizes
         * the count fits (docs/API.md §3 "The ETag is a checksum"), else 0
         */
        fun partSizeOf(eTag: String?, size: Long): Long {
            var tag = eTag?.trim() ?: return 0
            if (tag.startsWith("W/")) return 0
            tag = tag.removePrefix("\"").removeSuffix("\"").lowercase()
            val parts = Regex("^[0-9a-f]{32}-(\\d+)$").find(tag)?.groupValues?.get(1)
                ?.toLongOrNull() ?: return 0
            if (parts < 1 || size <= 0) return 0
            for (partSize in listOf(1L shl 30, 32L shl 20)) {
                if ((size + partSize - 1) / partSize == parts) return partSize
            }
            return 0
        }

        /**
         * Patch V (docs/DOWNLOADS.md §13.31): how many ranges a file of
         * [size] bytes in [partCount] parts (0: not multipart) gets when
         * [requested] are asked for. Over 4, never more than its parts, down
         * to 4: with fewer parts than ranges they'd all lie across the
         * ranges' boundaries, and none would be hashed while downloading
         */
        fun rangesFor(requested: Int, size: Long, partCount: Long): Int {
            val ranges = if (requested > 4 && partCount in 4 until requested) partCount else requested.toLong()
            return min(ranges, size).toInt()
        }

        /**
         * The folders a range's marker can be in: the configured temp folder,
         * else the engine's own choices (see `DownloadTaskRunner.process`)
         */
        fun markerDirs(appContext: Context): List<File> {
            val dirs = mutableListOf<File>()
            val config = PreferenceManager.getDefaultSharedPreferences(appContext)
                .getString(BDPlugin.keyConfigTempFilePath, null)
            if (!config.isNullOrEmpty()) dirs.add(File(config))
            baseDirPath(appContext, BaseDirectory.temporary)?.let { dirs.add(File(it)) }
            baseDirPath(appContext, BaseDirectory.applicationSupport)?.let { dirs.add(File(it)) }
            return dirs
        }

        /** Deletes the markers of the ranges with [taskIds] */
        fun deleteMarkers(appContext: Context, taskIds: Collection<String>) {
            val dirs = markerDirs(appContext)
            for (id in taskIds) {
                for (dir in dirs) {
                    try {
                        File(dir, tempFilenameFor(id)).delete()
                    } catch (_: Exception) {
                        // gone already
                    }
                }
            }
        }
    }
}

/**
 * Writes a range's bytes into [target] from [offset] on, and keeps [marker]'s
 * length at [markerBase] plus the bytes written (see [InPlaceTarget]).
 *
 * Writes go out in blocks of [blockSize] (the engine hands over 8 KiB at a
 * time; through FUSE each write is a trip to the system), and the marker
 * moves every [markEvery] bytes and when the stream is flushed or closed.
 * A [fresh] run starts the marker at 0, as a fresh partial file is empty.
 */
internal class InPlaceOutputStream(
    target: File,
    private val offset: Long,
    marker: File,
    private val markerBase: Long,
    fresh: Boolean,
    blockSize: Int = 1 shl 20,
    private val markEvery: Long = 8L shl 20,
    /** Patch P: hashes the range's parts as they're written, or null */
    private val hasher: PartHasher? = null,
) : OutputStream() {
    // Cinemakom (patch Y, docs/DOWNLOADS.md §13.34): a new download makes its
    // folder. Before, only the app's subtitles made it, so a title without
    // any failed here. Not on a resume: there it's gone with the bytes
    init {
        if (fresh) target.parentFile?.mkdirs()
    }

    private val channel: FileChannel = FileChannel.open(
        target.toPath(), StandardOpenOption.CREATE, StandardOpenOption.WRITE
    )
    private val markerFile = try {
        RandomAccessFile(marker, "rw")
    } catch (e: Exception) {
        channel.close()
        throw e
    }
    private val buffer: ByteBuffer = ByteBuffer.allocate(blockSize)
    private var position = offset
    private var markedAt = 0L
    private var closed = false

    /** Bytes in the target so far (not those still in the buffer) */
    val written: Long get() = position - offset

    init {
        try {
            if (fresh || markerFile.length() != markerBase) markerFile.setLength(markerBase)
            hasher?.start(offset, fresh)
        } catch (e: Exception) {
            markerFile.close()
            channel.close()
            throw e
        }
    }

    override fun write(b: Int) {
        if (!buffer.hasRemaining()) drain()
        buffer.put(b.toByte())
    }

    override fun write(b: ByteArray, off: Int, len: Int) {
        var from = off
        var left = len
        while (left > 0) {
            if (!buffer.hasRemaining()) drain()
            val n = min(left, buffer.remaining())
            buffer.put(b, from, n)
            from += n
            left -= n
        }
    }

    private fun drain() {
        buffer.flip()
        val start = position
        val length = buffer.remaining()
        try {
            while (buffer.hasRemaining()) {
                position += channel.write(buffer, position)
            }
            // what was written, at its place: a part's MD5 is only of bytes
            // in the file
            hasher?.update(buffer.array(), buffer.arrayOffset(), length, start)
        } finally {
            buffer.compact()
        }
        if (written - markedAt >= markEvery) mark()
    }

    private fun mark() {
        markerFile.setLength(markerBase + written)
        markedAt = written
    }

    override fun flush() {
        drain()
        mark()
    }

    override fun close() {
        if (closed) return
        closed = true
        try {
            drain()
        } finally {
            try {
                mark()
            } finally {
                hasher?.close()
                markerFile.close()
                channel.close()
            }
        }
    }
}

/**
 * Cinemakom (patch P, docs/DOWNLOADS.md §13.25): a range's part MD5s, made
 * as its bytes are written, so the check of a finished download needn't
 * read the file again (a 28 GB film: minutes of a hot phone, which the
 * system stops when the app leaves the screen).
 *
 * The CDN's multipart ETag is the MD5 of its parts' MD5s ([partSize]: 32 MiB
 * or 1 GiB). Each part that lies whole in this range ([rangeFrom] to
 * [rangeTo], of a file of [fileSize] bytes) is hashed as its bytes go into
 * [target], in order, and its MD5 is added to [partsFile] once its last byte
 * is written ("<index> <hex>" a line). A part the range doesn't hold whole,
 * or one it couldn't hash in order, is left out: the app's check reads it.
 *
 * A run that starts within a part goes on from the MD5 the last run of this
 * range left in this process ([cache], under [cacheKey]), else reads the
 * part's bytes so far back from [target] (after the app was killed).
 */
internal class PartHasher(
    private val target: File,
    private val partSize: Long,
    private val fileSize: Long,
    private val rangeFrom: Long,
    private val rangeTo: Long,
    private val partsFile: File,
    private val cacheKey: String,
) {
    private var part = -1L
    private var digest: MessageDigest? = null
    private var hashedTo = -1L

    private fun partStart(k: Long) = k * partSize
    private fun partEnd(k: Long) = min((k + 1) * partSize, fileSize)
    private fun holds(k: Long) = partStart(k) >= rangeFrom && partEnd(k) - 1 <= rangeTo

    /** Before the first byte, written at [position]; [fresh]: the range starts over */
    fun start(position: Long, fresh: Boolean) {
        val cached = cache.remove(cacheKey)
        if (fresh) partsFile.delete()
        if (position >= fileSize || position > rangeTo) return
        val k = position / partSize
        if (!holds(k)) return
        part = k
        hashedTo = position
        val begun = partStart(k)
        if (position == begun) {
            digest = MessageDigest.getInstance("MD5")
            return
        }
        if (cached != null && cached.first == position) {
            digest = cached.second
            return
        }
        // the part's bytes so far, written by a run that's gone
        val d = MessageDigest.getInstance("MD5")
        FileInputStream(target).use { input ->
            val channel = input.channel
            val buf = ByteBuffer.allocate(1 shl 20)
            var at = begun
            while (at < position) {
                buf.clear()
                buf.limit(min(buf.capacity().toLong(), position - at).toInt())
                val n = channel.read(buf, at)
                if (n <= 0) {
                    // shorter than the marker said: this part is left to the check
                    part = -1
                    digest = null
                    return
                }
                d.update(buf.array(), 0, n)
                at += n
            }
        }
        digest = d
    }

    /** [length] bytes of [bytes] from [offset], just written at [position] */
    fun update(bytes: ByteArray, offset: Int, length: Int, position: Long) {
        var at = position
        var from = offset
        var left = length
        while (left > 0) {
            val k = at / partSize
            val take = min(left.toLong(), partEnd(k) - at).toInt()
            if (take <= 0) return // past the file's end: nothing to hash
            if (holds(k)) {
                if (part != k || hashedTo != at) {
                    // a part begins; anything else isn't in order and is left out
                    if (at == partStart(k)) {
                        part = k
                        digest = MessageDigest.getInstance("MD5")
                        hashedTo = at
                    } else {
                        part = -1
                        digest = null
                    }
                }
                val d = digest
                if (d != null) {
                    d.update(bytes, from, take)
                    hashedTo += take
                    if (hashedTo == partEnd(k)) {
                        record(k, d.digest())
                        digest = null
                        part = -1
                    }
                }
            }
            at += take
            from += take
            left -= take
        }
    }

    /** The run ends: a part begun is kept for the next run in this process */
    fun close() {
        val d = digest ?: return
        if (part >= 0) cache[cacheKey] = Pair(hashedTo, d.clone() as MessageDigest)
    }

    private fun record(k: Long, md5: ByteArray) {
        partsFile.parentFile?.mkdirs()
        val hex = md5.joinToString("") { "%02x".format(it) }
        FileOutputStream(partsFile, true).use { it.write("$k $hex\n".toByteArray()) }
    }

    companion object {
        /** A part begun when a run stopped: its position and MD5 so far, by range */
        val cache = ConcurrentHashMap<String, Pair<Long, MessageDigest>>()

        /**
         * The part MD5s in [dir]'s range files, by part index, written into
         * [into] as "<part size> <file size>", then "<index> <hex>" a line;
         * the folder goes. False when there are none
         */
        fun merge(dir: File, partSize: Long, fileSize: Long, into: File): Boolean {
            val parts = read(dir)
            dir.deleteRecursively()
            if (parts.isEmpty()) return false
            write(into, partSize, fileSize, parts)
            return true
        }

        /** The part MD5s in [dir]'s range files, by part index (empty when none) */
        fun read(dir: File): MutableMap<Long, String> {
            val parts = sortedMapOf<Long, String>()
            dir.listFiles()?.forEach { f ->
                f.readLines().forEach { line ->
                    val bits = line.trim().split(" ")
                    val k = bits.getOrNull(0)?.toLongOrNull()
                    val hex = bits.getOrNull(1)
                    if (k != null && hex != null && hex.length == 32) parts[k] = hex
                }
            }
            return parts
        }

        /** [parts] into [into], in the form the app's check reads (see [merge]) */
        fun write(into: File, partSize: Long, fileSize: Long, parts: Map<Long, String>) {
            into.parentFile?.mkdirs()
            into.writeText(
                "$partSize $fileSize\n" +
                    parts.entries.sortedBy { it.key }.joinToString("") { "${it.key} ${it.value}\n" }
            )
        }
    }
}

/**
 * Cinemakom (patch Q, docs/DOWNLOADS.md §13.27): what the ranges couldn't
 * hash while writing, hashed when the file is whole, by the download's own
 * run, before it says complete. Natively: Android's MD5 read 1 GiB in 2.3 s
 * on the phone, where the app's check (Dart) took 7–9 s, and the system
 * freezes the app ~20 s after its network goes quiet (ColorOS), so a check
 * left to the app could stand still until the app was opened.
 *
 * What it hashes: a multipart ETag's parts the ranges left out (those
 * across a range's boundary, a run that couldn't hash in order), or, for a
 * plain ETag (a single-part file, up to 1 GiB: the CDN's MD5 of the whole
 * file), the whole file, written as one part of the file's size. The app's
 * check takes them from the parts file and reads nothing.
 */
internal object FinishDigests {
    /** Reads up to this many bytes; more is left to the app's check, which shows its progress */
    const val readLimit = 4L shl 30

    /**
     * The part size and every part's MD5 of [file] ([fileSize] bytes, with
     * the ETag [eTag]), [known] ones (by index, from the ranges) kept and
     * the rest read; null when there's nothing to do: an ETag of no known
     * form, more than [limit] bytes to read, or [keepGoing] said stop
     * (asked between reads).
     */
    fun complete(
        file: File,
        eTag: String?,
        fileSize: Long,
        known: Map<Long, String>,
        limit: Long = readLimit,
        keepGoing: () -> Boolean = { true },
    ): Pair<Long, Map<Long, String>>? {
        if (fileSize <= 0 || file.length() != fileSize) return null
        val partSize = InPlaceTarget.partSizeOf(eTag, fileSize).takeIf { it > 0 }
            ?: if (isPlainMd5(eTag)) fileSize else return null
        val count = (fileSize + partSize - 1) / partSize
        val parts = sortedMapOf<Long, String>()
        val missing = mutableListOf<Long>()
        for (k in 0 until count) {
            val hex = if (partSize == fileSize) null else known[k]
            if (hex != null) parts[k] = hex else missing.add(k)
        }
        val toRead = missing.sumOf { k -> min((k + 1) * partSize, fileSize) - k * partSize }
        if (toRead > limit) return null
        if (missing.isEmpty()) return Pair(partSize, parts)
        FileInputStream(file).use { input ->
            val channel = input.channel
            val buf = ByteBuffer.allocate(4 shl 20)
            for (k in missing) {
                val d = MessageDigest.getInstance("MD5")
                var at = k * partSize
                val end = min((k + 1) * partSize, fileSize)
                while (at < end) {
                    if (!keepGoing()) return null
                    buf.clear()
                    buf.limit(min(buf.capacity().toLong(), end - at).toInt())
                    val n = channel.read(buf, at)
                    if (n <= 0) return null // shorter than it said
                    d.update(buf.array(), 0, n)
                    at += n
                }
                parts[k] = d.digest().joinToString("") { "%02x".format(it) }
            }
        }
        return Pair(partSize, parts)
    }

    /** A plain MD5 ETag (no `-N`): the CDN's whole-file MD5 */
    fun isPlainMd5(eTag: String?): Boolean {
        var tag = eTag?.trim() ?: return false
        if (tag.startsWith("W/")) return false
        tag = tag.removePrefix("\"").removeSuffix("\"").lowercase()
        return Regex("^[0-9a-f]{32}$").matches(tag)
    }
}

/**
 * Cinemakom (patch R, docs/DOWNLOADS.md §13.27): a finish in place whose
 * shared file isn't whole. A range's marker is the count of bytes it wrote
 * and never leads them, so a range whose marker falls short of its size is
 * the one to continue; when none does, the file disagrees with what was
 * written, and only a start over is safe.
 */
internal object InPlaceFinish {
    /** A range of [size] bytes and its [marker] (null: none found), read once */
    class Range(val taskId: String, val size: Long, val marker: File?) {
        val written: Long = marker?.takeIf { it.exists() }?.length() ?: 0L
    }

    enum class Step { RENAMED_ALREADY, RENAME, NOT_WHOLE }

    /**
     * What a finish with every range done does: [shared] gone and [outFile]
     * whole ([total] bytes) means a run stopped after its rename, before it
     * could say so; [shared] whole is renamed; anything else isn't whole
     */
    fun step(shared: File, outFile: File, total: Long): Step = when {
        !shared.exists() && outFile.length() == total -> Step.RENAMED_ALREADY
        shared.exists() && shared.length() == total -> Step.RENAME
        else -> Step.NOT_WHOLE
    }

    /** The ranges to continue: those that wrote less than their size */
    fun shortRanges(ranges: List<Range>): List<Range> = ranges.filter { it.written < it.size }
}
