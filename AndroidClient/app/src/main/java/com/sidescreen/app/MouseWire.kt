package com.sidescreen.app

import java.nio.ByteBuffer
import java.nio.ByteOrder

/** The messages for a mouse or touchpad, see MouseMessage on the Mac. */
object MouseWire {
    /** To the Mac: "do you take mouse messages?" The same byte back means yes. */
    const val MESSAGE_SUPPORT = 25
    const val MESSAGE_MOUSE = 26

    /** Left, right and middle: the bits of MotionEvent.getButtonState, which are the Mac app's too. */
    const val BUTTONS = 7

    /**
     * @param x position on the screen, from 0 to 1
     * @param buttons the ones held down now
     * @param wheelX notches to the right since the last message
     * @param wheelY notches up since the last message
     */
    fun encode(
        x: Float,
        y: Float,
        buttons: Int,
        wheelX: Float,
        wheelY: Float,
    ): ByteArray =
        ByteBuffer
            .allocate(18)
            .order(ByteOrder.LITTLE_ENDIAN)
            .put(MESSAGE_MOUSE.toByte())
            .put((buttons and BUTTONS).toByte())
            .putFloat(x.coerceIn(0f, 1f))
            .putFloat(y.coerceIn(0f, 1f))
            .putFloat(wheelX)
            .putFloat(wheelY)
            .array()
}
