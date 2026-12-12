package com.bbflight.background_downloader

import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import java.security.MessageDigest
import kotlin.random.Random

/** Cinemakom (patch P, docs/DOWNLOADS.md §13.25): part MD5s made while writing */
class PartHasherTest {
    private lateinit var dir: File
    private lateinit var target: File
    private lateinit var partsDir: File
    private val partSize = 64L * 1024
    private val source = Random(11).nextBytes(1_000_003) // 16 parts, the last short

    @Before
    fun setUp() {
        dir = Files.createTempDirectory("parts").toFile()
        target = File(dir, ".film.mp4.0.chunk.mp4")
        partsDir = File(dir, "md5/parent")
        PartHasher.cache.clear()
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
        PartHasher.cache.clear()
    }

    private fun hex(b: ByteArray) = b.joinToString("") { "%02x".format(it) }
    private fun md5(from: Int, to: Int) =
        hex(MessageDigest.getInstance("MD5").apply { update(source, from, to - from) }.digest())

    private val partCount = ((source.size + partSize - 1) / partSize).toInt()
    private fun expected(k: Int) = md5((k * partSize).toInt(), minOf(((k + 1) * partSize).toInt(), source.size))

    private fun stream(range: LongRange, id: String, done: Long = 0, fresh: Boolean = done == 0L) =
        InPlaceOutputStream(
            target = target,
            offset = range.first + done,
            marker = File(dir, "marker$id"),
            markerBase = done,
            fresh = fresh,
            blockSize = 10_000,
            markEvery = 50_000,
            hasher = PartHasher(
                target, partSize, source.size.toLong(), range.first, range.last,
                File(partsDir, id), cacheKey = id
            )
        )

    private fun feed(out: InPlaceOutputStream, range: LongRange, start: Long, end: Long) {
        var at = (range.first + start).toInt()
        val stop = (range.first + end).toInt()
        var piece = 7
        while (at < stop) {
            val n = minOf(piece, stop - at)
            out.write(source, at, n)
            at += n
            piece = piece * 5 % 30_011 + 1
        }
    }

    private fun merged(): Map<Long, String> {
        val into = File(dir, "md5/parent.parts")
        assertTrue(PartHasher.merge(partsDir, partSize, source.size.toLong(), into))
        val lines = into.readLines()
        assertEquals("$partSize ${source.size}", lines.first())
        return lines.drop(1).associate { l -> l.split(" ").let { it[0].toLong() to it[1] } }
    }

    /** Ranges on part boundaries, as createChunks makes them with a multipart ETag */
    private fun aligned(n: Int): List<LongRange> {
        var offset = 0L
        return (0 until n).map { i ->
            val parts = partCount / n + if (i < partCount % n) 1 else 0
            val size = minOf(parts * partSize, source.size - offset)
            val r = offset until offset + size
            offset += size
            r
        }
    }

    @Test
    fun alignedRangesGiveEveryPart() {
        val ranges = aligned(4)
        val outs = ranges.mapIndexed { i, r -> stream(r, "r$i") }
        var at = 0L
        while (ranges.any { at < it.count() }) {
            ranges.forEachIndexed { i, r ->
                if (at < r.count()) feed(outs[i], r, at, minOf(at + 30_000, r.count().toLong()))
            }
            at += 30_000
        }
        outs.forEach { it.close() }
        val parts = merged()
        assertEquals(partCount, parts.size)
        for (k in 0 until partCount) assertEquals(expected(k), parts[k.toLong()])
        assertTrue(!partsDir.exists())
    }

    @Test
    fun aResumeWithinAPartGoesOnFromTheCacheOrTheFile() {
        val ranges = aligned(2)
        // first run: stops within a part
        ranges.forEachIndexed { i, r -> stream(r, "r$i").use { feed(it, r, 0, 100_000) } }
        // range 0 goes on in this process (the cache), range 1 after the app was killed
        PartHasher.cache.remove("r1")
        ranges.forEachIndexed { i, r ->
            val done = File(dir, "markerr$i").length()
            stream(r, "r$i", done).use { feed(it, r, done, r.count().toLong()) }
        }
        val parts = merged()
        assertEquals(partCount, parts.size)
        for (k in 0 until partCount) assertEquals(expected(k), parts[k.toLong()])
    }

    @Test
    fun unalignedRangesLeaveTheBoundaryPartsOut() {
        val size = source.size / 3
        val ranges = listOf(0L until size.toLong(), size.toLong() until 2L * size, 2L * size until source.size.toLong())
        ranges.forEachIndexed { i, r -> stream(r, "r$i").use { feed(it, r, 0, r.count().toLong()) } }
        val parts = merged()
        for (k in 0 until partCount) {
            val start = k * partSize
            val end = minOf((k + 1) * partSize, source.size.toLong()) - 1
            val whole = ranges.any { start >= it.first && end <= it.last }
            assertEquals(if (whole) expected(k) else null, parts[k.toLong()])
        }
        assertTrue(parts.size < partCount)
    }

    @Test
    fun aFreshRunDropsTheRangesOldParts() {
        val r = aligned(1).first()
        stream(r, "r0").use { feed(it, r, 0, 200_000) }
        assertTrue(File(partsDir, "r0").readLines().size == 3)
        stream(r, "r0", 0, fresh = true).use { feed(it, r, 0, 10) }
        assertTrue(!File(partsDir, "r0").exists())
    }

    @Test
    fun thePartSizeComesFromTheETag() {
        val md5 = "0123456789abcdef0123456789abcdef"
        assertEquals(32L shl 20, InPlaceTarget.partSizeOf("\"$md5-72\"", 2_414_553_511))
        assertEquals(1L shl 30, InPlaceTarget.partSizeOf("\"$md5-28\"", 29_901_349_360))
        assertEquals(1L shl 30, InPlaceTarget.partSizeOf("\"$md5-1\"", 900_000_000))
        assertEquals(0L, InPlaceTarget.partSizeOf("\"$md5\"", 900_000_000))
        assertEquals(0L, InPlaceTarget.partSizeOf("\"$md5-5\"", 900_000_000))
        assertEquals(0L, InPlaceTarget.partSizeOf("W/\"$md5-28\"", 29_901_349_360))
        assertEquals(0L, InPlaceTarget.partSizeOf(null, 10))
    }

    @Test
    fun moreRangesThanPartsFallBackToOneEach() {
        val gib = 1L shl 30
        // 4 ranges, the default: as asked, whatever the parts
        for (parts in 0L..28L) assertEquals(4, InPlaceTarget.rangesFor(4, 5 * gib, parts))
        assertEquals(2, InPlaceTarget.rangesFor(2, 5 * gib, 5))
        // 6 ranges: a range a part between 4 and 6 parts, so each is hashed
        assertEquals(6, InPlaceTarget.rangesFor(6, 15 * gib, 15))
        assertEquals(6, InPlaceTarget.rangesFor(6, 6 * gib, 6))
        assertEquals(5, InPlaceTarget.rangesFor(6, 5 * gib, 5))
        assertEquals(4, InPlaceTarget.rangesFor(6, 4 * gib, 4))
        // fewer parts than 4 ranges: not aligned at 4 either
        assertEquals(6, InPlaceTarget.rangesFor(6, 3 * gib, 3))
        assertEquals(6, InPlaceTarget.rangesFor(6, gib, 0))
        assertEquals(3, InPlaceTarget.rangesFor(6, 3, 0))
    }
}
