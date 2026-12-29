package com.apart.remote.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.WindowInsetsSides
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.ArrowBack
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Gesture
import androidx.compose.material.icons.rounded.Memory
import androidx.compose.material.icons.rounded.Router
import androidx.compose.material.icons.rounded.ScreenLockLandscape
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material.icons.rounded.Smartphone
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.apart.remote.R
import com.apart.remote.text

private val sections = listOf(
    Triple(Icons.Rounded.DesktopWindows, R.string.guide_pc_title, R.string.guide_pc),
    Triple(Icons.Rounded.Router, R.string.guide_router_title, R.string.guide_router),
    Triple(Icons.Rounded.Memory, R.string.guide_bios_title, R.string.guide_bios),
    Triple(Icons.Rounded.Smartphone, R.string.guide_phone_title, R.string.guide_phone),
    Triple(Icons.Rounded.Gesture, R.string.guide_gestures_title, R.string.guide_gestures),
    Triple(Icons.Rounded.ScreenLockLandscape, R.string.guide_lock_title, R.string.guide_lock),
    Triple(Icons.Rounded.Security, R.string.guide_security_title, R.string.guide_security),
)

internal val topAndSides = WindowInsetsSides.Top + WindowInsetsSides.Horizontal

@Composable
fun GuideScreen(back: () -> Unit) = Column(Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(topAndSides))) {
    TitleBar(text(R.string.guide), back)
    Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(start = 20.dp, end = 20.dp, top = 8.dp, bottom = 90.dp), Arrangement.spacedBy(16.dp)) {
        for ((icon, title, body) in sections) Card(Modifier.fillMaxWidth(), 24.dp, 18.dp, 10.dp) {
            Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
                Icon(icon, null, Modifier.size(22.dp))
                Text(text(title), style = Theme.headline)
            }
            Text(text(body), style = Theme.subheadline, color = Theme.secondary)
        }
    }
}

@Composable
fun TitleBar(title: String, back: (() -> Unit)? = null) = Box(Modifier.fillMaxWidth().padding(horizontal = 8.dp, vertical = 4.dp)) {
    if (back != null) IconButton(back, Modifier.align(Alignment.CenterStart)) { Icon(Icons.AutoMirrored.Rounded.ArrowBack, text(R.string.close)) }
    Text(title, Modifier.align(Alignment.Center).padding(vertical = 12.dp), style = Theme.headline)
}
