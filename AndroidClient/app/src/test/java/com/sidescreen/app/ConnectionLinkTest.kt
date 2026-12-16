package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Test

class ConnectionLinkTest {
    @Test
    fun `tells USB, Wi-Fi and VPN apart by the address`() {
        assertEquals(ConnectionLink.USB, ConnectionLink.of("127.0.0.1", cable = true))
        assertEquals(ConnectionLink.USB, ConnectionLink.of("localhost", cable = true))
        assertEquals(ConnectionLink.WIFI, ConnectionLink.of("192.168.1.20", cable = true))
        assertEquals(ConnectionLink.VPN, ConnectionLink.of("100.100.1.2", cable = true))
        assertEquals(ConnectionLink.VPN, ConnectionLink.of("mac.example.ts.net", cable = true))
    }

    @Test
    fun `names wireless debugging when USB mode runs without a cable`() {
        assertEquals(ConnectionLink.WIRELESS_DEBUGGING, ConnectionLink.of("127.0.0.1", cable = false))
        assertEquals(ConnectionLink.WIFI, ConnectionLink.of("192.168.1.20", cable = false))
        assertEquals(ConnectionLink.VPN, ConnectionLink.of("100.100.1.2", cable = false))
    }
}
