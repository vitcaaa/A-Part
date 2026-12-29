package com.apart.remote

import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.util.Log
import android.view.Surface
import androidx.annotation.StringRes
import java.nio.ByteBuffer

enum class VideoCodec(val id: String, val title: String, val mime: String, @StringRes val note: Int) {
    H264("h264", "H.264", MediaFormat.MIMETYPE_VIDEO_AVC, R.string.codec_h264_note),
    Hevc("hevc", "H.265", MediaFormat.MIMETYPE_VIDEO_HEVC, R.string.codec_hevc_note),
    Av1("av1", "AV1", MediaFormat.MIMETYPE_VIDEO_AV1, R.string.codec_av1_note);

    private val decoders: List<MediaCodecInfo> by lazy {
        MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { i -> !i.isEncoder && i.supportedTypes.any { it.equals(mime, true) } }
    }
    private val hardware by lazy { decoders.any { it.isHardwareAccelerated } }

    val softwareOnly get() = this == Av1 && !hardware

    val supported get() = when (this) {
        H264 -> true
        Hevc -> hardware
        Av1 -> decoders.isNotEmpty()
    }

    companion object {
        val available by lazy { entries.filter { it.supported } }
        fun title(id: String?) = when (id) {
            "jpeg" -> "JPEG"
            else -> entries.find { it.id == id }?.title
        }
    }
}

class VideoDecoder(private val needKeyframe: () -> Unit) {
    private var codec: MediaCodec? = null
    private var output: Thread? = null
    private var surface: Surface? = null
    private var type: VideoCodec? = null
    private var width = 0
    private var height = 0

    @Synchronized fun setSurface(s: Surface?) {
        if (s === surface) return
        stop()
        surface = s
        if (s != null) needKeyframe()
    }

    @Synchronized fun feed(kind: VideoCodec, w: Int, h: Int, key: Boolean, data: ByteArray, offset: Int) {
        val target = surface ?: return
        if (codec != null && (kind != type || w != width || h != height)) stop()
        try {
            if (codec == null) {
                if (!key) return needKeyframe()
                start(kind, w, h, target, data, offset)
            }
            val c = codec ?: return
            val index = c.dequeueInputBuffer(100_000)
            if (index < 0) return restart()
            val buffer = c.getInputBuffer(index)!!
            val size = data.size - offset
            if (size > buffer.capacity()) {
                c.queueInputBuffer(index, 0, 0, 0, 0)
                return restart()
            }
            buffer.clear()
            buffer.put(data, offset, size)
            c.queueInputBuffer(index, 0, size, System.nanoTime() / 1000, if (key) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0)
        } catch (e: Exception) {
            Log.w("APart", "video decoder", e)
            restart()
        }
    }

    @Synchronized fun release() {
        stop()
        surface = null
    }

    private fun restart() {
        stop()
        needKeyframe()
    }

    private fun start(kind: VideoCodec, w: Int, h: Int, target: Surface, data: ByteArray, offset: Int) {
        val format = MediaFormat.createVideoFormat(kind.mime, w, h)
        format.setInteger(MediaFormat.KEY_MAX_INPUT_SIZE, maxOf(4 shl 20, (data.size - offset) * 2))
        format.setInteger(MediaFormat.KEY_PRIORITY, 0)
        if (Build.VERSION.SDK_INT >= 30) format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        parameterSets(kind, data, offset).forEachIndexed { i, b -> format.setByteBuffer("csd-$i", b) }
        val c = MediaCodec.createDecoderByType(kind.mime)
        try {
            c.configure(format, target, null, 0)
            c.start()
        } catch (e: Exception) {
            c.release()
            throw e
        }
        codec = c
        type = kind
        width = w
        height = h
        output = Thread({ drain(c) }, "apart.video").apply { start() }
    }

    private fun drain(c: MediaCodec) {
        val info = MediaCodec.BufferInfo()
        try {
            while (!Thread.interrupted()) {
                val i = c.dequeueOutputBuffer(info, 20_000)
                if (i >= 0) c.releaseOutputBuffer(i, info.size > 0)
            }
        } catch (_: IllegalStateException) {
        }
    }

    private fun stop() {
        output?.interrupt()
        output?.join(500)
        output = null
        codec?.let { c ->
            runCatching { c.stop() }
            c.release()
        }
        codec = null
    }

    private fun parameterSets(kind: VideoCodec, d: ByteArray, offset: Int): List<ByteBuffer> {
        if (kind == VideoCodec.Av1) return emptyList()
        val wanted = if (kind == VideoCodec.H264) listOf(7, 8) else listOf(32, 33, 34)
        val sets = sortedMapOf<Int, ByteArray>()
        var i = offset
        var start = -1
        fun close(end: Int) {
            if (start < 0 || start >= end) return
            val t = d[start].toInt().let { if (kind == VideoCodec.H264) it and 0x1F else it shr 1 and 0x3F }
            if (t in wanted) sets[t] = byteArrayOf(0, 0, 0, 1) + d.copyOfRange(start, end).dropLastWhile { it == 0.toByte() }
        }
        while (i + 2 < d.size && sets.size < wanted.size) {
            if (d[i] == 0.toByte() && d[i + 1] == 0.toByte() && d[i + 2] == 1.toByte()) {
                close(i)
                start = i + 3
                i += 3
            } else i++
        }
        if (sets.size < wanted.size) return emptyList()
        return if (kind == VideoCodec.H264) sets.values.map(ByteBuffer::wrap)
        else listOf(ByteBuffer.wrap(sets.values.reduce(ByteArray::plus)))
    }
}
