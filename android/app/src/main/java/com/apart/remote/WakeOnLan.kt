package com.apart.remote

import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.UnknownHostException

object WakeOnLan {
    fun parseMac(s: String): ByteArray? {
        val hex = s.filter { it.isDigit() || it.uppercaseChar() in 'A'..'F' }
        if (hex.length != 12) return null
        return runCatching { ByteArray(6) { hex.substring(it * 2, it * 2 + 2).toInt(16).toByte() } }.getOrNull()
    }

    fun formatMac(s: String) = parseMac(s)?.joinToString(":") { "%02X".format(it) } ?: s

    suspend fun send(mac: String, host: String, port: Int): String? = withContext(Dispatchers.IO) {
        val m = parseMac(mac) ?: return@withContext text(R.string.e_mac_unknown)
        if (host.isEmpty() || port !in 1..65535) return@withContext text(R.string.e_wol_address)
        val data = ByteArray(6 + 16 * 6) { if (it < 6) -1 else m[(it - 6) % 6] }
        try {
            DatagramSocket().use { s ->
                s.broadcast = true
                val packet = DatagramPacket(data, data.size, InetAddress.getByName(host), port)
                repeat(5) {
                    s.send(packet)
                    delay(150)
                }
            }
            null
        } catch (e: IOException) {
            text(R.string.e_wol_send, if (e is UnknownHostException) text(R.string.e_dns) else e.localizedMessage.orEmpty())
        }
    }
}
