package biz.collver.aipocket

import android.graphics.Color
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import biz.collver.aipocket.ui.AIPocketTheme
import biz.collver.aipocket.ui.BgDark
import biz.collver.aipocket.ui.ConnectScreen
import biz.collver.aipocket.ui.MonitorScreen
import biz.collver.aipocket.ui.SettingsScreen

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
        )
        super.onCreate(savedInstanceState)

        setContent {
            AIPocketTheme {
                AIPocketApp()
            }
        }
    }
}

@Composable
private fun AIPocketApp(
    viewModel: MonitorViewModel = viewModel(),
) {
    val uiState by viewModel.uiState.collectAsStateWithLifecycle()

    when {
        !uiState.isLoaded -> {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .background(BgDark),
            )
        }
        uiState.savedAddress == null -> {
            ConnectScreen(
                isConnecting = uiState.isTestingAddress,
                errorMessage = uiState.addressTestError,
                onInputChanged = viewModel::clearAddressError,
                onConnect = { input ->
                    viewModel.connectAndSaveAddress(
                        rawInput = input,
                        closeSettingsOnSuccess = false,
                    )
                },
            )
        }
        uiState.showSettings -> {
            SettingsScreen(
                currentAddress = uiState.savedAddress.orEmpty(),
                showAgentTitles = uiState.showAgentTitles,
                isTestingAddress = uiState.isTestingAddress,
                addressError = uiState.addressTestError,
                onAddressEdited = viewModel::clearAddressError,
                onSaveAddress = { input ->
                    viewModel.connectAndSaveAddress(
                        rawInput = input,
                        closeSettingsOnSuccess = true,
                    )
                },
                onToggleAgentTitles = viewModel::setShowAgentTitles,
                onEraseSavedData = viewModel::eraseSavedData,
                onBack = viewModel::closeSettings,
            )
        }
        else -> {
            MonitorScreen(
                uiState = uiState,
                onAutoRefreshSuspend = viewModel::refreshSuspend,
                onTickClock = viewModel::tickClock,
                onManualRefresh = viewModel::triggerManualRefresh,
                onOpenSettings = viewModel::openSettings,
            )
        }
    }
}
