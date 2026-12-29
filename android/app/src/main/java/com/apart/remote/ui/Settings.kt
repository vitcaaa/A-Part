package com.apart.remote.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.WindowInsets
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.only
import androidx.compose.foundation.layout.safeDrawing
import androidx.compose.foundation.layout.windowInsetsPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.rounded.HelpOutline
import androidx.compose.material.icons.automirrored.rounded.KeyboardArrowRight
import androidx.compose.material.icons.rounded.Cable
import androidx.compose.material.icons.rounded.Check
import androidx.compose.material.icons.rounded.Language
import androidx.compose.material.icons.rounded.ScreenLockLandscape
import androidx.compose.material.icons.rounded.UnfoldMore
import androidx.compose.material.icons.rounded.Visibility
import androidx.compose.material.icons.rounded.VisibilityOff
import androidx.compose.material.icons.rounded.Warning
import androidx.compose.material.icons.rounded.Wifi
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.SliderState
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalFocusManager
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.apart.remote.AppLanguage
import com.apart.remote.BuildConfig
import com.apart.remote.Computer
import com.apart.remote.MouseMode
import com.apart.remote.Quality
import com.apart.remote.R
import com.apart.remote.Store
import com.apart.remote.VideoCodec
import com.apart.remote.WakeOnLan
import com.apart.remote.text
import java.util.Locale
import kotlin.math.roundToInt

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun SettingsScreen(store: Store, openGuide: () -> Unit) = Column(Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(topAndSides)).imePadding()) {
    TitleBar(text(R.string.settings))
    Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(start = 16.dp, end = 16.dp, bottom = 90.dp), Arrangement.spacedBy(22.dp)) {
        Section(text(R.string.section_picture)) {
            Segments(Quality.entries, store.quality, { text(it.title) }) { store.quality = it }
            Note(text(store.quality.note))
            Line()
            Segments(VideoCodec.available, store.codec, { it.title }) { store.codec = it }
            Note(codecNote(store))
            if (store.codec.softwareOnly) Warning(text(R.string.av1_software), Theme.red)
            Line()
            Choice(text(R.string.frame_rate), listOf(15, 30, 60), store.fps, { it.toString() }) { store.fps = it }
        }

        Section(text(R.string.section_control), text(R.string.control_note)) {
            Choice(text(R.string.mouse_mode), MouseMode.entries, store.mouseMode, { text(it.title) }) { store.mouseMode = it }
            Line()
            Column(Modifier.padding(start = 16.dp, end = 16.dp, top = 12.dp)) {
                Text(text(R.string.pointer_speed, String.format(Locale.ROOT, "%.1f", store.pointerSpeed)), style = Theme.body)
                val slider = remember { SliderState(store.pointerSpeed, trackRange = 0.4f..3f) }
                Slider(
                    slider, { slider.value = it; store.pointerSpeed = (it * 10).roundToInt() / 10f },
                    thumb = { Box(Modifier.size(24.dp).background(Color.White, CircleShape)) },
                    track = {
                        SliderDefaults.Track(
                            it, Modifier.height(6.dp), colors = SliderDefaults.colors(activeTrackColor = Theme.accent, inactiveTrackColor = Theme.edge),
                            drawStopIndicator = null, thumbTrackGapSize = 0.dp,
                        )
                    },
                )
            }
        }

        Section(text(R.string.section_lock), text(R.string.lock_note)) {
            Row(
                Modifier.fillMaxWidth().clickable(role = Role.Switch) { store.screenLock = !store.screenLock }.padding(horizontal = 16.dp, vertical = 6.dp),
                Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
            ) {
                Icon(Icons.Rounded.ScreenLockLandscape, null, tint = Theme.accent)
                Text(text(R.string.lock_toggle), Modifier.weight(1f), style = Theme.body)
                Switch(store.screenLock, { store.screenLock = it }, colors = SwitchDefaults.colors(
                    checkedThumbColor = Color.White, checkedTrackColor = Theme.online, uncheckedThumbColor = Color.White,
                    uncheckedTrackColor = Theme.glass, uncheckedBorderColor = Theme.edge,
                ))
            }
        }

        Section {
            Choice(text(R.string.language), AppLanguage.entries, store.language, { it.title }, Icons.Rounded.Language) { store.language = it }
            Line()
            Row(Modifier.fillMaxWidth().clickable(onClick = openGuide).padding(16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
                Icon(Icons.AutoMirrored.Rounded.HelpOutline, null, tint = Theme.accent)
                Text(text(R.string.guide), Modifier.weight(1f), style = Theme.body)
                Icon(Icons.AutoMirrored.Rounded.KeyboardArrowRight, null, tint = Theme.secondary)
            }
        }
        Text(text(R.string.version, BuildConfig.VERSION_NAME), Modifier.fillMaxWidth(), Theme.secondary, style = Theme.footnote, textAlign = TextAlign.Center)
    }
}

@Composable
fun ComputerScreen(store: Store, c: Computer, back: () -> Unit) = Column(Modifier.windowInsetsPadding(WindowInsets.safeDrawing.only(topAndSides)).imePadding()) {
    val new = remember { c !in store.computers }
    var showCode by remember { mutableStateOf(new) }

    TitleBar(if (new) text(R.string.new_computer) else c.displayName, back)
    Column(Modifier.verticalScroll(rememberScrollState()).navigationBarsPadding().padding(start = 16.dp, end = 16.dp, bottom = 90.dp), Arrangement.spacedBy(22.dp)) {
        Section(text(R.string.section_connection), text(R.string.code_note)) {
            Field(text(R.string.name), c.name, c.computerName.ifEmpty { text(R.string.my_computer) }, KeyboardType.Text) { c.name = it }
            Line()
            Field(text(R.string.address), c.host, text(R.string.address_hint), KeyboardType.Uri) { c.host = it }
            Line()
            Port(text(R.string.port_tcp), c.port) { c.port = it }
            Line()
            Field(
                text(R.string.code), c.code, "XXXXX-XXXXX", KeyboardType.Password, mono = true, hidden = !showCode,
                trailing = {
                    Icon(
                        if (showCode) Icons.Rounded.VisibilityOff else Icons.Rounded.Visibility,
                        text(if (showCode) R.string.code_hide else R.string.code_show),
                        Modifier.clip(CircleShape).clickable { showCode = !showCode }.padding(8.dp).size(22.dp), Theme.accent,
                    )
                },
            ) { c.code = it }
        }

        Section(text(R.string.wol), text(R.string.wol_note)) {
            Field(text(R.string.mac), c.mac, text(R.string.mac_hint), KeyboardType.Password, mono = true) { c.mac = it }
            if (c.mac.isNotEmpty() && WakeOnLan.parseMac(c.mac) == null) Warning(text(R.string.mac_bad), Theme.orange)
            if (c.nics.size > 1) {
                Line()
                var open by remember { mutableStateOf(false) }
                Box {
                    Text(text(R.string.mac_pick), Modifier.fillMaxWidth().clickable { open = true }.padding(16.dp), Theme.accent, style = Theme.body)
                    DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp)) {
                        for (n in c.nics) DropdownMenuItem(
                            { Text("${n.name}: ${n.mac}") }, { c.mac = n.mac; open = false },
                            leadingIcon = { Icon(if (n.wired) Icons.Rounded.Cable else Icons.Rounded.Wifi, null) },
                        )
                    }
                }
            }
            Line()
            Field(text(R.string.wol_host), c.wolHost, c.trimmedHost.ifEmpty { text(R.string.wol_host_hint) }, KeyboardType.Uri) { c.wolHost = it }
            Line()
            Port(text(R.string.wol_port), c.wolPort) { c.wolPort = it }
        }
    }
}

private fun codecNote(store: Store) = buildList {
    add(text(store.codec.note))
    val missing = VideoCodec.entries.filter { !it.supported }
    if (missing.isNotEmpty()) add(text(R.string.codec_no_device, missing.joinToString { it.title }))
    for (c in store.computers) if (c.encoders.isNotEmpty() && store.codec.id !in c.encoders) add(text(R.string.codec_no_computer, store.codec.title, c.displayName))
}.joinToString(" ")

@Composable
private fun Section(title: String? = null, note: String? = null, content: @Composable ColumnScope.() -> Unit) = Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
    if (title != null) Text(title, Modifier.padding(start = 16.dp), Theme.secondary, style = Theme.subheadline, fontWeight = FontWeight.SemiBold)
    Card(Modifier.fillMaxWidth(), 24.dp, 0.dp, 0.dp, content = content)
    if (note != null) Text(note, Modifier.padding(horizontal = 16.dp), Theme.secondary, style = Theme.footnote)
}

@Composable private fun Line() = HorizontalDivider(Modifier.padding(horizontal = 16.dp), 0.7.dp, Theme.edge)
@Composable private fun Note(t: String) = Text(t, Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp), Theme.secondary, style = Theme.footnote)

@Composable
private fun Warning(t: String, color: Color) = Row(Modifier.padding(start = 16.dp, end = 16.dp, bottom = 12.dp), Arrangement.spacedBy(8.dp)) {
    Icon(Icons.Rounded.Warning, null, Modifier.size(18.dp), color)
    Text(t, color = color, style = Theme.footnote, fontWeight = FontWeight.Medium)
}

@Composable
private fun Field(
    label: String, value: String, hint: String, type: KeyboardType, mono: Boolean = false, hidden: Boolean = false,
    trailing: @Composable (() -> Unit)? = null, onChange: (String) -> Unit,
) {
    val focus = LocalFocusManager.current
    val field = remember { FocusRequester() }
    val style = TextStyle(color = Color.White, fontSize = if (mono) 14.sp else 16.sp, textAlign = TextAlign.End, fontFamily = if (mono) Theme.mono else null)
    Row(
        Modifier.fillMaxWidth().clickable(null, null) { field.requestFocus() }.heightIn(min = 52.dp).padding(start = 16.dp, end = if (trailing == null) 16.dp else 6.dp),
        Arrangement.spacedBy(12.dp), Alignment.CenterVertically,
    ) {
        Text(label, style = Theme.body)
        BasicTextField(
            value, onChange, Modifier.weight(1f).focusRequester(field).semantics { contentDescription = label }, textStyle = style, singleLine = true, cursorBrush = SolidColor(Theme.accent),
            keyboardOptions = KeyboardOptions(if (mono) KeyboardCapitalization.Characters else KeyboardCapitalization.None, false, type, ImeAction.Done),
            keyboardActions = KeyboardActions { focus.clearFocus() },
            visualTransformation = if (hidden) PasswordVisualTransformation() else VisualTransformation.None,
            decorationBox = { input ->
                Box(contentAlignment = Alignment.CenterEnd) {
                    if (value.isEmpty()) Text(hint, color = Theme.secondary.copy(alpha = 0.35f), style = style.copy(color = Color.Unspecified), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    input()
                }
            },
        )
        trailing?.invoke()
    }
}

@Composable
private fun Port(label: String, value: Int, onChange: (Int) -> Unit) =
    Field(label, if (value > 0) value.toString() else "", "31313", KeyboardType.Number) { s -> onChange(s.filter(Char::isDigit).take(5).toIntOrNull() ?: 0) }

@Composable
private fun <T> Segments(all: List<T>, selected: T, title: (T) -> String, onSelect: (T) -> Unit) =
    Row(Modifier.fillMaxWidth().padding(12.dp).clip(CircleShape).background(Theme.glass).padding(3.dp)) {
        for (item in all) {
            val on = item == selected
            Box(
                Modifier.weight(1f).clip(CircleShape).background(if (on) Color(0x40FFFFFF) else Color.Transparent)
                    .semantics { this.selected = on }.clickable(role = Role.RadioButton) { onSelect(item) }.padding(horizontal = 4.dp, vertical = 8.dp),
                Alignment.Center,
            ) {
                BasicText(
                    title(item), maxLines = 1, autoSize = TextAutoSize.StepBased(9.sp, 14.sp, 0.5.sp),
                    style = TextStyle(color = Color.White, textAlign = TextAlign.Center, fontWeight = if (on) FontWeight.SemiBold else FontWeight.Normal),
                )
            }
        }
    }

@Composable
private fun <T> Choice(label: String, all: List<T>, selected: T, title: (T) -> String, icon: ImageVector? = null, onSelect: (T) -> Unit) {
    var open by remember { mutableStateOf(false) }
    Row(Modifier.fillMaxWidth().clickable { open = true }.padding(16.dp), Arrangement.spacedBy(12.dp), Alignment.CenterVertically) {
        if (icon != null) Icon(icon, null, tint = Theme.accent)
        Text(label, Modifier.weight(1f), style = Theme.body)
        Box {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(title(selected), color = Theme.accent, style = Theme.body)
                Icon(Icons.Rounded.UnfoldMore, null, Modifier.size(18.dp), Theme.accent)
            }
            DropdownMenu(open, { open = false }, shape = RoundedCornerShape(18.dp)) {
                for (item in all) DropdownMenuItem(
                    { Text(title(item), style = Theme.body) }, { onSelect(item); open = false },
                    leadingIcon = { if (item == selected) Icon(Icons.Rounded.Check, null, tint = Theme.accent) },
                )
            }
        }
    }
}
