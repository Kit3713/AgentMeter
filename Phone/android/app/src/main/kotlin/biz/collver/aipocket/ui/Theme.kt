package biz.collver.aipocket.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

val BgDark = Color(0xFF12151D)
val CardDark = Color(0xFF1C2029)
val TrackDark = Color(0xFF2A303D)
val AccentTeal = Color(0xFF5CE1CA)
val WarnOrange = Color(0xFFFFA63D)
val AlertRed = Color(0xFFFF5A5A)
val BusyGreen = Color(0xFF30D158)
val SoftText = Color(0xFF9AA0AA)
val PrimaryText = Color(0xFFF2F4F8)
val OnAccentDark = Color(0xFF071A17)

private val PocketDarkColorScheme = darkColorScheme(
    primary = AccentTeal,
    onPrimary = OnAccentDark,
    secondary = AccentTeal,
    onSecondary = OnAccentDark,
    tertiary = WarnOrange,
    background = BgDark,
    onBackground = PrimaryText,
    surface = CardDark,
    onSurface = PrimaryText,
    surfaceVariant = TrackDark,
    onSurfaceVariant = SoftText,
    error = AlertRed,
    onError = Color(0xFF1F0505),
    outline = Color(0xFF3A4152),
)

@Composable
fun AIPocketTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        colorScheme = PocketDarkColorScheme,
        content = content,
    )
}
