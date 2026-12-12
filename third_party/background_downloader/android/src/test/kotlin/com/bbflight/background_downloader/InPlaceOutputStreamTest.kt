package com.bbflight.background_downloader

import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Before
import org.junit.Test
import java.io.File
import java.nio.file.Files
import kotlin.random.Random

/** Cinemakom (patch O, docs/DOWNLOADS.md §13.24): ranges written in place */
class InPlaceOutputStreamTest {
    private lateinit var dir: File
    private lateinit var target: File
    private val source = Random(7).nextBytes(10_000_003)

    @Before
    fun setUp() {
        dir = Files.createTempDirectory("inplace").toFile()
        target = File(dir, ".film.mp4.0.chunk.mp4")
    }

    @After
    fun tearDown() {
        dir.deleteRecursively()
    }

    private fun ranges(n: Int): List<LongRange> {
        val size = source.size / n
        return (0 until n).map { i ->
            val from = i.toLong() * size
            val to = if (i == n - 1) source.size.toLong() - 1 else from + size - 1
            from..to
        }
    }

    private fun stream(range: LongRange, marker: File, done: Long = 0, fresh: Boolean = done == 0L) =
        InPlaceOutputStream(
            target = target,
            offset = range.first + done,
            marker = marker,
            markerBase = done,
            fresh = fresh,
            blockSize = 64 * 1024,
            markEvery = 256L * 1024,
        )

    /** Writes [range]'s bytes from [start] to [end] (relative) in uneven pieces */
    private fun feed(out: InPlaceOutputStream, range: LongRange, start: Int, end: Int) {
        var at = range.first.toInt() + start
        val stop = range.first.toInt() + end
        var piece = 1
        while (at < stop) {
            val n = minOf(piece, stop - at)
            out.write(source, at, n)
            at += n
            piece = piece * 3 % 20_011 + 1
        }
    }

    @Test
    fun fourRangesInterleavedMakeTheFile() {
        val parts = ranges(4)
        val markers = parts.indices.map { File(dir, "marker$it") }
        val outs = parts.mapIndexed { i, r -> stream(r, markers[i]) }
        // the ranges take turns, as four connections do
        val step = 100_000
        var at = 0
        while (parts.any { at < it.count() }) {
            parts.forEachIndexed { i, r ->
                val len = r.count()
                if (at < len) feed(outs[i], r, at, minOf(at + step, len))
            }
            at += step
        }
        outs.forEach { it.close() }
        assertArrayEquals(source, target.readBytes())
        parts.forEachIndexed { i, r -> assertEquals(r.count().toLong(), markers[i].length()) }
    }

    @Test
    fun theMarkerTrailsTheBytesUntilClosed() {
        val r = ranges(1).first()
        val marker = File(dir, "marker")
        val out = stream(r, marker)
        feed(out, r, 0, 300_000)
        // 256 KiB written in blocks of 64 KiB: marked at 256 KiB, the rest buffered or unmarked
        assertEquals(262_144L, marker.length())
        assert(marker.length() <= out.written)
        out.close()
        assertEquals(300_000L, marker.length())
    }

    @Test
    fun aResumeContinuesFromTheMarker() {
        val parts = ranges(2)
        val markers = parts.indices.map { File(dir, "marker$it") }
        // first run: half of each range, then paused
        parts.forEachIndexed { i, r ->
            stream(r, markers[i]).use { feed(it, r, 0, r.count() / 2) }
        }
        // the resume: from each marker's length
        parts.forEachIndexed { i, r ->
            val done = markers[i].length()
            assertEquals((r.count() / 2).toLong(), done)
            stream(r, markers[i], done).use { feed(it, r, done.toInt(), r.count()) }
        }
        assertArrayEquals(source, target.readBytes())
        parts.forEachIndexed { i, r -> assertEquals(r.count().toLong(), markers[i].length()) }
    }

    @Test
    fun aFreshRunStartsTheMarkerOver() {
        val r = ranges(1).first()
        val marker = File(dir, "marker")
        stream(r, marker).use { feed(it, r, 0, 500_000) }
        assertEquals(500_000L, marker.length())
        stream(r, marker, done = 0, fresh = true).use { feed(it, r, 0, 10) }
        assertEquals(10L, marker.length())
    }

    @Test
    fun singleBytesAreWritten() {
        val r = 0L..9L
        val marker = File(dir, "marker")
        stream(r, marker).use { out -> for (i in 0..9) out.write(source[i].toInt()) }
        assertArrayEquals(source.copyOfRange(0, 10), target.readBytes())
        assertEquals(10L, marker.length())
    }

    /** A title with no subtitles: nothing made its folder before the video */
    @Test
    fun aFreshRangeMakesTheMissingFolder() {
        val inNewFolder = File(dir, "Films/A film/.A film 1080p.mp4.0.chunk.mp4")
        InPlaceOutputStream(
            target = inNewFolder, offset = 0, marker = File(dir, "new"), markerBase = 0, fresh = true
        ).use { it.write(source, 0, 1000) }
        assertEquals(1000L, inNewFolder.length())
    }
}
