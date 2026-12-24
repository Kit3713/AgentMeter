package biz.collver.aipocket.ui

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.selection.toggleable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import biz.collver.aipocket.R

@Composable
fun SettingsScreen(
    currentAddress: String,
    showAgentTitles: Boolean,
    isTestingAddress: Boolean,
    addressError: String?,
    onAddressEdited: () -> Unit,
    onSaveAddress: (String) -> Unit,
    onToggleAgentTitles: (Boolean) -> Unit,
    onEraseSavedData: () -> Unit,
    onBack: () -> Unit,
) {
    BackHandler(onBack = onBack)

    var addressInput by rememberSaveable(currentAddress) { mutableStateOf(currentAddress) }
    var confirmErase by rememberSaveable { mutableStateOf(false) }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(BgDark)
            .windowInsetsPadding(WindowInsets.safeDrawing)
            .imePadding(),
        contentAlignment = Alignment.TopCenter,
    ) {
        Column(
            modifier = Modifier
                .widthIn(max = 640.dp)
                .fillMaxWidth()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 16.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(16.dp),
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                modifier = Modifier.fillMaxWidth(),
            ) {
                IconButton(
                    onClick = onBack,
                    modifier = Modifier.size(48.dp),
                ) {
                    Icon(
                        painter = painterResource(R.drawable.ic_arrow_back),
                        contentDescription = "Back",
                        tint = PrimaryText,
                    )
                }
                Spacer(modifier = Modifier.width(4.dp))
                Text(
                    text = "Settings",
                    style = MaterialTheme.typography.headlineSmall,
                    fontWeight = FontWeight.Bold,
                    color = PrimaryText,
                )
            }

            // 1. Change address
            Card(
                colors = CardDefaults.cardColors(containerColor = CardDark),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        text = "Monitor address",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = PrimaryText,
                    )
                    Text(
                        text = "Tested over HTTPS before saving.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = SoftText,
                    )
                    OutlinedTextField(
                        value = addressInput,
                        visualTransformation = androidx.compose.ui.text.input.PasswordVisualTransformation(),
                        onValueChange = {
                            addressInput = it
                            onAddressEdited()
                        },
                        label = { Text("Address") },
                        singleLine = true,
                        enabled = !isTestingAddress,
                        isError = addressError != null,
                        keyboardOptions = KeyboardOptions(
                            keyboardType = KeyboardType.Uri,
                            imeAction = ImeAction.Go,
                        ),
                        keyboardActions = KeyboardActions(
                            onGo = {
                                if (!isTestingAddress) onSaveAddress(addressInput)
                            },
                        ),
                        colors = OutlinedTextFieldDefaults.colors(
                            focusedBorderColor = AccentTeal,
                            unfocusedBorderColor = SoftText.copy(alpha = 0.4f),
                            focusedLabelColor = AccentTeal,
                            unfocusedLabelColor = SoftText,
                            cursorColor = AccentTeal,
                            focusedTextColor = PrimaryText,
                            unfocusedTextColor = PrimaryText,
                            errorBorderColor = AlertRed,
                            errorLabelColor = AlertRed,
                        ),
                        modifier = Modifier.fillMaxWidth(),
                    )

                    if (addressError != null) {
                        Row(
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.spacedBy(8.dp),
                        ) {
                            Icon(
                                painter = painterResource(R.drawable.ic_warning),
                                contentDescription = "Error",
                                tint = AlertRed,
                                modifier = Modifier.size(18.dp),
                            )
                            Text(
                                text = addressError,
                                style = MaterialTheme.typography.bodyMedium,
                                color = AlertRed,
                            )
                        }
                    }

                    Button(
                        onClick = { onSaveAddress(addressInput) },
                        enabled = !isTestingAddress && addressInput.isNotBlank(),
                        colors = ButtonDefaults.buttonColors(
                            containerColor = AccentTeal,
                            contentColor = OnAccentDark,
                            disabledContainerColor = TrackDark,
                            disabledContentColor = SoftText,
                        ),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                    ) {
                        if (isTestingAddress) {
                            CircularProgressIndicator(
                                color = AccentTeal,
                                strokeWidth = 2.dp,
                                modifier = Modifier.size(18.dp),
                            )
                            Spacer(modifier = Modifier.width(10.dp))
                            Text("Testing connection…", fontWeight = FontWeight.SemiBold)
                        } else {
                            Text("Connect", fontWeight = FontWeight.SemiBold)
                        }
                    }
                }
            }

            // 2. Agent titles toggle
            Card(
                colors = CardDefaults.cardColors(containerColor = CardDark),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(16.dp))
                        .toggleable(
                            value = showAgentTitles,
                            role = Role.Switch,
                            onValueChange = onToggleAgentTitles,
                        )
                        .padding(16.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(16.dp),
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = "Show agent titles",
                            style = MaterialTheme.typography.titleMedium,
                            fontWeight = FontWeight.SemiBold,
                            color = PrimaryText,
                        )
                        Text(
                            text = "Display session titles in the Active agents card.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = SoftText,
                        )
                    }
                    Switch(
                        checked = showAgentTitles,
                        onCheckedChange = null,
                        colors = SwitchDefaults.colors(
                            checkedThumbColor = OnAccentDark,
                            checkedTrackColor = AccentTeal,
                            uncheckedThumbColor = SoftText,
                            uncheckedTrackColor = TrackDark,
                        ),
                    )
                }
            }

            // 3. Erase saved data
            Card(
                colors = CardDefaults.cardColors(containerColor = CardDark),
                shape = RoundedCornerShape(16.dp),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(16.dp),
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Text(
                        text = "Saved data",
                        style = MaterialTheme.typography.titleMedium,
                        fontWeight = FontWeight.SemiBold,
                        color = PrimaryText,
                    )
                    Text(
                        text = "Remove the saved address, settings, and cached feed from this device.",
                        style = MaterialTheme.typography.bodyMedium,
                        color = SoftText,
                    )
                    OutlinedButton(
                        onClick = { confirmErase = true },
                        border = BorderStroke(1.dp, AlertRed),
                        colors = ButtonDefaults.outlinedButtonColors(
                            contentColor = AlertRed,
                        ),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier
                            .fillMaxWidth()
                            .heightIn(min = 48.dp),
                    ) {
                        Text("Erase saved data", fontWeight = FontWeight.SemiBold)
                    }
                }
            }
        }
    }

    if (confirmErase) {
        AlertDialog(
            onDismissRequest = { confirmErase = false },
            containerColor = CardDark,
            titleContentColor = PrimaryText,
            textContentColor = SoftText,
            title = { Text("Erase saved data?") },
            text = {
                Text("This clears your monitor address, cached feed data, and settings.")
            },
            confirmButton = {
                TextButton(
                    onClick = {
                        confirmErase = false
                        onEraseSavedData()
                    },
                ) {
                    Text("Erase", color = AlertRed, fontWeight = FontWeight.Bold)
                }
            },
            dismissButton = {
                TextButton(onClick = { confirmErase = false }) {
                    Text("Cancel", color = SoftText)
                }
            },
        )
    }
}
