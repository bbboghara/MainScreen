package com.sidescreen.app

/** How the tablet reaches the Mac, in the same words the Mac uses. */
enum class ConnectionLink(val label: String) {
    USB("USB"),
    WIFI("Wi-Fi"),
    VPN("Wi-Fi (VPN)"),
    ;

    companion object {
        /** Over USB the Mac is on the tablet's own loopback address, through adb reverse. */
        fun of(host: String): ConnectionLink =
            when {
                host == "localhost" || host == "::1" || host.startsWith("127.") -> USB
                SavedMacs.isVpnAddress(host) -> VPN
                else -> WIFI
            }
    }
}
