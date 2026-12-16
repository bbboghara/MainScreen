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
    fun `pairing is proved without sending the key`() {
        val token = ByteArray(32) { 7 }
        val message = TypingWire.encodeProofs(listOf(ByteArray(32), token), secret)
        assertEquals(2 + 2 * 32, message.size)
        assertArrayEquals(byteArrayOf(27, 2), message.copyOf(2))
        // The same value is in the Mac app's tests.
        assertEquals(
            "adbf4765a62c4b2c54134dc3613f74954fa30783ffb4025b0bdaaab7acedd635",
            message.drop(2 + 32).joinToString("") { "%02x".format(it) },
        )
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
        assertEquals(TypingStatus.NEEDS_PROOF, TypingStatus.of(4))
        assertEquals(TypingStatus.NOT_PAIRED, TypingStatus.of(5))
        assertEquals(TypingStatus.INPUT_OFF, TypingStatus.of(99))
    }

    private fun TypedText.write(
        word: String,
        before: String = "",
    ) = update(before + word, before.length + word.length, before.length, before.length + word.length)

    private fun TypedText.settle(text: String) = update(text, text.length)

    @Test
    fun `latin letters go out as typed and corrections delete back`() {
        val text = TypedText()
        assertEquals(TypedText.Edit(text = "t"), text.write("t"))
        assertEquals(TypedText.Edit(text = "eh"), text.write("teh"))
        assertEquals(TypedText.Edit(), text.settle("teh"))
        assertEquals(TypedText.Edit(backspaces = 2, text = "he "), text.settle("the "))
        assertEquals(TypedText.Edit(text = "x"), text.write("x", before = "the "))
        assertEquals(TypedText.Edit(backspaces = 1), text.settle("the "))
    }

    @Test
    fun `a change inside the text moves the cursor there and back`() {
        val text = TypedText()
        text.settle("one two")
        assertEquals(TypedText.Edit(move = -4), text.update("one two", 3))
        assertEquals(TypedText.Edit(text = "s"), text.update("ones two", 4))
        assertEquals(TypedText.Edit(move = 2, backspaces = 1, text = "T", moveAfter = -2), text.update("ones Two", 4))
        assertEquals(TypedText.Edit(move = 4), text.update("ones Two", 8))
    }

    @Test
    fun `other scripts wait until they are settled`() {
        val text = TypedText()
        assertEquals(TypedText.Edit(text = "na"), text.write("na"))
        assertEquals(TypedText.Edit(backspaces = 2), text.write("ન"))
        assertEquals("ન", text.waiting)
        assertEquals(TypedText.Edit(text = "નમસ્તે"), text.settle("નમસ્તે"))
        assertEquals("", text.waiting)
        assertEquals(TypedText.Edit(text = " "), text.settle("નમસ્તે "))
    }

    @Test
    fun `a settled word that is picked up again stays on the Mac`() {
        val text = TypedText()
        text.settle("નમસ્તે")
        assertEquals(TypedText.Edit(), text.write("નમસ્તે"))
        assertEquals("", text.waiting)
    }

    @Test
    fun `only letters of other scripts are left alone`() {
        assertEquals(0, TypedText.endOfOtherScript("hello é 🙂 ❤\uFE0F"))
        assertEquals(3, TypedText.endOfOtherScript("a ન b"))
        assertEquals(6, TypedText.endOfOtherScript("નમસ્તે ok"))
    }

    @Test
    fun `the character before the cursor is a whole emoji`() {
        assertEquals(1, TypedText.previousCharacter("a🙂", 3))
        assertEquals(0, TypedText.previousCharacter("a", 1))
    }

    @Test
    fun `an emoji is one delete`() {
        val text = TypedText()
        text.settle("a🙂")
        assertEquals(TypedText.Edit(backspaces = 1), text.settle("a"))
    }
}
