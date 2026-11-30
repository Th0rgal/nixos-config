package md.thomas.omarchdroid

import androidx.compose.animation.core.Spring
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.spring
import androidx.compose.foundation.clickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.Modifier
import androidx.compose.ui.composed
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight

val IbmPlexSans = FontFamily(
    Font(R.font.ibm_plex_sans_regular, FontWeight.Normal),
    Font(R.font.ibm_plex_sans_medium, FontWeight.Medium),
    Font(R.font.ibm_plex_sans_bold, FontWeight.Bold),
)

val Michelangelus = FontFamily(
    Font(R.font.michelangelus_regular, FontWeight.Normal),
)

val LilexMono = FontFamily(
    Font(R.font.lilex_regular, FontWeight.Normal),
    Font(R.font.lilex_medium, FontWeight.Medium),
)

@Immutable
data class OmarchPalette(
    val isDark: Boolean,
    val bg: Color,
    val surface: Color,
    val surfaceHover: Color,
    val border: Color,
    val fgStrong: Color,
    val fgMuted: Color,
    val fgSubtle: Color,
    val green: Color,
    val blue: Color,
    val amber: Color,
    val red: Color,
)

val ObsidianPalette = OmarchPalette(
    isDark = true,
    bg = Color(0xFF141414),
    surface = Color(0xFF1B1A19),
    surfaceHover = Color(0xFF232220),
    border = Color(0xFF2C2A27),
    fgStrong = Color(0xFFF3F0EA),
    fgMuted = Color(0xFF9C978E),
    fgSubtle = Color(0xFF6E6A63),
    green = Color(0xFF199E70),
    blue = Color(0xFF86AEE4),
    amber = Color(0xFFC98500),
    red = Color(0xFFE05D5D),
)

val AlabasterPalette = OmarchPalette(
    isDark = false,
    bg = Color(0xFFFBFAF6),
    surface = Color(0xFFF3F0EA),
    surfaceHover = Color(0xFFE9E5DC),
    border = Color(0xFFE0DBD1),
    fgStrong = Color(0xFF141414),
    fgMuted = Color(0xFF5C574D),
    fgSubtle = Color(0xFF8A8478),
    green = Color(0xFF10855B),
    blue = Color(0xFF2D6FD1),
    amber = Color(0xFFB37400),
    red = Color(0xFFCC3B3B),
)

val LocalOmarchPalette = staticCompositionLocalOf { ObsidianPalette }

@Composable
fun OmarchTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit,
) {
    val palette = if (darkTheme) ObsidianPalette else AlabasterPalette
    CompositionLocalProvider(LocalOmarchPalette provides palette, content = content)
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
