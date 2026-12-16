package com.sidescreen.app

import android.content.Context
import android.os.Build
import android.text.InputType
import android.util.AttributeSet
import android.view.KeyEvent
import android.view.View
import android.view.inputmethod.BaseInputConnection
import android.view.inputmethod.EditorInfo
import android.view.inputmethod.InputConnection
import android.view.inputmethod.TextAttribute
import androidx.annotation.RequiresApi
import kotlin.math.abs

/**
 * What the on-screen keyboard types into. It shows nothing and keeps nothing:
 * the text belongs to the Mac.
 */
class TypingView
    @JvmOverloads
    constructor(
        context: Context,
        attrs: AttributeSet? = null,
    ) : View(context, attrs) {
        interface Listener {
            fun onEdit(edit: ComposingText.Edit)

            fun onWaitingText(text: String)

            fun onKey(event: KeyEvent): Boolean

            fun onKeyTap(
                key: Int,
                count: Int,
            )
        }

        var listener: Listener? = null
        private val composing = ComposingText()

        fun forgetWord() {
            composing.reset()
            listener?.onWaitingText("")
        }

        /** Sends what is still waiting, so that the next key comes after it. */
        fun finishWord() {
            emit(composing.finish())
            composing.reset()
        }

        val isWriting get() = composing.isWriting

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
            forgetWord()
            return Connection()
        }

        private fun emit(edit: ComposingText.Edit) {
            if (edit.backspaces > 0 || edit.text.isNotEmpty()) listener?.onEdit(edit)
            listener?.onWaitingText(composing.waiting)
        }

        private inner class Connection : BaseInputConnection(this@TypingView, false) {
            override fun setComposingText(
                text: CharSequence,
                newCursorPosition: Int,
            ): Boolean {
                emit(composing.update(text.toString()))
                return true
            }

            override fun commitText(
                text: CharSequence,
                newCursorPosition: Int,
            ): Boolean {
                emit(composing.commit(text.toString()))
                return true
            }

            override fun finishComposingText(): Boolean {
                emit(composing.finish())
                return true
            }

            /** How keyboards swap a word for another suggestion since Android 14. */
            @RequiresApi(Build.VERSION_CODES.UPSIDE_DOWN_CAKE)
            override fun replaceText(
                start: Int,
                end: Int,
                text: CharSequence,
                newCursorPosition: Int,
                textAttribute: TextAttribute?,
            ): Boolean {
                emit(composing.replace(abs(end - start), text.toString()))
                return true
            }

            // The text already on the Mac cannot be picked up again.
            override fun setComposingRegion(
                start: Int,
                end: Int,
            ) = false

            override fun getTextBeforeCursor(
                length: Int,
                flags: Int,
            ): CharSequence = ""

            override fun getTextAfterCursor(
                length: Int,
                flags: Int,
            ): CharSequence = ""

            override fun getCursorCapsMode(reqModes: Int) = 0

            override fun deleteSurroundingText(
                beforeLength: Int,
                afterLength: Int,
            ): Boolean {
                finishWord()
                if (beforeLength > 0) listener?.onKeyTap(MacKey.BACKSPACE, beforeLength)
                if (afterLength > 0) listener?.onKeyTap(MacKey.FORWARD_DELETE, afterLength)
                return true
            }

            override fun deleteSurroundingTextInCodePoints(
                beforeLength: Int,
                afterLength: Int,
            ) = deleteSurroundingText(beforeLength, afterLength)

            override fun performEditorAction(actionCode: Int): Boolean {
                finishWord()
                listener?.onKeyTap(MacKey.ENTER, 1)
                return true
            }

            override fun sendKeyEvent(event: KeyEvent): Boolean {
                if (event.action == KeyEvent.ACTION_DOWN) finishWord()
                return listener?.onKey(event) ?: false
            }
        }
    }
