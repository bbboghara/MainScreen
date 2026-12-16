package com.sidescreen.app

import android.net.Uri
import android.util.Base64

object PairingURL {
    data class Parsed(
        val host: String,
        val port: Int,
        val token: ByteArray,
        /** Blank when the QR has no name. */
        val macName: String,
        /** Other addresses of the same Mac (its VPN address, for one), tried next to [host]. */
        val altHosts: List<String> = emptyList(),
        /** The Mac says that it encrypts. */
        val encrypts: Boolean = false,
    )

    private const val MAX_ALT_HOSTS = 4
    private val HOST_PATTERN = Regex("^[A-Za-z0-9.:-]{1,253}$")

    /**
     * The QR's optional `alt` parameter: comma-separated extra addresses. An
     * older Mac sends none; an older tablet ignores the parameter. Anything that
     * does not look like a host, repeats, or equals [primary] is dropped.
     */
    fun parseAltHosts(
        raw: String?,
        primary: String,
    ): List<String> =
        raw.orEmpty()
            .split(',')
            .map { it.trim() }
            .filter { it != primary && HOST_PATTERN.matches(it) }
            .distinct()
            .take(MAX_ALT_HOSTS)

    fun parse(url: String): Parsed? {
        val uri =
            try {
                Uri.parse(url)
            } catch (e: Exception) {
                return null
            }
        if (uri.scheme != "sidescreen") return null
        val host = uri.host ?: return null
        val port = uri.port.takeIf { it in 1..65535 } ?: return null
        val tokenB64 = uri.getQueryParameter("t") ?: return null
        val token =
            try {
                Base64.decode(tokenB64, Base64.URL_SAFE or Base64.NO_PADDING or Base64.NO_WRAP)
            } catch (e: IllegalArgumentException) {
                return null
            }
        if (token.size != 32) return null
        val name = uri.getQueryParameter("name").orEmpty().trim()
        val altHosts = parseAltHosts(uri.getQueryParameter("alt"), host)
        return Parsed(host, port, token, name, altHosts, uri.getQueryParameter("enc") == "1")
    }
}
