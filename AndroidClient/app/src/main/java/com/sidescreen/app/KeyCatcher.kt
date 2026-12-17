package com.sidescreen.app

import android.content.Context
import android.util.AttributeSet
import android.view.KeyEvent
import android.view.View

/**
 * Has the focus while the Mac's screen is shown, so that a physical keyboard's
 * keys come here first. With nothing in focus, Android takes the first Tab,
 * arrow, Enter or Space after every touch to choose a button of this app, and
 * the tablet's on-screen keyboard app takes keys for its own shortcuts.
 */
class KeyCatcher
    @JvmOverloads
    constructor(
        context: Context,
        attrs: AttributeSet? = null,
    ) : View(context, attrs) {
        var onKey: ((KeyEvent) -> Boolean)? = null

        init {
            defaultFocusHighlightEnabled = false
        }

        fun catchKeys(isOn: Boolean) {
            isFocusable = isOn
            isFocusableInTouchMode = isOn
            if (isOn) requestFocus() else clearFocus()
        }

        override fun dispatchKeyEventPreIme(event: KeyEvent): Boolean =
            onKey?.invoke(event) == true || super.dispatchKeyEventPreIme(event)
    }
