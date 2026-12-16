package com.sidescreen.app

/**
 * When to ask the Mac over the cable whether the running wireless connection
 * can move there.
 *
 * A cable alone says little: it may only charge, or lead to a computer without
 * Main Screen. So the Mac has to answer over it first, and the picture stays
 * where it is until then.
 */
class CableSwitch {
    private var timesSeen = 0
    private var notBefore = 0L

    /** Called every [CHECK_MS] with whether a cable is there. */
    fun shouldAsk(
        cable: Boolean,
        now: Long,
    ): Boolean {
        if (!cable) {
            // Plugging it in again is a reason to try again.
            timesSeen = 0
            notBefore = 0
            return false
        }
        timesSeen++
        return timesSeen >= STEADY_CHECKS && now >= notBefore
    }

    /** Nobody answered: the Mac may still be setting up its end, or its app is restarting. */
    fun onNoAnswer(now: Long) {
        notBefore = now + ASK_AGAIN_MS
    }

    /** It connected, but soon dropped, as with a bad cable. Wireless stays for a while. */
    fun onTrouble(now: Long) {
        notBefore = now + REST_MS
    }

    companion object {
        const val CHECK_MS = 2_000L
        const val STEADY_CHECKS = 2
        const val ASK_AGAIN_MS = 5_000L
        const val REST_MS = 60_000L

        /** A connection over the cable that ended sooner did not hold. */
        const val HELD_MS = 30_000L
    }
}
