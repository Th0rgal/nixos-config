package md.thomas.sidesystem

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.ReadOnlyComposable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

val OrbSansFont = FontFamily(
    Font(R.font.ibm_plex_sans_regular, FontWeight.Normal),
    Font(R.font.ibm_plex_sans_medium, FontWeight.Medium),
    Font(R.font.ibm_plex_sans_semibold, FontWeight.SemiBold)
)

val OrbMonoFont = FontFamily(
    Font(R.font.lilex_regular, FontWeight.Normal),
    Font(R.font.lilex_medium, FontWeight.Medium)
)

val OrbSerifFont = FontFamily(
    Font(R.font.michelangelus_regular, FontWeight.Normal)
)

enum class ThemeMode(val key: String, val label: String) {
    SYSTEM("system", "System"),
    LIGHT("light", "Light"),
    DARK("dark", "Dark");

    companion object {
        fun fromKey(key: String?): ThemeMode = entries.firstOrNull { it.key == key } ?: SYSTEM
    }
}

@Immutable
data class OrbPalette(
    val isDark: Boolean,
    val bg: Color,
    val surface: Color,
    val surfaceHover: Color,
    val border: Color,
    val fgStrong: Color,
    val fgMuted: Color,
    val fgSubtle: Color,
    val green: Color,
    val amber: Color,
    val blue: Color,
    val red: Color
)

val OrbDarkPalette = OrbPalette(
    isDark = true,
    bg = Color(0xFF141414),
    surface = Color(0xFF1B1A19),
    surfaceHover = Color(0xFF232220),
    border = Color(0xFF2C2A27),
    fgStrong = Color(0xFFF3F0EA),
    fgMuted = Color(0xFF9C978E),
    fgSubtle = Color(0xFF6E6A63),
    green = Color(0xFF199E70),
    amber = Color(0xFFC98500),
    blue = Color(0xFF86AEE4),
    red = Color(0xFFE05D5D)
)

val OrbLightPalette = OrbPalette(
    isDark = false,
    bg = Color(0xFFFBFAF6),
    surface = Color(0xFFF3F0EA),
    surfaceHover = Color(0xFFE9E5DC),
    border = Color(0xFFE0DBD1),
    fgStrong = Color(0xFF141414),
    fgMuted = Color(0xFF5C574D),
    fgSubtle = Color(0xFF8A8478),
    green = Color(0xFF10855B),
    amber = Color(0xFFB37400),
    blue = Color(0xFF2D6FD1),
    red = Color(0xFFCC3B3B)
)

val LocalOrbPalette = staticCompositionLocalOf { OrbDarkPalette }

val OrbBg: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.bg
val OrbSurface: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.surface
val OrbSurfaceHover: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.surfaceHover
val OrbBorder: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.border
val OrbFgStrong: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.fgStrong
val OrbFgMuted: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.fgMuted
val OrbFgSubtle: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.fgSubtle
val OrbGreen: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.green
val OrbAmber: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.amber
val OrbBlue: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.blue
val OrbRed: Color @Composable @ReadOnlyComposable get() = LocalOrbPalette.current.red

private val OrbDarkColorScheme = darkColorScheme(
    primary = OrbDarkPalette.fgStrong,
    onPrimary = OrbDarkPalette.bg,
    primaryContainer = OrbDarkPalette.surfaceHover,
    onPrimaryContainer = OrbDarkPalette.fgStrong,
    secondary = OrbDarkPalette.blue,
    onSecondary = OrbDarkPalette.bg,
    secondaryContainer = OrbDarkPalette.surfaceHover,
    onSecondaryContainer = OrbDarkPalette.fgStrong,
    tertiary = OrbDarkPalette.green,
    onTertiary = OrbDarkPalette.bg,
    tertiaryContainer = OrbDarkPalette.surfaceHover,
    onTertiaryContainer = OrbDarkPalette.green,
    error = OrbDarkPalette.red,
    onError = OrbDarkPalette.bg,
    errorContainer = Color(0xFF2A1616),
    onErrorContainer = OrbDarkPalette.red,
    background = OrbDarkPalette.bg,
    onBackground = OrbDarkPalette.fgStrong,
    surface = OrbDarkPalette.surface,
    onSurface = OrbDarkPalette.fgStrong,
    surfaceVariant = OrbDarkPalette.surfaceHover,
    onSurfaceVariant = OrbDarkPalette.fgMuted,
    outline = OrbDarkPalette.border,
    outlineVariant = OrbDarkPalette.border
)

private val OrbLightColorScheme = lightColorScheme(
    primary = OrbLightPalette.fgStrong,
    onPrimary = Color.White,
    primaryContainer = OrbLightPalette.surfaceHover,
    onPrimaryContainer = OrbLightPalette.fgStrong,
    secondary = OrbLightPalette.blue,
    onSecondary = Color.White,
    secondaryContainer = OrbLightPalette.surfaceHover,
    onSecondaryContainer = OrbLightPalette.fgStrong,
    tertiary = OrbLightPalette.green,
    onTertiary = Color.White,
    tertiaryContainer = OrbLightPalette.surfaceHover,
    onTertiaryContainer = OrbLightPalette.green,
    error = OrbLightPalette.red,
    onError = Color.White,
    errorContainer = Color(0xFFFCE8E8),
    onErrorContainer = OrbLightPalette.red,
    background = OrbLightPalette.bg,
    onBackground = OrbLightPalette.fgStrong,
    surface = OrbLightPalette.surface,
    onSurface = OrbLightPalette.fgStrong,
    surfaceVariant = OrbLightPalette.surfaceHover,
    onSurfaceVariant = OrbLightPalette.fgMuted,
    outline = OrbLightPalette.border,
    outlineVariant = OrbLightPalette.border
)

private val OrbTypography = Typography(
    headlineMedium = TextStyle(
        fontFamily = OrbSerifFont,
        fontWeight = FontWeight.Normal,
        fontSize = 28.sp,
        lineHeight = 34.sp,
        letterSpacing = (-0.3).sp
    ),
    headlineSmall = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.SemiBold,
        fontSize = 21.sp,
        lineHeight = 26.sp,
        letterSpacing = (-0.35).sp
    ),
    titleMedium = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.Medium,
        fontSize = 16.sp,
        lineHeight = 22.sp,
        letterSpacing = (-0.2).sp
    ),
    titleSmall = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.Medium,
        fontSize = 13.sp,
        lineHeight = 18.sp,
        letterSpacing = (-0.1).sp
    ),
    bodyMedium = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.Normal,
        fontSize = 14.sp,
        lineHeight = 20.sp
    ),
    bodySmall = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 16.sp
    ),
    labelLarge = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.SemiBold,
        fontSize = 14.sp,
        lineHeight = 18.sp,
        letterSpacing = (-0.1).sp
    ),
    labelMedium = TextStyle(
        fontFamily = OrbSansFont,
        fontWeight = FontWeight.Medium,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        letterSpacing = 0.1.sp
    ),
    labelSmall = TextStyle(
        fontFamily = OrbMonoFont,
        fontWeight = FontWeight.Normal,
        fontSize = 12.sp,
        lineHeight = 16.sp,
        fontFeatureSettings = "tnum"
    )
)

@Composable
fun SideSystemTheme(
    themeMode: ThemeMode = ThemeMode.SYSTEM,
    content: @Composable () -> Unit
) {
    val useDark = when (themeMode) {
        ThemeMode.SYSTEM -> isSystemInDarkTheme()
        ThemeMode.DARK -> true
        ThemeMode.LIGHT -> false
    }
    val palette = if (useDark) OrbDarkPalette else OrbLightPalette
    val colorScheme = if (useDark) OrbDarkColorScheme else OrbLightColorScheme
    CompositionLocalProvider(LocalOrbPalette provides palette) {
        MaterialTheme(
            colorScheme = colorScheme,
            typography = OrbTypography,
            content = content
        )
    }
}

fun Modifier.orbPressClickable(
    enabled: Boolean = true,
    pressedScale: Float = 0.94f,
    onClick: () -> Unit,
): Modifier = composed {
    val interactionSource = remember { MutableInteractionSource() }
    val pressed by interactionSource.collectIsPressedAsState()
    val scale by animateFloatAsState(
        targetValue = if (pressed && enabled) pressedScale else 1f,
        animationSpec = spring(
            dampingRatio = Spring.DampingRatioNoBouncy,
            stiffness = Spring.StiffnessMediumLow,
        ),
        label = "orbPressScale",
    )
    this
        .graphicsLayer {
            scaleX = scale
            scaleY = scale
        }
        .clickable(
            enabled = enabled,
            interactionSource = interactionSource,
            indication = null,
            onClick = onClick,
        )
}
