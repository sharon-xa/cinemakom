package com.bbflight.background_downloader

import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** Cinemakom (patch Z): when a series' notification group ends */
class VerdictGroupTest {
    private val series = VerdictGroup.keyFor("1")
    private val summaryId = "$series:summary".hashCode()

    @Test
    fun staysWhileAnotherEpisodeIsShown() {
        val shown = listOf(summaryId to series, 10 to series, 11 to series)
        assertFalse(VerdictGroup.endsWithout(10, series, shown))
    }

    @Test
    fun endsWithItsLastEpisode() {
        val other = VerdictGroup.keyFor("2")
        assertNotEquals(series, other)
        val shown = listOf(summaryId to series, 10 to series, 20 to other, 30 to null)
        assertTrue(VerdictGroup.endsWithout(10, series, shown))
    }

    @Test
    fun endsWhenTheOthersWereJustRemoved() {
        // Delete all: Android still lists the ones removed a moment ago
        val shown = listOf(summaryId to series, 10 to series, 11 to series, 12 to series)
        assertFalse(VerdictGroup.endsWithout(11, series, shown, setOf(10)))
        assertTrue(VerdictGroup.endsWithout(12, series, shown, setOf(10, 11)))
    }
}
