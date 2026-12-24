package biz.collver.aipocket

import android.content.Context
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import java.io.File

data class StoredSnapshot(
    val address: String?,
    val showAgentTitles: Boolean,
    val lastFeed: Feed?,
    val lastFetchedAtSec: Long?,
)

class Store(context: Context) {
    private val appContext: Context = context.applicationContext
    private val prefs = appContext.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
    private val feedFile = File(appContext.filesDir, FEED_FILE_NAME)
    private val tempFile = File(appContext.filesDir, "$FEED_FILE_NAME.tmp")

    fun getAddress(): String? = synchronized(LOCK) {
        prefs.getString(KEY_ADDRESS, null)?.takeIf { it.isNotBlank() }
    }

    fun setAddress(cleanedAddress: String) {
        synchronized(LOCK) {
            prefs.edit().putString(KEY_ADDRESS, cleanedAddress).commit()
        }
        bumpRevision()
    }

    fun getShowAgentTitles(): Boolean = synchronized(LOCK) {
        prefs.getBoolean(KEY_SHOW_AGENT_TITLES, true)
    }

    fun setShowAgentTitles(show: Boolean) {
        synchronized(LOCK) {
            prefs.edit().putBoolean(KEY_SHOW_AGENT_TITLES, show).commit()
        }
        bumpRevision()
    }

    fun saveLastGoodFeed(rawJson: String, fetchedAtSec: Long) {
        if (rawJson.toByteArray(Charsets.UTF_8).size > FeedClient.MAX_BYTES) return
        synchronized(LOCK) {
            try {
                tempFile.writeText(rawJson, Charsets.UTF_8)
                if (!tempFile.renameTo(feedFile)) {
                    feedFile.writeText(rawJson, Charsets.UTF_8)
                    tempFile.delete()
                }
                prefs.edit().putLong(KEY_LAST_FETCHED_AT, fetchedAtSec).commit()
            } catch (_: Throwable) {
                // Ignore disk full / transient I/O errors without crashing UI
            }
        }
        bumpRevision()
    }

    fun saveConnectionSuccess(cleanedAddress: String, rawJson: String, fetchedAtSec: Long) {
        synchronized(LOCK) {
            prefs.edit()
                .putString(KEY_ADDRESS, cleanedAddress)
                .putLong(KEY_LAST_FETCHED_AT, fetchedAtSec)
                .commit()
            try {
                if (rawJson.toByteArray(Charsets.UTF_8).size <= FeedClient.MAX_BYTES) {
                    tempFile.writeText(rawJson, Charsets.UTF_8)
                    if (!tempFile.renameTo(feedFile)) {
                        feedFile.writeText(rawJson, Charsets.UTF_8)
                        tempFile.delete()
                    }
                }
            } catch (_: Throwable) {
                // Ignore disk errors
            }
        }
        bumpRevision()
    }

    fun getLastGoodJson(): String? = synchronized(LOCK) {
        try {
            if (!feedFile.exists() || feedFile.length() > FeedClient.MAX_BYTES) {
                null
            } else {
                feedFile.readText(Charsets.UTF_8)
            }
        } catch (_: Throwable) {
            null
        }
    }

    fun getLastFetchedAtSec(): Long? = synchronized(LOCK) {
        val value = prefs.getLong(KEY_LAST_FETCHED_AT, -1L)
        if (value > 0L) value else null
    }

    fun readSnapshot(): StoredSnapshot = synchronized(LOCK) {
        val address = prefs.getString(KEY_ADDRESS, null)?.takeIf { it.isNotBlank() }
        val showTitles = prefs.getBoolean(KEY_SHOW_AGENT_TITLES, true)
        val fetchedAt = prefs.getLong(KEY_LAST_FETCHED_AT, -1L).takeIf { it > 0L }
        val raw = try {
            if (feedFile.exists() && feedFile.length() <= FeedClient.MAX_BYTES) {
                feedFile.readText(Charsets.UTF_8)
            } else {
                null
            }
        } catch (_: Throwable) {
            null
        }
        val feed = Feed.parse(raw)
        StoredSnapshot(
            address = address,
            showAgentTitles = showTitles,
            lastFeed = feed,
            lastFetchedAtSec = fetchedAt,
        )
    }

    fun eraseAll() {
        synchronized(LOCK) {
            prefs.edit().clear().commit()
            try {
                feedFile.delete()
                tempFile.delete()
            } catch (_: Throwable) {
                // Ignore deletion errors
            }
        }
        bumpRevision()
    }

    companion object {
        private const val PREFS_NAME = "ai_pocket_store"
        private const val FEED_FILE_NAME = "last_feed.json"
        private const val KEY_ADDRESS = "address"
        private const val KEY_SHOW_AGENT_TITLES = "show_agent_titles"
        private const val KEY_LAST_FETCHED_AT = "last_fetched_at_sec"

        private val LOCK = Any()
        private val _revision = MutableStateFlow(0L)
        val revision: StateFlow<Long> = _revision.asStateFlow()

        private fun bumpRevision() {
            _revision.value = _revision.value + 1L
        }
    }
}
