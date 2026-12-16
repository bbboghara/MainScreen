package com.sidescreen.app

import android.content.Context
import android.content.SharedPreferences

/** Keeps the saved Macs on the tablet. The rules for the list itself are in [SavedMacs]. */
class PairedHostStorage(context: Context) {
    private val prefs: SharedPreferences =
        context.getSharedPreferences("paired_host", Context.MODE_PRIVATE)

    init {
        migrateSingleMac()
    }

    /** Most recently used first. */
    fun all(): List<SavedMac> = SavedMacs.decode(prefs.getString(KEY_MACS, null))

    /** Adds the Mac, or updates it when it is already there, and returns it as saved. */
    fun add(mac: SavedMac): SavedMac {
        val added = SavedMacs.add(all(), mac)
        write(added.list)
        return added.mac
    }

    fun rename(
        id: String,
        name: String,
    ) = write(SavedMacs.rename(all(), id, name))

    fun remove(id: String) = write(SavedMacs.remove(all(), id))

    /** commit, not apply: a pairing must be on disk before the app can be killed. */
    private fun write(list: List<SavedMac>) {
        prefs.edit().putString(KEY_MACS, SavedMacs.encode(list)).commit()
    }

    /** Up to 1.3.0 the app remembered one Mac, in keys of its own. */
    private fun migrateSingleMac() {
        if (prefs.contains(KEY_MACS)) return
        val host = prefs.getString("host", null) ?: return
        val port = prefs.getInt("port", -1)
        val token = prefs.getString("token_b64", null) ?: return
        if (port !in 1..65535 || !SavedMacs.isValidToken(token)) return
        val mac =
            SavedMac(
                macName = prefs.getString("mac_name", null).orEmpty(),
                host = host,
                port = port,
                tokenB64 = token,
                altHosts = PairingURL.parseAltHosts(prefs.getString("alt_hosts", null), host),
            )
        val edit = prefs.edit().putString(KEY_MACS, SavedMacs.encode(listOf(mac)))
        for (key in listOf("host", "port", "token_b64", "mac_name", "alt_hosts")) edit.remove(key)
        edit.commit()
    }

    private companion object {
        const val KEY_MACS = "saved_macs"
    }
}
