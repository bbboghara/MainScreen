package com.sidescreen.app

/** How the tablet reaches the Mac, in the same words the Mac uses. */
enum class ConnectionLink(val label: String) {
    USB("USB cable"),
    WIRELESS_DEBUGGING("Wireless debugging"),
    WIFI("Wi-Fi"),
    VPN("Wi-Fi (VPN)"),
    ;

    companion object {
        /**
         * In USB mode the Mac is on the tablet's own loopback address, through adb
         * reverse. adb itself can run over a cable or over wireless debugging.
         */
        fun of(
            host: String,
            cable: Boolean,
        ): ConnectionLink =
            when {
                host == "localhost" || host == "::1" || host.startsWith("127.") ->
                    if (cable) USB else WIRELESS_DEBUGGING
                SavedMacs.isVpnAddress(host) -> VPN
                else -> WIFI
            }
    }
}
