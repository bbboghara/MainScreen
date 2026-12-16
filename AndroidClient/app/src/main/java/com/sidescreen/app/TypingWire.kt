package com.sidescreen.app

import android.view.KeyEvent
import java.io.ByteArrayOutputStream

/** Whether the Mac lets this tablet type, see TypingStatus on the Mac. */
enum class TypingStatus {
    ALLOWED,

    /** Plain Wi-Fi: the stream is not encrypted, so typing would be readable. */
    NEEDS_PRIVATE_LINK,
    INPUT_OFF,
    NEEDS_ACCESSIBILITY,
    ;

    companion object {
        /** A reason this version does not know still means no. */
        fun of(wire: Int): TypingStatus = entries.getOrElse(wire) { INPUT_OFF }
    }
}

/** Keys that are not characters. The numbers are shared with SpecialKey on the Mac. */
object MacKey {
    const val ESCAPE = 128
    const val TAB = 129
    const val ENTER = 130
    const val BACKSPACE = 131
    const val FORWARD_DELETE = 132
    const val LEFT = 133
    const val RIGHT = 134
    const val UP = 135
    const val DOWN = 136
    const val HOME = 137
    const val END = 138
    const val PAGE_UP = 139
    const val PAGE_DOWN = 140
    const val F1 = 141
    const val SHIFT = 153
    const val CONTROL = 154
    const val OPTION = 155
    const val COMMAND = 156

    const val MOD_SHIFT = 1
    const val MOD_CONTROL = 2
    const val MOD_OPTION = 4
    const val MOD_COMMAND = 8

    const val ACTION_DOWN = 0
    const val ACTION_UP = 1
    const val ACTION_TAP = 2

    /** The Mac key for an Android key that is not a character, or null. */
    fun of(keyCode: Int): Int? =
        when (keyCode) {
            KeyEvent.KEYCODE_ESCAPE -> ESCAPE
            KeyEvent.KEYCODE_TAB -> TAB
            KeyEvent.KEYCODE_ENTER, KeyEvent.KEYCODE_NUMPAD_ENTER -> ENTER
            KeyEvent.KEYCODE_DEL -> BACKSPACE
            KeyEvent.KEYCODE_FORWARD_DEL -> FORWARD_DELETE
            KeyEvent.KEYCODE_DPAD_LEFT -> LEFT
            KeyEvent.KEYCODE_DPAD_RIGHT -> RIGHT
            KeyEvent.KEYCODE_DPAD_UP -> UP
            KeyEvent.KEYCODE_DPAD_DOWN -> DOWN
            KeyEvent.KEYCODE_MOVE_HOME -> HOME
            KeyEvent.KEYCODE_MOVE_END -> END
            KeyEvent.KEYCODE_PAGE_UP -> PAGE_UP
            KeyEvent.KEYCODE_PAGE_DOWN -> PAGE_DOWN
            in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12 -> F1 + keyCode - KeyEvent.KEYCODE_F1
            else -> modifierKey(keyCode)
        }

    private fun modifierKey(keyCode: Int): Int? =
        when (keyCode) {
            KeyEvent.KEYCODE_SHIFT_LEFT, KeyEvent.KEYCODE_SHIFT_RIGHT -> SHIFT
            KeyEvent.KEYCODE_CTRL_LEFT, KeyEvent.KEYCODE_CTRL_RIGHT -> CONTROL
            KeyEvent.KEYCODE_ALT_LEFT, KeyEvent.KEYCODE_ALT_RIGHT -> OPTION
            KeyEvent.KEYCODE_META_LEFT, KeyEvent.KEYCODE_META_RIGHT -> COMMAND
            else -> null
        }

    fun modifiers(metaState: Int): Int {
        var result = 0
        if (metaState and KeyEvent.META_SHIFT_ON != 0) result = result or MOD_SHIFT
        if (metaState and KeyEvent.META_CTRL_ON != 0) result = result or MOD_CONTROL
        if (metaState and KeyEvent.META_ALT_ON != 0) result = result or MOD_OPTION
        if (metaState and KeyEvent.META_META_ON != 0) result = result or MOD_COMMAND
        return result
    }
}

/** The typing messages, see TypingCodec on the Mac. */
object TypingWire {
    const val MESSAGE_REQUEST = 28
    const val MESSAGE_STATUS = 29
    const val MESSAGE_TEXT = 30
    const val MESSAGE_KEY = 31
    const val SECRET_LENGTH = 8

    /** The Mac takes 4096 bytes at a time, and a character needs up to four. */
    private const val MAX_CODE_POINTS = 1000

    /** [text] as one or more messages; empty for no text. */
    fun encodeText(
        secret: ByteArray,
        text: String,
    ): ByteArray {
        val out = ByteArrayOutputStream()
        var start = 0
        while (start < text.length) {
            val count = minOf(MAX_CODE_POINTS, text.codePointCount(start, text.length))
            val end = text.offsetByCodePoints(start, count)
            val bytes = text.substring(start, end).toByteArray(Charsets.UTF_8)
            out.write(MESSAGE_TEXT)
            out.write(secret)
            out.write(bytes.size shr 8)
            out.write(bytes.size and 0xFF)
            out.write(bytes)
            start = end
        }
        return out.toByteArray()
    }

    fun encodeKey(
        secret: ByteArray,
        key: Int,
        modifiers: Int,
        action: Int,
    ): ByteArray =
        byteArrayOf(MESSAGE_KEY.toByte()) + secret +
            byteArrayOf(key.toByte(), modifiers.toByte(), action.toByte())
}

/**
 * Follows the word the on-screen keyboard is still working on.
 *
 * Latin letters go to the Mac as they are typed, and a correction deletes back
 * to where the word differs. Other scripts wait until the keyboard settles on
 * the text: one letter there can replace several, and how much a Mac app
 * deletes at a time differs, so corrections would garble it.
 */
class ComposingText {
    data class Edit(val backspaces: Int, val text: String)

    /** What the Mac already has of the current word. */
    private var sent = ""

    /** The current word, when it is waiting here. */
    var waiting = ""
        private set

    /** What was last settled, while a correction can still delete it. */
    private var settled = ""

    val isWriting get() = sent.isNotEmpty() || waiting.isNotEmpty()

    fun update(text: String): Edit {
        if (text.all { it in ' '..LAST_LATIN }) {
            waiting = ""
            return replaceSent(text)
        }
        waiting = text
        return replaceSent("")
    }

    fun commit(text: String): Edit {
        waiting = ""
        settled = if (text.all { it in ' '..LAST_LATIN }) text else ""
        return replaceSent(text).also { sent = "" }
    }

    /** The keyboard puts [text] in place of the last [count] characters. */
    fun replace(
        count: Int,
        text: String,
    ): Edit {
        if (!isWriting) sent = settled
        return commit(waiting.ifEmpty { sent }.dropLast(count) + text)
    }

    /** The keyboard leaves the word as it is. */
    fun finish(): Edit = if (isWriting) commit(waiting.ifEmpty { sent }) else Edit(0, "")

    fun reset() {
        sent = ""
        waiting = ""
        settled = ""
    }

    private fun replaceSent(text: String): Edit {
        val same = sent.commonPrefixWith(text).length
        val edit = Edit(sent.length - same, text.substring(same))
        sent = text
        return edit
    }

    private companion object {
        /** Up to here every letter is one character and one delete. */
        const val LAST_LATIN = 'ɏ'
    }
}
