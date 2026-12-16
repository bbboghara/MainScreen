package com.sidescreen.app

import org.junit.Assert.assertArrayEquals
import org.junit.Test

class LinkProbeTest {
    @Test
    fun `the number goes back as it came`() {
        assertArrayEquals(byteArrayOf(33, 0, 0, 0, 0, 0, 0, 1, 2), LinkProbe.answer(258))
    }
}
