package biz.collver.aipocket

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.ZoneOffset

class FormatTest {

    @Test
    fun formatsTokensAccordingToSpec() {
        assertEquals("—", Format.formatTokens(null))
        assertEquals("—", Format.formatTokens(-5L))
        assertEquals("0", Format.formatTokens(0L))
        assertEquals("999", Format.formatTokens(999L))
        assertEquals("1.0K", Format.formatTokens(1_000L))
        assertEquals("15.4K", Format.formatTokens(15_420L))
        assertEquals("1.0M", Format.formatTokens(999_950L))
        assertEquals("42.5M", Format.formatTokens(42_500_000L))
        assertEquals("30.0M", Format.formatTokens(30_000_000L))
        assertEquals("145.0M", Format.formatTokens(145_000_000L))
        assertEquals("1.5B", Format.formatTokens(1_500_000_000L))
    }

    @Test
    fun formatsDecimalBytesAccordingToSpec() {
        assertEquals("—", Format.formatBytes(null))
        assertEquals("—", Format.formatBytes(-1L))
        assertEquals("0 B", Format.formatBytes(0L))
        assertEquals("512 B", Format.formatBytes(512L))
        assertEquals("1.5 KB", Format.formatBytes(1_500L))
        assertEquals("320.0 MB", Format.formatBytes(320_000_000L))
        assertEquals("24.3 GB", Format.formatBytes(24_300_000_000L))
        assertEquals("1.2 TB", Format.formatBytes(1_200_000_000_000L))
    }

    @Test
    fun formatsMoneyAccordingToSpec() {
        assertEquals("—", Format.formatMoney(null))
        assertEquals("—", Format.formatMoney(-0.01))
        assertEquals("—", Format.formatMoney(Double.NaN))
        assertEquals("—", Format.formatMoney(Double.POSITIVE_INFINITY))
        assertEquals("$0.00", Format.formatMoney(0.0))
        assertEquals("$0.31", Format.formatMoney(0.31))
        assertEquals("$12.34", Format.formatMoney(12.34))
        assertEquals("$123.45", Format.formatMoney(123.45))
        assertEquals("$999.99", Format.formatMoney(999.99))
        assertEquals("$1,000", Format.formatMoney(999.999))
        assertEquals("$1,000", Format.formatMoney(1000.0))
        assertEquals("$2,346", Format.formatMoney(2345.60))
        assertEquals("$12,346", Format.formatMoney(12345.67))
    }

    @Test
    fun formatsAgesResetsAndStaleness() {
        val now = 1_800_000_000L
        assertEquals("—", Format.formatAge(null, now))
        assertEquals("—", Format.formatAge(now, null))
        assertEquals("0s ago", Format.formatAge(now + 10L, now))
        assertEquals("12s ago", Format.formatAge(now - 12L, now))
        assertEquals("2m ago", Format.formatAge(now - 150L, now))
        assertEquals("2h ago", Format.formatAge(now - 7_200L, now))
        assertEquals("3h ago", Format.formatAge(now - 10_800L, now))
        assertEquals("2d ago", Format.formatAge(now - 172_800L, now))

        assertFalse(Format.isStale(now - 150L, now))
        assertTrue(Format.isStale(now - 151L, now))
        assertFalse(Format.isStale(null, now))

        assertEquals("—", Format.formatReset(null, now))
        assertEquals("now", Format.formatReset(now - 5L, now))
        assertEquals("in 45s", Format.formatReset(now + 45L, now))
        assertEquals("in 25m", Format.formatReset(now + 1_500L, now))
        assertEquals("in 4h 10m", Format.formatReset(1_800_015_000L, now))
        assertEquals("in 1d 14h", Format.formatReset(1_800_140_000L, now))
        assertEquals("08:00", Format.formatWidgetTime(1_800_000_000L, ZoneOffset.UTC))
        assertEquals("08:45", Format.formatWidgetTime(1_800_002_700L, ZoneOffset.UTC))
        assertEquals("—", Format.formatWidgetTime(null, ZoneOffset.UTC))
    }

    @Test
    fun formatsSpeedPercentAndTemperature() {
        assertEquals("—", Format.formatSpeedWhole(null))
        assertEquals("9", Format.formatSpeedWhole(9.3))
        assertEquals("19", Format.formatSpeedWhole(19.1))
        assertEquals("55", Format.formatSpeedWhole(55.0))

        assertEquals("—", Format.formatPercent(null))
        assertEquals("83.3%", Format.formatPercent(83.3))
        assertEquals("0.0%", Format.formatPercent(0.0))

        assertEquals("—", Format.formatLeftPercent(null))
        assertEquals("20% left", Format.formatLeftPercent(20.0))
        assertEquals("100% left", Format.formatLeftPercent(105.0))

        assertNull(Format.formatTempC(null))
        assertEquals("70°C", Format.formatTempC(70.0))
    }

    @Test
    fun cleansValidAddresses() {
        assertEquals(
            "https://monitor.tailnet.ts.net",
            Format.cleanAddress("monitor.tailnet.ts.net"),
        )
        assertEquals(
            "https://monitor.tailnet.ts.net",
            Format.cleanAddress("  HTTPS://Monitor.Tailnet.TS.Net/  "),
        )
        assertEquals(
            "https://macmini:8443",
            Format.cleanAddress("macmini:8443"),
        )
        assertEquals(
            "https://monitor.example.com:8443/pocket",
            Format.cleanAddress("https://monitor.example.com:8443/pocket/feed.json"),
        )
        assertEquals(
            "https://[fd7a:115c:a1e0::1]:8443",
            Format.cleanAddress("[fd7a:115c:a1e0::1]:8443"),
        )
        assertEquals(
            "https://monitor.tailnet.ts.net/feed.json",
            Format.feedUrl("https://monitor.tailnet.ts.net"),
        )
    }

    @Test
    fun rejectsHttpSchemeByDefault() {
        assertNull(Format.cleanAddress("http://example.com"))
        assertNull(Format.cleanAddress("HTTP://example.com:8080"))
        assertNull(Format.cleanAddress("http:example.com"))
        assertNull(Format.cleanAddress("http:8080"))
        assertNull(Format.cleanAddress("http://10.0.2.2"))
        assertNull(Format.cleanAddress("http://10.0.2.2:8080"))
    }

    @Test
    fun allowsOnlyEmulatorHttpInDebugMode() {
        assertEquals(
            "http://10.0.2.2",
            Format.cleanAddress("http://10.0.2.2/", allowDebugLoopbackHttp = true),
        )
        assertEquals(
            "http://10.0.2.2:8080",
            Format.cleanAddress("http://10.0.2.2:8080/feed.json", allowDebugLoopbackHttp = true),
        )
        assertNull(Format.cleanAddress("http://example.com", allowDebugLoopbackHttp = true))
        assertNull(Format.cleanAddress("http://localhost:8080", allowDebugLoopbackHttp = true))
        assertNull(Format.cleanAddress("http://127.0.0.1:8080", allowDebugLoopbackHttp = true))
        assertNull(Format.cleanAddress("http:10.0.2.2", allowDebugLoopbackHttp = true))
    }

    @Test
    fun rejectsUserinfoOtherSchemesSpacesAndMalformedAddresses() {
        // Userinfo
        assertNull(Format.cleanAddress("https://user:pass@example.com"))
        assertNull(Format.cleanAddress("https://user@example.com"))
        assertNull(Format.cleanAddress("user:pass@example.com"))
        assertNull(Format.cleanAddress("user@example.com"))
        assertNull(Format.cleanAddress("https://@example.com"))

        // Other schemes
        assertNull(Format.cleanAddress("ftp://example.com"))
        assertNull(Format.cleanAddress("ws://example.com"))
        assertNull(Format.cleanAddress("wss://example.com"))
        assertNull(Format.cleanAddress("file:///etc/passwd"))
        assertNull(Format.cleanAddress("javascript:alert(1)"))
        assertNull(Format.cleanAddress("mailto:admin@example.com"))
        assertNull(Format.cleanAddress("data:text/plain;base64,SGVsbG8="))
        assertNull(Format.cleanAddress("://example.com"))

        // Spaces and blank inputs
        assertNull(Format.cleanAddress(null))
        assertNull(Format.cleanAddress(""))
        assertNull(Format.cleanAddress("   "))
        assertNull(Format.cleanAddress("my host.local"))
        assertNull(Format.cleanAddress("https://exam ple.com"))
        assertNull(Format.cleanAddress("https://example.com/my path"))
        assertNull(Format.cleanAddress("example.com\t8080"))

        // Query, fragment, invalid ports, path traversal
        assertNull(Format.cleanAddress("https://example.com?token=1"))
        assertNull(Format.cleanAddress("https://example.com#section"))
        assertNull(Format.cleanAddress("https://example.com:0"))
        assertNull(Format.cleanAddress("https://example.com:70000"))
        assertNull(Format.cleanAddress("https://example.com:"))
        assertNull(Format.cleanAddress("https://example.com/../secret"))
    }
}
