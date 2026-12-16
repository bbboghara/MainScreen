package com.sidescreen.app

import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import java.util.Base64
import java.util.UUID

/** A Mac this tablet can connect to over Wi-Fi without pairing again. */
data class SavedMac(
    /** What the Mac calls itself; blank when it did not say. */
    val macName: String,
    val host: String,
    val port: Int,
    val tokenB64: String,
    /** Other addresses of the same Mac (its VPN address, for one). */
    val altHosts: List<String> = emptyList(),
    /** The name the user typed, which wins over [macName] and survives a re-pair. */
    val label: String? = null,
    /**
     * It has encrypted before, so a connection that does not is suspect. Pairing again
     * sets it anew: the QR code of an older Mac app is proof enough that it cannot.
     */
    val encrypts: Boolean = false,
    val id: String = UUID.randomUUID().toString(),
) {
    val token: ByteArray
        get() = Base64.getDecoder().decode(tokenB64)

    val displayName: String
        get() = label?.ifBlank { null } ?: macName.ifBlank { FALLBACK_NAME }

    val needsName: Boolean
        get() = label.isNullOrBlank() && macName.isBlank()

    val addresses: List<String>
        get() = listOf(host) + altHosts

    /** "192.168.0.95:54321", plus the other addresses when there are any. */
    val addressLabel: String
        get() = "$host:$port" + if (altHosts.isEmpty()) "" else " or ${altHosts.joinToString(", ")}"

    /** Without the token: this can end up in a log. */
    override fun toString(): String = "SavedMac($displayName, $addressLabel)"

    companion object {
        const val FALLBACK_NAME = "Mac"
        const val TOKEN_LEN = 32

        fun encodeToken(token: ByteArray): String = Base64.getEncoder().withoutPadding().encodeToString(token)
    }
}

/** The list of saved Macs, most recently used first. Pure, so it can be tested without a device. */
object SavedMacs {
    private const val MAX_ALT_HOSTS = 4

    data class Added(val list: List<SavedMac>, val mac: SavedMac)

    /**
     * Puts [incoming] at the top. A Mac that is already in the list is updated
     * in place of being listed twice: it keeps its id, the name the user gave
     * it and the VPN addresses the new pairing did not mention.
     */
    fun add(
        list: List<SavedMac>,
        incoming: SavedMac,
    ): Added {
        val known = list.firstOrNull { isSameMac(it, incoming) } ?: return Added(listOf(incoming) + list, incoming)
        val addresses = mergeAddresses(known.addresses, incoming.addresses)
        val merged =
            incoming.copy(
                id = known.id,
                macName = incoming.macName.ifBlank { known.macName },
                label = incoming.label ?: known.label,
                host = addresses.first(),
                altHosts = addresses.drop(1),
            )
        return Added(listOf(merged) + list.filterNot { isSameMac(it, incoming) }, merged)
    }

    fun rename(
        list: List<SavedMac>,
        id: String,
        name: String,
    ): List<SavedMac> = list.map { if (it.id == id) it.copy(label = name.trim().ifBlank { null }) else it }

    fun remove(
        list: List<SavedMac>,
        id: String,
    ): List<SavedMac> = list.filterNot { it.id == id }

    /**
     * The token is the Mac's identity. After "Reset Token" it changes, so the
     * name together with a shared address counts too. An address alone does
     * not: a router can hand it to another Mac. Nor does a missing name.
     */
    private fun isSameMac(
        a: SavedMac,
        b: SavedMac,
    ): Boolean =
        a.tokenB64 == b.tokenB64 ||
            (
                a.macName.isNotBlank() && a.macName != SavedMac.FALLBACK_NAME && a.macName == b.macName &&
                    a.addresses.any { it in b.addresses }
            )

    /**
     * The address on the local network goes first, because [HostFallback] only
     * tries the others while a VPN is up. A local address the new pairing no
     * longer lists is dropped: another device may have it by now. VPN addresses
     * stay with a Mac and are kept. The Mac lists those of every VPN after the
     * local one, so all but the first count as such, whatever they look like.
     */
    fun mergeAddresses(
        old: List<String>,
        new: List<String>,
    ): List<String> {
        val primary = new.firstOrNull { !isVpnAddress(it) } ?: old.firstOrNull { !isVpnAddress(it) } ?: new.first()
        val kept = old.filterIndexed { i, host -> i > 0 || isVpnAddress(host) }
        val others = (new + kept).distinct().filter { it != primary }
        return listOf(primary) + others.take(MAX_ALT_HOSTS)
    }

    /** 100.64.0.0/10, which Tailscale and similar VPNs give out, and Tailscale's own names. */
    fun isVpnAddress(host: String): Boolean {
        if (host.endsWith(".ts.net", ignoreCase = true)) return true
        val parts = host.split('.').map { it.toIntOrNull() ?: return false }
        return parts.size == 4 && parts[0] == 100 && parts[1] in 64..127
    }

    fun encode(list: List<SavedMac>): String {
        val array = JSONArray()
        for (mac in list) {
            array.put(
                JSONObject()
                    .put("id", mac.id)
                    .put("mac_name", mac.macName)
                    .put("host", mac.host)
                    .put("port", mac.port)
                    .put("token", mac.tokenB64)
                    .put("alt_hosts", JSONArray(mac.altHosts))
                    .put("encrypts", mac.encrypts)
                    .apply { mac.label?.let { put("label", it) } },
            )
        }
        return array.toString()
    }

    /** An entry that cannot be read is skipped; it never costs the user the others. */
    fun decode(raw: String?): List<SavedMac> {
        if (raw.isNullOrEmpty()) return emptyList()
        val array =
            try {
                JSONArray(raw)
            } catch (e: JSONException) {
                return emptyList()
            }
        return (0 until array.length()).mapNotNull { i -> array.optJSONObject(i)?.let(::decodeEntry) }
    }

    private fun decodeEntry(json: JSONObject): SavedMac? {
        val host = json.optString("host").ifBlank { return null }
        val port = json.optInt("port", -1).takeIf { it in 1..65535 } ?: return null
        val token = json.optString("token")
        if (!isValidToken(token)) return null
        val alt = json.optJSONArray("alt_hosts") ?: JSONArray()
        val hosts = (0 until alt.length()).map { alt.optString(it) }.filter { it.isNotBlank() }
        return SavedMac(
            macName = json.optString("mac_name"),
            host = host,
            port = port,
            tokenB64 = token,
            altHosts = hosts,
            label = json.optString("label").ifBlank { null },
            encrypts = json.optBoolean("encrypts"),
            id = json.optString("id").ifBlank { UUID.randomUUID().toString() },
        )
    }

    fun isValidToken(tokenB64: String): Boolean =
        try {
            Base64.getDecoder().decode(tokenB64).size == SavedMac.TOKEN_LEN
        } catch (e: IllegalArgumentException) {
            false
        }
}
