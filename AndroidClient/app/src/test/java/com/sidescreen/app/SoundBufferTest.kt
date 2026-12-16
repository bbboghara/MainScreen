package com.sidescreen.app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class SoundBufferTest {
    private var time = 0L
    private val buffer = SoundBuffer { time }

    private fun put(count: Int) = repeat(count) { buffer.put(byteArrayOf(it.toByte())) }

    @Test
    fun `waits for a few packets and then keeps their order`() {
        put(SoundBuffer.MIN_TARGET - 1)
        assertNull(buffer.poll())
        buffer.put(byteArrayOf(9))
        assertArrayEquals(byteArrayOf(0), buffer.poll())
        assertArrayEquals(byteArrayOf(1), buffer.poll())
        assertArrayEquals(byteArrayOf(9), buffer.poll())
        assertNull(buffer.poll())
    }

    @Test
    fun `holds more back on an uneven link, but not after a silent Mac`() {
        put(3)
        repeat(4) { buffer.poll() }
        time += 100
        put(1)
        assertEquals(SoundBuffer.MIN_TARGET + 1, buffer.target)

        put(3)
        repeat(5) { buffer.poll() }
        time += 5_000
        put(1)
        assertEquals(SoundBuffer.MIN_TARGET + 1, buffer.target)
    }

    @Test
    fun `a burst after a stall is cut down`() {
        put(60)
        assertTrue(buffer.size <= SoundBuffer.MIN_TARGET + SoundBuffer.MAX_EXTRA)
    }

    @Test
    fun `does not fall behind when the Mac's clock is faster`() {
        put(SoundBuffer.MIN_TARGET + 5)
        repeat(SoundBuffer.COUNT * 10) {
            assertNotNull(buffer.poll())
            put(1)
        }
        assertEquals(SoundBuffer.MIN_TARGET + 1, buffer.size)
    }

    @Test
    fun `nothing is left after the sound went back to the Mac`() {
        put(10)
        buffer.clear()
        assertNull(buffer.poll())
        assertEquals(0, buffer.size)
    }

    @Test
    fun `closing ends the wait`() {
        val waiting = Thread { assertNull(buffer.take()) }.apply { start() }
        buffer.close()
        waiting.join(2_000)
        assertTrue(!waiting.isAlive)
    }

    @Test
    fun `the messages are what the Mac expects`() {
        assertArrayEquals(byteArrayOf(36, 1), SoundWire.output(true))
        assertArrayEquals(byteArrayOf(36, 0), SoundWire.output(false))
        val (head, skip, roll) = SoundWire.decoderSetup()
        assertEquals("OpusHead", String(head, 0, 8, Charsets.US_ASCII))
        assertEquals(19, head.size)
        assertEquals(8, skip.size)
        assertEquals(8, roll.size)
    }
}
