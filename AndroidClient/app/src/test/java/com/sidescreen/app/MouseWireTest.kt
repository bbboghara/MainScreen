package com.sidescreen.app

import android.view.MotionEvent
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class MouseWireTest {
    /** The Mac's MouseInputTests read the same bytes. */
    @Test
    fun `position, buttons and wheel`() {
        val expected = byteArrayOf(26, 2, 0, 0, 0, 63, 0, 0, -128, 62, 0, 0, -128, -65, 0, 0, 0, 64)
        assertArrayEquals(expected, MouseWire.encode(0.5f, 0.25f, MotionEvent.BUTTON_SECONDARY, -1f, 2f))
    }

    @Test
    fun `a drag past the edge stays on the screen`() {
        assertArrayEquals(MouseWire.encode(0f, 1f, 1, 0f, 0f), MouseWire.encode(-0.2f, 1.3f, 1, 0f, 0f))
    }

    @Test
    fun `the buttons have Android's bits, without back and forward`() {
        val all = MotionEvent.BUTTON_PRIMARY or MotionEvent.BUTTON_SECONDARY or MotionEvent.BUTTON_TERTIARY
        assertEquals(MouseWire.BUTTONS, all)
        assertEquals(0, MouseWire.encode(0f, 0f, MotionEvent.BUTTON_BACK, 0f, 0f)[1].toInt())
    }
}
