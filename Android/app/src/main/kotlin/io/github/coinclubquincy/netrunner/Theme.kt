package io.github.coinclubquincy.netrunner

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/** NetRunner design tokens: the same values as NetRunner Desktop (Desktop/src/styles.css). */
object Tokens {
    val bg = Color(0xFF08090B)
    val surface = Color(0xFF111216)
    val elevated = Color(0xFF191B20)
    val border = Color(0xFF292B31)
    val borderStrong = Color(0xFF3A3D45)
    val text = Color(0xFFECEDF0)
    val muted = Color(0xFF9A9CA5)
    val faint = Color(0xFF6B6E78)
    val accent = Color(0xFFF34B65)
    val success = Color(0xFF80BBA4)
    val warning = Color(0xFFD8AC75)
    val info = Color(0xFF8FA8D8)
}

private val colors = darkColorScheme(
    primary = Tokens.accent,
    onPrimary = Tokens.text,
    background = Tokens.bg,
    onBackground = Tokens.text,
    surface = Tokens.surface,
    onSurface = Tokens.text,
    surfaceVariant = Tokens.elevated,
    onSurfaceVariant = Tokens.muted,
    outline = Tokens.border,
    error = Tokens.warning,
)

val Mono = FontFamily.Monospace

private val type = Typography(
    headlineSmall = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 22.sp, letterSpacing = (-0.2).sp),
    titleMedium = TextStyle(fontWeight = FontWeight.SemiBold, fontSize = 16.sp),
    bodyMedium = TextStyle(fontSize = 15.sp, lineHeight = 22.sp),
    labelSmall = TextStyle(fontFamily = Mono, fontSize = 11.sp, letterSpacing = 0.6.sp),
)

@Composable
fun NetRunnerTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = colors, typography = type, content = content)
}
