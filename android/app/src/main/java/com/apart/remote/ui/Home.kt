package com.apart.remote.ui

import androidx.activity.ComponentActivity
import androidx.activity.compose.LocalActivity
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.requiredSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.rounded.Add
import androidx.compose.material.icons.rounded.Bedtime
import androidx.compose.material.icons.rounded.Bolt
import androidx.compose.material.icons.rounded.CheckCircle
import androidx.compose.material.icons.rounded.Delete
import androidx.compose.material.icons.rounded.DesktopWindows
import androidx.compose.material.icons.rounded.Edit
import androidx.compose.material.icons.rounded.Error
import androidx.compose.material.icons.rounded.MoreHoriz
import androidx.compose.material.icons.rounded.PowerSettingsNew
import androidx.compose.material.icons.rounded.SmartDisplay
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.repeatOnLifecycle
import com.apart.remote.Computer
import com.apart.remote.Power
import com.apart.remote.R
import com.apart.remote.Store
import com.apart.remote.StretchedKey
import com.apart.remote.WakeOnLan
import com.apart.remote.probe
import com.apart.remote.sendLock
import com.apart.remote.sendPower
import com.apart.remote.text
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicInteger

private sealed interface Status {
    data object WakeSending : Status
    data class WakeWaiting(val since: Long) : Status
    data object Awake : Status
    data object WakeTimeout : Status
    data object OffSending : Status
    data class OffWaiting(val since: Long) : Status
    data object Off : Status
    data object OffTimeout : Status
    data class Failed(val reason: String) : Status

    val busy get() = this is WakeSending || this is WakeWaiting || this is OffSending || this is OffWaiting
}

private fun now() = System.currentTimeMillis()

@Composable
fun HomeScreen(store: Store, open: (Computer) -> Unit, edit: (Computer?) -> Unit) = Column(
    Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).safeDrawingPadding().padding(start = 16.dp, end = 16.dp, top = 12.dp, bottom = 100.dp),
    Arrangement.spacedBy(18.dp),
) {
    Row(horizontalArrangement = Arrangement.spacedBy(14.dp), verticalAlignment = Alignment.CenterVertically) {
        LogoTile(36.dp)
        Column(Modifier.weight(1f)) {
            Text("A/Part", fontSize = 28.sp, lineHeight = 34.sp, fontWeight = FontWeight.Bold)
            Text(text(R.string.subtitle), style = Theme.subheadline, color = Theme.secondary)
        }
        RoundButton(Icons.Rounded.Add, text(R.string.add_computer), 44.dp, tint = Theme.glass) { edit(null) }
    }

    if (store.computers.isEmpty()) Card(Modifier.fillMaxWidth()) {
        Row(horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Icon(Icons.Rounded.DesktopWindows, null)
            Text(text(R.string.setup_title), style = Theme.headline)
        }
        Text(text(R.string.setup_text), style = Theme.subheadline, color = Theme.secondary)
        Pill(text(R.string.add_computer), icon = Icons.Rounded.Add, prominent = true) { edit(null) }
    }
    for (c in store.computers) key(c.id) { ComputerItem(store, c, { open(c) }, { edit(c) }) }
}

@Composable
private fun ComputerItem(store: Store, c: Computer, open: () -> Unit, edit: () -> Unit) {
    val context = LocalContext.current
    val haptic = LocalHapticFeedback.current
    val scope = rememberCoroutineScope()
    var online by remember { mutableStateOf(if (store.isDemo) c.id == "1" else null) }
    var status by remember {
        mutableStateOf(when (store.demo) {
            "wake" -> Status.WakeWaiting(now() - 23_000)
            "timeout" -> Status.WakeTimeout
            else -> null
        })
    }
    var job by remember { mutableStateOf<Job?>(null) }
    var locked by remember { mutableStateOf(if (store.isDemo) false else null) }
    var asked by remember { mutableStateOf<Boolean?>(null) }
    val asks = remember { AtomicInteger() }
    val lifecycle = (LocalActivity.current as? ComponentActivity)?.lifecycle
    var confirmOff by remember { mutableStateOf(false) }
    var confirmDelete by remember { mutableStateOf(false) }

    LaunchedEffect(c.trimmedHost, c.port, c.isConfigured) {
        if (store.isDemo || !c.isConfigured) return@LaunchedEffect
        StretchedKey.prepare(context.applicationContext, c)
        online = null
        locked = null
        lifecycle?.repeatOnLifecycle(Lifecycle.State.STARTED) {
            while (true) {
                val before = asks.get()
                val reply = probe(context.applicationContext, c)
                online = reply != null
                if (asks.get() == before && (reply == null || reply.locked != null)) locked = reply?.locked
                delay(3_000)
            }
        }
    }

    fun start(action: suspend () -> Unit) {
        job?.cancel()
        job = scope.launch { action() }
    }

    suspend fun wake() {
        status = Status.WakeSending
        WakeOnLan.send(c.mac, c.effectiveWolHost, c.wolPort)?.let { status = Status.Failed(it); return }
        val since = now()
        var sent = since
        status = Status.WakeWaiting(since)
        while (now() - since < 180_000) {
            if (probe(context.applicationContext, c) != null) {
                online = true
                status = Status.Awake
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                return
            }
            if (now() - sent > 30_000) {
                sent = now()
                WakeOnLan.send(c.mac, c.effectiveWolHost, c.wolPort)
            }
            delay(3000)
        }
        status = Status.WakeTimeout
    }

    suspend fun shutdown() {
        status = Status.OffSending
        sendPower(context.applicationContext, store, c, Power.Shutdown)?.let { status = Status.Failed(it); return }
        val since = now()
        status = Status.OffWaiting(since)
        var misses = 0
        while (now() - since < 120_000) {
            delay(3000)
            misses = if (probe(context.applicationContext, c) != null) 0 else misses + 1
            if (misses >= 3) {
                online = false
                status = Status.Off
                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                return
            }
        }
        status = Status.OffTimeout
    }

    suspend fun lock(on: Boolean) {
        status = null
        asked = on
        asks.incrementAndGet()
        try {
            val error = sendLock(context.applicationContext, store, c, on)
            if (error == null) locked = on else status = Status.Failed(error)
        } finally {
            asks.incrementAndGet()
            asked = null
        }
    }

    Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
        Row(
            Modifier.fillMaxWidth().glass(RoundedCornerShape(28.dp)).clickable(onClick = if (c.isConfigured) open else edit).padding(14.dp),
            Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
        ) {
            val state = text(when (online) { true -> R.string.online; false -> R.string.offline; null -> R.string.checking })
            Box(Modifier.size(44.dp).glass(CircleShape), Alignment.Center) { Icon(systemIcon(c.os), state, Modifier.size(22.dp)) }
            Column(Modifier.weight(1f), Arrangement.spacedBy(3.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(9.dp).background(if (online == true) Theme.online else Color.Gray, CircleShape))
                    LockButton(asked ?: locked, online == true && status?.busy != true && asked == null) { start { lock(it) } }
                    Text(c.displayName, style = Theme.headline, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (c.isConfigured) Text("${c.trimmedHost}:${c.port}", style = Theme.footnote, fontFamily = Theme.mono, color = Theme.secondary, maxLines = 1, overflow = TextOverflow.Ellipsis)
                else Text(text(R.string.not_set_up), style = Theme.footnote, color = Theme.orange)
            }
            ComputerMenu(c.isConfigured, status?.busy == true) {
                when (it) {
                    Action.Connect -> open()
                    Action.TurnOn -> start(::wake)
                    Action.TurnOff -> confirmOff = true
                    Action.Edit -> edit()
                    Action.Delete -> confirmDelete = true
                }
            }
        }
        status?.let { StatusLine(it, "${c.effectiveWolHost}:${c.wolPort}") }
        if (c.outdated) Line(Icons.Rounded.Warning, Theme.orange, text(R.string.outdated))
    }

    if (confirmOff) ConfirmDialog(text(R.string.shutdown_ask), text(R.string.shutdown_text), text(R.string.turn_off), { confirmOff = false }) { start(::shutdown) }
    if (confirmDelete) ConfirmDialog(text(R.string.delete_ask, c.displayName), text(R.string.delete_text), text(R.string.delete), { confirmDelete = false }) { store.remove(c) }
}

@Composable
private fun LockButton(locked: Boolean?, enabled: Boolean, onChoose: (Boolean) -> Unit) = Box(Modifier.size(25.dp, 20.dp), Alignment.Center) {
    var open by remember { mutableStateOf(false) }
    Box(Modifier.requiredSize(38.dp).clip(CircleShape).clickable(enabled, role = Role.Button) { open = true }, Alignment.Center) {
        Icon(lockIcon(locked), text(if (locked == true) R.string.lock_on else if (locked == false) R.string.lock_off else R.string.section_lock), Modifier.size(16.dp), if (enabled) Color.White else Theme.secondary.copy(alpha = 0.35f))
    }
    LockMenu(open, locked, { open = false }, onChoose)
}

private enum class Action { Connect, TurnOn, TurnOff, Edit, Delete }

@Composable
private fun ComputerMenu(configured: Boolean, busy: Boolean, onAction: (Action) -> Unit) = Box {
    var open by remember { mutableStateOf(false) }

    @Composable
    fun Item(title: Int, icon: ImageVector, action: Action, color: Color = Color.White, enabled: Boolean = configured && !busy) = DropdownMenuItem(
        { Text(text(title), style = Theme.body, color = if (enabled) color else Theme.secondary) }, { open = false; onAction(action) }, enabled = enabled,
        leadingIcon = { Icon(icon, null, Modifier.size(22.dp), if (enabled) color else Theme.secondary) },
    )

    RoundButton(Icons.Rounded.MoreHoriz, text(R.string.a_more), 44.dp, tint = Theme.glass) { open = true }
    DropdownMenu(open, { open = false }, Modifier.widthIn(min = 230.dp), shape = RoundedCornerShape(22.dp)) {
        Item(R.string.connect, Icons.Rounded.SmartDisplay, Action.Connect, enabled = configured)
        Item(R.string.turn_on, Icons.Rounded.Bolt, Action.TurnOn)
        Item(R.string.turn_off, Icons.Rounded.PowerSettingsNew, Action.TurnOff)
        HorizontalDivider(Modifier.padding(vertical = 4.dp), 0.7.dp, Theme.edge)
        Item(R.string.edit, Icons.Rounded.Edit, Action.Edit, enabled = true)
        Item(R.string.delete, Icons.Rounded.Delete, Action.Delete, Theme.red, true)
    }
}

@Composable
private fun StatusLine(status: Status, target: String) {
    var time by remember { mutableLongStateOf(now()) }
    LaunchedEffect(status) {
        while (status.busy) {
            time = now()
            delay(500)
        }
    }
    fun clock(since: Long) = ((time - since) / 1000).coerceAtLeast(0).let { "%d:%02d".format(it / 60, it % 60) }
    when (status) {
        Status.WakeSending -> Line(null, Theme.secondary, text(R.string.wake_sending))
        is Status.WakeWaiting -> Line(null, Theme.secondary, text(R.string.wake_waiting, target, clock(status.since)))
        Status.Awake -> Line(Icons.Rounded.CheckCircle, Theme.online, text(R.string.wake_awake))
        Status.WakeTimeout -> Line(Icons.Rounded.Warning, Theme.orange, text(R.string.wake_timeout))
        Status.OffSending -> Line(null, Theme.secondary, text(R.string.off_sending))
        is Status.OffWaiting -> Line(null, Theme.secondary, text(R.string.off_waiting, clock(status.since)))
        Status.Off -> Line(Icons.Rounded.Bedtime, Theme.accent, text(R.string.off_done))
        Status.OffTimeout -> Line(Icons.Rounded.Warning, Theme.orange, text(R.string.off_timeout))
        is Status.Failed -> Line(Icons.Rounded.Error, Theme.red, status.reason)
    }
}

@Composable
private fun Line(icon: ImageVector?, color: Color, message: String) = Card(Modifier.fillMaxWidth(), 20.dp, 14.dp) {
    Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
        if (icon == null) CircularProgressIndicator(Modifier.padding(2.dp).size(16.dp), Theme.secondary, 2.dp)
        else Icon(icon, null, Modifier.size(20.dp), color)
        Text(message, style = Theme.subheadline, color = if (icon == null) Theme.secondary else Color.White)
    }
}
