package biz.collver.aipocket

import android.app.Application
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import biz.collver.aipocket.widget.WidgetWorkScheduler
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

data class MonitorUiState(
    val isLoaded: Boolean = false,
    val savedAddress: String? = null,
    val showSettings: Boolean = false,
    val showAgentTitles: Boolean = true,
    val feed: Feed? = null,
    val lastFetchedAtSec: Long? = null,
    val currentWallSec: Long = System.currentTimeMillis() / 1_000L,
    val isOffline: Boolean = false,
    val isInitialFetching: Boolean = false,
    val isManualRefreshing: Boolean = false,
    val isTestingAddress: Boolean = false,
    val addressTestError: String? = null,
)

class MonitorViewModel(application: Application) : AndroidViewModel(application) {
    private val store = Store(application)
    private val refreshMutex = Mutex()

    private val _uiState = MutableStateFlow(MonitorUiState())
    val uiState: StateFlow<MonitorUiState> = _uiState.asStateFlow()

    private var addressTestJob: Job? = null
    private var lastWidgetSyncMs: Long = 0L

    init {
        viewModelScope.launch {
            val snapshot = withContext(Dispatchers.IO) {
                store.readSnapshot()
            }
            _uiState.update { state ->
                state.copy(
                    isLoaded = true,
                    savedAddress = snapshot.address,
                    showAgentTitles = snapshot.showAgentTitles,
                    feed = snapshot.lastFeed,
                    lastFetchedAtSec = snapshot.lastFetchedAtSec,
                    currentWallSec = System.currentTimeMillis() / 1_000L,
                )
            }
            WidgetWorkScheduler.sync(getApplication(), forceWidgetUpdate = false)
        }
    }

    fun tickClock() {
        _uiState.update { it.copy(currentWallSec = System.currentTimeMillis() / 1_000L) }
    }

    fun clearAddressError() {
        if (_uiState.value.addressTestError != null) {
            _uiState.update { it.copy(addressTestError = null) }
        }
    }

    fun openSettings() {
        addressTestJob?.cancel()
        _uiState.update {
            it.copy(
                showSettings = true,
                isTestingAddress = false,
                addressTestError = null,
            )
        }
    }

    fun closeSettings() {
        addressTestJob?.cancel()
        _uiState.update {
            it.copy(
                showSettings = false,
                isTestingAddress = false,
                addressTestError = null,
            )
        }
    }

    fun setShowAgentTitles(show: Boolean) {
        _uiState.update { it.copy(showAgentTitles = show) }
        viewModelScope.launch(Dispatchers.IO) {
            store.setShowAgentTitles(show)
        }
    }

    fun connectAndSaveAddress(rawInput: String, closeSettingsOnSuccess: Boolean) {
        val cleaned = Format.cleanAddress(
            raw = rawInput,
            allowDebugLoopbackHttp = BuildMode.ALLOW_DEBUG_LOOPBACK_HTTP,
        )
        if (cleaned == null) {
            val trimmed = rawInput.trim()
            val reason = when {
                trimmed.isEmpty() -> "Enter your monitor host name or https:// address."
                trimmed.startsWith("http:", ignoreCase = true) ->
                    "HTTPS is required (cleartext http:// is not allowed)."
                trimmed.contains('@') ->
                    "User credentials in the address are not allowed."
                trimmed.any { it.isWhitespace() } ->
                    "Address must not contain spaces."
                else ->
                    "Enter a valid HTTPS host or address."
            }
            _uiState.update { it.copy(addressTestError = reason, isTestingAddress = false) }
            return
        }

        addressTestJob?.cancel()
        addressTestJob = viewModelScope.launch {
            _uiState.update { it.copy(isTestingAddress = true, addressTestError = null) }
            try {
                when (val result = FeedClient.fetch(cleaned)) {
                    is FeedResult.Success -> {
                        withContext(Dispatchers.IO) {
                            store.saveConnectionSuccess(
                                cleanedAddress = cleaned,
                                rawJson = result.rawJson,
                                fetchedAtSec = result.fetchedAtEpochSec,
                            )
                        }
                        _uiState.update { state ->
                            state.copy(
                                savedAddress = cleaned,
                                feed = result.feed,
                                lastFetchedAtSec = result.fetchedAtEpochSec,
                                currentWallSec = System.currentTimeMillis() / 1_000L,
                                isOffline = false,
                                isInitialFetching = false,
                                isTestingAddress = false,
                                addressTestError = null,
                                showSettings = if (closeSettingsOnSuccess) false else state.showSettings,
                            )
                        }
                        lastWidgetSyncMs = System.currentTimeMillis()
                        WidgetWorkScheduler.sync(getApplication(), forceWidgetUpdate = true)
                    }
                    is FeedResult.Error -> {
                        _uiState.update {
                            it.copy(
                                isTestingAddress = false,
                                addressTestError = "Can't reach the monitor (${result.message}). Check your private network and address.",
                            )
                        }
                    }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                _uiState.update {
                    it.copy(
                        isTestingAddress = false,
                        addressTestError = "Can't reach the monitor. Check your private network and address.",
                    )
                }
            }
        }
    }

    fun triggerManualRefresh() {
        if (_uiState.value.savedAddress == null) return
        viewModelScope.launch {
            _uiState.update { it.copy(isManualRefreshing = true) }
            try {
                refreshSuspend()
            } finally {
                _uiState.update { it.copy(isManualRefreshing = false) }
            }
        }
    }

    suspend fun refreshSuspend() {
        val address = _uiState.value.savedAddress ?: return
        refreshMutex.withLock {
            val currentAddress = _uiState.value.savedAddress ?: return@withLock
            if (currentAddress != address) return@withLock
            if (_uiState.value.feed == null) {
                _uiState.update { it.copy(isInitialFetching = true) }
            }
            try {
                when (val result = FeedClient.fetch(currentAddress)) {
                    is FeedResult.Success -> {
                        withContext(Dispatchers.IO) {
                            store.saveLastGoodFeed(result.rawJson, result.fetchedAtEpochSec)
                        }
                        _uiState.update { state ->
                            state.copy(
                                feed = result.feed,
                                lastFetchedAtSec = result.fetchedAtEpochSec,
                                currentWallSec = System.currentTimeMillis() / 1_000L,
                                isOffline = false,
                                isInitialFetching = false,
                            )
                        }
                        val nowMs = System.currentTimeMillis()
                        if (nowMs - lastWidgetSyncMs >= WIDGET_SYNC_THROTTLE_MS) {
                            lastWidgetSyncMs = nowMs
                            WidgetWorkScheduler.sync(getApplication(), forceWidgetUpdate = true)
                        }
                    }
                    is FeedResult.Error -> {
                        _uiState.update { state ->
                            state.copy(
                                currentWallSec = System.currentTimeMillis() / 1_000L,
                                isOffline = true,
                                isInitialFetching = false,
                            )
                        }
                    }
                }
            } catch (ce: CancellationException) {
                throw ce
            } catch (_: Throwable) {
                _uiState.update { state ->
                    state.copy(
                        currentWallSec = System.currentTimeMillis() / 1_000L,
                        isOffline = true,
                        isInitialFetching = false,
                    )
                }
            }
        }
    }

    fun eraseSavedData() {
        addressTestJob?.cancel()
        viewModelScope.launch {
            withContext(Dispatchers.IO) {
                store.eraseAll()
            }
            _uiState.value = MonitorUiState(
                isLoaded = true,
                savedAddress = null,
                showSettings = false,
                showAgentTitles = true,
                feed = null,
                lastFetchedAtSec = null,
                currentWallSec = System.currentTimeMillis() / 1_000L,
                isOffline = false,
            )
            lastWidgetSyncMs = 0L
            WidgetWorkScheduler.sync(getApplication(), forceWidgetUpdate = true)
        }
    }

    companion object {
        private const val WIDGET_SYNC_THROTTLE_MS = 30_000L
    }
}
