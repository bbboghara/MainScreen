package com.sidescreen.app

import android.view.KeyEvent
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

class TypingWireTest {
    private val secret = ByteArray(8) { (it + 1).toByte() }

    @Test
    fun `text carries the secret and its length in bytes`() {
        val message = TypingWire.encodeText(secret, "é")
        assertArrayEquals(byteArrayOf(30) + secret + byteArrayOf(0, 2) + "é".toByteArray(), message)
        assertEquals(0, TypingWire.encodeText(secret, "").size)
    }

    @Test
    fun `long text is split between characters within the Mac's limit`() {
        val text = "🙂".repeat(1500)
        val message = TypingWire.encodeText(secret, text)
        var at = 0
        var read = ""
        while (at < message.size) {
            assertEquals(30, message[at].toInt())
            val length = (message[at + 9].toInt() and 0xFF shl 8) or (message[at + 10].toInt() and 0xFF)
            assertEquals(true, length in 1..4096)
            read += String(message, at + 11, length, Charsets.UTF_8)
            at += 11 + length
        }
        assertEquals(text, read)
    }

    @Test
    fun `a key is secret, key, modifiers and action`() {
        val message = TypingWire.encodeKey(secret, MacKey.TAB, MacKey.MOD_COMMAND, MacKey.ACTION_TAP)
        assertArrayEquals(byteArrayOf(31) + secret + byteArrayOf(129.toByte(), 8, 2), message)
    }

    @Test
    fun `android keys become mac keys`() {
        assertEquals(MacKey.BACKSPACE, MacKey.of(KeyEvent.KEYCODE_DEL))
        assertEquals(152, MacKey.of(KeyEvent.KEYCODE_F12))
        assertEquals(MacKey.COMMAND, MacKey.of(KeyEvent.KEYCODE_META_RIGHT))
        assertNull(MacKey.of(KeyEvent.KEYCODE_BACK))
        assertNull(MacKey.of(KeyEvent.KEYCODE_A))
        assertEquals(
            MacKey.MOD_COMMAND or MacKey.MOD_SHIFT,
            MacKey.modifiers(KeyEvent.META_META_ON or KeyEvent.META_SHIFT_ON),
        )
    }

    @Test
    fun `an unknown status is a no`() {
        assertEquals(TypingStatus.ALLOWED, TypingStatus.of(0))
        assertEquals(TypingStatus.NEEDS_PRIVATE_LINK, TypingStatus.of(1))
        assertEquals(TypingStatus.INPUT_OFF, TypingStatus.of(99))
    }

    @Test
    fun `latin letters go out as typed and corrections delete back`() {
        val word = ComposingText()
        assertEquals(ComposingText.Edit(0, "t"), word.update("t"))
        assertEquals(ComposingText.Edit(0, "eh"), word.update("teh"))
        assertEquals(ComposingText.Edit(2, "he "), word.commit("the "))
        assertEquals(ComposingText.Edit(0, "x"), word.update("x"))
        assertEquals(ComposingText.Edit(0, ""), word.finish())
        assertEquals(ComposingText.Edit(0, ""), word.finish())
    }

    @Test
    fun `other scripts wait until they are settled`() {
        val word = ComposingText()
        assertEquals(ComposingText.Edit(0, "na"), word.update("na"))
        assertEquals(ComposingText.Edit(2, ""), word.update("ન"))
        assertEquals("ન", word.waiting)
        assertEquals(ComposingText.Edit(0, "નમસ્તે"), word.commit("નમસ્તે"))
        assertEquals("", word.waiting)
    }

    @Test
    fun `a changed word replaces the one on the Mac`() {
        val word = ComposingText()
        word.update("teh")
        assertEquals(ComposingText.Edit(2, "he"), word.replace(3, "the"))
        // Also when the keyboard has just let go of the word.
        word.update("teh")
        word.finish()
        assertEquals(ComposingText.Edit(2, "he"), word.replace(3, "the"))
        // But not once the cursor can be elsewhere.
        word.update("teh")
        word.finish()
        word.reset()
        assertEquals(ComposingText.Edit(0, "the"), word.replace(3, "the"))
    }

    @Test
    fun `a changed word of another script is sent once`() {
        val word = ComposingText()
        word.update("ન")
        assertEquals(ComposingText.Edit(0, "નમ"), word.replace(1, "નમ"))
        assertEquals("", word.waiting)
    }

    @Test
    fun `waiting text is sent when the keyboard leaves it`() {
        val word = ComposingText()
        word.update("ન")
        assertEquals(ComposingText.Edit(0, "ન"), word.finish())
    }
}
