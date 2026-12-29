package com.apart.remote

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import androidx.annotation.StringRes
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.content.edit
import org.json.JSONArray
import org.json.JSONObject
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import kotlin.properties.ReadWriteProperty
import kotlin.reflect.KProperty

enum class Quality(val id: String, @StringRes val title: Int, @StringRes val note: Int, val maxWidth: Int, val jpeg: Int, val bitrate: Int) {
    Economy("economy", R.string.q_economy, R.string.q_economy_note, 1280, 45, 2_500),
    Balanced("balanced", R.string.q_balanced, R.string.q_balanced_note, 1920, 62, 6_000),
    Sharp("sharp", R.string.q_sharp, R.string.q_sharp_note, 2560, 78, 12_000),
    Native("native", R.string.q_native, R.string.q_native_note, 0, 90, 20_000),
}

enum class MouseMode(val id: String, @StringRes val title: Int) {
    Trackpad("trackpad", R.string.mouse_trackpad), Touch("touch", R.string.mouse_touch)
}

data class NicInfo(val mac: String, val name: String, val ip: String, val wired: Boolean) {
    fun json(): JSONObject = JSONObject().put("mac", mac).put("name", name).put("ip", ip).put("wired", wired)

    companion object {
        fun list(a: JSONArray?): List<NicInfo> = (0 until (a?.length() ?: 0)).map {
            val o = a!!.getJSONObject(it)
            NicInfo(o.optString("mac"), o.optString("name"), o.optString("ip"), o.optBoolean("wired"))
        }
    }
}

data class MonitorDesc(val index: Int, val width: Int, val height: Int, val primary: Boolean)

data class ServerInfo(
    val host: String, val monitors: List<MonitorDesc>, val monitor: Int, val nics: List<NicInfo>, val desktop: String,
    val codec: String?, val encoders: List<String>?, val screenLock: Boolean?, val os: String,
) {
    val isMac get() = os == MAC

    companion object {
        fun parse(o: JSONObject): ServerInfo {
            val m = o.optJSONArray("monitors") ?: JSONArray()
            return ServerInfo(
                host = o.optString("host"),
                monitors = (0 until m.length()).map {
                    val d = m.getJSONObject(it)
                    MonitorDesc(d.optInt("index"), d.optInt("width"), d.optInt("height"), d.optBoolean("primary"))
                },
                monitor = o.optInt("monitor"),
                nics = NicInfo.list(o.optJSONArray("nics")),
                desktop = o.optString("desktop", "Default"),
                codec = if (o.has("codec")) o.optString("codec") else null,
                encoders = o.optJSONArray("encoders")?.let { a -> (0 until a.length()).map(a::getString) },
                screenLock = if (o.has("screenLock")) o.optBoolean("screenLock") else null,
                os = o.optString("os", WINDOWS),
            )
        }
        const val WINDOWS = "windows"
        const val MAC = "macos"
    }
}

class Computer internal constructor(val id: String, private val json: JSONObject, private val onChange: (Computer) -> Unit) {
    private inner class Field<T>(initial: T, private val put: JSONObject.(T) -> Unit) : ReadWriteProperty<Computer, T> {
        private var value by mutableStateOf(initial)
        override fun getValue(thisRef: Computer, property: KProperty<*>) = value
        override fun setValue(thisRef: Computer, property: KProperty<*>, value: T) {
            if (this.value == value) return
            this.value = value
            json.put(value)
            onChange(this@Computer)
        }
    }

    private fun string(key: String) = Field(json.optString(key)) { put(key, it) }
    private fun int(key: String, def: Int) = Field(json.optInt(key, def)) { put(key, it) }

    var name by string("name")
    var host by string("host")
    var port by int("port", 31313)
    var code by Field(Secret.decrypt(json.optString("code").ifEmpty { null })) { put("code", Secret.encrypt(it).orEmpty()) }

    var mac by string("mac")
    var wolHost by string("wolHost")
    var wolPort by int("wolPort", 31313)

    var computerName by string("computerName")
    var nics by Field(NicInfo.list(json.optJSONArray("nics"))) { put("nics", JSONArray(it.map(NicInfo::json))) }

    var encoders by Field(json.optString("encoders").split(',').filter(String::isNotEmpty)) { put("encoders", it.joinToString(",")) }

    var outdated by Field(json.optBoolean("outdated")) { put("outdated", it) }

    var os by string("os")

    var noStatus by Field(json.optBoolean("noStatus")) { put("noStatus", it) }
    internal var statusMisses = 0

    internal val saved: String get() = json.toString()

    val trimmedHost get() = host.trim()
    val isConfigured get() = trimmedHost.isNotEmpty() && Store.normalize(code).length >= 10 && port in 1..65535
    val isEmpty get() = trimmedHost.isEmpty() && code.isBlank() && name.isBlank()
    val effectiveWolHost get() = wolHost.trim().ifEmpty { trimmedHost }
    val displayName get() = name.trim().ifEmpty { computerName }.ifEmpty { trimmedHost }.ifEmpty { text(R.string.my_computer) }

    fun remember(info: ServerInfo) {
        if (info.host.isNotEmpty()) computerName = info.host
        os = info.os
        askAgain()
        info.encoders?.let { encoders = it }
        outdated = info.codec == null && info.encoders == null
        if (info.nics.isNotEmpty()) {
            nics = info.nics
            if (WakeOnLan.parseMac(mac) == null) mac = (info.nics.find { it.wired } ?: info.nics.first()).mac
        }
    }

    private fun askAgain() {
        noStatus = false
        statusMisses = 0
    }

    fun tidy() {
        askAgain()
        name = name.trim()
        host = trimmedHost
        mac = WakeOnLan.formatMac(mac)
    }
}

class Store(private val context: Context, val demo: String?, demoLanguage: String?) {
    private val prefs: SharedPreferences = context.getSharedPreferences(if (demo == null) "settings" else "demo", Context.MODE_PRIVATE)
    val isDemo get() = demo != null

    init { if (isDemo) prefs.edit(commit = true) { clear() } }

    private inner class Saved<T>(initial: T, private val write: SharedPreferences.Editor.(T) -> Unit) : ReadWriteProperty<Store, T> {
        private var value by mutableStateOf(initial)
        override fun getValue(thisRef: Store, property: KProperty<*>) = value
        override fun setValue(thisRef: Store, property: KProperty<*>, value: T) {
            this.value = value
            if (!isDemo) prefs.edit { write(value) }
        }
    }

    private fun string(key: String, def: String = "") = Saved(prefs.getString(key, def)!!) { putString(key, it) }
    private fun int(key: String, def: Int) = Saved(prefs.getInt(key, def)) { putInt(key, it) }
    private fun bool(key: String, def: Boolean) = Saved(prefs.getBoolean(key, def)) { putBoolean(key, it) }
    private fun <T> choice(key: String, all: List<T>, id: (T) -> String, def: T) =
        Saved(all.find { id(it) == prefs.getString(key, null) } ?: def) { putString(key, id(it)) }

    private var savedLanguage by choice("language", AppLanguage.entries, { it.code }, AppLanguage.of(demoLanguage) ?: AppLanguage.system())
    var language: AppLanguage
        get() = savedLanguage
        set(value) {
            savedLanguage = value
            Strings.use(context, value)
        }

    var languageChosen by bool("languageChosen", isDemo && demo != "language")

    val computers = mutableStateListOf<Computer>()

    var quality by choice("quality", Quality.entries, { it.id }, Quality.Balanced)
    var fps by int("fps", 30)
    var mouseMode by choice("mouseMode", MouseMode.entries, { it.id }, MouseMode.Trackpad)
    var pointerSpeed by Saved(prefs.getFloat("pointerSpeed", 1f)) { putFloat("pointerSpeed", it) }
    var codec by choice("codec", VideoCodec.entries, { it.id }, VideoCodec.H264)

    var screenLock by bool("screenLock", true)

    init {
        Strings.use(context, language)
        if (isDemo) {
            if (demo == "settingsAV1") codec = VideoCodec.Av1
            if (demo != "setup") {
                demoComputer("1", "DESKTOP-PC", "203.0.113.10", ServerInfo.WINDOWS, demo!!.startsWith("outdated"))
                if (demo != "wake" && demo != "timeout") demoComputer("2", "MacBook Pro", "203.0.113.24", ServerInfo.MAC, false)
            }
        } else load()
    }

    private fun demoComputer(id: String, name: String, address: String, system: String, old: Boolean) = computers.add(Computer(id, JSONObject()) {}.apply {
        host = address
        code = "ABCDE-FGHJK"
        computerName = name
        os = system
        mac = "00:11:22:33:44:55"
        encoders = listOf("h264", "hevc", "av1")
        outdated = old
    })

    private fun load() {
        for (id in prefs.getString("computers", "")!!.split(',').filter(String::isNotEmpty)) {
            val json = runCatching { JSONObject(prefs.getString("computer.$id", null).orEmpty()) }.getOrNull() ?: continue
            computers.add(Computer(id, json, ::save))
        }
        if (!prefs.contains("computers") && !prefs.getString("host", "").isNullOrEmpty()) {
            val json = JSONObject().put("port", prefs.getInt("port", 31313)).put("wolPort", prefs.getInt("wolPort", 31313))
                .put("nics", runCatching { JSONArray(prefs.getString("nics", "[]")) }.getOrDefault(JSONArray())).put("outdated", prefs.getBoolean("outdated", false))
            for (key in listOf("host", "code", "mac", "wolHost", "computerName", "encoders")) json.put(key, prefs.getString(key, null).orEmpty())
            add(Computer(UUID.randomUUID().toString(), json, ::save))
            prefs.edit { for (key in listOf("host", "port", "code", "mac", "wolHost", "wolPort", "nics", "computerName", "encoders", "outdated")) remove(key) }
        }
    }

    fun draft() = Computer(UUID.randomUUID().toString(), JSONObject(), ::save)

    private fun save(c: Computer) { if (!isDemo && c in computers) prefs.edit { putString("computer.${c.id}", c.saved) } }
    private fun saveList() { if (!isDemo) prefs.edit { putString("computers", computers.joinToString(",") { it.id }) } }

    fun add(c: Computer) {
        if (c in computers) return
        computers.add(c)
        save(c)
        saveList()
    }

    fun remove(c: Computer) {
        computers.remove(c)
        if (!isDemo) prefs.edit { remove("computer.${c.id}") }
        StretchedKey.remove(context, c.id)
        saveList()
    }

    companion object {
        fun normalize(code: String) = code.uppercase().filter { it in 'A'..'Z' || it in '0'..'9' }
    }
}

object StretchedKey {
    private fun prefs(context: Context) = context.getSharedPreferences("keys", Context.MODE_PRIVATE)

    @Synchronized
    fun get(context: Context, id: String, code: String): ByteArray {
        val saved = Secret.decrypt(prefs(context).getString(id, null)).split(':')
        if (saved.size == 2 && saved[0] == code) return Base64.decode(saved[1], Base64.NO_WRAP)
        val spec = PBEKeySpec(code.toCharArray(), "apart-v2".toByteArray(), 600_000, 256)
        val key = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
        prefs(context).edit { putString(id, Secret.encrypt(code + ":" + Base64.encodeToString(key, Base64.NO_WRAP))) }
        return key
    }

    fun prepare(context: Context, computer: Computer) {
        val id = computer.id
        val code = Store.normalize(computer.code)
        if (code.length in 10..15) Thread { get(context, id, code) }.start()
    }

    fun remove(context: Context, id: String) = prefs(context).edit { remove(id) }
}

private object Secret {
    private const val ALIAS = "apart.code"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
            init(
                KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build()
            )
        }.generateKey()
    }

    fun encrypt(s: String): String? = if (s.isEmpty()) null else runCatching {
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key()) }
        Base64.encodeToString(c.iv + c.doFinal(s.toByteArray()), Base64.NO_WRAP)
    }.getOrNull()

    fun decrypt(s: String?): String = if (s == null) "" else runCatching {
        val b = Base64.decode(s, Base64.NO_WRAP)
        val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, b, 0, 12)) }
        String(c.doFinal(b, 12, b.size - 12))
    }.getOrDefault("")
}
