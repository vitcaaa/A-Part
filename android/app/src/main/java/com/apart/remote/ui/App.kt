package com.apart.remote.ui

import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.Crossfade
import androidx.compose.animation.slideInHorizontally
import androidx.compose.animation.slideOutHorizontally
import androidx.compose.animation.togetherWith
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Settings
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apart.remote.Computer
import com.apart.remote.R
import com.apart.remote.Session
import com.apart.remote.Store
import com.apart.remote.text

private enum class Tab { Computer, Settings }

@Composable
fun App(store: Store, session: Session?, open: (Computer) -> Unit, close: () -> Unit) = APartTheme {
    Crossfade(store.languageChosen, label = "start") { chosen ->
        when {
            !chosen -> LanguageScreen(store)
            session != null -> SessionScreen(session, close)
            else -> Tabs(store, open)
        }
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Tabs(store: Store, open: (Computer) -> Unit) {
    var tab by remember { mutableStateOf(if (store.demo in listOf("settings", "settingsAV1", "outdatedSettings", "help")) Tab.Settings else Tab.Computer) }
    var guide by remember { mutableStateOf(store.demo == "help") }
    var editing by remember { mutableStateOf(if (store.demo == "edit") store.computers.first() else null) }

    fun closeEditor() {
        editing?.let { c ->
            c.tidy()
            if (!c.isEmpty) store.add(c)
        }
        editing = null
    }

    Background {
        Crossfade(tab, label = "tab") { t ->
            if (t == Tab.Computer) AnimatedContent(editing, label = "computer", transitionSpec = {
                val side = if (targetState != null) 1 else -1
                slideInHorizontally { it * side } togetherWith slideOutHorizontally { -it * side }
            }) { c -> if (c != null) ComputerScreen(store, c, ::closeEditor) else HomeScreen(store, open) { editing = it ?: store.draft() } }
            else AnimatedContent(guide, label = "guide", transitionSpec = {
                val side = if (targetState) 1 else -1
                slideInHorizontally { it * side } togetherWith slideOutHorizontally { -it * side }
            }) { opened -> if (opened) GuideScreen { guide = false } else SettingsScreen(store) { guide = true } }
        }
        if (!WindowInsets.isImeVisible) Row(
            Modifier.align(Alignment.BottomCenter).navigationBarsPadding().padding(bottom = 10.dp).glass(CircleShape, Theme.panel).padding(4.dp),
            Arrangement.spacedBy(2.dp),
        ) {
            TabItem(Icons.Rounded.DesktopWindows, text(R.string.tab_computer), tab == Tab.Computer) {
                if (tab == Tab.Computer) closeEditor()
                tab = Tab.Computer
            }
            TabItem(Icons.Rounded.Settings, text(R.string.settings), tab == Tab.Settings) {
                if (tab == Tab.Settings) guide = false
                tab = Tab.Settings
            }
        }
    }
    BackHandler(tab == Tab.Settings || editing != null) {
        if (tab == Tab.Computer) closeEditor() else if (guide) guide = false else tab = Tab.Computer
    }
}

@Composable
private fun TabItem(icon: ImageVector, label: String, selected: Boolean, onClick: () -> Unit) {
    val color = if (selected) Theme.accent else Color.White
    Column(
        Modifier.clip(CircleShape)
            .then(if (selected) Modifier.glass(CircleShape) else Modifier)
            .semantics { this.selected = selected }
            .clickable(role = Role.Tab, onClick = onClick)
            .widthIn(min = 104.dp).padding(horizontal = 14.dp, vertical = 7.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Icon(icon, null, Modifier.size(24.dp), color)
        Text(label, color = color, fontSize = 11.sp, lineHeight = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1)
    }
}
