package com.sidescreen.app

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class CableSwitchTest {
    private val switch = CableSwitch()

    @Test
    fun `asks once the cable has stayed in`() {
        assertFalse(switch.shouldAsk(cable = false, now = 0))
        assertFalse(switch.shouldAsk(cable = true, now = 2_000))
        assertTrue(switch.shouldAsk(cable = true, now = 4_000))
    }

    @Test
    fun `a loose plug does not count`() {
        repeat(5) {
            assertFalse(switch.shouldAsk(cable = true, now = it * 4_000L))
            assertFalse(switch.shouldAsk(cable = false, now = it * 4_000L + 2_000))
        }
    }

    @Test
    fun `keeps asking a Mac that does not answer yet, but not every time`() {
        switch.shouldAsk(cable = true, now = 0)
        switch.onNoAnswer(now = 2_000)
        assertFalse(switch.shouldAsk(cable = true, now = 4_000))
        assertTrue(switch.shouldAsk(cable = true, now = 2_000 + CableSwitch.ASK_AGAIN_MS))
    }

    @Test
    fun `rests after a connection that did not hold, unless the cable is plugged in again`() {
        switch.shouldAsk(cable = true, now = 0)
        switch.onTrouble(now = 2_000)
        assertFalse(switch.shouldAsk(cable = true, now = 60_000))
        assertTrue(switch.shouldAsk(cable = true, now = 2_000 + CableSwitch.REST_MS))

        switch.onTrouble(now = 70_000)
        switch.shouldAsk(cable = false, now = 72_000)
        switch.shouldAsk(cable = true, now = 74_000)
        assertTrue(switch.shouldAsk(cable = true, now = 76_000))
    }
}
