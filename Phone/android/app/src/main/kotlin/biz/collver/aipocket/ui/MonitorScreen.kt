package biz.collver.aipocket.ui

import androidx.compose.ui.platform.LocalDensity
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.IntrinsicSize
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.asPaddingValues
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.pulltorefresh.PullToRefreshBox
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import biz.collver.aipocket.AgentStatus
import biz.collver.aipocket.Feed
import biz.collver.aipocket.Format
import biz.collver.aipocket.LimitService
import biz.collver.aipocket.LimitWindow
import biz.collver.aipocket.MachineStatus
import biz.collver.aipocket.ModelStatus
import biz.collver.aipocket.MonitorUiState
import biz.collver.aipocket.R
import biz.collver.aipocket.SavingsSection
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun MonitorScreen(
    uiState: MonitorUiState,
    onAutoRefreshSuspend: suspend () -> Unit,
    onTickClock: () -> Unit,
    onManualRefresh: () -> Unit,
    onOpenSettings: () -> Unit,
    demo: Boolean = false,
) {
    val lifecycleOwner = LocalLifecycleOwner.current
    LaunchedEffect(lifecycleOwner, uiState.savedAddress) {
        if (uiState.savedAddress == null) return@LaunchedEffect
        lifecycleOwner.lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            launch {
                while (true) {
                    delay(1_000L)
                    onTickClock()
                }
            }
            while (true) {
                onAutoRefreshSuspend()
                delay(10_000L)
            }
        }
    }

    val feed = uiState.feed
    val effectiveNow = Format.effectiveNowSec(
        feedNowSec = feed?.now,
        fetchedAtWallSec = uiState.lastFetchedAtSec,
        currentWallSec = uiState.currentWallSec,
    )

    val macSeen = feed?.mac?.seen
    val macStaleMessage: String? = if (Format.isStale(macSeen, effectiveNow)) {
        "Last seen ${Format.formatAge(macSeen, effectiveNow)}"
    } else {
        null
    }

    val contentAlpha = if (uiState.isOffline) 0.55f else 1f
    val bottomInset = WindowInsets.safeDrawing
        .only(WindowInsetsSides.Bottom)
        .asPaddingValues()
        .calculateBottomPadding()

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(BgDark)
            .windowInsetsPadding(
                WindowInsets.safeDrawing.only(WindowInsetsSides.Top + WindowInsetsSides.Horizontal),
            ),
        contentAlignment = Alignment.TopCenter,
    ) {
        PullToRefreshBox(
            isRefreshing = uiState.isManualRefreshing,
            onRefresh = onManualRefresh,
            modifier = Modifier
                .widthIn(max = 640.dp)
                .fillMaxSize(),
        ) {
            LazyColumn(
                modifier = Modifier.fillMaxSize(),
                contentPadding = PaddingValues(
                    start = 16.dp,
                    end = 16.dp,
                    top = 12.dp,
                    bottom = 24.dp + bottomInset,
                ),
                verticalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                // 1. Header: app name, "Updated 12s ago"; orange when older than 150 s.
                item(key = "header") {
                    HeaderSection(
                        feed = feed,
                        effectiveNow = effectiveNow,
                        isInitialFetching = uiState.isInitialFetching,
                        onOpenSettings = onOpenSettings,
                        demo = demo,
                    )
                }

                feed?.fleet?.let { fleet ->
                    item(key = "fleet") {
                        Text(
                            text = "Fleet · ${fleet.fresh} live · ${fleet.stale} stale · ${fleet.partial} partial",
                            color = if (fleet.stale > 0 || fleet.partial > 0) WarnOrange else SoftText,
                            style = MaterialTheme.typography.bodyMedium,
                        )
                    }
                }

                // Offline banner if last request failed
                if (uiState.isOffline) {
                    item(key = "offline_banner") {
                        OfflineBanner(
                            isRetrying = uiState.isManualRefreshing,
                            onRetry = onManualRefresh,
                        )
                    }
                }

                // 2. Four tiles: Tokens today, Active agents, Models working, Fastest now
                item(key = "tiles") {
                    SummaryTilesSection(
                        feed = feed,
                        macStaleMessage = macStaleMessage,
                        modifier = Modifier.alpha(contentAlpha),
                    )
                }

                // 3. Limits
                val hasLimits = !feed?.limits.isNullOrEmpty()
                if (macStaleMessage != null || hasLimits) {
                    item(key = "limits") {
                        LimitsCard(
                            limits = feed?.limits.orEmpty(),
                            effectiveNow = effectiveNow,
                            macStaleMessage = macStaleMessage,
                            modifier = Modifier.alpha(contentAlpha),
                        )
                    }
                }

                // 4. Local models, tokens per second
                val models = feed?.models.orEmpty().filter {
                    it.name != null || it.detail != null || it.speed != null
                }
                if (models.isNotEmpty()) {
                    item(key = "models") {
                        LocalModelsCard(
                            models = models,
                            modifier = Modifier.alpha(contentAlpha),
                        )
                    }
                }

                // 5. AI share of CPU
                val machines = feed?.machines.orEmpty().filter {
                    it.name != null || it.cpu != null || it.mem != null
                }
                if (machines.isNotEmpty()) {
                    item(key = "machines") {
                        CpuShareCard(
                            machines = machines,
                            effectiveNow = effectiveNow,
                            modifier = Modifier.alpha(contentAlpha),
                        )
                    }
                }

                // 6. Local usage at Claude API prices
                val savings = feed?.savings
                if (macStaleMessage != null || savings != null) {
                    item(key = "savings") {
                        SavingsCard(
                            savings = savings,
                            effectiveNow = effectiveNow,
                            macStaleMessage = macStaleMessage,
                            modifier = Modifier.alpha(contentAlpha),
                        )
                    }
                }

                // 7. Active agents
                val agents = feed?.mac?.agents
                if (macStaleMessage != null || agents != null) {
                    item(key = "agents") {
                        ActiveAgentsCard(
                            agents = agents.orEmpty(),
                            showAgentTitles = uiState.showAgentTitles,
                            macStaleMessage = macStaleMessage,
                            modifier = Modifier.alpha(contentAlpha),
                        )
                    }
                }
            }
        }
        // Keeps scrolled text from showing through the navigation buttons.
        Box(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth()
                .height(bottomInset)
                .background(BgDark.copy(alpha = 0.88f)),
        )
    }
}

@Composable
private fun HeaderSection(
    feed: Feed?,
    effectiveNow: Long,
    isInitialFetching: Boolean,
    onOpenSettings: () -> Unit,
    demo: Boolean = false,
) {
    val feedNow = feed?.now
    val isFeedStale = Format.isStale(feedNow, effectiveNow)
    val subtitleText = when {
        demo -> "Sample data · Offline"
        feedNow != null -> "Updated ${Format.formatAge(feedNow, effectiveNow)}"
        isInitialFetching -> "Updating…"
        else -> "No data yet"
    }
    val subtitleColor = if (isFeedStale) WarnOrange else SoftText
    val a11yDescription = if (isFeedStale) "Stale data, $subtitleText" else subtitleText

    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = stringResource(R.string.app_name),
                style = MaterialTheme.typography.headlineSmall,
                fontWeight = FontWeight.Bold,
                color = PrimaryText,
            )
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                modifier = Modifier.semantics(mergeDescendants = true) {
                    contentDescription = a11yDescription
                },
            ) {
                if (isFeedStale) {
                    Icon(
                        painter = painterResource(R.drawable.ic_warning),
                        contentDescription = null,
                        tint = WarnOrange,
                        modifier = Modifier.size(15.dp),
                    )
                }
                Text(
                    text = subtitleText,
                    style = MaterialTheme.typography.bodyMedium,
                    color = subtitleColor,
                )
            }
        }

        if (demo) {
            androidx.compose.material3.TextButton(onClick = onOpenSettings) { Text("Exit demo", color = AccentTeal) }
        } else IconButton(
            onClick = onOpenSettings,
            modifier = Modifier.size(48.dp),
        ) {
            Icon(
                painter = painterResource(R.drawable.ic_settings),
                contentDescription = "Settings",
                tint = SoftText,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun OfflineBanner(
    isRetrying: Boolean,
    onRetry: () -> Unit,
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = CardDark),
        shape = RoundedCornerShape(16.dp),
        modifier = Modifier.fillMaxWidth(),
    ) {
        FlowRow(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    painter = painterResource(R.drawable.ic_warning),
                    contentDescription = "Connection warning",
                    tint = WarnOrange,
                    modifier = Modifier.size(20.dp),
                )
                Text(
                    text = "Can't reach the monitor. Check your private network and address.",
                    style = MaterialTheme.typography.bodyLarge,
                    color = PrimaryText,
                )
            }

            Button(
                onClick = onRetry,
                enabled = !isRetrying,
                colors = ButtonDefaults.buttonColors(
                    containerColor = AccentTeal,
                    contentColor = OnAccentDark,
                ),
                shape = RoundedCornerShape(10.dp),
                modifier = Modifier.heightIn(min = 40.dp),
            ) {
                Text(
                    text = if (isRetrying) "Retrying…" else "Retry",
                    fontWeight = FontWeight.SemiBold,
                )
            }
        }
    }
}

@Composable
private fun SummaryTilesSection(
    feed: Feed?,
    macStaleMessage: String?,
    modifier: Modifier = Modifier,
) {
    val models = feed?.models.orEmpty()
    val totalModels = models.size
    val busyModels = models.filter { it.busy == true }
    val modelsWorkingValue = if (totalModels > 0) {
        "${busyModels.size} of $totalModels"
    } else {
        Format.DASH
    }

    val fastestBusySpeed = busyModels
        .mapNotNull { it.speed?.takeIf { s -> s.isFinite() && s >= 0.0 } }
        .maxOrNull()
    val fastestValue = if (fastestBusySpeed != null) {
        "${Format.formatSpeedWhole(fastestBusySpeed)} tok/s"
    } else {
        Format.DASH
    }

    val tokensTodayValue = macStaleMessage ?: Format.formatTokens(feed?.mac?.tokensToday)
    val activeAgentsValue = macStaleMessage ?: (feed?.mac?.activeAgents?.toString() ?: Format.DASH)
    val macTileIsStale = macStaleMessage != null

    Column(
        modifier = modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(12.dp),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Min),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SummaryTile(
                label = "Tokens today",
                value = tokensTodayValue,
                isStaleNote = macTileIsStale,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            )
            SummaryTile(
                label = "Active agents",
                value = activeAgentsValue,
                isStaleNote = macTileIsStale,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            )
        }
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .height(IntrinsicSize.Min),
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            SummaryTile(
                label = "Models working",
                value = modelsWorkingValue,
                isStaleNote = false,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            )
            SummaryTile(
                label = "Fastest now",
                value = fastestValue,
                isStaleNote = false,
                modifier = Modifier
                    .weight(1f)
                    .fillMaxHeight(),
            )
        }
    }
}

@Composable
private fun SummaryTile(
    label: String,
    value: String,
    isStaleNote: Boolean,
    modifier: Modifier = Modifier,
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = CardDark),
        shape = RoundedCornerShape(16.dp),
        modifier = modifier,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(14.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = label,
                style = MaterialTheme.typography.labelLarge,
                color = SoftText,
            )
            Text(
                text = value,
                style = if (isStaleNote) {
                    MaterialTheme.typography.bodyMedium
                } else {
                    MaterialTheme.typography.headlineSmall
                },
                fontWeight = if (isStaleNote) FontWeight.Medium else FontWeight.Bold,
                color = if (isStaleNote) WarnOrange else PrimaryText,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LimitsCard(
    limits: List<LimitService>,
    effectiveNow: Long,
    macStaleMessage: String?,
    modifier: Modifier = Modifier,
) {
    SectionCard(title = "Limits", modifier = modifier) {
        if (macStaleMessage != null) {
            StaleSectionNotice(macStaleMessage)
        }
        if (limits.isNotEmpty()) {
            limits.forEachIndexed { index, service ->
                if (index > 0) {
                    HorizontalDivider(
                        color = TrackDark,
                        modifier = Modifier.padding(vertical = 4.dp),
                    )
                }
                LimitServiceBlock(service = service, effectiveNow = effectiveNow)
            }
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LimitServiceBlock(
    service: LimitService,
    effectiveNow: Long,
) {
    val serviceName = service.name?.takeIf { it.isNotBlank() } ?: Format.DASH
    val plan = service.plan?.takeIf { it.isNotBlank() }
    val tokensText = if (service.tokensToday != null) {
        "${Format.formatTokens(service.tokensToday)} today"
    } else {
        Format.DASH
    }

    Column(
        modifier = Modifier.fillMaxWidth(),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = serviceName,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = PrimaryText,
                )
                if (plan != null) {
                    Text(
                        text = plan,
                        style = MaterialTheme.typography.labelMedium,
                        color = SoftText,
                        modifier = Modifier
                            .clip(RoundedCornerShape(6.dp))
                            .background(TrackDark)
                            .padding(horizontal = 7.dp, vertical = 2.dp),
                    )
                }
            }

            Text(
                text = tokensText,
                style = MaterialTheme.typography.bodyMedium,
                color = SoftText,
            )
        }

        service.windows.orEmpty().forEach { window ->
            LimitWindowRow(
                serviceName = serviceName,
                window = window,
                effectiveNow = effectiveNow,
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LimitWindowRow(
    serviceName: String,
    window: LimitWindow,
    effectiveNow: Long,
) {
    val label = window.label?.takeIf { it.isNotBlank() } ?: Format.DASH
    val left = window.left?.takeIf { it.isFinite() }
    val clampedLeft = left?.coerceIn(0.0, 100.0)
    val leftText = Format.formatLeftPercent(clampedLeft)
    val resetText = if (window.reset != null) {
        val formatted = Format.formatReset(window.reset, effectiveNow)
        if (formatted == "now") "resets now" else "resets $formatted"
    } else {
        Format.DASH
    }

    val barColor = when {
        clampedLeft == null -> SoftText
        clampedLeft <= 5.0 -> AlertRed
        clampedLeft <= 20.0 -> WarnOrange
        else -> AccentTeal
    }
    val isWarning = clampedLeft != null && clampedLeft <= 20.0
    val severityWord = when {
        clampedLeft == null -> "unknown remaining"
        clampedLeft <= 5.0 -> "critical, $leftText"
        clampedLeft <= 20.0 -> "low, $leftText"
        else -> leftText
    }
    val fraction = ((clampedLeft ?: 0.0) / 100.0).toFloat().coerceIn(0f, 1f)
    val barDescription = "$serviceName $label window: $severityWord, $resetText"

    Column(
        modifier = Modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {
                contentDescription = barDescription
            },
        verticalArrangement = Arrangement.spacedBy(6.dp),
    ) {
        FlowRow(
            modifier = Modifier.fillMaxWidth(),
            horizontalArrangement = Arrangement.SpaceBetween,
            verticalArrangement = Arrangement.spacedBy(4.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(
                    text = label,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = PrimaryText,
                )
                if (isWarning) {
                    Icon(
                        painter = painterResource(R.drawable.ic_warning),
                        contentDescription = null,
                        tint = barColor,
                        modifier = Modifier.size(14.dp),
                    )
                }
                Text(
                    text = leftText,
                    style = MaterialTheme.typography.bodyMedium,
                    fontWeight = FontWeight.Medium,
                    color = if (clampedLeft != null && clampedLeft <= 20.0) barColor else PrimaryText,
                )
            }

            Text(
                text = resetText,
                style = MaterialTheme.typography.bodySmall,
                color = SoftText,
            )
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .height(8.dp)
                .clip(RoundedCornerShape(4.dp))
                .background(TrackDark)
                .semantics {
                    progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
                },
        ) {
            Box(
                modifier = Modifier
                    .fillMaxWidth(fraction)
                    .fillMaxHeight()
                    .clip(RoundedCornerShape(4.dp))
                    .background(barColor),
            )
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun LocalModelsCard(
    models: List<ModelStatus>,
    modifier: Modifier = Modifier,
) {
    SectionCard(
        title = "Local models",
        subtitle = "tokens per second",
        modifier = modifier,
    ) {
        models.forEachIndexed { index, model ->
            if (index > 0) {
                HorizontalDivider(color = TrackDark)
            }
            val isBusy = model.busy == true
            val name = model.name?.takeIf { it.isNotBlank() } ?: Format.DASH
            val detail = model.detail?.takeIf { it.isNotBlank() }
            val tempText = Format.formatTempC(model.tempC)
            val isHot = model.hot == true
            val speedText = Format.formatSpeedWhole(model.speed)

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                StatusDot(
                    busy = isBusy,
                    label = if (isBusy) "$name busy" else "$name idle",
                )

                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = name,
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = FontWeight.Medium,
                        color = PrimaryText,
                    )
                    if (detail != null || tempText != null || isHot) {
                        FlowRow(
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                            verticalArrangement = Arrangement.spacedBy(2.dp),
                        ) {
                            if (detail != null) {
                                Text(
                                    text = detail,
                                    style = MaterialTheme.typography.bodySmall,
                                    color = SoftText,
                                )
                            }
                            if (tempText != null || isHot) {
                                val tempDisplay = when {
                                    tempText != null && isHot -> "$tempText · Hot"
                                    tempText != null -> tempText
                                    else -> "Hot"
                                }
                                Text(
                                    text = tempDisplay,
                                    style = MaterialTheme.typography.bodySmall,
                                    fontWeight = if (isHot) FontWeight.SemiBold else FontWeight.Normal,
                                    color = if (isHot) WarnOrange else SoftText,
                                )
                            }
                        }
                    }
                }

                Text(
                    text = speedText,
                    style = MaterialTheme.typography.titleLarge,
                    fontWeight = FontWeight.Bold,
                    color = if (isBusy) PrimaryText else SoftText.copy(alpha = 0.55f),
                    modifier = Modifier.semantics {
                        contentDescription = if (speedText == Format.DASH) {
                            "Speed unavailable"
                        } else {
                            "$speedText tokens per second"
                        }
                    },
                )
            }
        }
    }
}

@Composable
private fun CpuShareCard(
    machines: List<MachineStatus>,
    effectiveNow: Long,
    modifier: Modifier = Modifier,
) {
    SectionCard(title = "Machines · AI resource use", modifier = modifier) {
        machines.forEachIndexed { index, machine ->
            if (index > 0) {
                HorizontalDivider(color = TrackDark)
            }
            val name = machine.name?.takeIf { it.isNotBlank() } ?: Format.DASH
            val memText = Format.formatBytes(machine.mem)
            val isStale = Format.isStale(machine.seen, effectiveNow)

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 4.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(12.dp),
            ) {
                Column(
                    modifier = Modifier.weight(1f),
                    verticalArrangement = Arrangement.spacedBy(2.dp),
                ) {
                    Text(
                        text = name,
                        style = MaterialTheme.typography.bodyLarge,
                        fontWeight = FontWeight.Medium,
                        color = PrimaryText,
                    )
                    if (!isStale) {
                        Text(text = memText, style = MaterialTheme.typography.bodySmall, color = SoftText)
                        machine.tokensToday?.let {
                            Text(text = Format.formatTokens(it) + " tokens" + (if (machine.partial == true) " · partial" else ""),
                                style = MaterialTheme.typography.bodySmall, color = SoftText)
                        }
                        machine.activeAgents?.let {
                            val writes = machine.writeBps?.let { speed -> " · " + Format.formatBytes(speed) + "/s writes" }.orEmpty()
                            Text(text = "≈$it agents$writes", style = MaterialTheme.typography.bodySmall, color = SoftText)
                        }
                    }
                }

                if (isStale) {
                    Text(
                        text = "last seen ${Format.formatAge(machine.seen, effectiveNow)}",
                        style = MaterialTheme.typography.bodyMedium,
                        color = SoftText.copy(alpha = 0.7f),
                    )
                } else {
                    Text(
                        text = Format.formatPercent(machine.cpu),
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.Bold,
                        color = PrimaryText,
                    )
                }
            }
        }
    }
}

@Composable
private fun SavingsCard(
    savings: SavingsSection?,
    effectiveNow: Long,
    macStaleMessage: String?,
    modifier: Modifier = Modifier,
) {
    val savingsStaleMessage = macStaleMessage ?: if (Format.isStale(savings?.seen, effectiveNow)) {
        "Last seen ${Format.formatAge(savings?.seen, effectiveNow)}"
    } else {
        null
    }

    SectionCard(
        title = "Local usage at Claude API prices",
        modifier = modifier,
    ) {
        if (savingsStaleMessage != null) {
            StaleSectionNotice(savingsStaleMessage)
        }
        if (savings != null) {
            val periods = savings.periods.orEmpty()
            val rows = savings.rows.orEmpty()
            val tokens = savings.tokens.orEmpty()
            val colCount = maxOf(
                periods.size,
                tokens.size,
                rows.maxOfOrNull { it.usd?.size ?: 0 } ?: 0,
            )

            if (colCount > 0 || rows.isNotEmpty()) {
                BoxWithConstraints(modifier = Modifier.fillMaxWidth()) {
                    val minTableWidth = maxOf(maxWidth, ((84 + colCount * 72) * LocalDensity.current.fontScale).dp)
                    Column(
                        modifier = Modifier
                            .fillMaxWidth()
                            .horizontalScroll(rememberScrollState()),
                    ) {
                        Column(
                            modifier = Modifier.width(minTableWidth),
                            verticalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            if (colCount > 0) {
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Spacer(modifier = Modifier.weight(1.25f))
                                    for (i in 0 until colCount) {
                                        Text(
                                            text = periods.getOrNull(i)?.takeIf { it.isNotBlank() }
                                                ?: Format.DASH,
                                            style = MaterialTheme.typography.labelMedium,
                                            color = SoftText,
                                            textAlign = TextAlign.End,
                                            modifier = Modifier.weight(1f),
                                        )
                                    }
                                }
                            }

                            rows.forEach { row ->
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = row.name?.takeIf { it.isNotBlank() } ?: Format.DASH,
                                        style = MaterialTheme.typography.bodyMedium,
                                        fontWeight = FontWeight.Medium,
                                        color = PrimaryText,
                                        modifier = Modifier.weight(1.25f),
                                    )
                                    for (i in 0 until colCount) {
                                        Text(
                                            text = Format.formatMoney(row.usd?.getOrNull(i)),
                                            style = MaterialTheme.typography.bodyMedium,
                                            color = PrimaryText,
                                            textAlign = TextAlign.End,
                                            modifier = Modifier.weight(1f),
                                        )
                                    }
                                }
                            }

                            if (tokens.isNotEmpty() && colCount > 0) {
                                HorizontalDivider(color = TrackDark)
                                Row(
                                    modifier = Modifier.fillMaxWidth(),
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Text(
                                        text = "Tokens",
                                        style = MaterialTheme.typography.bodySmall,
                                        color = SoftText,
                                        modifier = Modifier.weight(1.25f),
                                    )
                                    for (i in 0 until colCount) {
                                        Text(
                                            text = Format.formatTokens(tokens.getOrNull(i)),
                                            style = MaterialTheme.typography.bodySmall,
                                            color = SoftText,
                                            textAlign = TextAlign.End,
                                            modifier = Modifier.weight(1f),
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            Text(
                text = "Estimate, not a bill.",
                style = MaterialTheme.typography.bodySmall,
                color = SoftText,
            )
        }
    }
}

@Composable
private fun ActiveAgentsCard(
    agents: List<AgentStatus>,
    showAgentTitles: Boolean,
    macStaleMessage: String?,
    modifier: Modifier = Modifier,
) {
    SectionCard(title = "Active agents", modifier = modifier) {
        if (macStaleMessage != null) {
            StaleSectionNotice(macStaleMessage)
        }
        if (agents.isEmpty()) {
            Text(
                text = Format.DASH,
                style = MaterialTheme.typography.bodyMedium,
                color = SoftText,
            )
        } else {
            agents.forEachIndexed { index, agent ->
                if (index > 0) {
                    HorizontalDivider(color = TrackDark)
                }
                val isBusy = agent.busy == true
                val title = if (showAgentTitles) {
                    agent.title?.takeIf { it.isNotBlank() } ?: "Agent ${index + 1}"
                } else {
                    "Agent ${index + 1}"
                }
                val statusLabel = if (isBusy) "Busy" else "Idle"

                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    StatusDot(
                        busy = isBusy,
                        label = "$title $statusLabel",
                    )
                    Text(
                        text = title,
                        style = MaterialTheme.typography.bodyLarge,
                        color = PrimaryText,
                        modifier = Modifier.weight(1f),
                    )
                    Text(
                        text = statusLabel,
                        style = MaterialTheme.typography.bodyMedium,
                        fontWeight = if (isBusy) FontWeight.SemiBold else FontWeight.Normal,
                        color = if (isBusy) BusyGreen else SoftText,
                    )
                }
            }
        }
    }
}

@Composable
private fun SectionCard(
    title: String,
    modifier: Modifier = Modifier,
    subtitle: String? = null,
    content: @Composable () -> Unit,
) {
    Card(
        colors = CardDefaults.cardColors(containerColor = CardDark),
        shape = RoundedCornerShape(16.dp),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Column(verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = title,
                    style = MaterialTheme.typography.titleMedium,
                    fontWeight = FontWeight.SemiBold,
                    color = PrimaryText,
                )
                if (subtitle != null) {
                    Text(
                        text = subtitle,
                        style = MaterialTheme.typography.labelMedium,
                        color = SoftText,
                    )
                }
            }
            content()
        }
    }
}

@Composable
private fun StaleSectionNotice(message: String) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Icon(
            painter = painterResource(R.drawable.ic_warning),
            contentDescription = null,
            tint = WarnOrange,
            modifier = Modifier.size(16.dp),
        )
        Text(
            text = message,
            style = MaterialTheme.typography.bodyMedium,
            color = WarnOrange,
        )
    }
}

/**
 * Busy/Idle indicator dot that uses BOTH shape (filled circle vs hollow ring) and color
 * (green vs grey) plus an explicit screen-reader contentDescription ("never colour alone").
 */
@Composable
private fun StatusDot(
    busy: Boolean,
    label: String,
) {
    val dotColor: Color = if (busy) BusyGreen else SoftText
    Canvas(
        modifier = Modifier
            .size(11.dp)
            .semantics { contentDescription = label },
    ) {
        if (busy) {
            drawCircle(color = dotColor)
        } else {
            drawCircle(
                color = dotColor,
                style = Stroke(width = 2.dp.toPx()),
            )
        }
    }
}
