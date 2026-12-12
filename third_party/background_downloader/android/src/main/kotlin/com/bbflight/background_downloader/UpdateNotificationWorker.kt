package com.bbflight.background_downloader

import android.content.Context
import androidx.core.app.NotificationManagerCompat
import androidx.work.WorkerParameters
import kotlinx.serialization.json.Json

/**
 * Worker that updates the notification for a task, given a
 * NotificationConfig and a TaskStatus.
 *
 * Used to update a task notification initiated from the Dart side, when
 * no actual TaskWorker is active for the task, e.g. when failing for the
 * last time on retry.  We need a [TaskWorker] in order to call the
 * [NotificationService] to update the associated notification.
 *
 * Note this implementation is only valid for two situations:
 * - taskStatus is null -> deletes the notification
 * - taskStatus is TaskStatus.failed -> displays error notification if needed
 */
class UpdateNotificationWorker(applicationContext: Context, workerParams: WorkerParameters) :
    TaskWorker(applicationContext, workerParams) {

    companion object {
        const val keyTaskStatusOrdinal = "taskStatusOrdinal"

        // Cinemakom (patch H): the app's own "Downloaded" or "Damaged" after
        // its check of the finished file, apart from the engine's notification
        const val keyVerdict = "verdict"

        // Cinemakom (patch Z): the series an episode's verdict is grouped under
        const val keyVerdictGroupId = "verdictGroupId"
        const val keyVerdictGroupTitle = "verdictGroupTitle"

        fun verdictNotificationIdFor(taskId: String): Int = "verdict:$taskId".hashCode()
    }

    /** Cinemakom (patch H): set when this worker posts or removes a verdict */
    var verdictNotificationId: Int? = null

    /** Cinemakom (patch Z): [VerdictGroup]'s key and title, null for none */
    var verdictGroup: Pair<String, String>? = null

    override suspend fun doWork(): Result {
        task = bdJson.decodeFromString(inputData.getString(keyTask)!!)
        notificationConfigJsonString = inputData.getString(keyNotificationConfig)
        notificationConfig =
            if (notificationConfigJsonString != null) bdJson.decodeFromString(notificationConfigJsonString!!) else null
        val taskStatusOrdinal = inputData.getInt(keyTaskStatusOrdinal, -1)
        notificationId = task.taskId.hashCode()
        if (inputData.getBoolean(keyVerdict, false)) {
            notificationId = verdictNotificationIdFor(task.taskId)
            verdictNotificationId = notificationId
            verdictGroup = inputData.getString(keyVerdictGroupId)?.let { id ->
                VerdictGroup.keyFor(id) to (inputData.getString(keyVerdictGroupTitle) ?: "")
            }
        }
        if (taskStatusOrdinal == -1) {
            // delete notification
            if (verdictNotificationId == null) {
                with(NotificationManagerCompat.from(applicationContext)) {
                    cancel(notificationId)
                }
            } else {
                VerdictGroup.cancel(applicationContext, notificationId) // patch Z
                NotificationTapStore.remove(applicationContext, notificationId)
            }
        } else {
            // update notification for this taskStatus
            val taskStatus = TaskStatus.entries[taskStatusOrdinal]
            if (verdictNotificationId != null) {
                // Cinemakom (docs/DOWNLOADS.md §13.26): the app's verdict is the
                // last word on the task, so the engine's own last notification
                // goes ("Download paused" stayed beside "Downloaded" when the
                // last thing the engine said was a pause)
                with(NotificationManagerCompat.from(applicationContext)) {
                    cancel(task.taskId.hashCode())
                }
            }
            NotificationService.updateNotification(this, taskStatus)
        }
        return Result.success()
    }
}
