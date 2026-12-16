package com.sidescreen.app

import android.view.KeyEvent
import java.io.ByteArrayOutputStream
import java.text.BreakIterator
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/** Whether the Mac lets this tablet type, see TypingStatus on the Mac. */
enum class TypingStatus {
    ALLOWED,

    /** Plain Wi-Fi: the stream is not encrypted, so typing would be readable. */
    NEEDS_PRIVATE_LINK,
    INPUT_OFF,
    NEEDS_ACCESSIBILITY,

    /** Over USB: the Mac wants to see that this tablet is paired. [StreamClient] answers it. */
    NEEDS_PROOF,
    NOT_PAIRED,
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
    const val MESSAGE_PROOF = 27
    const val MESSAGE_REQUEST = 28
    const val MESSAGE_STATUS = 29
    const val MESSAGE_TEXT = 30
    const val MESSAGE_KEY = 31
    const val SECRET_LENGTH = 8

    /** The Mac takes 4096 bytes at a time, and a character needs up to four. */
    private const val MAX_CODE_POINTS = 1000

    /** The Mac takes this many proofs for one challenge. */
    const val MAX_PROOFS = 8

    /**
     * Shows that this tablet knows the Mac's pairing key, without sending it.
     * Over USB nothing says which Mac this is, so there is a proof for each.
     *
     * @param tokens at most [MAX_PROOFS]
     */
    fun encodeProofs(
        tokens: List<ByteArray>,
        challenge: ByteArray,
    ): ByteArray {
        require(tokens.size in 1..MAX_PROOFS)
        val proofs = tokens.map { proof(it, challenge) }
        val header = byteArrayOf(MESSAGE_PROOF.toByte(), proofs.size.toByte())
        return proofs.fold(header) { message, proof -> message + proof }
    }

    private fun proof(
        token: ByteArray,
        challenge: ByteArray,
    ): ByteArray {
        val mac = Mac.getInstance("HmacSHA256")
        mac.init(SecretKeySpec(token, "HmacSHA256"))
        mac.update("typing-over-usb-1".toByteArray())
        return mac.doFinal(challenge)
    }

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
 * Follows the text the on-screen keyboard is editing, and works out the keys
 * that bring the Mac's copy in line with it.
 *
 * Latin letters go to the Mac as they are typed. Other scripts wait until the
 * keyboard settles on the word: one letter there can replace several, and how
 * much a Mac app deletes at a time differs, so corrections would garble it.
 */
class TypedText {
    /** Cursor steps (left is negative), deletions, new text, and steps again. */
    data class Edit(
        val move: Int = 0,
        val backspaces: Int = 0,
        val text: String = "",
        val moveAfter: Int = 0,
    )

    /** What the Mac has, and where its cursor is in it. */
    private var sent = ""
    private var cursor = 0

    /** The current word, when it is waiting here. */
    var waiting = ""
        private set

    fun reset() {
        sent = ""
        cursor = 0
        waiting = ""
    }

    /** [composingStart] and [composingEnd] are -1 when no word is being written. */
    fun update(
        text: String,
        selection: Int,
        composingStart: Int = -1,
        composingEnd: Int = -1,
    ): Edit {
        val word = if (composingStart in 0 until composingEnd) text.substring(composingStart, composingEnd) else ""
        // A word that is picked up again unchanged stays on the Mac.
        if (text == sent || word.all { it in ' '..LAST_LATIN }) {
            waiting = ""
            return bringTo(text, selection)
        }
        waiting = word
        val before = selection.coerceAtMost(composingStart)
        val after = (selection - composingEnd).coerceAtLeast(0)
        return bringTo(text.removeRange(composingStart, composingEnd), before + after)
    }

    private fun bringTo(
        text: String,
        selection: Int,
    ): Edit {
        val old = sent
        val from = cursor
        sent = text
        cursor = selection
        if (old == text) return Edit(move = steps(old, from, selection))

        var start = old.commonPrefixWith(text).length
        while (start > 0 && !(isBoundary(old, start) && isBoundary(text, start))) start--
        // At the end of the text, type the rest again: that needs no cursor keys.
        if (from == old.length && selection == text.length) {
            return Edit(backspaces = characters(old.substring(start)), text = text.substring(start))
        }
        var same = old.substring(start).commonSuffixWith(text.substring(start)).length
        while (same > 0 && !(isBoundary(old, old.length - same) && isBoundary(text, text.length - same))) same--
        val end = old.length - same
        val typed = text.substring(start, text.length - same)
        return Edit(
            move = steps(old, from, end),
            backspaces = characters(old.substring(start, end)),
            text = typed,
            moveAfter = steps(text, start + typed.length, selection),
        )
    }

    private fun steps(
        text: String,
        from: Int,
        to: Int,
    ): Int = if (to >= from) characters(text.substring(from, to)) else -characters(text.substring(to, from))

    private fun isBoundary(
        text: String,
        at: Int,
    ): Boolean = BreakIterator.getCharacterInstance().apply { setText(text) }.isBoundary(at)

    companion object {
        /** Up to here every letter is one character and one delete. */
        private const val LAST_LATIN = 'ɏ'

        /** As a reader counts them: an emoji of several code points is one. */
        fun characters(text: String): Int {
            val breaks = BreakIterator.getCharacterInstance().apply { setText(text) }
            var count = 0
            while (breaks.next() != BreakIterator.DONE) count++
            return count
        }

        /** Where the character before [at] starts. */
        fun previousCharacter(
            text: String,
            at: Int,
        ): Int = BreakIterator.getCharacterInstance().apply { setText(text) }.preceding(at).coerceAtLeast(0)

        /** The end of the last letter of another script, or 0. Up to there the Mac's text is left alone. */
        fun endOfOtherScript(text: CharSequence): Int {
            val last = text.indexOfLast { it > LAST_LATIN && (it.isLetter() || isVowelSign(it)) }
            return last + 1
        }

        private fun isVowelSign(character: Char) =
            character.category == CharCategory.COMBINING_SPACING_MARK ||
                (character.category == CharCategory.NON_SPACING_MARK && character !in '\uFE00'..'\uFE0F')
    }
}
