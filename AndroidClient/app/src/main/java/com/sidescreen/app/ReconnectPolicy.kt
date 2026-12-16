package com.sidescreen.app

/** Why a running connection ended. */
enum class SessionEnd {
    /** The Mac closed it: the app quit or restarted, or another device took its place. */
    CLOSED_BY_MAC,

    /** Nothing arrived for [StreamClient.SILENCE_TIMEOUT_MS], although the Mac answers a ping every second. */
    SILENT,

    /** Anything else, such as the tablet leaving the network. */
    LOST,
}

/**
 * How long to wait before connecting again after a drop.
 *
 * It keeps trying for as long as the app is open: the tablet may be the Mac's
 * only screen. The one exception is a Mac that takes the tablet back and closes
 * the connection again, several times in a row. The Mac serves one tablet, so
 * that is most likely a second one doing the same, and the two would throw each
 * other out forever.
 */
class ReconnectPolicy {
    private var failures = 0
    private var shortSessions = 0
    private var connectedAt = 0L

    /** The user connects or disconnects: earlier trouble no longer counts. */
    fun reset() {
        failures = 0
        shortSessions = 0
    }

    fun onConnected(nowMs: Long) {
        connectedAt = nowMs
    }

    /** @return how long to wait, or null to give up. */
    fun onDropped(
        end: SessionEnd,
        nowMs: Long,
    ): Long? {
        if (nowMs - connectedAt >= STABLE_SESSION_MS) {
            reset()
        } else if (end == SessionEnd.CLOSED_BY_MAC) {
            shortSessions++
            if (shortSessions >= MAX_SHORT_SESSIONS) return null
        }
        return nextDelay()
    }

    /** The Mac could not be reached, so no other tablet is using it either. */
    fun onAttemptFailed(): Long {
        shortSessions = 0
        return nextDelay()
    }

    private fun nextDelay(): Long = DELAYS_MS[failures.coerceAtMost(DELAYS_MS.lastIndex)].also { failures++ }

    companion object {
        const val STABLE_SESSION_MS = 30_000L
        const val MAX_SHORT_SESSIONS = 3
        private val DELAYS_MS = longArrayOf(1_000, 2_000, 3_000, 5_000)
    }
}
