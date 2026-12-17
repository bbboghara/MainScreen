package com.sidescreen.app

import android.content.Context
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.KeyCharacterMap
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.Window
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import android.widget.LinearLayout
import android.widget.TextView
import android.widget.Toast
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import com.sidescreen.app.databinding.ActivityMainBinding
import kotlin.math.abs

/**
 * Typing on the Mac: the on-screen keyboard with a row of Mac keys above it,
 * and a physical keyboard, which works without opening anything. UI thread only.
 */
class TypingController(
    private val window: Window,
    private val binding: ActivityMainBinding,
    private val client: () -> StreamClient?,
    private val onChanged: () -> Unit,
) : TypingView.Listener {
    /** The Mac's app knows about typing. Null before it has said so. */
    private var status: TypingStatus? = null
    private var openWhenAllowed = false
    private val context: Context get() = binding.root.context
    private val handler = Handler(Looper.getMainLooper())
    private val inputMethods = context.getSystemService(InputMethodManager::class.java)

    val isSupported get() = status != null
    var isOpen = false
        private set

    /** Pressed in the key row, for the next key only. */
    private var nextModifiers = 0
    private val modifierButtons = mutableMapOf<Int, TextView>()
    private lateinit var waitingText: TextView

    /** Keys of a physical keyboard that are down on the Mac. */
    private val heldKeys = mutableSetOf<Int>()
    private var refusalShown = false
    private var lastAsked = 0L

    /** An accent key of a physical keyboard, waiting for its letter. */
    private var accent = 0

    private var keyboardHeight = 0
    private var keyboardWasVisible = false
    private var previousSoftInputMode = 0

    // Where the user last tapped the Mac's screen, to keep it above the keyboard.
    private var focusY = -1f
    private var downX = 0f
    private var downY = 0f
    private val recenter = Runnable { pan() }

    init {
        binding.typingView.listener = this
        binding.keyCatcher.onKey = ::onKeyFirst
        buildKeyRow()
        binding.keyBar.addOnLayoutChangeListener { _, _, top, _, bottom, _, oldTop, _, oldBottom ->
            if (isOpen && bottom - top != oldBottom - oldTop) handler.post(recenter)
        }
        ViewCompat.setOnApplyWindowInsetsListener(binding.keyBar) { _, insets ->
            onKeyboardInsets(
                insets.isVisible(WindowInsetsCompat.Type.ime()),
                insets.getInsets(WindowInsetsCompat.Type.ime()).bottom,
            )
            insets
        }
    }

    // ==================== Connection ====================

    fun onStatus(new: TypingStatus) {
        status = new
        if (new == TypingStatus.ALLOWED) {
            refusalShown = false
            if (openWhenAllowed) open()
        } else if (openWhenAllowed || isOpen) {
            close()
            explain(new)
        }
        openWhenAllowed = false
        catchKeys()
        onChanged()
    }

    /** The on-screen keyboard needs the focus for itself while it is open. */
    private fun catchKeys() {
        if (!isOpen) binding.keyCatcher.catchKeys(isSupported)
    }

    fun onDisconnected() {
        status = null
        openWhenAllowed = false
        refusalShown = false
        heldKeys.clear()
        close()
        catchKeys()
        onChanged()
    }

    /** Asks first: the answer may have changed since the connection was made. */
    fun toggle() {
        if (isOpen) {
            close()
        } else {
            openWhenAllowed = true
            client()?.requestTyping()
        }
    }

    private fun explain(status: TypingStatus) {
        val message =
            when (status) {
                TypingStatus.ALLOWED, TypingStatus.NEEDS_PROOF -> return
                TypingStatus.NOT_PAIRED ->
                    "To type over USB, pair this tablet with the Mac once: choose Wireless in both apps."
                TypingStatus.NEEDS_PRIVATE_LINK ->
                    "This connection is not encrypted. To type, update the Mac app, or use USB or Tailscale."
                TypingStatus.INPUT_OFF ->
                    "Touch input is switched off in the Mac app's settings, and typing with it."
                TypingStatus.NEEDS_ACCESSIBILITY ->
                    "The Mac has not allowed this yet: System Settings → Privacy & Security → Accessibility."
            }
        Toast.makeText(context, message, Toast.LENGTH_LONG).show()
    }

    // ==================== On-screen keyboard ====================

    private fun open() {
        if (isOpen) return
        isOpen = true
        keyboardWasVisible = false
        previousSoftInputMode = window.attributes.softInputMode
        // Before Android 11 the keyboard's height is only reported this way.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            @Suppress("DEPRECATION")
            window.setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE)
        }
        binding.keyBar.visibility = View.VISIBLE
        binding.typingView.isFocusable = true
        binding.typingView.isFocusableInTouchMode = true
        binding.typingView.requestFocus()
        binding.typingView.post { inputMethods.showSoftInput(binding.typingView, 0) }
        onChanged()
    }

    fun close() {
        if (!isOpen) return
        setNextModifiers(0)
        binding.typingView.endText()
        isOpen = false
        handler.removeCallbacks(recenter)
        inputMethods.hideSoftInputFromWindow(binding.typingView.windowToken, 0)
        binding.typingView.clearFocus()
        binding.typingView.isFocusable = false
        binding.keyBar.visibility = View.GONE
        catchKeys()
        keyboardHeight = 0
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) window.setSoftInputMode(previousSoftInputMode)
        pan()
        onChanged()
    }

    private fun onKeyboardInsets(
        visible: Boolean,
        height: Int,
    ) {
        if (!isOpen) return
        if (keyboardWasVisible && !visible) {
            // Put away with the back gesture or its own key.
            handler.post { close() }
            return
        }
        keyboardWasVisible = visible
        keyboardHeight = if (visible) height else 0
        pan()
    }

    /** Moves the picture up so that the place last tapped stays in view. */
    private fun pan() {
        binding.keyBar.translationY = -keyboardHeight.toFloat()
        val full = binding.root.height.toFloat()
        val covered = if (isOpen) (keyboardHeight + binding.keyBar.height).toFloat() else 0f
        val focus = if (focusY < 0) full / 2 else focusY
        val shift = (focus - (full - covered) / 2).coerceIn(0f, covered)
        binding.surfaceView.translationY = -shift
        binding.textureView.translationY = -shift
    }

    fun onStreamTouch(event: MotionEvent) {
        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                handler.removeCallbacks(recenter)
                // The tap can move the Mac's cursor away from the word.
                if (isOpen) binding.typingView.endText()
                downX = event.x
                downY = event.y
            }
            MotionEvent.ACTION_UP -> {
                val slop = TAP_SLOP_DP * context.resources.displayMetrics.density
                if (abs(event.x - downX) > slop || abs(event.y - downY) > slop) return
                focusY = event.y
                // Not at once: the picture must not move under a double tap.
                if (isOpen) handler.postDelayed(recenter, RECENTER_DELAY_MS)
            }
        }
    }

    // ==================== What the on-screen keyboard types ====================

    override fun onEdit(edit: TypedText.Edit) {
        val modifiers = nextModifiers
        if (modifiers != 0 && edit.text.isNotEmpty()) {
            setNextModifiers(0)
            // Keyboards send Enter as text. Plain Enter instead of Cmd+Enter could send a message.
            if (edit.text == "\n") {
                client()?.sendKey(MacKey.ENTER, modifiers, MacKey.ACTION_TAP)
                return
            }
            // A whole word, from a suggestion or a swipe, is not a shortcut.
            if (edit.text.length == 1 && edit.text[0] in ' '..'~') {
                sendShortcut(edit.text[0], modifiers)
                binding.typingView.endText()
                return
            }
        }
        moveCursor(edit.move)
        repeat(edit.backspaces) { client()?.sendKey(MacKey.BACKSPACE, 0, MacKey.ACTION_TAP) }
        client()?.sendText(edit.text)
        moveCursor(edit.moveAfter)
    }

    private fun moveCursor(steps: Int) {
        val key = if (steps < 0) MacKey.LEFT else MacKey.RIGHT
        repeat(abs(steps)) { client()?.sendKey(key, 0, MacKey.ACTION_TAP) }
    }

    override fun onCommand(character: Char) = sendShortcut(character, MacKey.MOD_COMMAND)

    override fun onWaitingText(text: String) {
        waitingText.text = text
        waitingText.visibility = if (text.isEmpty()) View.GONE else View.VISIBLE
    }

    override fun onKeyTap(
        key: Int,
        count: Int,
    ) {
        repeat(count.coerceAtMost(MAX_REPEAT)) { client()?.sendKey(key, nextModifiers, MacKey.ACTION_TAP) }
        setNextModifiers(0)
    }

    private fun sendShortcut(
        character: Char,
        modifiers: Int,
    ) {
        val shift = if (character.isUpperCase()) MacKey.MOD_SHIFT else 0
        client()?.sendKey(character.lowercaseChar().code, modifiers or shift, MacKey.ACTION_TAP)
    }

    // ==================== Physical keyboard ====================

    /**
     * Before Android and the on-screen keyboard can use the key for themselves.
     * While that keyboard is open it gets what it needs to write words.
     */
    override fun onKeyFirst(event: KeyEvent): Boolean {
        if (status != TypingStatus.ALLOWED) return false
        val shortcut = event.metaState and (KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON) != 0
        if (isOpen && !shortcut && event.keyCode != KeyEvent.KEYCODE_TAB) return false
        return onPhysicalKey(event)
    }

    /** A key the on-screen keyboard knows nothing of, so its word ends here. */
    fun onPhysicalKey(event: KeyEvent): Boolean {
        val types = event.action == KeyEvent.ACTION_DOWN && !KeyEvent.isModifierKey(event.keyCode)
        if (types && isOpen) binding.typingView.endText()
        return onKey(event)
    }

    /** A key from the on-screen keyboard that is not text. */
    override fun onKeyPress(event: KeyEvent): Boolean {
        val special = MacKey.of(event.keyCode) ?: return onKey(event)
        if (special >= MacKey.SHIFT) return true
        client()?.sendKey(special, MacKey.modifiers(event.metaState) or nextModifiers, MacKey.ACTION_TAP)
        setNextModifiers(0)
        return true
    }

    /** @return false for keys that are the tablet's own, such as Back and volume. */
    private fun onKey(event: KeyEvent): Boolean {
        val special = MacKey.of(event.keyCode)
        val character = event.unicodeChar
        val plain = event.getUnicodeChar(0)
        if (special == null && character == 0 && plain == 0) return false
        val status = status ?: return false
        if (status != TypingStatus.ALLOWED) {
            if (!refusalShown && event.action == KeyEvent.ACTION_DOWN) {
                refusalShown = true
                explain(status)
            }
            askAgain()
            return false
        }
        val modifiers = MacKey.modifiers(event.metaState) or nextModifiers
        if (special != null) {
            sendHeldKey(special, modifiers, event.action)
        } else if (event.action == KeyEvent.ACTION_DOWN) {
            val shortcut = modifiers and MacKey.MOD_SHIFT.inv() != 0 || nextModifiers != 0
            if (shortcut && !isAltGrCharacter(event) && plain in ' '.code..'~'.code) {
                client()?.sendKey(plain, modifiers, MacKey.ACTION_TAP)
                accent = 0
                setNextModifiers(0)
            } else if (character != 0) {
                typeCharacter(character)
            }
        }
        return true
    }

    /** Right Alt gives many layouts a third character, such as @ or €. */
    private fun isAltGrCharacter(event: KeyEvent): Boolean {
        val others = KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON or KeyEvent.META_ALT_LEFT_ON
        if (nextModifiers != 0 || event.metaState and KeyEvent.META_ALT_RIGHT_ON == 0) return false
        if (event.metaState and others != 0) return false
        return event.unicodeChar != 0 &&
            event.unicodeChar != event.getUnicodeChar(event.metaState and KeyEvent.META_SHIFT_MASK)
    }

    private fun typeCharacter(character: Int) {
        val before = accent
        accent = 0
        if (character and KeyCharacterMap.COMBINING_ACCENT != 0) {
            accent = character and KeyCharacterMap.COMBINING_ACCENT_MASK
            if (before != 0) client()?.sendText(String(Character.toChars(before)))
            return
        }
        val combined = if (before != 0) KeyCharacterMap.getDeadChar(before, character) else character
        val text =
            if (combined != 0) {
                String(Character.toChars(combined))
            } else {
                String(Character.toChars(before)) + String(Character.toChars(character))
            }
        client()?.sendText(text)
    }

    /** What stood in the way may have been put right on the Mac. */
    private fun askAgain() {
        val now = SystemClock.uptimeMillis()
        if (now - lastAsked < ASK_AGAIN_MS) return
        lastAsked = now
        client()?.requestTyping()
    }

    private fun sendHeldKey(
        key: Int,
        modifiers: Int,
        action: Int,
    ) {
        if (action == KeyEvent.ACTION_DOWN) {
            heldKeys.add(key)
            if (key < MacKey.SHIFT) accent = 0
            client()?.sendKey(key, modifiers, MacKey.ACTION_DOWN)
        } else if (action == KeyEvent.ACTION_UP) {
            heldKeys.remove(key)
            client()?.sendKey(key, modifiers, MacKey.ACTION_UP)
            if (key < MacKey.SHIFT) setNextModifiers(0)
        }
    }

    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (hasFocus) {
            catchKeys()
            return
        }
        // The tablet does not hear a key go up while another window is in front.
        heldKeys.forEach { client()?.sendKey(it, 0, MacKey.ACTION_UP) }
        heldKeys.clear()
    }

    // ==================== Key row ====================

    private fun setNextModifiers(modifiers: Int) {
        nextModifiers = modifiers
        modifierButtons.forEach { (modifier, button) -> button.isActivated = modifiers and modifier != 0 }
        modifierButtons.forEach { (_, button) -> button.background = keyBackground(button.isActivated) }
    }

    private fun buildKeyRow() {
        addButton("✕", "Close the keyboard") { close() }
        waitingText = addButton("", "Text being written") {}
        waitingText.visibility = View.GONE
        addKey("esc", "Escape", MacKey.ESCAPE)
        addKey("tab", "Tab", MacKey.TAB)
        addModifier("⌃", "Control", MacKey.MOD_CONTROL)
        addModifier("⌥", "Option", MacKey.MOD_OPTION)
        addModifier("⌘", "Command", MacKey.MOD_COMMAND)
        addModifier("⇧", "Shift", MacKey.MOD_SHIFT)
        addKey("←", "Left", MacKey.LEFT)
        addKey("↑", "Up", MacKey.UP)
        addKey("↓", "Down", MacKey.DOWN)
        addKey("→", "Right", MacKey.RIGHT)
        addKey("del", "Forward delete", MacKey.FORWARD_DELETE)
        addKey("home", "Home", MacKey.HOME)
        addKey("end", "End", MacKey.END)
        addKey("pg up", "Page up", MacKey.PAGE_UP)
        addKey("pg dn", "Page down", MacKey.PAGE_DOWN)
        for (n in 1..12) addKey("F$n", "F$n", MacKey.F1 + n - 1)
    }

    private fun addModifier(
        label: String,
        description: String,
        modifier: Int,
    ) {
        modifierButtons[modifier] =
            addButton(label, description) {
                binding.typingView.endText()
                setNextModifiers(nextModifiers xor modifier)
            }
    }

    /** Holding the button repeats the key. */
    private fun addKey(
        label: String,
        description: String,
        key: Int,
    ) {
        fun press() {
            binding.typingView.endText()
            onKeyTap(key, 1)
        }
        val button = addButton(label, description) { press() }
        button.setOnLongClickListener {
            val again =
                object : Runnable {
                    override fun run() {
                        if (!isOpen || !button.isPressed) return
                        press()
                        handler.postDelayed(this, REPEAT_MS)
                    }
                }
            again.run()
            true
        }
    }

    private fun addButton(
        label: String,
        description: String,
        onClick: () -> Unit,
    ): TextView {
        val density = context.resources.displayMetrics.density
        val button =
            TextView(context).apply {
                text = label
                contentDescription = description
                textSize = 16f
                gravity = Gravity.CENTER
                setTextColor(Color.WHITE)
                minWidth = (48 * density).toInt()
                val side = (12 * density).toInt()
                setPadding(side, 0, side, 0)
                background = keyBackground(false)
                setOnClickListener { onClick() }
            }
        val params = LinearLayout.LayoutParams(LinearLayout.LayoutParams.WRAP_CONTENT, (44 * density).toInt())
        params.marginEnd = (6 * density).toInt()
        binding.keyBarRow.addView(button, params)
        return button
    }

    private fun keyBackground(active: Boolean) =
        GradientDrawable().apply {
            cornerRadius = 8 * context.resources.displayMetrics.density
            setColor(Color.parseColor(if (active) "#3D7BFF" else "#3A3A3C"))
        }

    private companion object {
        const val TAP_SLOP_DP = 12
        const val RECENTER_DELAY_MS = 450L
        const val REPEAT_MS = 60L
        const val ASK_AGAIN_MS = 2000L
        const val MAX_REPEAT = 100
    }
}
