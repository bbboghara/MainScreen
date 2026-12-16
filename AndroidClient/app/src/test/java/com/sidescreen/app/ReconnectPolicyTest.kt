package com.sidescreen.app

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Test

class ReconnectPolicyTest {
    private val policy = ReconnectPolicy()
    private val long = ReconnectPolicy.STABLE_SESSION_MS

    @Test
    fun `waits longer after each failure, up to five seconds, and never gives up`() {
        val waits = listOf(policy.onDropped(SessionEnd.LOST, long)) + List(200) { policy.onAttemptFailed() }
        assertEquals(listOf(1_000L, 2_000L, 3_000L, 5_000L, 5_000L), waits.take(5))
        assertEquals(5_000L, waits.last())
    }

    @Test
    fun `a session that lasted starts over`() {
        repeat(5) { policy.onAttemptFailed() }
        assertEquals(1_000L, policy.onDropped(SessionEnd.SILENT, long))
    }

    @Test
    fun `leaves the Mac to the tablet that took over`() {
        assertNull(policy.onDropped(SessionEnd.REPLACED, long))
        assertNull(policy.onDropped(SessionEnd.REPLACED, 500))
    }

    @Test
    fun `gives up when the Mac keeps closing new connections`() {
        // An older Mac app does not say that another tablet took over.
        assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, long))
        repeat(ReconnectPolicy.MAX_SHORT_SESSIONS - 1) {
            assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
        }
        assertNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
    }

    @Test
    fun `a bad network is not mistaken for another tablet`() {
        repeat(20) {
            assertNotNull(policy.onDropped(SessionEnd.LOST, 1_000))
            assertNotNull(policy.onDropped(SessionEnd.SILENT, 1_000))
        }
    }

    @Test
    fun `trying out resolutions on the Mac is not mistaken for another tablet`() {
        // Each change restarts the Mac app, and the next attempt already works.
        repeat(20) { assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, 8_000)) }
    }

    @Test
    fun `a Mac that could not be reached in between was restarting`() {
        repeat(20) {
            assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
            policy.onAttemptFailed()
        }
    }

    @Test
    fun `connecting by hand gives it a fresh start`() {
        repeat(ReconnectPolicy.MAX_SHORT_SESSIONS) { policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000) }
        policy.reset()
        assertEquals(1_000L, policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
    }
}
