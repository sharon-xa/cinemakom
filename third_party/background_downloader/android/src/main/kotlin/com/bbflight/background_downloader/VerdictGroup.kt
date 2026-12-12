package com.bbflight.background_downloader

import android.annotation.SuppressLint
import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import androidx.core.app.NotificationCompat
import androidx.core.app.NotificationManagerCompat

/**
 * Cinemakom (patch Z, docs/DOWNLOADS.md §13.35): the "Downloaded"
 * notifications of one series are one Android group, which shows as a single
 * card that opens to its episodes.
 *
 * Android draws a group only when it has a summary notification. It is posted
 * with the group's first episode and goes with its last.
 */
internal object VerdictGroup {
    private const val keyPrefix = "verdictGroup:"

    /**
     * Removed, but maybe still among the active ones: Android takes a moment,
     * and Delete all removes a season at once. Without this each saw the
     * others, and an empty card stayed
     */
    private val removed = mutableSetOf<Int>()

    /** The Android group of the app's group [id] */
    fun keyFor(id: String): String = "$keyPrefix$id"

    private fun summaryIdFor(key: String): Int = "$key:summary".hashCode()

    /**
     * Whether the summary of group [key] goes once notification [removedId]
     * is gone: nothing else in [shown] (ID to group) is in it, apart from
     * those [removed] before it
     */
    fun endsWithout(
        removedId: Int,
        key: String,
        shown: List<Pair<Int, String?>>,
        removed: Set<Int> = emptySet()
    ): Boolean = shown.none { (id, group) ->
        group == key && id != removedId && id != summaryIdFor(key) && id !in removed
    }

    /** Notification [id] is about to be shown (again) */
    @Synchronized
    fun willShow(id: Int) {
        removed.remove(id)
    }

    /** Shows the summary of group [key], called [title], over its [child] */
    @SuppressLint("MissingPermission") // the child was just shown
    @Synchronized
    fun showSummary(context: Context, key: String, title: String, child: Notification) {
        val summary = NotificationCompat.Builder(
            context, NotificationCompat.getChannelId(child) ?: return
        )
            .setSmallIcon(R.drawable.outline_download_done_24)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentTitle(title)
            .setContentIntent(child.contentIntent)
            .setGroup(key)
            .setGroupSummary(true)
            .setGroupAlertBehavior(NotificationCompat.GROUP_ALERT_CHILDREN)
            .setOnlyAlertOnce(true)
            // Swiping away the last episode takes the empty card too
            .setAutoCancel(true)
            .build()
        NotificationManagerCompat.from(context).notify(summaryIdFor(key), summary)
    }

    /**
     * Removes notification [id], and its group's summary when it was the last.
     * The summary never goes before: Android removes a group with it.
     */
    @Synchronized
    fun cancel(context: Context, id: Int) {
        val manager =
            context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val shown = try {
            manager.activeNotifications.map { it.id to it.notification.group }
        } catch (_: Exception) {
            emptyList()
        }
        removed.retainAll(shown.map { it.first }.toSet())
        manager.cancel(id)
        val key = shown.firstOrNull { it.first == id }?.second ?: return
        val ends = key.startsWith(keyPrefix) && endsWithout(id, key, shown, removed)
        removed.add(id)
        if (ends) {
            manager.cancel(summaryIdFor(key))
        }
    }
}
