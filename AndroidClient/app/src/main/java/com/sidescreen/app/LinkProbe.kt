package com.sidescreen.app

import java.nio.ByteBuffer

/**
 * Lets the Mac measure the link, for its Auto quality: it sends numbers between the frames
 * and gets them back. See LinkMeter in the Mac app.
 */
object LinkProbe {
    /** To the Mac: "I return probes." Macs that predate this skip the byte. */
    const val MESSAGE_SUPPORT = 32

    /** Both ways, with the 8 bytes of the number. */
    const val MESSAGE_PROBE = 33

    fun answer(number: Long): ByteArray =
        ByteBuffer
            .allocate(9)
            .put(MESSAGE_PROBE.toByte())
            .putLong(number)
            .array()
}
