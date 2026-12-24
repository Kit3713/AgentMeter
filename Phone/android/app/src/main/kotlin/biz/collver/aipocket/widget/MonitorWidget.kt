package biz.collver.aipocket.widget

import android.appwidget.AppWidgetManager
import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.DpSize
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.ImageProvider
import androidx.glance.LocalSize
import androidx.glance.action.actionStartActivity
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.SizeMode
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.color.ColorProvider
import androidx.glance.layout.Alignment
import androidx.glance.layout.Box
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.Spacer
import androidx.glance.layout.fillMaxHeight
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.height
import androidx.glance.layout.padding
import androidx.glance.layout.width
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextStyle
import biz.collver.aipocket.Feed
import biz.collver.aipocket.Format
import biz.collver.aipocket.MainActivity
import biz.collver.aipocket.ModelStatus
import biz.collver.aipocket.R
import biz.collver.aipocket.Store
import biz.collver.aipocket.ui.AccentTeal
import biz.collver.aipocket.ui.AlertRed
import biz.collver.aipocket.ui.BusyGreen
import biz.collver.aipocket.ui.PrimaryText
import biz.collver.aipocket.ui.SoftText
import biz.collver.aipocket.ui.WarnOrange
import kotlin.math.roundToInt

private fun fixedColor(color: Color) = ColorProvider(day = color, night = color)

private data class WidgetLimitEntry(
    val serviceName: String,
    val windowLabel: String,
    val leftPercent: Double,
)

class MonitorWidget : GlanceAppWidget() {

    override val sizeMode: SizeMode = SizeMode.Responsive(
        setOf(SMALL_SIZE, MEDIUM_SIZE),
    )

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val store = Store(context)
        provideContent {
            val rev by Store.revision.collectAsState()
            val snapshot = remember(rev) { store.readSnapshot() }
            val size = LocalSize.current

            Box(
                modifier = GlanceModifier
                    .fillMaxSize()
                    .background(ImageProvider(R.drawable.widget_bg))
                    .clickable(actionStartActivity<MainActivity>())
                    .padding(12.dp),
            ) {
                when {
                    snapshot.address == null -> UnconfiguredWidgetContent()
                    size.width < 200.dp -> SmallWidgetContent(feed = snapshot.lastFeed)
                    else -> MediumWidgetContent(feed = snapshot.lastFeed)
                }
            }
        }
    }

    companion object {
        val SMALL_SIZE = DpSize(110.dp, 110.dp)
        val MEDIUM_SIZE = DpSize(250.dp, 130.dp)
    }
}

@Composable
private fun UnconfiguredWidgetContent() {
    Column(
        modifier = GlanceModifier.fillMaxSize(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = "AI Pocket Monitor",
            style = TextStyle(
                color = fixedColor(PrimaryText),
                fontSize = 14.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
        Spacer(modifier = GlanceModifier.height(4.dp))
        Text(
            text = "Tap to set address",
            style = TextStyle(
                color = fixedColor(AccentTeal),
                fontSize = 12.sp,
            ),
            maxLines = 2,
        )
    }
}

@Composable
private fun SmallWidgetContent(feed: Feed?) {
    val models = feed?.models.orEmpty()
    val modelsWorking = if (models.isNotEmpty()) {
        "${models.count { it.busy == true }} of ${models.size}"
    } else {
        Format.DASH
    }

    val macStale = Format.isStale(feed?.mac?.seen, feed?.now)
    val lowest = if (macStale) null else extractLimitEntries(feed).minByOrNull { it.leftPercent }
    val timeText = Format.formatWidgetTime(feed?.now)

    Column(
        modifier = GlanceModifier.fillMaxSize(),
    ) {
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "AI Pocket",
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                    fontWeight = FontWeight.Medium,
                ),
                maxLines = 1,
                modifier = GlanceModifier.defaultWeight(),
            )
            Text(
                text = timeText,
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                ),
                maxLines = 1,
            )
        }

        Spacer(modifier = GlanceModifier.height(6.dp))

        Text(
            text = "Models working",
            style = TextStyle(
                color = fixedColor(SoftText),
                fontSize = 11.sp,
            ),
            maxLines = 1,
        )
        Text(
            text = modelsWorking,
            style = TextStyle(
                color = fixedColor(PrimaryText),
                fontSize = 17.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )

        Spacer(modifier = GlanceModifier.height(6.dp))

        if (macStale) {
            Text(
                text = "Lowest limit",
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                ),
                maxLines = 1,
            )
            Text(
                text = "Mac stale",
                style = TextStyle(
                    color = fixedColor(WarnOrange),
                    fontSize = 13.sp,
                    fontWeight = FontWeight.Medium,
                ),
                maxLines = 1,
            )
        } else if (lowest != null) {
            val pct = lowest.leftPercent.coerceIn(0.0, 100.0).roundToInt()
            val color = limitColor(lowest.leftPercent)
            val prefix = if (lowest.leftPercent <= 20.0) "! " else ""
            Text(
                text = "${lowest.serviceName} · ${lowest.windowLabel}",
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                ),
                maxLines = 1,
            )
            Text(
                text = "$prefix$pct% left",
                style = TextStyle(
                    color = fixedColor(color),
                    fontSize = 15.sp,
                    fontWeight = FontWeight.Bold,
                ),
                maxLines = 1,
            )
        } else {
            Text(
                text = "Lowest limit",
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                ),
                maxLines = 1,
            )
            Text(
                text = Format.DASH,
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 14.sp,
                ),
                maxLines = 1,
            )
        }
    }
}

@Composable
private fun MediumWidgetContent(feed: Feed?) {
    val models = feed?.models.orEmpty()
        .filter { it.name != null || it.speed != null }
        .take(4)
    val macStale = Format.isStale(feed?.mac?.seen, feed?.now)
    val limitEntries = if (macStale) emptyList() else extractLimitEntries(feed).take(4)
    val timeText = Format.formatWidgetTime(feed?.now)
    val totalModels = feed?.models?.size ?: 0
    val busyCount = feed?.models?.count { it.busy == true } ?: 0
    val headerSummary = if (totalModels > 0) {
        "AI Pocket · $busyCount/$totalModels working"
    } else {
        "AI Pocket Monitor"
    }

    Column(
        modifier = GlanceModifier.fillMaxSize(),
    ) {
        Row(
            modifier = GlanceModifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = headerSummary,
                style = TextStyle(
                    color = fixedColor(PrimaryText),
                    fontSize = 12.sp,
                    fontWeight = FontWeight.Bold,
                ),
                maxLines = 1,
                modifier = GlanceModifier.defaultWeight(),
            )
            Text(
                text = timeText,
                style = TextStyle(
                    color = fixedColor(SoftText),
                    fontSize = 11.sp,
                ),
                maxLines = 1,
            )
        }

        Spacer(modifier = GlanceModifier.height(6.dp))

        Row(
            modifier = GlanceModifier.fillMaxSize(),
        ) {
            // Left panel: up to 4 models with speed
            Column(
                modifier = GlanceModifier
                    .defaultWeight()
                    .fillMaxHeight()
                    .background(ImageProvider(R.drawable.widget_card_bg))
                    .padding(8.dp),
            ) {
                Text(
                    text = "Models (tok/s)",
                    style = TextStyle(
                        color = fixedColor(SoftText),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(4.dp))
                if (models.isEmpty()) {
                    Text(
                        text = Format.DASH,
                        style = TextStyle(
                            color = fixedColor(SoftText),
                            fontSize = 12.sp,
                        ),
                    )
                } else {
                    models.forEach { model ->
                        WidgetModelRow(model)
                    }
                }
            }

            Spacer(modifier = GlanceModifier.width(8.dp))

            // Right panel: limits
            Column(
                modifier = GlanceModifier
                    .defaultWeight()
                    .fillMaxHeight()
                    .background(ImageProvider(R.drawable.widget_card_bg))
                    .padding(8.dp),
            ) {
                Text(
                    text = "Limits",
                    style = TextStyle(
                        color = fixedColor(SoftText),
                        fontSize = 10.sp,
                        fontWeight = FontWeight.Medium,
                    ),
                    maxLines = 1,
                )
                Spacer(modifier = GlanceModifier.height(4.dp))
                when {
                    macStale -> {
                        Text(
                            text = "Mac last seen ${Format.formatAge(feed?.mac?.seen, feed?.now)}",
                            style = TextStyle(
                                color = fixedColor(WarnOrange),
                                fontSize = 11.sp,
                            ),
                            maxLines = 2,
                        )
                    }
                    limitEntries.isEmpty() -> {
                        Text(
                            text = Format.DASH,
                            style = TextStyle(
                                color = fixedColor(SoftText),
                                fontSize = 12.sp,
                            ),
                        )
                    }
                    else -> {
                        limitEntries.forEach { entry ->
                            WidgetLimitRow(entry)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun WidgetModelRow(model: ModelStatus) {
    val isBusy = model.busy == true
    val dotText = if (isBusy) "● " else "○ "
    val dotColor = if (isBusy) BusyGreen else SoftText
    val name = model.name?.takeIf { it.isNotBlank() } ?: Format.DASH
    val speed = Format.formatSpeedWhole(model.speed)
    val speedColor = if (isBusy) PrimaryText else SoftText

    Row(
        modifier = GlanceModifier
            .fillMaxWidth()
            .padding(vertical = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = dotText,
            style = TextStyle(
                color = fixedColor(dotColor),
                fontSize = 10.sp,
            ),
            maxLines = 1,
        )
        Text(
            text = name,
            style = TextStyle(
                color = fixedColor(PrimaryText),
                fontSize = 11.sp,
            ),
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
        )
        Spacer(modifier = GlanceModifier.width(4.dp))
        Text(
            text = speed,
            style = TextStyle(
                color = fixedColor(speedColor),
                fontSize = 12.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}

@Composable
private fun WidgetLimitRow(entry: WidgetLimitEntry) {
    val pct = entry.leftPercent.coerceIn(0.0, 100.0).roundToInt()
    val color = limitColor(entry.leftPercent)
    val prefix = if (entry.leftPercent <= 20.0) "! " else ""

    Row(
        modifier = GlanceModifier
            .fillMaxWidth()
            .padding(vertical = 1.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Text(
            text = "${entry.serviceName} ${entry.windowLabel}",
            style = TextStyle(
                color = fixedColor(PrimaryText),
                fontSize = 11.sp,
            ),
            maxLines = 1,
            modifier = GlanceModifier.defaultWeight(),
        )
        Spacer(modifier = GlanceModifier.width(4.dp))
        Text(
            text = "$prefix$pct%",
            style = TextStyle(
                color = fixedColor(color),
                fontSize = 11.sp,
                fontWeight = FontWeight.Bold,
            ),
            maxLines = 1,
        )
    }
}

private fun extractLimitEntries(feed: Feed?): List<WidgetLimitEntry> {
    val result = mutableListOf<WidgetLimitEntry>()
    feed?.limits.orEmpty().forEach { service ->
        val serviceName = service.name?.takeIf { it.isNotBlank() } ?: "Limit"
        service.windows.orEmpty().forEach { window ->
            val left = window.left?.takeIf { it.isFinite() }
            if (left != null) {
                result.add(
                    WidgetLimitEntry(
                        serviceName = serviceName,
                        windowLabel = window.label?.takeIf { it.isNotBlank() }.orEmpty(),
                        leftPercent = left,
                    ),
                )
            }
        }
    }
    return result
}

private fun limitColor(left: Double): Color = when {
    left <= 5.0 -> AlertRed
    left <= 20.0 -> WarnOrange
    else -> AccentTeal
}

class MonitorWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget: GlanceAppWidget = MonitorWidget()

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        WidgetWorkScheduler.onWidgetEnabledOrUpdated(context)
    }

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray,
    ) {
        super.onUpdate(context, appWidgetManager, appWidgetIds)
        WidgetWorkScheduler.onWidgetEnabledOrUpdated(context)
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        WidgetWorkScheduler.cancelPeriodic(context)
    }
}
