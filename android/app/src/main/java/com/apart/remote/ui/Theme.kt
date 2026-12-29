package com.apart.remote.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.LockOpen
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.LocalContentColor
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawBehind
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Shape
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apart.remote.R
import com.apart.remote.ServerInfo
import com.apart.remote.text

object Theme {
    val background = Color(0xFF080A17)
    val indigo = Color(0.35f, 0.31f, 0.93f)
    val cyan = Color(0.09f, 0.71f, 1f)
    val purple = Color(0.69f, 0.32f, 0.87f)
    val accent = Color(0.45f, 0.62f, 1f)
    val button = Color(0xFF6B98FF)
    val online = Color(0.25f, 0.85f, 0.5f)
    val orange = Color(0xFFFF9F0A)
    val red = Color(0xFFFF6961)
    val secondary = Color(0x99EBEBF5)
    val glass = Color(0x1AFFFFFF)
    val edge = Color(0x24FFFFFF)
    val panel = Color(0xE61B1E30)
    val menu = Color(0xFF1E2136)

    val headline = TextStyle(fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
    val body = TextStyle(fontSize = 16.sp)
    val subheadline = TextStyle(fontSize = 15.sp, lineHeight = 20.sp)
    val footnote = TextStyle(fontSize = 13.sp, lineHeight = 18.sp)
    val caption = TextStyle(fontSize = 12.sp, lineHeight = 16.sp)
    val mono = FontFamily.Monospace
}

@Composable
fun APartTheme(content: @Composable () -> Unit) {
    MaterialTheme(
        darkColorScheme(
            primary = Theme.accent, onPrimary = Color.White, background = Theme.background, onBackground = Color.White,
            surface = Theme.background, onSurface = Color.White, onSurfaceVariant = Theme.secondary,
            surfaceContainer = Theme.menu, surfaceContainerHigh = Theme.menu,
        )
    ) {
        CompositionLocalProvider(LocalContentColor provides Color.White) { content() }
    }
}

@Composable
fun Background(content: @Composable BoxScope.() -> Unit) {
    Box(
        Modifier.fillMaxSize().background(Theme.background).drawBehind {
            fun blob(color: Color, alpha: Float, x: Int, y: Int, radius: Int) {
                val at = Offset(center.x + x.dp.toPx(), center.y + y.dp.toPx())
                val fade = arrayOf(0f to 1f, 0.25f to 0.88f, 0.5f to 0.5f, 0.75f to 0.14f, 1f to 0f).map { (p, a) -> p to color.copy(alpha = alpha * a) }
                drawRect(Brush.radialGradient(*fade.toTypedArray(), center = at, radius = radius.dp.toPx()))
            }
            blob(Theme.indigo, 0.50f, -140, -260, 370)
            blob(Theme.cyan, 0.32f, 170, 120, 360)
            blob(Theme.purple, 0.20f, -80, 420, 320)
        },
        content = content,
    )
}

fun Modifier.glass(shape: Shape, tint: Color = Theme.glass) = clip(shape).background(tint).border(BorderStroke(0.7.dp, Theme.edge), shape)

@Composable
fun Card(modifier: Modifier = Modifier, radius: Dp = 28.dp, padding: Dp = 16.dp, spacing: Dp = 12.dp, tint: Color = Theme.glass, content: @Composable ColumnScope.() -> Unit) {
    Column(modifier.glass(RoundedCornerShape(radius), tint).padding(padding), Arrangement.spacedBy(spacing), content = content)
}

@Composable
fun Pill(label: String, modifier: Modifier = Modifier, icon: ImageVector? = null, prominent: Boolean = false, enabled: Boolean = true, onClick: () -> Unit) {
    Row(
        modifier.alpha(if (enabled) 1f else 0.4f).glass(CircleShape, if (prominent) Theme.button else Theme.glass)
            .clickable(enabled, role = Role.Button, onClick = onClick).heightIn(min = 46.dp).padding(horizontal = 18.dp, vertical = 10.dp),
        Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally), Alignment.CenterVertically,
    ) {
        val color = if (prominent) Color.White else Theme.accent
        if (icon != null) Icon(icon, null, Modifier.size(20.dp), color)
        Text(label, color = color, style = Theme.body, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}

@Composable
fun RoundButton(icon: ImageVector, label: String, size: Dp = 46.dp, active: Boolean = false, tint: Color = Theme.panel, onClick: () -> Unit) {
    val fill = animateColorAsState(if (active) Theme.button else tint, label = "button")
    Box(Modifier.size(size).glass(CircleShape, fill.value).clickable(role = Role.Button, onClick = onClick), Alignment.Center) {
        Icon(icon, label, Modifier.size(22.dp))
    }
}

@Composable
fun LogoTile(size: Dp) {
    Box(Modifier.size(size * 1.6f).glass(RoundedCornerShape(size * 0.5f), Theme.indigo.copy(alpha = 0.35f)), Alignment.Center) {
        Canvas(Modifier.size(size * 1.35f)) {
            val k = this.size.width / 1024
            val from = Offset(398 * k, 826 * k)
            val to = Offset(626 * k, 198 * k)
            for (i in 6 downTo 1) drawLine(Theme.cyan.copy(alpha = 0.05f), from, to, (152 + i * 34) * k, StrokeCap.Round)
            drawLine(Brush.verticalGradient(listOf(Color(0xFF5CE2FF), Color(0xFF7062FF)), 198 * k, 826 * k), from, to, 152 * k, StrokeCap.Round)
        }
    }
}

fun systemIcon(os: String) = when (os) { ServerInfo.WINDOWS -> WindowsLogo; ServerInfo.MAC -> AppleLogo; else -> Icons.Rounded.DesktopWindows }

private fun logo(name: String, width: Float, height: Float, path: String) =
    ImageVector.Builder(name, 24.dp, 24.dp, width, height).addPath(addPathNodes(path), fill = SolidColor(Color.White)).build()

private val WindowsLogo by lazy { logo("Windows", 24f, 24f, "M2.5 2.5h9v9h-9zM12.5 2.5h9v9h-9zM2.5 12.5h9v9h-9zM12.5 12.5h9v9h-9z") }

private val AppleLogo by lazy {
    ImageVector.Builder("Apple", 24.dp, 24.dp, 512f, 512f).addGroup(translationX = 64f).addPath(
        addPathNodes(
            "M318.7 268.7c-.2-36.7 16.4-64.4 50-84.8-18.8-26.9-47.2-41.7-84.7-44.6-35.5-2.8-74.3 20.7-88.5 20.7-15 0-49.4-19.7-76.4-19.7C63.3 141.2 4 184.8 4 273.5" +
                "q0 39.3 14.4 81.2c12.8 36.7 59 126.7 107.2 125.2 25.2-.6 43-17.9 75.8-17.9 31.8 0 48.3 17.9 76.4 17.9 48.6-.7 90.4-82.5 102.6-119.3-65.2-30.7-61.7-90-61.7-91.9z" +
                "m-56.6-164.2c27.3-32.4 24.8-61.9 24-72.5-24.1 1.4-52 16.4-67.9 34.9-17.5 19.8-27.8 44.3-25.6 71.9 26.1 2 49.9-11.4 69.5-34.3z"
        ), fill = SolidColor(Color.White),
    ).clearGroup().build()
}

fun lockIcon(locked: Boolean?) = if (locked == true) Icons.Rounded.Lock else Icons.Rounded.LockOpen

@Composable
fun LockMenu(open: Boolean, locked: Boolean?, onDismiss: () -> Unit, onChoose: (Boolean) -> Unit) =
    DropdownMenu(open, onDismiss, Modifier.widthIn(min = 230.dp), shape = RoundedCornerShape(22.dp)) {
        for (on in listOf(true, false)) DropdownMenuItem(
            { Text(text(if (on) R.string.lock_on else R.string.lock_off), style = Theme.body) }, { onDismiss(); if (on != locked) onChoose(on) },
            leadingIcon = { Icon(lockIcon(on), null, Modifier.size(22.dp), Color.White) },
            trailingIcon = { if (on == locked) Icon(Icons.Rounded.Check, null, Modifier.size(20.dp), Theme.accent) },
        )
    }

@Composable
fun ConfirmDialog(title: String, message: String?, action: String, onDismiss: () -> Unit, onConfirm: () -> Unit) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title, style = Theme.headline, fontSize = 19.sp) },
        text = message?.let { { Text(it, style = Theme.subheadline, color = Theme.secondary) } },
        confirmButton = { TextButton({ onDismiss(); onConfirm() }) { Text(action, color = Theme.red, fontWeight = FontWeight.SemiBold) } },
        dismissButton = { TextButton(onDismiss) { Text(text(R.string.cancel)) } },
        containerColor = Theme.menu,
    )
}
