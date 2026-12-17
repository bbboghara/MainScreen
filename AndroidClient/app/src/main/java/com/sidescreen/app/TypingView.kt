package com.sidescreen.app

import android.content.Context
import android.text.Editable
import android.text.InputType
import android.text.Selection
import android.text.SpannableStringBuilder
import android.util.AttributeSet
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.InputMethodManager
import android.view.inputmethod.SurroundingText
import android.view.inputmethod.TextAttribute
import androidx.annotation.RequiresApi

/**
 * What the on-screen keyboard types into. It shows nothing. It remembers the
 * text typed since the cursor was last moved, because keyboards correct words
 * by their place in the text, and passes every change on.
 */
class TypingView
    @JvmOverloads
    constructor(
        context: Context,
        attrs: AttributeSet? = null,
    ) : View(context, attrs) {
        interface Listener {
            fun onEdit(edit: TypedText.Edit)

            fun onWaitingText(text: String)

            /** A key of a physical keyboard, before the on-screen keyboard sees it. */
            fun onKeyFirst(event: KeyEvent): Boolean

            fun onKeyPress(event: KeyEvent): Boolean

            fun onKeyTap(
                key: Int,
                count: Int,
            )

            fun onCommand(character: Char)
        }

        var listener: Listener? = null
        private val typed = TypedText()
        private var connection: Connection? = null
        private var finishing = false
        private val inputMethods = context.getSystemService(InputMethodManager::class.java)

        val hasText get() = !connection?.buffer.isNullOrEmpty()

        /** Sends what is still waiting, and starts afresh: the Mac's cursor may go elsewhere. */
        fun endText() {
            val hadText = hasText
            if (finishText() && hadText) inputMethods.restartInput(this)
        }

        /** @return false when it is being finished already: sending the rest can lead back here. */
        private fun finishText(): Boolean {
            if (finishing) return false
            finishing = true
            connection?.flush()
            connection?.clear()
            typed.reset()
            listener?.onWaitingText("")
            finishing = false
            return true
        }

        override fun dispatchKeyEventPreIme(event: KeyEvent): Boolean =
            listener?.onKeyFirst(event) == true || super.dispatchKeyEventPreIme(event)

        override fun onCheckIsTextEditor() = true

        override fun onCreateInputConnection(outAttrs: EditorInfo): InputConnection {
            outAttrs.inputType =
                InputType.TYPE_CLASS_TEXT or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS or
                InputType.TYPE_TEXT_FLAG_MULTI_LINE
            // No personalized learning: what is typed here can be a password.
            outAttrs.imeOptions =
                EditorInfo.IME_ACTION_NONE or
                EditorInfo.IME_FLAG_NO_ENTER_ACTION or
                EditorInfo.IME_FLAG_NO_EXTRACT_UI or
                EditorInfo.IME_FLAG_NO_FULLSCREEN or
                EditorInfo.IME_FLAG_NO_PERSONALIZED_LEARNING
            outAttrs.initialSelStart = 0
            outAttrs.initialSelEnd = 0
            // Android replaces the connection by itself too, such as for another keyboard.
            finishText()
            return Connection().also { connection = it }
        }

        private inner class Connection : BaseInputConnection(this@TypingView, true) {
            val buffer = SpannableStringBuilder()
            private var depth = 0

            init {
                Selection.setSelection(buffer, 0)
            }

            fun clear() {
                buffer.clear()
                Selection.setSelection(buffer, 0)
            }

            /** Also in the middle of a batch, which would otherwise end with nothing left to send. */
            fun flush() {
                removeComposingSpans(buffer)
                passOn()
            }

            override fun closeConnection() {
                depth = 0
                super.closeConnection()
            }

            override fun getEditable(): Editable = buffer

            private val cursor get() = Selection.getSelectionStart(buffer).coerceAtLeast(0)

            /**
             * Leaves out words of other scripts that are on the Mac already, so
             * that the keyboard does not try to change them.
             */
            override fun getTextBeforeCursor(
                length: Int,
                flags: Int,
            ): CharSequence {
                val writing = getComposingSpanStart(buffer)
                val settled = if (writing in 0..cursor) writing else cursor
                val start = TypedText.endOfOtherScript(buffer.subSequence(0, settled))
                return buffer.substring(maxOf(start, cursor - length.coerceAtLeast(0)), cursor)
            }

            @RequiresApi(31)
            override fun getSurroundingText(
                beforeLength: Int,
                afterLength: Int,
                flags: Int,
            ): SurroundingText {
                val before = getTextBeforeCursor(beforeLength, flags)
                val selected = getSelectedText(flags) ?: ""
                val after = getTextAfterCursor(afterLength, flags) ?: ""
                return SurroundingText(
                    "$before$selected$after",
                    before.length,
                    before.length + selected.length,
                    cursor - before.length,
                )
            }

            /** A keyboard may make one change in several steps; only the result counts. */
            private inline fun edit(change: () -> Boolean): Boolean {
                depth++
                val done = change()
                depth--
                if (depth == 0) passOn()
                return done
            }

            private fun passOn() {
                // One that was replaced can still be told to finish.
                if (connection !== this) return
                val start = getComposingSpanStart(buffer)
                val end = getComposingSpanEnd(buffer)
                val cursor = Selection.getSelectionEnd(buffer).coerceAtLeast(0)
                val edit = typed.update(buffer.toString(), cursor, start, end)
                val anchor = Selection.getSelectionStart(buffer).coerceAtLeast(0)
                inputMethods.updateSelection(this@TypingView, anchor, cursor, start, end)
                listener?.onWaitingText(typed.waiting)
                if (edit != TypedText.Edit()) listener?.onEdit(edit)
                // An editor may indent the new line by itself, and long text is slow to compare.
                if ('\n' in edit.text || (start < 0 && buffer.length > MAX_LENGTH)) endText()
            }

            override fun beginBatchEdit(): Boolean {
                depth++
                return true
            }

            override fun endBatchEdit(): Boolean {
                if (depth > 0 && --depth == 0) passOn()
                return depth > 0
            }

            override fun setComposingText(
                text: CharSequence,
                newCursorPosition: Int,
            ) = edit { super.setComposingText(text, newCursorPosition) }

            override fun commitText(
                text: CharSequence,
                newCursorPosition: Int,
            ) = edit { super.commitText(text, newCursorPosition) }

            override fun finishComposingText() = edit { super.finishComposingText() }

            override fun setComposingRegion(
                start: Int,
                end: Int,
            ) = edit { super.setComposingRegion(start, end) }

            override fun setSelection(
                start: Int,
                end: Int,
            ) = edit { super.setSelection(start, end) }

            /** How keyboards swap a word for another suggestion since Android 14. */
            @RequiresApi(34)
            override fun replaceText(
                start: Int,
                end: Int,
                text: CharSequence,
                newCursorPosition: Int,
                textAttribute: TextAttribute?,
            ) = edit { super.replaceText(start, end, text, newCursorPosition, textAttribute) }

            override fun deleteSurroundingText(
                beforeLength: Int,
                afterLength: Int,
            ): Boolean {
                val known = cursor
                val removed = buffer.substring((known - beforeLength).coerceIn(0, known), known)
                if (getComposingSpanStart(buffer) < 0 && TypedText.endOfOtherScript(removed) > 0) {
                    // How much one delete takes of such a letter is up to the Mac's app.
                    endText()
                    listener?.onKeyTap(MacKey.BACKSPACE, TypedText.characters(removed))
                    return true
                }
                edit { super.deleteSurroundingText(beforeLength, afterLength) }
                // Further back is text on the Mac that was not typed just now.
                if (beforeLength > known) listener?.onKeyTap(MacKey.BACKSPACE, beforeLength - known)
                return true
            }

            override fun deleteSurroundingTextInCodePoints(
                beforeLength: Int,
                afterLength: Int,
            ): Boolean {
                val end = Selection.getSelectionEnd(buffer).coerceAtLeast(0)
                val before = Character.codePointCount(buffer, 0, cursor).coerceAtMost(beforeLength)
                val after = Character.codePointCount(buffer, end, buffer.length).coerceAtMost(afterLength)
                return deleteSurroundingText(
                    cursor - Character.offsetByCodePoints(buffer, cursor, -before) + beforeLength - before,
                    Character.offsetByCodePoints(buffer, end, after) - end,
                )
            }

            override fun performEditorAction(actionCode: Int): Boolean {
                endText()
                listener?.onKeyTap(MacKey.ENTER, 1)
                return true
            }

            /** The keyboard's own editing buttons. */
            override fun performContextMenuAction(id: Int): Boolean {
                val character =
                    when (id) {
                        android.R.id.selectAll -> 'a'
                        android.R.id.copy -> 'c'
                        android.R.id.cut -> 'x'
                        android.R.id.paste, android.R.id.pasteAsPlainText -> 'v'
                        android.R.id.undo -> 'z'
                        else -> return false
                    }
                endText()
                listener?.onCommand(character)
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                // One press, not down and up: the up can get lost when the input restarts.
                if (event.action != KeyEvent.ACTION_DOWN) return true
                if (event.keyCode == KeyEvent.KEYCODE_DEL && event.hasNoModifiers() && buffer.isNotEmpty()) {
                    finishComposingText()
                    if (cursor != Selection.getSelectionEnd(buffer)) return commitText("", 1)
                    if (cursor > 0) {
                        val start = TypedText.previousCharacter(buffer.toString(), cursor)
                        return deleteSurroundingText(cursor - start, 0)
                    }
                }
                if (!KeyEvent.isModifierKey(event.keyCode)) endText()
                return listener?.onKeyPress(event) ?: false
            }
        }

        private companion object {
            const val MAX_LENGTH = 2000
        }
    }
