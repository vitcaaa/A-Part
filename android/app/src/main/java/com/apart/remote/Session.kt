package com.apart.remote

import android.content.Context
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.Settings
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONArray
import org.json.JSONObject
import java.nio.ByteBuffer
import java.util.concurrent.atomic.AtomicInteger
import kotlin.coroutines.resume

data class Transfer(
    val upload: Boolean, val id: Int, val name: String, val size: Long,
    val moved: Long = 0, val state: State = State.Active, val savedName: String? = null, val error: String = "",
) {
    enum class State { Active, Done, Failed }
    val progress get() = if (size > 0) (moved.toFloat() / size).coerceIn(0f, 1f) else 1f
}

enum class Power(val code: Int) { Sleep(1), Restart(2), Shutdown(3), Lock(4) }
enum class MouseButton { Left, Right, Middle }

private fun hello(context: Context, store: Store, screenLock: Boolean): JSONObject = JSONObject()
    .put("device", Settings.Global.getString(context.contentResolver, Settings.Global.DEVICE_NAME) ?: Build.MODEL)
    .put("maxWidth", store.quality.maxWidth)
    .put("quality", store.quality.jpeg)
    .put("fps", store.fps)
    .put("bitrate", store.quality.bitrate)
    .put("codec", store.codec.id)
    .put("codecs", JSONArray(VideoCodec.available.map { it.id } + "jpeg"))
    .put("screenLock", screenLock)
    .put("ping", 1)
    .put("lang", store.language.code)

class Session(private val context: Context, val store: Store, val computer: Computer) : Connection.Listener {
    sealed interface Phase {
        data object Connecting : Phase
        data object Connected : Phase
        data class Closed(val reason: String) : Phase
    }

    var phase by mutableStateOf<Phase>(Phase.Connecting)
        private set
    var info by mutableStateOf<ServerInfo?>(null)
        private set
    var notice by mutableStateOf<String?>(null)
    val transfers = mutableStateListOf<Transfer>()

    var rtt by mutableStateOf<Int?>(null)
        private set
    var fps by mutableIntStateOf(0)
        private set

    var screenLock by mutableStateOf(store.screenLock)
        private set
    val screenLockSupported get() = info?.screenLock != null
    val secureDesktop get() = info?.let { !it.desktop.equals("default", true) } ?: false

    var view: RemoteView? = null
    val decoder = VideoDecoder(::requestKeyframe)

    private var connection: Connection? = null
    private val frames = AtomicInteger()
    private var resumedAt = 0L
    private val waiting = mutableListOf<Uri>()
    private val main = Handler(Looper.getMainLooper())
    @Volatile private var lastRefresh = 0L

    private val counter = object : Runnable {
        override fun run() {
            fps = frames.getAndSet(0)
            main.postDelayed(this, 1000)
        }
    }

    fun connect() {
        if (store.isDemo) return loadDemo()
        connection?.stop()
        phase = Phase.Connecting
        info = null
        rtt = null
        connection = Connection(context, computer, hello(context, store, screenLock), this).also { it.start() }
        main.removeCallbacks(counter)
        frames.set(0)
        main.postDelayed(counter, 1000)
    }

    fun disconnect() {
        val c = connection
        if (c != null && phase == Phase.Connected && screenLock && screenLockSupported)
            c.stopAfter(byteArrayOf(Msg.SETTINGS.toByte()) + JSONObject().put("screenLock", false).put("closing", true).toString().toByteArray())
        else c?.stop()
        closed(text(R.string.disconnected))
    }

    fun resume() {
        resumedAt = SystemClock.elapsedRealtime()
        if (phase is Phase.Closed) connect()
    }

    fun suspend() {
        if (phase is Phase.Closed || transfers.any { it.state == Transfer.State.Active }) return
        connection?.stop()
        closed(text(R.string.disconnected))
    }

    private fun closed(reason: String) {
        main.removeCallbacks(counter)
        connection = null
        stickyMods.clear()
        transfers.forEachIndexed { i, t ->
            if (t.state == Transfer.State.Active) transfers[i] = t.copy(state = Transfer.State.Failed, error = text(R.string.e_lost_short))
        }
        if (phase !is Phase.Closed) phase = Phase.Closed(reason)
    }

    override fun onInfo(info: ServerInfo, first: Boolean) {
        this.info = info
        computer.remember(info)
        info.screenLock?.let { screenLock = it }
        if (first) {
            phase = Phase.Connected
            view?.tick()
        }
    }

    override fun onVideo(codec: VideoCodec, w: Int, h: Int, key: Boolean, data: ByteArray, offset: Int) {
        frames.incrementAndGet()
        view?.showVideo(w, h)
        decoder.feed(codec, w, h, key, data, offset)
    }

    override fun onTiles(w: Int, h: Int, count: Int, data: ByteBuffer) {
        frames.incrementAndGet()
        view?.showTiles(w, h, count, data)
    }

    override fun onCursor(x: Int, y: Int, shape: Int, visible: Boolean) { view?.setRemoteCursor(x, y, shape, visible) }
    override fun onPong(ms: Int) {
        rtt = ms
        waiting.forEach { connection?.upload(it) }
        waiting.clear()
    }
    override fun onNotice(text: String) { notice = text }
    override fun onClosed(reason: String) {
        val inBackground = phase == Phase.Connected && SystemClock.elapsedRealtime() - resumedAt < 5000
        closed(reason)
        if (inBackground) connect()
    }

    private fun update(upload: Boolean, id: Int, change: (Transfer) -> Transfer) {
        val i = transfers.indexOfFirst { it.upload == upload && it.id == id }
        if (i >= 0) transfers[i] = change(transfers[i])
    }

    override fun onTransferStarted(upload: Boolean, id: Int, name: String, size: Long) { transfers.add(Transfer(upload, id, name, size)) }
    override fun onTransferProgress(upload: Boolean, id: Int, moved: Long) = update(upload, id) { it.copy(moved = moved) }
    override fun onTransferDone(upload: Boolean, id: Int, savedAs: String?) {
        update(upload, id) { it.copy(moved = it.size, state = Transfer.State.Done, savedName = savedAs?.ifEmpty { null }) }
        view?.tick()
    }
    override fun onTransferFailed(upload: Boolean, id: Int, reason: String) =
        update(upload, id) { it.copy(state = Transfer.State.Failed, error = reason) }

    private fun settings(fill: JSONObject.() -> Unit) { connection?.send(Msg.SETTINGS, JSONObject().apply(fill)) }

    fun applyQuality() = settings {
        put("maxWidth", store.quality.maxWidth)
        put("quality", store.quality.jpeg)
        put("fps", store.fps)
        put("bitrate", store.quality.bitrate)
        put("codec", store.codec.id)
    }

    fun selectMonitor(index: Int) = settings { put("monitor", index) }

    fun changeScreenLock(on: Boolean) {
        if (!screenLockSupported) {
            notice = text(R.string.m_lock_outdated)
            return
        }
        screenLock = on
        settings { put("screenLock", on) }
    }

    fun refresh() { connection?.send(message(Msg.REFRESH)) }

    private fun requestKeyframe() {
        val now = System.currentTimeMillis()
        if (now - lastRefresh < 1000) return
        lastRefresh = now
        refresh()
    }

    fun upload(uri: Uri) { waiting.add(uri) }

    fun closeTransfer(t: Transfer) {
        if (t.state != Transfer.State.Active || connection == null) transfers.removeAll { it.upload == t.upload && it.id == t.id }
        else if (t.upload) connection?.cancelUpload(t.id)
        else connection?.cancelDownload(t.id)
    }

    fun moveRelative(dx: Float, dy: Float) { connection?.send(message(Msg.MOUSE_REL, 8) { putFloat(dx).putFloat(dy) }) }
    fun moveAbsolute(x: Float, y: Float) {
        connection?.send(message(Msg.MOUSE_ABS, 4) { putShort(x.toInt().coerceIn(0, 65535).toShort()).putShort(y.toInt().coerceIn(0, 65535).toShort()) })
    }
    fun button(b: MouseButton, down: Boolean) { connection?.send(message(Msg.MOUSE_BUTTON, 2) { put(b.ordinal.toByte()).put(if (down) 1 else 0) }) }
    fun click(b: MouseButton) {
        button(b, true)
        button(b, false)
    }
    fun wheel(dy: Int, dx: Int) {
        val limit = Short.MIN_VALUE.toInt()..Short.MAX_VALUE.toInt()
        connection?.send(message(Msg.WHEEL, 4) { putShort(dy.coerceIn(limit).toShort()).putShort(dx.coerceIn(limit).toShort()) })
    }

    fun key(vk: Int, down: Boolean) { connection?.send(message(Msg.KEY, 3) { putShort(vk.toShort()).put(if (down) 1 else 0) }) }
    private fun tap(vk: Int) {
        key(vk, true)
        key(vk, false)
    }

    fun combo(vararg keys: Int) {
        keys.forEach { key(it, true) }
        keys.reversed().forEach { key(it, false) }
    }

    val stickyMods = mutableStateListOf<Int>()

    fun toggleMod(vk: Int) {
        val on = vk !in stickyMods
        if (on) stickyMods.add(vk) else stickyMods.remove(vk)
        key(vk, on)
    }

    private fun releaseMods() {
        stickyMods.reversed().forEach { key(it, false) }
        stickyMods.clear()
    }

    fun press(vk: Int) {
        tap(vk)
        releaseMods()
    }

    fun type(s: String) {
        if (s.isEmpty()) return
        val vk = if (s == "\n") VK.ENTER else if (stickyMods.isNotEmpty() && s.length == 1) VK.forChar(s[0]) else null
        if (vk != null) return press(vk)
        connection?.send(byteArrayOf(Msg.TEXT.toByte()) + s.toByteArray())
        releaseMods()
    }

    fun ctrlAltDel() { connection?.send(message(Msg.SAS)) }
    fun power(p: Power) { connection?.send(message(Msg.POWER, 1) { put(p.code.toByte()) }) }

    private fun loadDemo() {
        phase = Phase.Connected
        info = ServerInfo(
            "DESKTOP-PC", listOf(MonitorDesc(0, 2560, 1440, true), MonitorDesc(1, 1920, 1080, false)), 0, emptyList(), "Default",
            "h264", listOf("h264", "hevc", "av1"), true, "windows",
        )
        rtt = 24
        fps = 60
        transfers.clear()
        if (store.demo == "transfer") transfers.addAll(
            listOf(
                Transfer(false, 1, "Report.zip", 48_000_000, 48_000_000, Transfer.State.Done),
                Transfer(true, 2, "IMG_0412.jpg", 3_100_000, 3_100_000, Transfer.State.Done, "IMG_0412.jpg"),
                Transfer(false, 3, "Presentation.mp4", 900_000_000, 312_000_000),
            )
        )
    }
}

suspend fun sendPower(context: Context, store: Store, computer: Computer, action: Power): String? = suspendCancellableCoroutine { cont ->
    lateinit var connection: Connection
    var sent = false
    fun finish(result: String?) {
        connection.stop()
        if (cont.isActive) cont.resume(result)
    }
    val hello = hello(context, store, false).put("maxWidth", 640).put("quality", 20).put("fps", 5)
    connection = Connection(context, computer, hello, object : Connection.Listener {
        override fun onInfo(info: ServerInfo, first: Boolean) {
            if (!first) return
            computer.remember(info)
            connection.send(message(Msg.POWER, 1) { put(action.code.toByte()) })
            sent = true
            Handler(Looper.getMainLooper()).postDelayed({ finish(null) }, 3000)
        }
        override fun onClosed(reason: String) = finish(if (sent) null else reason)
    })
    cont.invokeOnCancellation { connection.stop() }
    connection.start()
}

suspend fun sendLock(context: Context, store: Store, computer: Computer, on: Boolean): String? = suspendCancellableCoroutine { cont ->
    lateinit var connection: Connection
    fun finish(result: String?) {
        connection.stop()
        if (cont.isActive) cont.resume(result)
    }
    val hello = hello(context, store, false).put("command", if (on) "lock" else "unlock")
    connection = Connection(context, computer, hello, object : Connection.Listener {
        override fun onInfo(info: ServerInfo, first: Boolean) = finish(text(R.string.m_lock_outdated))
        override fun onClosed(reason: String) = finish(reason.ifEmpty { null })
    })
    cont.invokeOnCancellation { connection.stop() }
    connection.start()
}
