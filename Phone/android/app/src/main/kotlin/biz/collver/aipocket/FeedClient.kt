package biz.collver.aipocket

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URI
import javax.net.ssl.HttpsURLConnection
import kotlin.coroutines.coroutineContext

sealed interface FeedResult {
    data class Success(
        val feed: Feed,
        val rawJson: String,
        val fetchedAtEpochSec: Long,
    ) : FeedResult

    data class Error(val message: String) : FeedResult
}

object FeedClient {
    const val TIMEOUT_MS: Int = 10_000
    const val MAX_BYTES: Int = 1_048_576 // 1 MB
    private const val MAX_REDIRECTS: Int = 3
    private const val BUFFER_SIZE: Int = 8 * 1024

    /**
     * Fetches `<address>/feed.json` over HTTPS (or `http://10.0.2.2` in debug builds only).
     * Enforces a 10 s timeout, 1 MB response cap, and blocks redirects to any other host
     * or scheme. Never throws an exception to the UI (only rethrows coroutine cancellation).
     */
    suspend fun fetch(
        rawOrCleanedAddress: String,
        allowDebugLoopbackHttp: Boolean = BuildMode.ALLOW_DEBUG_LOOPBACK_HTTP,
    ): FeedResult = withContext(Dispatchers.IO) {
        try {
            val cleaned = Format.cleanAddress(
                raw = rawOrCleanedAddress,
                allowDebugLoopbackHttp = allowDebugLoopbackHttp,
            ) ?: return@withContext FeedResult.Error("Invalid monitor address.")

            var currentUri = URI(Format.feedUrl(cleaned))
            val initialScheme = currentUri.scheme?.lowercase() ?: return@withContext FeedResult.Error("HTTPS required.")
            val initialHost = currentUri.host?.lowercase() ?: return@withContext FeedResult.Error("Invalid host.")
            val deadlineNanos = System.nanoTime() + TIMEOUT_MS * 1_000_000L

            for (hop in 0..MAX_REDIRECTS) {
                coroutineContext.ensureActive()
                val remainingMs = ((deadlineNanos - System.nanoTime()) / 1_000_000L)
                    .coerceAtMost(TIMEOUT_MS.toLong())
                    .toInt()
                if (remainingMs <= 0) {
                    return@withContext FeedResult.Error("Connection timed out.")
                }

                val scheme = currentUri.scheme?.lowercase()
                val host = currentUri.host?.lowercase()
                val isAllowedDebugHttp =
                    allowDebugLoopbackHttp && scheme == "http" && host == "10.0.2.2"
                if (scheme != "https" && !isAllowedDebugHttp) {
                    return@withContext FeedResult.Error("HTTPS is required.")
                }

                val rawConn = currentUri.toURL().openConnection()
                val conn: HttpURLConnection = if (scheme == "https") {
                    rawConn as? HttpsURLConnection
                        ?: return@withContext FeedResult.Error("HTTPS connection required.")
                } else {
                    rawConn as? HttpURLConnection
                        ?: return@withContext FeedResult.Error("Invalid HTTP connection.")
                }

                try {
                    conn.instanceFollowRedirects = false
                    conn.requestMethod = "GET"
                    conn.connectTimeout = remainingMs
                    conn.readTimeout = remainingMs
                    conn.useCaches = false
                    conn.setRequestProperty("Accept", "application/json")
                    conn.setRequestProperty("Accept-Encoding", "identity")

                    val status = conn.responseCode
                    if (status in intArrayOf(301, 302, 303, 307, 308)) {
                        if (hop == MAX_REDIRECTS) {
                            return@withContext FeedResult.Error("Too many redirects.")
                        }
                        val location = conn.getHeaderField("Location")
                            ?.takeIf { it.isNotBlank() }
                            ?: return@withContext FeedResult.Error("Redirect missing Location.")
                        val nextUri = currentUri.resolve(location)
                        if (nextUri.rawUserInfo != null) {
                            return@withContext FeedResult.Error("Redirect with userinfo rejected.")
                        }
                        if (!nextUri.scheme.equals(initialScheme, ignoreCase = true)) {
                            return@withContext FeedResult.Error("Redirect changed scheme.")
                        }
                        if (!nextUri.host.equals(initialHost, ignoreCase = true)) {
                            return@withContext FeedResult.Error("Redirect to another host blocked.")
                        }
                        currentUri = nextUri
                        continue
                    }

                    if (status != HttpURLConnection.HTTP_OK) {
                        return@withContext FeedResult.Error("HTTP $status")
                    }

                    val contentLength = conn.contentLengthLong
                    if (contentLength > MAX_BYTES) {
                        return@withContext FeedResult.Error("Response exceeds 1 MB limit.")
                    }

                    val out = ByteArrayOutputStream()
                    var total = 0
                    val buffer = ByteArray(BUFFER_SIZE)
                    conn.inputStream.use { input ->
                        while (true) {
                            coroutineContext.ensureActive()
                            if (System.nanoTime() > deadlineNanos) {
                                return@withContext FeedResult.Error("Read timed out.")
                            }
                            val read = input.read(buffer)
                            if (read < 0) break
                            total += read
                            if (total > MAX_BYTES) {
                                return@withContext FeedResult.Error("Response exceeds 1 MB limit.")
                            }
                            out.write(buffer, 0, read)
                        }
                    }

                    val rawJson = out.toString(Charsets.UTF_8.name())
                    val feed = Feed.parse(rawJson)
                        ?: return@withContext FeedResult.Error("Invalid feed document.")
                    val fetchedAtSec = System.currentTimeMillis() / 1_000L
                    return@withContext FeedResult.Success(
                        feed = feed,
                        rawJson = rawJson,
                        fetchedAtEpochSec = fetchedAtSec,
                    )
                } finally {
                    conn.disconnect()
                }
            }

            FeedResult.Error("Too many redirects.")
        } catch (ce: CancellationException) {
            throw ce
        } catch (t: Throwable) {
            FeedResult.Error(t.message?.takeIf { it.isNotBlank() } ?: "Connection failed.")
        }
    }
}
