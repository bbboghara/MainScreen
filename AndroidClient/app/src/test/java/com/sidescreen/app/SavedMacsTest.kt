package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class SavedMacsTest {
    private fun token(fill: Int) = SavedMac.encodeToken(ByteArray(32) { fill.toByte() })

    private fun mac(
        name: String = "Mac mini",
        host: String = "192.168.1.10",
        fill: Int = 1,
        alt: List<String> = emptyList(),
        label: String? = null,
    ) = SavedMac(name, host, 54321, token(fill), alt, label)

    @Test fun aNewMacGoesFirstAndKeepsTheOthers() {
        val first = mac()
        val second = mac(name = "MacBook", host = "192.168.1.20", fill = 2)
        assertEquals(listOf(second, first), SavedMacs.add(listOf(first), second).list)
    }

    @Test fun pairingAgainUpdatesTheEntryInsteadOfAddingOne() {
        val saved = mac(label = "Desk")
        val added = SavedMacs.add(listOf(saved), mac(host = "192.168.1.77"))
        assertEquals(1, added.list.size)
        assertEquals(saved.id, added.mac.id)
        assertEquals("Desk", added.mac.displayName)
        assertEquals("192.168.1.77", added.mac.host)
    }

    @Test fun aResetTokenReplacesTheOldOne() {
        val added = SavedMacs.add(listOf(mac(fill = 1)), mac(fill = 9))
        assertEquals(listOf(token(9)), added.list.map { it.tokenB64 })
    }

    @Test fun aMacThatEncryptedIsRememberedAsSuch() {
        val saved = mac().copy(encrypts = true)
        assertTrue(SavedMacs.add(listOf(saved), saved).mac.encrypts)
        // Paired again with the QR code of an older Mac app.
        assertFalse(SavedMacs.add(listOf(saved), mac(host = "192.168.1.77")).mac.encrypts)
        assertTrue(SavedMacs.decode(SavedMacs.encode(listOf(saved))).single().encrypts)
        assertFalse(SavedMacs.decode(SavedMacs.encode(listOf(mac()))).single().encrypts)
    }

    @Test fun anotherMacOnAReusedAddressStaysSeparate() {
        val added = SavedMacs.add(listOf(mac()), mac(name = "MacBook", fill = 2))
        assertEquals(2, added.list.size)
    }

    @Test fun twoMacsWithTheSameNameStaySeparate() {
        val added = SavedMacs.add(listOf(mac()), mac(host = "192.168.1.20", fill = 2))
        assertEquals(2, added.list.size)
    }

    @Test fun connectingAgainMovesTheMacToTheTopUnchanged() {
        val a = mac(alt = listOf("100.100.1.2", "10.8.0.2"))
        val b = mac(name = "MacBook", host = "192.168.1.20", fill = 2)
        assertEquals(listOf(a, b), SavedMacs.add(listOf(b, a), a).list)
    }

    @Test fun pairingByVpnAddressKeepsTheLocalOneFirst() {
        assertEquals(
            listOf("192.168.1.10", "100.100.1.2"),
            SavedMacs.mergeAddresses(listOf("192.168.1.10"), listOf("100.100.1.2")),
        )
    }

    @Test fun pairingByLocalAddressKeepsTheVpnOne() {
        assertEquals(
            listOf("192.168.1.10", "100.100.1.2"),
            SavedMacs.mergeAddresses(listOf("100.100.1.2"), listOf("192.168.1.10")),
        )
    }

    @Test fun anOldLocalAddressIsDropped() {
        assertEquals(
            listOf("192.168.1.77", "100.100.1.2"),
            SavedMacs.mergeAddresses(listOf("192.168.1.10", "100.100.1.2"), listOf("192.168.1.77")),
        )
    }

    @Test fun addressesOfAnyOtherVpnAreKeptToo() {
        assertEquals(
            listOf("192.168.1.77", "10.8.0.2"),
            SavedMacs.mergeAddresses(listOf("192.168.1.10", "10.8.0.2"), listOf("192.168.1.77")),
        )
    }

    @Test fun twoMacsWithoutANameStaySeparateOnAReusedAddress() {
        for (name in listOf("", "Mac")) {
            val added = SavedMacs.add(listOf(mac(name = name, label = "Desk")), mac(name = name, fill = 2))
            assertEquals(2, added.list.size)
        }
    }

    @Test fun vpnAddresses() {
        for (host in listOf("100.64.0.1", "100.127.255.255", "mini.tail1234.ts.net")) {
            assertTrue(host, SavedMacs.isVpnAddress(host))
        }
        for (host in listOf("192.168.1.10", "100.63.0.1", "100.128.0.1", "mac.local", "100.64.0")) {
            assertFalse(host, SavedMacs.isVpnAddress(host))
        }
    }

    @Test fun renamingAndRemovingTouchOneMac() {
        val a = mac()
        val b = mac(name = "MacBook", host = "192.168.1.20", fill = 2)
        assertEquals(listOf("Desk", "MacBook"), SavedMacs.rename(listOf(a, b), a.id, " Desk ").map { it.displayName })
        assertEquals(listOf("Mac mini", "MacBook"), SavedMacs.rename(listOf(a, b), a.id, " ").map { it.displayName })
        assertEquals(listOf(b), SavedMacs.remove(listOf(a, b), a.id))
    }

    @Test fun aMacWithoutANameAsksForOne() {
        assertTrue(mac(name = "").needsName)
        assertEquals("Mac", mac(name = "").displayName)
        assertFalse(mac(name = "", label = "Desk").needsName)
        assertFalse(mac().needsName)
    }

    @Test fun theListSurvivesBeingStored() {
        val list = listOf(mac(alt = listOf("100.100.1.2"), label = "Büro \"1\""), mac(name = "MacBook", fill = 2))
        assertEquals(list, SavedMacs.decode(SavedMacs.encode(list)))
        assertEquals(emptyList<SavedMac>(), SavedMacs.decode(null))
        assertEquals(emptyList<SavedMac>(), SavedMacs.decode("not json"))
    }

    @Test fun oneBrokenEntryDoesNotCostTheOthers() {
        val good = mac()
        val raw = SavedMacs.encode(listOf(mac(fill = 2).copy(tokenB64 = "short"), good))
        assertEquals(listOf(good), SavedMacs.decode(raw))
    }

    @Test fun theTokenStaysOutOfLogs() {
        assertFalse(mac().toString().contains(token(1)))
    }
}
