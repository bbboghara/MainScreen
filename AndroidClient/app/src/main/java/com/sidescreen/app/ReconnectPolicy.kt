package com.sidescreen.app

/** Why a running connection ended. */
enum class SessionEnd {
    /** The Mac said that another tablet has taken this one's place. */
    REPLACED,

    /** The Mac closed it: the app quit or restarted, or, with an older Mac app, another device took its place. */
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
 * only screen. The exception is another tablet, because the Mac serves one at a
 * time and the two would throw each other out forever. The Mac says when that
 * happened; an older Mac app does not, but shows it by taking the tablet back
 * and closing the connection within seconds, several times in a row.
 */
class ReconnectPolicy {
    private var failures = 0
    private var shortSessions = 0

    /** The user connects or disconnects: earlier trouble no longer counts. */
    fun reset() {
        failures = 0
        shortSessions = 0
    }

    /**
     * @param lastedMs how long the connection was up
     * @return how long to wait, or null to give up.
     */
    fun onDropped(
        end: SessionEnd,
        lastedMs: Long,
    ): Long? {
        if (end == SessionEnd.REPLACED) return null
        if (lastedMs >= STABLE_SESSION_MS) reset()
        // Someone trying out resolutions on the Mac restarts it too, but not this fast.
        if (lastedMs >= SHORT_SESSION_MS) {
            shortSessions = 0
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
        const val SHORT_SESSION_MS = 6_000L
        const val MAX_SHORT_SESSIONS = 3
        private val DELAYS_MS = longArrayOf(1_000, 2_000, 3_000, 5_000)
    }
}
