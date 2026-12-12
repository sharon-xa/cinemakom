package com.bbflight.background_downloader

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import kotlin.random.Random

/**
 * Cinemakom (patches Q and R, docs/DOWNLOADS.md §13.27): what a finish in
 * place hashes, what it does when every range is done, and which ranges it
 * continues when the file isn't whole.
 */
class FinishTest {
    private lateinit var dir: File
    private val source = Random(7).nextBytes(1_000_003)

    @Before
    fun setUp() {
        dir = Files.createTempDirectory("finish").toFile()
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    private fun md5(from: Int, to: Int) =
        hex(MessageDigest.getInstance("MD5").apply { update(source, from, to - from) }.digest())

    private fun file(name: String = "film.mp4", bytes: ByteArray = source) =
        File(dir, name).apply { writeBytes(bytes) }

    /** S3's multipart ETag of [source] at [partSize] */
    private fun multipartETag(partSize: Int): String {
        val all = MessageDigest.getInstance("MD5")
        var parts = 0
        var at = 0
        while (at < source.size) {
            val end = minOf(at + partSize, source.size)
            all.update(MessageDigest.getInstance("MD5").apply { update(source, at, end - at) }.digest())
            at = end
            parts++
        }
        return "\"${hex(all.digest())}-$parts\""
    }

    // FinishDigests (patch Q): what the ranges couldn't hash, hashed at the finish

    @Test
    fun `a single-part file gets its whole MD5, as one part of its size`() {
        val f = file()
        val eTag = "\"${md5(0, source.size)}\""
        val done = FinishDigests.complete(f, eTag, source.size.toLong(), emptyMap())!!
        assertEquals(source.size.toLong(), done.first)
        assertEquals(mapOf(0L to md5(0, source.size)), done.second)
    }

    @Test
    fun `a multipart file keeps the ranges' part MD5s and hashes only the missing ones`() {
        // the CDN's part sizes are 32 MiB and 1 GiB; a small file with a
        // 32 MiB ETag of one part is too small to tell them apart, so this
        // uses a real 32 MiB part count over a sparse file
        val partSize = 32L shl 20
        val size = 3 * partSize + 5
        val f = File(dir, "big.mp4")
        java.io.RandomAccessFile(f, "rw").use { raf ->
            raf.setLength(size)
            raf.seek(partSize + 17)
            raf.write(source, 0, 4096)
        }
        val zeros = MessageDigest.getInstance("MD5")
        val buf = ByteArray(1 shl 20)
        var left = partSize
        while (left > 0) {
            val n = minOf(left, buf.size.toLong()).toInt()
            zeros.update(buf, 0, n)
            left -= n
        }
        val zeroPart = hex(zeros.digest())
        // part 1 (holding the source's bytes) is the one a range left out
        val known = mapOf(0L to zeroPart, 2L to zeroPart, 3L to "0".repeat(32))
        val eTag = "\"${"a".repeat(32)}-4\""
        val done = FinishDigests.complete(f, eTag, size, known)!!
        assertEquals(partSize, done.first)
        assertEquals(setOf(0L, 1L, 2L, 3L), done.second.keys)
        assertEquals(zeroPart, done.second[0])
        assertEquals("0".repeat(32), done.second[3]) // kept as the range made it
        val part1 = MessageDigest.getInstance("MD5")
        java.io.RandomAccessFile(f, "r").use { raf ->
            raf.seek(partSize)
            var rest = partSize
            while (rest > 0) {
                val n = raf.read(buf, 0, minOf(rest, buf.size.toLong()).toInt())
                part1.update(buf, 0, n)
                rest -= n
            }
        }
        assertEquals(hex(part1.digest()), done.second[1])
    }

    @Test
    fun `every part known reads nothing`() {
        val partSize = 32L shl 20
        val size = 2 * partSize
        val f = File(dir, "known.mp4")
        java.io.RandomAccessFile(f, "rw").use { it.setLength(size) }
        val known = mapOf(0L to "1".repeat(32), 1L to "2".repeat(32))
        var asked = 0
        val done = FinishDigests.complete(f, "\"${"b".repeat(32)}-2\"", size, known) { asked++; true }!!
        assertEquals(known, done.second)
        assertEquals(0, asked)
    }

    @Test
    fun `nothing is done for an ETag of no known form, a wrong size, or past the limit`() {
        val f = file()
        val size = source.size.toLong()
        assertNull(FinishDigests.complete(f, null, size, emptyMap()))
        assertNull(FinishDigests.complete(f, "W/\"${md5(0, source.size)}\"", size, emptyMap()))
        assertNull(FinishDigests.complete(f, "\"not-an-etag\"", size, emptyMap()))
        assertNull(FinishDigests.complete(f, "\"${md5(0, source.size)}\"", size + 1, emptyMap()))
        assertNull(FinishDigests.complete(f, "\"${md5(0, source.size)}\"", size, emptyMap(), limit = size - 1))
    }

    @Test
    fun `a stop between reads gives nothing, not half an MD5`() {
        val f = file()
        var reads = 0
        val done = FinishDigests.complete(f, "\"${md5(0, source.size)}\"", source.size.toLong(), emptyMap()) {
            reads++ < 0
        }
        assertNull(done)
    }

    @Test
    fun `the ETag's part count decides the part size, as the app's check does`() {
        assertEquals(32L shl 20, InPlaceTarget.partSizeOf(multipartETag(1 shl 20).replace(Regex("-\\d+"), "-3"), (32L shl 20) * 3))
        assertTrue(FinishDigests.isPlainMd5("\"${md5(0, 10)}\""))
        assertTrue(!FinishDigests.isPlainMd5("\"${md5(0, 10)}-2\""))
    }

    // InPlaceFinish.step (item 20): a resume that finds every range done

    @Test
    fun `every range done, a whole shared file is renamed`() {
        val shared = file(".film.mp4.0.chunk.mp4")
        val out = File(dir, "film.mp4")
        assertEquals(InPlaceFinish.Step.RENAME, InPlaceFinish.step(shared, out, source.size.toLong()))
    }

    @Test
    fun `every range done, stopped after the rename, counts as renamed already, never started over`() {
        val shared = File(dir, ".film.mp4.0.chunk.mp4") // gone: it was renamed
        val out = file("film.mp4")
        assertEquals(InPlaceFinish.Step.RENAMED_ALREADY, InPlaceFinish.step(shared, out, source.size.toLong()))
    }

    @Test
    fun `a shared file that isn't whole, or none at all, is not whole`() {
        val total = source.size.toLong()
        val out = File(dir, "film.mp4")
        val short = file(".film.mp4.0.chunk.mp4", source.copyOf(source.size - 1))
        assertEquals(InPlaceFinish.Step.NOT_WHOLE, InPlaceFinish.step(short, out, total))
        short.delete()
        assertEquals(InPlaceFinish.Step.NOT_WHOLE, InPlaceFinish.step(short, out, total))
        // an old finished file of another size doesn't count as renamed
        file("film.mp4", source.copyOf(10))
        assertEquals(InPlaceFinish.Step.NOT_WHOLE, InPlaceFinish.step(short, out, total))
    }

    // InPlaceFinish.shortRanges (item 21): which ranges continue

    private fun marker(name: String, written: Long) =
        File(dir, name).apply { java.io.RandomAccessFile(this, "rw").use { it.setLength(written) } }

    @Test
    fun `only the ranges whose markers fall short continue, from their bytes`() {
        val ranges = listOf(
            InPlaceFinish.Range("c0", 100, marker("m0", 100)),
            InPlaceFinish.Range("c1", 100, marker("m1", 60)),
            InPlaceFinish.Range("c2", 100, marker("m2", 100)),
            InPlaceFinish.Range("c3", 101, null),
        )
        val short = InPlaceFinish.shortRanges(ranges)
        assertEquals(listOf("c1", "c3"), short.map { it.taskId })
        assertEquals(listOf(60L, 0L), short.map { it.written })
    }

    @Test
    fun `every marker full, nothing to continue (the file disagrees, start over)`() {
        val ranges = listOf(
            InPlaceFinish.Range("c0", 100, marker("m0", 100)),
            InPlaceFinish.Range("c1", 100, marker("m1", 100)),
        )
        assertTrue(InPlaceFinish.shortRanges(ranges).isEmpty())
    }
}

/** Cinemakom (patch T, docs/DOWNLOADS.md §13.29): a UIDT job's re-runs */
class MustWaitTest {
    @Test
    fun aResumedDownloadWaitsForOthersButNotForItsOwnSlot() {
        // one download at a time, the app's limit
        assertEquals(false, HoldingQueue.mustWait(0, 1, ownsSlot = false, othersWaiting = false))
        assertEquals(true, HoldingQueue.mustWait(1, 1, ownsSlot = false, othersWaiting = false))
        // paused a moment ago, its run still ending: the slot is its own
        assertEquals(false, HoldingQueue.mustWait(1, 1, ownsSlot = true, othersWaiting = false))
        // the one in line takes that slot first
        assertEquals(true, HoldingQueue.mustWait(1, 1, ownsSlot = true, othersWaiting = true))
        // two at a time (one connection)
        assertEquals(false, HoldingQueue.mustWait(1, 2, ownsSlot = false, othersWaiting = false))
    }
}

class UidtReRunTest {
    @Test
    fun `a first run, a new enqueue, and a job from before patch T all run`() {
        assertTrue(!UidtReRuns.isReRun(null, "a"))
        assertTrue(!UidtReRuns.isReRun("a", "b"))
        assertTrue(!UidtReRuns.isReRun("a", null))
        assertTrue(!UidtReRuns.isReRun(null, null))
    }

    @Test
    fun `the same job run again is a re-run`() {
        assertTrue(UidtReRuns.isReRun("a", "a"))
    }
}
