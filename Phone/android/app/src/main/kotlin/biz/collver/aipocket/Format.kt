package biz.collver.aipocket

import java.net.URI
import java.net.URISyntaxException
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.roundToInt
import kotlin.math.roundToLong

object Format {
    const val DASH: String = "—"
    const val STALE_THRESHOLD_SEC: Long = 150L

    private val RESERVED_SCHEMES = setOf(
        "http",
        "https",
        "ftp",
        "ftps",
        "ws",
        "wss",
        "file",
        "data",
        "mailto",
        "javascript",
        "tel",
        "ssh",
        "content",
        "intent",
    )

    private val WIDGET_TIME_FORMATTER: DateTimeFormatter =
        DateTimeFormatter.ofPattern("HH:mm", Locale.US)

    fun isStale(timestampSec: Long?, nowSec: Long?): Boolean {
        if (timestampSec == null || nowSec == null) return false
        return (nowSec - timestampSec) > STALE_THRESHOLD_SEC
    }

    /**
     * Computes the reference "now" in Unix seconds.
     * Uses real wall clock when feed.now is in the past/present; if feed.now is a synthetic
     * future timestamp (such as sample.json), advances from feed.now by elapsed time since fetch.
     */
    fun effectiveNowSec(
        feedNowSec: Long?,
        fetchedAtWallSec: Long?,
        currentWallSec: Long,
    ): Long {
        if (feedNowSec == null) return currentWallSec
        val elapsed = if (fetchedAtWallSec != null) maxOf(0L, currentWallSec - fetchedAtWallSec) else 0L
        return if (feedNowSec > currentWallSec) {
            feedNowSec + elapsed
        } else {
            currentWallSec
        }
    }

    /**
     * Compact token count: e.g. 42500000 -> "42.5M", 0 -> "0", null -> "—".
     */
    fun formatTokens(tokens: Long?): String {
        if (tokens == null || tokens < 0L) return DASH
        return when {
            tokens < 1_000L -> tokens.toString()
            tokens < 999_950L -> String.format(Locale.US, "%.1fK", tokens / 1_000.0)
            tokens < 999_950_000L -> String.format(Locale.US, "%.1fM", tokens / 1_000_000.0)
            tokens < 999_950_000_000L -> String.format(Locale.US, "%.1fB", tokens / 1_000_000_000.0)
            else -> String.format(Locale.US, "%.1fT", tokens / 1_000_000_000_000.0)
        }
    }

    /**
     * Decimal byte size: e.g. 24300000000 -> "24.3 GB", null -> "—".
     */
    fun formatBytes(bytes: Long?): String {
        if (bytes == null || bytes < 0L) return DASH
        return when {
            bytes < 1_000L -> "$bytes B"
            bytes < 999_950L -> String.format(Locale.US, "%.1f KB", bytes / 1_000.0)
            bytes < 999_950_000L -> String.format(Locale.US, "%.1f MB", bytes / 1_000_000.0)
            bytes < 999_950_000_000L -> String.format(Locale.US, "%.1f GB", bytes / 1_000_000_000.0)
            else -> String.format(Locale.US, "%.1f TB", bytes / 1_000_000_000_000.0)
        }
    }

    /**
     * USD amount: "$12.34" below $1000, "$2,346" from $1000 upward.
     */
    fun formatMoney(usd: Double?): String {
        if (usd == null || !usd.isFinite() || usd < 0.0) return DASH
        return if (usd >= 999.995) {
            String.format(Locale.US, "$%,d", usd.roundToLong())
        } else {
            String.format(Locale.US, "$%.2f", usd)
        }
    }

    /**
     * Relative age such as "12s ago", "5m ago", "2h ago", "3d ago".
     */
    fun formatAge(timestampSec: Long?, nowSec: Long?): String {
        if (timestampSec == null || nowSec == null) return DASH
        val diff = maxOf(0L, nowSec - timestampSec)
        return when {
            diff < 60L -> "${diff}s ago"
            diff < 3_600L -> "${diff / 60L}m ago"
            diff < 86_400L -> "${diff / 3_600L}h ago"
            else -> "${diff / 86_400L}d ago"
        }
    }

    /**
     * Remaining time until a limit window reset: e.g. "in 4h 10m", "in 1d 14h", "now".
     */
    fun formatReset(resetSec: Long?, nowSec: Long?): String {
        if (resetSec == null || nowSec == null) return DASH
        val rem = resetSec - nowSec
        return when {
            rem <= 0L -> "now"
            rem < 60L -> "in ${rem}s"
            rem < 3_600L -> "in ${rem / 60L}m"
            rem < 86_400L -> {
                val h = rem / 3_600L
                val m = (rem % 3_600L) / 60L
                if (m == 0L) "in ${h}h" else "in ${h}h ${m}m"
            }
            else -> {
                val d = rem / 86_400L
                val h = (rem % 86_400L) / 3_600L
                if (h == 0L) "in ${d}d" else "in ${d}d ${h}h"
            }
        }
    }

    /**
     * Model speed as a whole number string: e.g. 19.1 -> "19", null -> "—".
     */
    fun formatSpeedWhole(speed: Double?): String {
        if (speed == null || !speed.isFinite() || speed < 0.0) return DASH
        return speed.roundToLong().toString()
    }

    /**
     * CPU share percentage: e.g. 83.3 -> "83.3%", null -> "—".
     */
    fun formatPercent(pct: Double?): String {
        if (pct == null || !pct.isFinite() || pct < 0.0) return DASH
        return String.format(Locale.US, "%.1f%%", pct)
    }

    /**
     * Window percent left label: e.g. 20 -> "20% left", null -> "—".
     */
    fun formatLeftPercent(left: Double?): String {
        if (left == null || !left.isFinite()) return DASH
        val clamped = left.coerceIn(0.0, 100.0).roundToInt()
        return "$clamped% left"
    }

    /**
     * Temperature in Celsius if present: e.g. 70 -> "70°C", null -> null.
     */
    fun formatTempC(tempC: Double?): String? {
        if (tempC == null || !tempC.isFinite()) return null
        return "${tempC.roundToInt()}°C"
    }

    /**
     * Clock time of feed data for the home-screen widget: e.g. "14:30".
     */
    fun formatWidgetTime(epochSec: Long?, zoneId: ZoneId = ZoneId.systemDefault()): String {
        if (epochSec == null || epochSec <= 0L) return DASH
        return WIDGET_TIME_FORMATTER.withZone(zoneId).format(Instant.ofEpochSecond(epochSec))
    }

    /**
     * Normalizes a user-entered monitor address into a canonical base URL without trailing slash
     * (and strips a trailing "/feed.json" if pasted).
     *
     * Adds "https://" when no scheme is supplied. Rejects:
     * - blank strings or any internal spaces / control characters
     * - userinfo ("user@host", "user:pass@host", "@host")
     * - http: (except http://10.0.2.2[:port] when [allowDebugLoopbackHttp] is true)
     * - any other scheme (ftp:, ws:, file:, javascript:, etc.)
     * - query strings, fragments, relative path traversal, or invalid ports
     */
    fun cleanAddress(raw: String?, allowDebugLoopbackHttp: Boolean = false): String? {
        if (raw == null) return null
        val trimmed = raw.trim()
        if (trimmed.isEmpty()) return null
        if (trimmed.any { it.isWhitespace() || it.code < 0x20 }) return null

        val withScheme = if (trimmed.contains("://")) {
            trimmed
        } else {
            val colonIdx = trimmed.indexOf(':')
            if (colonIdx >= 0 && !trimmed.startsWith("[")) {
                val beforeColon = trimmed.substring(0, colonIdx)
                val afterColon = trimmed.substring(colonIdx + 1)
                val slashIdx = afterColon.indexOf('/')
                val portPart = if (slashIdx >= 0) afterColon.substring(0, slashIdx) else afterColon
                if (beforeColon.isEmpty() ||
                    beforeColon.lowercase(Locale.US) in RESERVED_SCHEMES ||
                    beforeColon.contains('/') ||
                    portPart.isEmpty() ||
                    !portPart.all { it.isDigit() }
                ) {
                    return null
                }
            }
            "https://$trimmed"
        }

        val schemeSep = withScheme.indexOf("://")
        if (schemeSep <= 0) return null
        val afterScheme = withScheme.substring(schemeSep + 3)
        val authorityEnd = afterScheme.indexOfAny(charArrayOf('/', '?', '#')).let {
            if (it < 0) afterScheme.length else it
        }
        val rawAuthority = afterScheme.substring(0, authorityEnd)
        if (rawAuthority.isEmpty() || rawAuthority.contains('@') || rawAuthority.endsWith(":")) {
            return null
        }

        val uri = try {
            URI(withScheme)
        } catch (_: URISyntaxException) {
            return null
        }

        if (uri.rawUserInfo != null || uri.userInfo != null) return null
        if (uri.rawQuery != null || uri.rawFragment != null) return null

        val scheme = uri.scheme?.lowercase(Locale.US) ?: return null
        val host = uri.host?.lowercase(Locale.US) ?: return null
        if (host.isEmpty() || host.startsWith(".") || host.endsWith(".") || host.contains("..")) {
            return null
        }

        when (scheme) {
            "https" -> Unit
            "http" -> {
                if (!allowDebugLoopbackHttp || host != "10.0.2.2") {
                    return null
                }
            }
            else -> return null
        }

        val port = uri.port
        if (port != -1 && port !in 1..65535) return null

        var path = uri.rawPath.orEmpty()
        if (path.contains("..") || path.contains("//")) return null
        if (path.endsWith("/feed.json", ignoreCase = true)) {
            path = path.dropLast("/feed.json".length)
        }
        path = path.trimEnd('/')

        val portSuffix = if (port != -1) ":$port" else ""
        return "$scheme://$host$portSuffix$path"
    }

    fun feedUrl(cleanedBaseAddress: String): String =
        "${cleanedBaseAddress.trimEnd('/')}/feed.json"
}
