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
        policy.onConnected(0)
        val waits = listOf(policy.onDropped(SessionEnd.LOST, long)) + List(200) { policy.onAttemptFailed() }
        assertEquals(listOf(1_000L, 2_000L, 3_000L, 5_000L, 5_000L), waits.take(5))
        assertEquals(5_000L, waits.last())
    }

    @Test
    fun `a session that lasted starts over`() {
        repeat(5) { policy.onAttemptFailed() }
        policy.onConnected(0)
        assertEquals(1_000L, policy.onDropped(SessionEnd.SILENT, long))
    }

    @Test
    fun `gives up when the Mac keeps closing new connections`() {
        var now = 0L
        policy.onConnected(now)
        now += long
        // Another tablet connects: ours is thrown out, and the two take turns.
        assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, now))
        repeat(ReconnectPolicy.MAX_SHORT_SESSIONS - 1) {
            policy.onConnected(now)
            now += 1_000
            assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, now))
        }
        policy.onConnected(now)
        assertNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, now + 1_000))
    }

    @Test
    fun `a bad network is not mistaken for another tablet`() {
        repeat(20) {
            policy.onConnected(0)
            assertNotNull(policy.onDropped(SessionEnd.LOST, 1_000))
            policy.onConnected(0)
            assertNotNull(policy.onDropped(SessionEnd.SILENT, 1_000))
        }
    }

    @Test
    fun `a Mac that restarts several times is not mistaken for another tablet`() {
        repeat(20) {
            policy.onConnected(0)
            assertNotNull(policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
            policy.onAttemptFailed()
        }
    }

    @Test
    fun `connecting by hand gives it a fresh start`() {
        repeat(ReconnectPolicy.MAX_SHORT_SESSIONS) {
            policy.onConnected(0)
            policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000)
        }
        policy.reset()
        policy.onConnected(0)
        assertEquals(1_000L, policy.onDropped(SessionEnd.CLOSED_BY_MAC, 1_000))
    }
}
