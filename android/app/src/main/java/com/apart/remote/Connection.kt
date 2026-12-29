package com.apart.remote

import android.content.Context
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.io.BufferedInputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Socket
import java.net.SocketTimeoutException
import java.net.UnknownHostException
import java.nio.ByteBuffer
import java.security.GeneralSecurityException
import java.security.SecureRandom
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.Semaphore
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

object Msg {
    const val INFO = 0x01; const val FRAME = 0x02; const val CURSOR = 0x03; const val PONG = 0x04; const val NOTICE = 0x05; const val BYE = 0x06
    const val FILE_BEGIN = 0x07; const val FILE_CHUNK = 0x08; const val FILE_END = 0x09; const val UPLOAD_RESULT = 0x0A
    const val VIDEO = 0x0B; const val VIDEO_EX = 0x0C; const val STATUS = 0x0D
    const val HELLO = 0x10; const val SETTINGS = 0x11; const val ACK = 0x12; const val REFRESH = 0x13; const val FILE_CANCEL = 0x14
    const val UPLOAD_BEGIN = 0x15; const val UPLOAD_CHUNK = 0x16; const val UPLOAD_END = 0x17; const val STATUS_QUERY = 0x18
    const val MOUSE_ABS = 0x20; const val MOUSE_REL = 0x21; const val MOUSE_BUTTON = 0x22; const val WHEEL = 0x23
    const val KEY = 0x30; const val TEXT = 0x31; const val SAS = 0x32
    const val POWER = 0x40; const val PING = 0x50
}

fun message(type: Int, size: Int = 0, fill: ByteBuffer.() -> Unit = {}): ByteArray =
    ByteBuffer.allocate(1 + size).put(type.toByte()).apply(fill).array()

private class Aes(key: ByteArray, private val mode: Int) {
    private val key = SecretKeySpec(key, "AES")
    private val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    private var counter = 0L
    fun next(data: ByteArray): ByteArray {
        cipher.init(mode, key, GCMParameterSpec(128, ByteBuffer.allocate(12).putInt(0).putLong(counter++).array()))
        return cipher.doFinal(data)
    }
}

private val MAGIC = "APRT".toByteArray()
private const val MAX_FRAME = 64 shl 20

private fun versionFor(code: String) = if (code.length < 16) 2 else 1

private fun DataInputStream.frame(): ByteArray {
    val size = readInt()
    if (size !in 1..MAX_FRAME) throw GeneralSecurityException()
    return ByteArray(size).also(::readFully)
}

private fun Socket.write(body: ByteArray) =
    getOutputStream().write(ByteBuffer.allocate(4 + body.size).putInt(body.size).put(body).array())

private fun greet(socket: Socket, input: DataInputStream, version: Int): ByteArray? {
    val magic = MAGIC + version.toByte()
    val nonce = ByteArray(32).also(SecureRandom()::nextBytes)
    socket.write(magic + nonce)
    val reply = input.frame()
    return if (reply.size == 37 && reply.copyOf(5).contentEquals(magic)) nonce + reply.copyOfRange(5, 37) else null
}

private fun hkdf(ikm: ByteArray, salt: ByteArray, info: String): ByteArray {
    fun hmac(key: ByteArray, data: ByteArray) = Mac.getInstance("HmacSHA256").run { init(SecretKeySpec(key, "HmacSHA256")); doFinal(data) }
    return hmac(hmac(salt, ikm), info.toByteArray() + 1)
}

private fun ikm(context: Context, id: String, code: String) = if (versionFor(code) == 2) StretchedKey.get(context, id, code) else code.toByteArray()

class Reply(val locked: Boolean?)

suspend fun probe(context: Context, c: Computer): Reply? {
    val host = c.trimmedHost
    val port = c.port
    val code = Store.normalize(c.code)
    val ask = !c.noStatus
    var refused = false
    val status = withContext(Dispatchers.IO) {
        var greeted = false
        try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), 3500)
                socket.soTimeout = 3500
                socket.tcpNoDelay = true
                val input = DataInputStream(socket.getInputStream())
                val version = versionFor(code)
                val salt = greet(socket, input, version) ?: return@withContext null
                greeted = true
                if (!ask) return@withContext JSONObject()
                val key = ikm(context, c.id, code)
                socket.write(Aes(hkdf(key, salt, "apart-v$version c2s"), Cipher.ENCRYPT_MODE).next(message(Msg.STATUS_QUERY)))
                val m = Aes(hkdf(key, salt, "apart-v$version s2c"), Cipher.DECRYPT_MODE).next(input.frame())
                if (m[0].toInt() == Msg.STATUS) JSONObject(String(m, 1, m.size - 1)) else JSONObject()
            }
        } catch (e: Exception) {
            refused = greeted && e !is SocketTimeoutException
            if (greeted) JSONObject() else null
        }
    } ?: return null
    if (ask) {
        c.statusMisses = if (refused) c.statusMisses + 1 else 0
        if (c.statusMisses >= 2) c.noStatus = true
    }
    status.optString("os").ifEmpty { null }?.let { c.os = it }
    return Reply(if (status.has("locked")) status.optBoolean("locked") else null)
}

class Connection(
    private val context: Context, computer: Computer, private val hello: JSONObject, private val listener: Listener,
) {
    interface Listener {
        fun onInfo(info: ServerInfo, first: Boolean) {}
        fun onPong(ms: Int) {}
        fun onNotice(text: String) {}
        fun onCursor(x: Int, y: Int, shape: Int, visible: Boolean) {}
        fun onTransferStarted(upload: Boolean, id: Int, name: String, size: Long) {}
        fun onTransferProgress(upload: Boolean, id: Int, moved: Long) {}
        fun onTransferDone(upload: Boolean, id: Int, savedAs: String?) {}
        fun onTransferFailed(upload: Boolean, id: Int, reason: String) {}
        fun onClosed(reason: String) {}

        fun onVideo(codec: VideoCodec, w: Int, h: Int, key: Boolean, data: ByteArray, offset: Int) {}
        fun onTiles(w: Int, h: Int, count: Int, data: ByteBuffer) {}
    }

    private val id = computer.id
    private val host = computer.trimmedHost
    private val port = computer.port
    private val code = Store.normalize(computer.code)
    private val version = versionFor(code)
    private val main = Handler(Looper.getMainLooper())
    private val socket = Socket()
    private val finished = AtomicBoolean(false)
    @Volatile private var muted = false
    @Volatile private var secured = false
    @Volatile private var gotInfo = false

    private class Outgoing(val data: ByteArray, val sent: (() -> Unit)?)
    private val queue = LinkedBlockingQueue<Outgoing>()

    private val incoming = ConcurrentHashMap<Int, IncomingFile>()
    private val uploads: MutableSet<Int> = ConcurrentHashMap.newKeySet()

    fun start() {
        Thread(::run, "apart.net").start()
        main.postDelayed({ if (!gotInfo) finish(text(R.string.e_no_answer)) }, 15_000)
    }

    fun stop() {
        muted = true
        finish("")
    }

    fun stopAfter(data: ByteArray) {
        muted = true
        if (!secured) return finish("")
        queue.put(Outgoing(data) { finish("") })
        main.postDelayed({ finish("") }, 1000)
    }

    fun send(data: ByteArray) { if (secured && !finished.get()) queue.put(Outgoing(data, null)) }
    fun send(type: Int, json: JSONObject) = send(byteArrayOf(type.toByte()) + json.toString().toByteArray())

    private fun run() {
        try {
            if (port !in 1..65535) return finish(text(R.string.e_port))
            val ikm = ikm(context, id, code)
            socket.tcpNoDelay = true
            socket.keepAlive = true
            try {
                socket.connect(InetSocketAddress(host, port), 10_000)
            } catch (e: IOException) {
                return finish(text(R.string.e_unavailable, describe(e)))
            }
            val input = DataInputStream(BufferedInputStream(socket.getInputStream(), 1 shl 18))
            val salt = greet(socket, input, version) ?: return finish(text(R.string.e_not_apart))
            val seal = Aes(hkdf(ikm, salt, "apart-v$version c2s"), Cipher.ENCRYPT_MODE)
            val open = Aes(hkdf(ikm, salt, "apart-v$version s2c"), Cipher.DECRYPT_MODE)
            queue.put(Outgoing(byteArrayOf(Msg.HELLO.toByte()) + hello.toString().toByteArray(), null))
            secured = true
            Thread({ writeLoop(seal) }, "apart.send").start()
            socket.soTimeout = 15_000
            while (!finished.get()) {
                val m = open.next(input.frame())
                if (m.isNotEmpty()) dispatch(m)
            }
        } catch (_: EOFException) {
            finish(closedByComputer())
        } catch (_: GeneralSecurityException) {
            finish(text(if (gotInfo) R.string.e_corrupt else R.string.e_code))
        } catch (e: IOException) {
            finish(if (secured && !gotInfo) text(R.string.e_code) else text(R.string.e_lost, describe(e)))
        }
    }

    private fun closedByComputer() = text(if (gotInfo) R.string.e_closed else if (secured) R.string.e_code else R.string.e_banned)

    private fun describe(e: IOException): String {
        val m = e.message.orEmpty()
        return when {
            e is UnknownHostException -> text(R.string.e_dns)
            e is SocketTimeoutException || "ETIMEDOUT" in m -> text(R.string.e_timed_out)
            "ECONNREFUSED" in m -> text(R.string.e_refused)
            e is NoRouteToHostException || "UNREACH" in m -> text(R.string.e_no_route)
            "ECONNRESET" in m || "EPIPE" in m || "reset" in m -> text(R.string.e_reset)
            e is ConnectException -> text(R.string.e_refused)
            else -> e.localizedMessage ?: e.javaClass.simpleName
        }
    }

    private fun writeLoop(seal: Aes) {
        var nextPing = 0L
        try {
            while (!finished.get()) {
                val now = System.currentTimeMillis()
                if (gotInfo && now >= nextPing) {
                    nextPing = now + 1000
                    socket.write(seal.next(message(Msg.PING, 8) { putLong(System.nanoTime()) }))
                }
                val m = queue.poll(200, java.util.concurrent.TimeUnit.MILLISECONDS) ?: continue
                socket.write(seal.next(m.data))
                m.sent?.invoke()
            }
        } catch (e: IOException) {
            Thread.sleep(300)
            finish(if (gotInfo) text(R.string.e_lost, describe(e)) else text(R.string.e_code))
        }
    }

    private fun emit(action: Listener.() -> Unit) { main.post { if (!muted) listener.action() } }

    private fun finish(reason: String) {
        if (!finished.compareAndSet(false, true)) return
        incoming.values.forEach { it.discard() }
        val lost = text(R.string.e_lost_short)
        incoming.keys.forEach { emit { onTransferFailed(false, it, lost) } }
        uploads.forEach { emit { onTransferFailed(true, it, lost) } }
        incoming.clear()
        uploads.clear()
        Thread { runCatching { socket.close() } }.start()
        emit { onClosed(reason) }
    }

    private fun dispatch(m: ByteArray) {
        val b = ByteBuffer.wrap(m, 1, m.size - 1)
        fun u8() = b.get().toInt() and 0xFF
        fun u16() = b.short.toInt() and 0xFFFF
        fun rest() = String(m, b.position(), b.remaining())
        try {
            when (m[0].toInt()) {
                Msg.INFO -> {
                    val info = ServerInfo.parse(JSONObject(rest()))
                    val first = !gotInfo
                    gotInfo = true
                    emit { onInfo(info, first) }
                }
                Msg.VIDEO, Msg.VIDEO_EX -> {
                    val id = b.int
                    val w = u16()
                    val h = u16()
                    val key = u8() != 0
                    val codec = if (m[0].toInt() == Msg.VIDEO_EX) VideoCodec.entries.getOrNull(u8()) else VideoCodec.H264
                    if (codec != null) listener.onVideo(codec, w, h, key, m, b.position())
                    send(message(Msg.ACK, 4) { putInt(id) })
                }
                Msg.FRAME -> {
                    val id = b.int
                    listener.onTiles(u16(), u16(), u16(), b)
                    send(message(Msg.ACK, 4) { putInt(id) })
                }
                Msg.CURSOR -> {
                    val x = u16()
                    val y = u16()
                    val shape = u8()
                    val visible = u8() != 0
                    emit { onCursor(x, y, shape, visible) }
                }
                Msg.PONG -> ((System.nanoTime() - b.long) / 1_000_000).toInt().let { emit { onPong(it) } }
                Msg.NOTICE -> rest().let { emit { onNotice(it) } }
                Msg.BYE -> finish(rest())
                Msg.FILE_BEGIN -> beginFile(b.int, b.long, rest())
                Msg.FILE_CHUNK -> chunkFile(b.int, m, b.position(), b.remaining())
                Msg.FILE_END -> endFile(b.int, u8() != 0)
                Msg.UPLOAD_RESULT -> {
                    val id = b.int
                    val ok = u8() != 0
                    val t = rest()
                    if (uploads.remove(id)) emit { if (ok) onTransferDone(true, id, t) else onTransferFailed(true, id, t) }
                }
            }
        } catch (_: java.nio.BufferUnderflowException) {
        } catch (_: org.json.JSONException) {
        }
    }

    private fun beginFile(id: Int, size: Long, name: String) {
        emit { onTransferStarted(false, id, name, size) }
        try {
            incoming[id] = IncomingFile(context, name)
        } catch (_: Exception) {
            send(message(Msg.FILE_CANCEL, 4) { putInt(id) })
            emit { onTransferFailed(false, id, text(R.string.e_file_create)) }
        }
    }

    private fun chunkFile(id: Int, data: ByteArray, offset: Int, size: Int) {
        val f = incoming[id] ?: return
        try {
            f.write(data, offset, size)
        } catch (_: IOException) {
            cancelDownload(id, text(R.string.e_no_space))
            return
        }
        if (f.shouldReport()) f.received.let { n -> emit { onTransferProgress(false, id, n) } }
    }

    private fun endFile(id: Int, ok: Boolean) {
        val f = incoming.remove(id) ?: return
        when {
            !ok -> { f.discard(); emit { onTransferFailed(false, id, text(R.string.e_file_stopped)) } }
            f.save() -> emit { onTransferDone(false, id, null) }
            else -> emit { onTransferFailed(false, id, text(R.string.e_file_save)) }
        }
    }

    fun cancelDownload(id: Int, reason: String = text(R.string.cancelled)) {
        val f = incoming.remove(id) ?: return
        f.discard()
        send(message(Msg.FILE_CANCEL, 4) { putInt(id) })
        emit { onTransferFailed(false, id, reason) }
    }

    fun upload(uri: Uri) {
        val id = uploadSeq.incrementAndGet()
        Thread({
            var temp: File? = null
            try {
                var (name, size) = describe(uri)
                if (size < 0) {
                    temp = File.createTempFile("upload", null, context.cacheDir)
                    openInput(uri).use { i -> temp.outputStream().use(i::copyTo) }
                    size = temp.length()
                }
                uploads.add(id)
                emit { onTransferStarted(true, id, name, size) }
                val nameBytes = name.toByteArray()
                send(message(Msg.UPLOAD_BEGIN, 12 + nameBytes.size) { putInt(id).putLong(size).put(nameBytes) })
                (temp?.inputStream() ?: openInput(uri)).use { pump(id, it) }
            } catch (_: Exception) {
                val known = uploads.remove(id)
                if (known) send(message(Msg.UPLOAD_END, 5) { putInt(id).put(0) })
                emit {
                    if (!known) onTransferStarted(true, id, uri.lastPathSegment.orEmpty(), 0)
                    onTransferFailed(true, id, text(if (finished.get()) R.string.e_no_connection else R.string.e_file_open))
                }
            } finally {
                temp?.delete()
            }
        }, "apart.upload").start()
    }

    private fun pump(id: Int, input: InputStream) {
        val window = Semaphore(2)
        val buffer = ByteArray(256 * 1024)
        var sent = 0L
        var reported = 0L
        while (true) {
            var n = 0
            while (n < buffer.size) {
                val r = input.read(buffer, n, buffer.size - n)
                if (r < 0) break
                n += r
            }
            if (n == 0) break
            while (!window.tryAcquire(1, java.util.concurrent.TimeUnit.SECONDS)) if (finished.get()) return
            if (id !in uploads || finished.get()) return
            queue.put(Outgoing(message(Msg.UPLOAD_CHUNK, 4 + n) { putInt(id).put(buffer, 0, n) }) { window.release() })
            sent += n
            val now = System.currentTimeMillis()
            if (now - reported > 150) {
                reported = now
                val progress = sent
                emit { onTransferProgress(true, id, progress) }
            }
        }
        send(message(Msg.UPLOAD_END, 5) { putInt(id).put(1) })
        emit { onTransferProgress(true, id, sent) }
    }

    fun cancelUpload(id: Int) {
        if (!uploads.remove(id)) return
        send(message(Msg.UPLOAD_END, 5) { putInt(id).put(0) })
        emit { onTransferFailed(true, id, text(R.string.cancelled)) }
    }

    private fun openInput(uri: Uri) = context.contentResolver.openInputStream(uri) ?: throw IOException()

    private fun describe(uri: Uri): Pair<String, Long> {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
            if (c.moveToFirst()) return (c.getString(0) ?: "file") to (if (c.isNull(1)) -1 else c.getLong(1))
        }
        return (uri.lastPathSegment ?: "file") to -1
    }

    private companion object {
        val uploadSeq = AtomicInteger()
    }
}
