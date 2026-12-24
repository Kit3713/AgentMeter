package biz.collver.aipocket.widget

import android.content.Context
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.updateAll
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import biz.collver.aipocket.FeedClient
import biz.collver.aipocket.FeedResult
import biz.collver.aipocket.Store
import kotlinx.coroutines.CancellationException
import java.util.concurrent.TimeUnit

class WidgetRefreshWorker(
    appContext: Context,
    params: WorkerParameters,
) : CoroutineWorker(appContext, params) {

    override suspend fun doWork(): Result {
        return try {
            val glanceIds = GlanceAppWidgetManager(applicationContext)
                .getGlanceIds(MonitorWidget::class.java)
            if (glanceIds.isEmpty()) {
                WidgetWorkScheduler.cancelPeriodic(applicationContext)
                return Result.success()
            }

            val store = Store(applicationContext)
            val address = store.getAddress()
            if (address == null) {
                MonitorWidget().updateAll(applicationContext)
                return Result.success()
            }

            when (val result = FeedClient.fetch(address)) {
                is FeedResult.Success -> {
                    store.saveLastGoodFeed(
                        rawJson = result.rawJson,
                        fetchedAtSec = result.fetchedAtEpochSec,
                    )
                }
                is FeedResult.Error -> {
                    // Keep last good cached feed on failure
                }
            }
            MonitorWidget().updateAll(applicationContext)
            Result.success()
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            Result.success()
        }
    }
}

object WidgetWorkScheduler {
    private const val PERIODIC_WORK_NAME = "biz.collver.aipocket.WIDGET_REFRESH_PERIODIC"
    private const val IMMEDIATE_WORK_NAME = "biz.collver.aipocket.WIDGET_REFRESH_NOW"
    private const val REFRESH_INTERVAL_MINUTES = 20L

    private fun networkConstraints(): Constraints =
        Constraints.Builder()
            .setRequiredNetworkType(NetworkType.CONNECTED)
            .build()

    fun enqueuePeriodic(context: Context) {
        val appContext = context.applicationContext
        val request = PeriodicWorkRequestBuilder<WidgetRefreshWorker>(
            REFRESH_INTERVAL_MINUTES,
            TimeUnit.MINUTES,
        )
            .setConstraints(networkConstraints())
            .build()

        WorkManager.getInstance(appContext).enqueueUniquePeriodicWork(
            PERIODIC_WORK_NAME,
            ExistingPeriodicWorkPolicy.KEEP,
            request,
        )
    }

    fun enqueueImmediate(context: Context) {
        val appContext = context.applicationContext
        val request = OneTimeWorkRequestBuilder<WidgetRefreshWorker>()
            .setConstraints(networkConstraints())
            .build()

        WorkManager.getInstance(appContext).enqueueUniqueWork(
            IMMEDIATE_WORK_NAME,
            ExistingWorkPolicy.KEEP,
            request,
        )
    }

    fun cancelPeriodic(context: Context) {
        val appContext = context.applicationContext
        WorkManager.getInstance(appContext).cancelUniqueWork(PERIODIC_WORK_NAME)
    }

    fun onWidgetEnabledOrUpdated(context: Context) {
        val appContext = context.applicationContext
        if (Store(appContext).getAddress() != null) {
            enqueuePeriodic(appContext)
            enqueueImmediate(appContext)
        }
    }

    suspend fun sync(context: Context, forceWidgetUpdate: Boolean) {
        val appContext = context.applicationContext
        try {
            val hasWidgets = GlanceAppWidgetManager(appContext)
                .getGlanceIds(MonitorWidget::class.java)
                .isNotEmpty()
            val hasAddress = Store(appContext).getAddress() != null

            if (hasWidgets && hasAddress) {
                enqueuePeriodic(appContext)
            } else {
                cancelPeriodic(appContext)
            }

            if (forceWidgetUpdate && hasWidgets) {
                MonitorWidget().updateAll(appContext)
            }
        } catch (ce: CancellationException) {
            throw ce
        } catch (_: Throwable) {
            // Ignore widget manager / WorkManager errors so UI never crashes
        }
    }
}
