package com.apart.remote.ui

import android.text.format.Formatter
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts.OpenMultipleDocuments
import androidx.activity.result.contract.ActivityResultContracts.PickMultipleVisualMedia
import androidx.activity.result.contract.ActivityResultContracts.PickVisualMedia
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.animateContentSize
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.slideInVertically
import androidx.compose.animation.slideOutVertically
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.BoxScope
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.isImeVisible
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.ArrowCircleDown
import androidx.compose.material.icons.rounded.ArrowCircleUp
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.BarChart
import androidx.compose.material.icons.rounded.CancelPresentation
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.Search
import androidx.compose.material.icons.rounded.Dangerous
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.FilterNone
import androidx.compose.material.icons.rounded.Info
import androidx.compose.material.icons.rounded.Keyboard
import androidx.compose.material.icons.rounded.KeyboardArrowDown
import androidx.compose.material.icons.rounded.KeyboardArrowUp
import androidx.compose.material.icons.rounded.KeyboardCommandKey
import androidx.compose.material.icons.rounded.KeyboardHide
import androidx.compose.material.icons.rounded.LinkOff
import androidx.compose.material.icons.rounded.Lock
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PhotoLibrary
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material.icons.rounded.RestartAlt
import androidx.compose.material.icons.rounded.Security
import androidx.compose.material.icons.rounded.UploadFile
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.apart.remote.MainActivity
import com.apart.remote.Power
import com.apart.remote.Quality
import com.apart.remote.R
import com.apart.remote.RemoteView
import com.apart.remote.Session
import com.apart.remote.Transfer
import com.apart.remote.VK
import com.apart.remote.VideoCodec
import com.apart.remote.text
import kotlinx.coroutines.delay

@Composable
fun SessionScreen(session: Session, close: () -> Unit) {
    val activity = LocalActivity.current
    val store = session.store
    val view = remember { arrayOfNulls<RemoteView>(1) }

    val files = rememberLauncherForActivityResult(OpenMultipleDocuments()) { it.forEach(session::upload) }
    val photos = rememberLauncherForActivityResult(PickMultipleVisualMedia(30)) { it.forEach(session::upload) }
    val pick = { photo: Boolean ->
        (activity as? MainActivity)?.picking = true
        if (photo) photos.launch(PickVisualMediaRequest(PickVisualMedia.ImageAndVideo)) else files.launch(arrayOf("*/*"))
    }

    DisposableEffect(Unit) {
        val window = activity?.window ?: return@DisposableEffect onDispose { }
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        bars.systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        bars.hide(WindowInsetsCompat.Type.systemBars())
        onDispose {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            bars.show(WindowInsetsCompat.Type.systemBars())
            bars.hide(WindowInsetsCompat.Type.ime())
        }
    }
    BackHandler(onBack = close)

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        AndroidView(
            { RemoteView(it, session).also { v -> view[0] = v } }, Modifier.fillMaxSize().imePadding(),
            onRelease = RemoteView::release,
        ) {
            it.mode = store.mouseMode
            it.speed = store.pointerSpeed
        }
        when (val phase = session.phase) {
            Session.Phase.Connecting -> Popup {
                CircularProgressIndicator(Modifier.size(36.dp), Color.White, 3.dp)
                Text(text(R.string.connecting, session.computer.displayName), style = Theme.headline, textAlign = TextAlign.Center)
                Text("${session.computer.trimmedHost}:${session.computer.port}", style = Theme.footnote, fontFamily = Theme.mono, color = Theme.secondary)
                Pill(text(R.string.cancel), onClick = close)
            }
            is Session.Phase.Closed -> Popup {
                Icon(Icons.Rounded.LinkOff, null, Modifier.size(40.dp))
                Text(text(R.string.closed_title), style = Theme.headline)
                Text(phase.reason, style = Theme.subheadline, color = Theme.secondary, textAlign = TextAlign.Center)
                FlowRow(horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Pill(text(R.string.close), onClick = close)
                    Pill(text(R.string.reconnect), prominent = true) { session.connect() }
                }
            }
            Session.Phase.Connected -> Overlay(session, view, pick, close)
        }
    }
}

@Composable
private fun BoxScope.Popup(content: @Composable ColumnScope.() -> Unit) = Column(
    Modifier.align(Alignment.Center).safeDrawingPadding().padding(16.dp).widthIn(max = 476.dp).glass(RoundedCornerShape(30.dp), Theme.panel).padding(horizontal = 20.dp, vertical = 28.dp),
    Arrangement.spacedBy(14.dp), Alignment.CenterHorizontally, content,
)

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun Overlay(session: Session, view: Array<RemoteView?>, pick: (photo: Boolean) -> Unit, close: () -> Unit) {
    val store = session.store
    val context = LocalContext.current
    val keyboard = remember { context.getSystemService(InputMethodManager::class.java) }
    val typing = WindowInsets.isImeVisible
    var keys by remember { mutableStateOf(false) }
    var collapsed by remember { mutableStateOf(false) }

    fun toggleKeyboard(show: Boolean) {
        val v = view[0] ?: return
        if (show) {
            v.requestFocus()
            keyboard.showSoftInput(v, 0)
        } else keyboard.hideSoftInputFromWindow(v.windowToken, 0)
    }

    Column(
        Modifier.fillMaxSize().safeDrawingPadding().padding(start = 12.dp, end = 12.dp, top = 4.dp, bottom = 6.dp),
        Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally,
    ) {
        StatusBar(session)
        Box(Modifier.weight(1f).fillMaxWidth(), Alignment.TopCenter) {
            Column(Modifier.verticalScroll(rememberScrollState()), Arrangement.spacedBy(10.dp), Alignment.CenterHorizontally) {
                session.notice?.let { notice ->
                    LaunchedEffect(notice) {
                        delay(6000)
                        session.notice = null
                    }
                    Row(
                        Modifier.widthIn(max = 460.dp).glass(RoundedCornerShape(22.dp), Theme.panel).clickable { session.notice = null }.padding(horizontal = 16.dp, vertical = 12.dp),
                        Arrangement.spacedBy(10.dp), Alignment.CenterVertically,
                    ) {
                        Icon(Icons.Rounded.Info, null, Modifier.size(20.dp), Theme.accent)
                        Text(notice, style = Theme.subheadline)
                    }
                }
                if (session.transfers.isNotEmpty()) Column(Modifier.widthIn(max = 460.dp).animateContentSize(), Arrangement.spacedBy(8.dp)) {
                    for (t in session.transfers.toList()) TransferCard(t) { session.closeTransfer(t) }
                }
            }
        }
        AnimatedVisibility(keys && !collapsed, enter = slideInVertically { it } + fadeIn(), exit = slideOutVertically { it } + fadeOut()) { KeysBar(session) }
        if (collapsed) Box(Modifier.fillMaxWidth(), Alignment.CenterEnd) {
            RoundButton(Icons.Rounded.KeyboardArrowUp, text(R.string.a_expand), 44.dp) { collapsed = false }
        } else Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            RoundButton(Icons.Rounded.Close, text(R.string.close), onClick = close)
            RoundButton(if (typing) Icons.Rounded.KeyboardHide else Icons.Rounded.Keyboard, text(R.string.a_keyboard), active = typing) { toggleKeyboard(!typing) }
            RoundButton(Icons.Rounded.KeyboardCommandKey, text(R.string.a_keys), active = keys) { keys = !keys }
            Box {
                var choosing by remember { mutableStateOf(false) }
                val locked = session.screenLockSupported && session.screenLock
                RoundButton(lockIcon(locked), text(if (locked) R.string.lock_on else R.string.lock_off)) { choosing = true }
                LockMenu(choosing, locked, { choosing = false }, session::changeScreenLock)
            }
            MoreMenu(session, pick)
            RoundButton(Icons.Rounded.KeyboardArrowDown, text(R.string.a_collapse)) {
                toggleKeyboard(false)
                keys = false
                collapsed = true
            }
        }
    }
}

@Composable
private fun StatusBar(session: Session) = Row(
    Modifier.glass(CircleShape, Theme.panel).padding(horizontal = 12.dp, vertical = 6.dp), Arrangement.spacedBy(8.dp), Alignment.CenterVertically,
) {
    val info = session.info
    Box(Modifier.size(13.dp), Alignment.Center) {
        if (session.secureDesktop) Icon(Icons.Rounded.Lock, text(R.string.secure_desktop), tint = Theme.orange)
        else Box(Modifier.size(7.dp).background(Theme.online, CircleShape))
    }
    Text(session.computer.displayName, Modifier.weight(1f, false), style = Theme.caption, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
    Slot(text(R.string.rtt, session.rtt?.coerceAtMost(999)?.toString() ?: "—"), text(R.string.rtt, "999"))
    Slot(text(R.string.fps, session.fps.coerceAtMost(999).toString()), text(R.string.fps, if (session.store.fps < 100) "99" else "999"))
    if (info != null) {
        val software = info.codec == "av1" && VideoCodec.Av1.softwareOnly
        val title = VideoCodec.title(info.codec)
        Slot(title ?: "JPEG", "H.264", if (software) Theme.red else if (title == null) Theme.orange else Theme.secondary)
    }
}

@Composable
private fun Slot(value: String, template: String, color: Color = Theme.secondary) = Box(contentAlignment = Alignment.CenterEnd) {
    val digits = Theme.caption.copy(fontFeatureSettings = "tnum")
    Text(template, Modifier.alpha(0f).clearAndSetSemantics {}, style = digits, maxLines = 1, softWrap = false)
    Text(value, color = color, style = digits, maxLines = 1, softWrap = false)
}

@Composable
private fun Small(t: String, color: Color = Theme.secondary) = Text(t, color = color, style = Theme.caption, maxLines = 1)

@Composable
private fun TransferCard(t: Transfer, onClose: () -> Unit) {
    val context = LocalContext.current
    fun bytes(n: Long) = Formatter.formatShortFileSize(context, n)
    val (icon, color) = when (t.state) {
        Transfer.State.Active -> (if (t.upload) Icons.Rounded.ArrowCircleUp else Icons.Rounded.ArrowCircleDown) to Theme.accent
        Transfer.State.Done -> Icons.Rounded.CheckCircle to Theme.online
        Transfer.State.Failed -> Icons.Rounded.Warning to Theme.orange
    }
    Row(
        Modifier.fillMaxWidth().glass(RoundedCornerShape(22.dp), Theme.panel).padding(12.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        Icon(icon, null, Modifier.width(28.dp), color)
        Column(Modifier.weight(1f), Arrangement.spacedBy(5.dp)) {
            Text(t.name, style = Theme.subheadline, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.MiddleEllipsis)
            when (t.state) {
                Transfer.State.Active -> {
                    LinearProgressIndicator({ t.progress }, Modifier.fillMaxWidth(), Theme.accent, Theme.edge, drawStopIndicator = {})
                    Small(
                        if (t.upload && t.size > 0 && t.moved >= t.size) text(R.string.t_saving)
                        else text(if (t.upload) R.string.t_up else R.string.t_down, bytes(t.moved), bytes(t.size))
                    )
                }
                Transfer.State.Done -> Text(
                    if (t.upload) text(R.string.t_up_done, t.savedName ?: t.name) else text(R.string.t_down_done),
                    color = Theme.secondary, style = Theme.caption, maxLines = 2, overflow = TextOverflow.Ellipsis,
                )
                Transfer.State.Failed -> Text(t.error, color = Theme.orange, style = Theme.caption)
            }
        }
        Box(Modifier.size(34.dp).background(Color(0x1FFFFFFF), CircleShape).clickable(onClick = onClose), Alignment.Center) {
            Icon(Icons.Rounded.Close, text(if (t.state == Transfer.State.Active) R.string.cancel else R.string.close), Modifier.size(17.dp))
        }
    }
}

private val stickyKeys = setOf(VK.CTRL, VK.ALT, VK.SHIFT, VK.WIN)
private val panelKeys = listOf(
    "Esc" to VK.ESC, "Tab" to VK.TAB, "Ctrl" to VK.CTRL, "Alt" to VK.ALT, "Shift" to VK.SHIFT, "Win" to VK.WIN,
    "←" to VK.LEFT, "↑" to VK.UP, "↓" to VK.DOWN, "→" to VK.RIGHT, "Enter" to VK.ENTER, "⌫" to VK.BACK, "Del" to VK.DEL,
    "Home" to VK.HOME, "End" to VK.END, "PgUp" to VK.PG_UP, "PgDn" to VK.PG_DN, "Ins" to VK.INS, "PrtSc" to VK.PRT_SC,
) + (1..12).map { "F$it" to VK.f(it) }

private val macKeys = panelKeys.filter { it.second != VK.INS && it.second != VK.PRT_SC }.map { (title, vk) ->
    when (vk) { VK.CTRL -> "⌃"; VK.ALT -> "⌥"; VK.SHIFT -> "⇧"; VK.WIN -> "⌘"; else -> title } to vk
}

@Composable
private fun KeysBar(session: Session) {
    val haptic = LocalHapticFeedback.current
    Row(Modifier.horizontalScroll(rememberScrollState()).padding(vertical = 4.dp), Arrangement.spacedBy(6.dp)) {
        for ((title, vk) in if (session.info?.isMac == true) macKeys else panelKeys) Box(
            Modifier.glass(CircleShape, if (vk in session.stickyMods) Theme.button else Theme.panel).clickable {
                if (vk in stickyKeys) session.toggleMod(vk) else session.press(vk)
                haptic.performHapticFeedback(HapticFeedbackType.VirtualKey)
            }.widthIn(min = 54.dp).padding(horizontal = 10.dp, vertical = 10.dp),
            Alignment.Center,
        ) { Text(title, fontSize = 15.sp, lineHeight = 20.sp, fontWeight = FontWeight.SemiBold, maxLines = 1) }
    }
}

@Composable
private fun MoreMenu(session: Session, pick: (photo: Boolean) -> Unit) {
    val store = session.store
    var open by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf<Power?>(null) }

    @Composable
    fun Item(title: String, icon: ImageVector? = null, color: Color = Color.White, action: () -> Unit) = DropdownMenuItem(
        { Text(title, style = Theme.body, color = color) }, { open = false; action() },
        leadingIcon = { if (icon != null) Icon(icon, null, Modifier.size(22.dp), color) else Spacer(Modifier.size(22.dp)) },
    )

    @Composable
    fun Title(title: String, first: Boolean = false) {
        if (!first) HorizontalDivider(Modifier.padding(vertical = 4.dp), 0.7.dp, Theme.edge)
        Text(title, Modifier.padding(horizontal = 16.dp, vertical = 6.dp), Theme.secondary, style = Theme.caption, fontWeight = FontWeight.Medium)
    }

    Box {
        RoundButton(Icons.Rounded.MoreHoriz, text(R.string.a_more)) { open = true }
        DropdownMenu(open, { open = false }, Modifier.widthIn(min = 250.dp, max = 320.dp), shape = RoundedCornerShape(22.dp)) {
            fun mark(on: Boolean) = if (on) Icons.Rounded.Check else null

            Title(text(R.string.m_send), first = true)
            Item(text(R.string.m_file), Icons.Rounded.UploadFile) { pick(false) }
            Item(text(R.string.m_photo), Icons.Rounded.PhotoLibrary) { pick(true) }

            val monitors = session.info?.monitors.orEmpty()
            if (monitors.size > 1) {
                Title(text(R.string.m_monitor))
                for (m in monitors) {
                    val size = "${m.index + 1}: ${m.width}×${m.height}"
                    Item(if (m.primary) text(R.string.m_primary, size) else size, mark(m.index == session.info?.monitor)) { session.selectMonitor(m.index) }
                }
            }

            Title(text(R.string.section_picture))
            for (q in Quality.entries) Item(text(q.title), mark(q == store.quality)) { store.quality = q; session.applyQuality() }
            Item(text(R.string.m_refresh), Icons.Rounded.Refresh) { session.refresh() }

            Title(text(R.string.m_codec, VideoCodec.title(session.info?.codec) ?: "—"))
            for (c in VideoCodec.available) {
                val encoders = session.info?.encoders ?: session.computer.encoders
                val title = when {
                    encoders.isNotEmpty() && c.id !in encoders -> text(R.string.m_codec_no_computer, c.title)
                    c.softwareOnly -> text(R.string.m_codec_software, c.title)
                    else -> c.title
                }
                Item(title, mark(c == store.codec)) { store.codec = c; session.applyQuality() }
            }

            Title(text(R.string.m_shortcuts))
            if (session.info?.isMac == true) {
                Item(text(R.string.m_force_quit), Icons.Rounded.Dangerous) { session.ctrlAltDel() }
                Item("⌘Tab", Icons.Rounded.FilterNone) { session.combo(VK.WIN, VK.TAB) }
                Item(text(R.string.m_spotlight), Icons.Rounded.Search) { session.combo(VK.WIN, VK.SPACE) }
                Item("⌘Q", Icons.Rounded.CancelPresentation) { session.combo(VK.WIN, VK.Q) }
            } else {
                Item("Ctrl+Alt+Del", Icons.Rounded.Security) { session.ctrlAltDel() }
                Item("Alt+Tab", Icons.Rounded.FilterNone) { session.combo(VK.ALT, VK.TAB) }
                Item(text(R.string.m_desktop), Icons.Rounded.DesktopWindows) { session.combo(VK.WIN, VK.D) }
                Item(text(R.string.m_task_manager), Icons.Rounded.BarChart) { session.combo(VK.CTRL, VK.SHIFT, VK.ESC) }
                Item("Alt+F4", Icons.Rounded.CancelPresentation) { session.combo(VK.ALT, VK.f(4)) }
            }

            Title(text(R.string.m_power))
            Item(text(R.string.m_lock_windows), Icons.Rounded.Lock) { session.power(Power.Lock) }
            Item(text(R.string.m_sleep), Icons.Rounded.Bedtime) { confirm = Power.Sleep }
            Item(text(R.string.m_restart), Icons.Rounded.RestartAlt) { confirm = Power.Restart }
            Item(text(R.string.turn_off), Icons.Rounded.PowerSettingsNew, Theme.red) { confirm = Power.Shutdown }
        }
    }

    confirm?.let { p ->
        val (title, action) = when (p) {
            Power.Sleep -> R.string.sleep_ask to R.string.m_sleep
            Power.Restart -> R.string.restart_ask to R.string.m_restart
            else -> R.string.shutdown_ask to R.string.turn_off
        }
        ConfirmDialog(text(title), null, text(action), { confirm = null }) { session.power(p) }
    }
}
