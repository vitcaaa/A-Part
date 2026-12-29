package com.apart.remote

import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.webkit.MimeTypeMap
import java.io.IOException
import java.io.OutputStream

class IncomingFile(context: Context, name: String) {
    private val resolver = context.contentResolver
    private val uri: Uri
    private val out: OutputStream
    private var closed = false
    private var lastReport = 0L
    var received = 0L
        private set

    init {
        val safe = name.map { if (it in "/\\:*?\"<>|" || it < ' ') '_' else it }.joinToString("").trim().ifEmpty { "file" }
        uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, ContentValues().apply {
            put(MediaStore.MediaColumns.DISPLAY_NAME, safe)
            val type = MimeTypeMap.getSingleton().getMimeTypeFromExtension(safe.substringAfterLast('.', "").lowercase())
            put(MediaStore.MediaColumns.MIME_TYPE, type ?: "application/octet-stream")
            put(MediaStore.MediaColumns.RELATIVE_PATH, Environment.DIRECTORY_DOWNLOADS + "/A-Part")
            put(MediaStore.MediaColumns.IS_PENDING, 1)
        }) ?: throw IOException()
        out = resolver.openOutputStream(uri) ?: throw IOException()
    }

    @Synchronized fun write(data: ByteArray, offset: Int, size: Int) {
        if (closed) return
        out.write(data, offset, size)
        received += size
    }

    fun shouldReport(): Boolean {
        val now = System.currentTimeMillis()
        return (now - lastReport > 150).also { if (it) lastReport = now }
    }

    @Synchronized fun save(): Boolean = runCatching {
        closed = true
        out.close()
        resolver.update(uri, ContentValues().apply { put(MediaStore.MediaColumns.IS_PENDING, 0) }, null, null) > 0
    }.getOrDefault(false).also { if (!it) discard() }

    @Synchronized fun discard() {
        closed = true
        runCatching { out.close() }
        runCatching { resolver.delete(uri, null, null) }
    }
}
