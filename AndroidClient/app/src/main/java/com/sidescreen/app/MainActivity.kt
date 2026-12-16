package com.sidescreen.app

import android.annotation.SuppressLint
import android.app.Dialog
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ActivityInfo
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.graphics.drawable.ColorDrawable
import android.media.AudioManager
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.provider.Settings
import android.view.InputDevice
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.Surface
import android.view.SurfaceHolder
import android.view.TextureView
import android.view.View
import android.view.Window
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.view.WindowManager
import android.widget.TextView
import androidx.appcompat.app.AppCompatActivity
import androidx.constraintlayout.widget.ConstraintLayout
import androidx.constraintlayout.widget.ConstraintSet
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import com.google.android.material.button.MaterialButton
import com.google.android.material.slider.Slider
import com.google.android.material.switchmaterial.SwitchMaterial
import com.sidescreen.app.databinding.ActivityMainBinding
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.net.InetSocketAddress
import java.net.Socket

private fun mainDiag(msg: String) = DiagLog.log("MA", msg)

private const val MAC_APP_URL = "https://github.com/bbboghara/MainScreen#installation"
private const val REPORT_PROBLEM_URL = "https://github.com/bbboghara/MainScreen/issues/new/choose"

class MainActivity : AppCompatActivity() {
    private lateinit var wirelessController: WirelessTabController
    private lateinit var appUpdater: AppUpdater
    private lateinit var reviewPrompter: ReviewPrompter
    private val pairedHostStorage by lazy { PairedHostStorage(this) }
    private val cameraPerm by lazy { CameraPermissionManager(this) }
    private lateinit var binding: ActivityMainBinding
    private lateinit var prefs: PreferencesManager
    private lateinit var typing: TypingController
    private var videoDecoder: VideoDecoder? = null
    private var streamClient: StreamClient? = null

    /** In-flight code-pairing attempt (issue #35); cancelled when its dialog closes. */
    private var pairingJob: Job? = null
    private var currentSurfaceHolder: SurfaceHolder? = null
    private var currentTextureSurface: Surface? = null
    private var decoderUsingTextureView = false

    // Logical desktop behind the stream, 0 when the Mac predates desktopGeometry.
    // Shown next to the stream size; never used to size the decoder.
    private var desktopWidth = 0
    private var desktopHeight = 0

    private var displayWidth = 0 // 0 = no config received yet
    private var displayHeight = 0 // 0 = no config received yet
    private var displayRotation = 0 // 0, 90, 180, 270 degrees
    private var displayFlipHorizontal = false
    private var displayFlipVertical = false
    private var wakeLock: PowerManager.WakeLock? = null
    private var pingJob: kotlinx.coroutines.Job? = null

    // For dragging stats overlay
    private var isDraggingOverlay = false
    private var overlayDx = 0f
    private var overlayDy = 0f

    // Input prediction for low-latency gaming
    private val inputPredictor = InputPredictor()

    // Checklist status handler
    private val checklistHandler = Handler(Looper.getMainLooper())
    private var checklistRunnable: Runnable? = null
    private var isConnected = false // Track connection state to prevent checklist conflicts

    /** Whether USB debugging over a cable was there when the connection was made. */
    private var connectedWithCable = false

    /** A mouse button went down on the picture and is still held. */
    private var mouseHeld = false

    // Bringing back a dropped connection. UI thread only.
    private val reconnectPolicy = ReconnectPolicy()
    private var reconnectTimer: Job? = null

    /** The user asked for a connection and has not ended it: a drop is not what they want. */
    private var wantsConnection = false

    /** The connection dropped, and the app is waiting for the next attempt or making it. */
    private var reconnecting = false

    // Moving a wireless connection to the cable and back. UI thread only.
    private val cableSwitch = CableSwitch()

    /** The user chose wireless, and the connection goes through the cable for now. */
    private var onCable = false

    /** The old connection is being closed to make room for the one over the other link. */
    private var switchingLink = false

    /** This Mac can be asked over USB without dropping the tablet it serves; older Mac apps cannot. */
    private var macAnswersWhileBusy = false
    private var framesWithoutDecoder = 0
    private var usbHost = "127.0.0.1"
    private var usbPort = 54321

    /** The settings panel while it is open, so that it can follow a connection that drops. */
    private var settingsDialog: Dialog? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        DiagLog.init(applicationContext)
        prefs = PreferencesManager(this)
        // The volume keys are for the Mac's sound, also while it is silent.
        volumeControlStream = AudioManager.STREAM_MUSIC

        // Allow rotation based on device sensor when not connected
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR

        // Keep screen on
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)

        // Enable edge-to-edge display (draw behind system bars and cutout)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }

        binding = ActivityMainBinding.inflate(layoutInflater)
        setContentView(binding.root)
        appUpdater = AppUpdater(this)
        reviewPrompter = ReviewPrompter(this) { !isConnected && !reconnecting }

        // Apply fullscreen mode immediately
        enableFullscreenMode()

        // Enable performance mode for gaming (after binding is initialized)
        enablePerformanceMode()

        setupSurface()
        setupUI()
        setupDraggableOverlay()
        setupSettingsButton()
        setupTyping()
        restoreOverlayPosition()
        restoreSettingsButtonPosition()
        startChecklistUpdates()
        setupModeToggle()
        setupWirelessController()
        watchCable()
    }

    private fun setupModeToggle() {
        // Restore previous mode and reflect in toggle.
        val saved = prefs.connectionMode
        binding.modeToggleGroup.check(if (saved == ConnectionMode.WIRELESS) R.id.modeWireless else R.id.modeUSB)
        applyModeVisibility(saved)

        binding.modeToggleGroup.addOnButtonCheckedListener { _, checkedId, isChecked ->
            if (!isChecked) return@addOnButtonCheckedListener
            val mode = if (checkedId == R.id.modeWireless) ConnectionMode.WIRELESS else ConnectionMode.USB
            // An attempt still going on belongs to the other tab.
            if (wantsConnection && !isConnected) disconnect()
            prefs.connectionMode = mode
            applyModeVisibility(mode)
            if (mode == ConnectionMode.WIRELESS) {
                wirelessController.show()
            }
        }
    }

    private fun applyModeVisibility(mode: ConnectionMode) {
        binding.usbModeContent.visibility = if (mode == ConnectionMode.USB) View.VISIBLE else View.GONE
        binding.wirelessModeContent.visibility = if (mode == ConnectionMode.WIRELESS) View.VISIBLE else View.GONE
        // USB checklist polls 127.0.0.1:port every 2s via adb-reverse to verify Mac
        // server reachability. While in Wireless mode that probe creates loopback
        // connections that fight the wireless session for the Mac's single client
        // slot — kicking the wireless client off seconds after it auths. Pause
        // checklist updates whenever Wireless is the active tab.
        if (mode == ConnectionMode.WIRELESS) {
            stopChecklistUpdates()
        } else {
            startChecklistUpdates()
        }
    }

    private fun setupWirelessController() {
        wirelessController =
            WirelessTabController(
                activity = this,
                views =
                    WirelessTabController.Views(
                        connecting = binding.wirelessConnecting,
                        firstTime = binding.wirelessFirstTime,
                        connected = binding.wirelessConnected,
                        savedMacs = binding.wirelessSavedMacs,
                        savedMacsList = binding.wirelessSavedMacsList,
                        repair = binding.wirelessTokenMismatch,
                        permDenied = binding.wirelessPermDenied,
                        scanButton = binding.wirelessScanButton,
                        rescanButton = binding.wirelessRescanButton,
                        addScanButton = binding.wirelessAddScanButton,
                        enterCodeButton = binding.wirelessEnterCodeButton,
                        repairEnterCodeButton = binding.wirelessRepairEnterCodeButton,
                        permDeniedEnterCodeButton = binding.wirelessPermDeniedEnterCodeButton,
                        addEnterCodeButton = binding.wirelessAddEnterCodeButton,
                        retryButton = binding.wirelessRetryButton,
                        cancelButton = binding.wirelessCancelButton,
                        openSettingsButton = binding.wirelessOpenSettingsButton,
                        connectedMacName = binding.connectedMacName,
                        connectedMacIp = binding.connectedMacIp,
                        connectingLabel = binding.connectingLabel,
                        connectingSubtitle = binding.connectingSubtitle,
                        repairTitle = binding.repairTitle,
                        repairMessage = binding.repairMessage,
                    ),
                storage = pairedHostStorage,
                cameraPerm = cameraPerm,
                onConnectRequested = { mac, deviceName -> connectWireless(mac, deviceName) },
                onCodePairRequested = { prefill -> showCodePairingDialog(prefill) },
                onCancelRequested = { disconnect() },
            )
        wirelessController.bind()
        binding.wirelessDisconnectButton.setOnClickListener { disconnect() }
        if (prefs.connectionMode == ConnectionMode.WIRELESS) {
            wirelessController.show()
        }
    }

    override fun onActivityResult(
        requestCode: Int,
        resultCode: Int,
        data: android.content.Intent?,
    ) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == WirelessTabController.REQ_SCAN && resultCode == RESULT_OK) {
            val url = data?.getStringExtra(QRScannerActivity.EXTRA_URL) ?: return
            wirelessController.onScanResult(url)
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == WirelessTabController.REQ_CAMERA) {
            val granted = grantResults.firstOrNull() == android.content.pm.PackageManager.PERMISSION_GRANTED
            wirelessController.onCameraPermissionResult(granted)
        }
    }

    /**
     * Enable performance mode for streaming
     * NOTE: setSustainedPerformanceMode is DISABLED - it causes thermal throttling
     * which makes the entire device laggy. Normal power management is more efficient.
     */
    private fun enablePerformanceMode() {
        try {
            // REMOVED: setSustainedPerformanceMode(true)
            // Sustained performance mode forces max CPU/GPU clocks which causes
            // thermal throttling on extended use, making the device laggy.
            // Let the SoC manage power efficiently instead.

            // Use PARTIAL_WAKE_LOCK with timeout to prevent battery drain
            // Screen is already kept on via FLAG_KEEP_SCREEN_ON
            val powerManager = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock =
                powerManager.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "SideScreen::PerformanceMode",
                )
            // 30 minute timeout instead of infinite acquire
            wakeLock?.acquire(30 * 60 * 1000L)

            log("🎮 Performance mode ENABLED (balanced)")
        } catch (e: Exception) {
            log("⚠️ Performance mode failed: ${e.message}")
        }
    }

    /**
     * Enable fullscreen immersive mode
     * Uses modern WindowInsets API on Android R+ for better system compatibility
     * Also handles display cutout (notch) to use full screen area
     */
    private fun enableFullscreenMode() {
        // Ensure we draw behind the cutout
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            window.attributes.layoutInDisplayCutoutMode =
                WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let { controller ->
                controller.hide(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
                controller.systemBarsBehavior = WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = (
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                    or View.SYSTEM_UI_FLAG_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                    or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                    or View.SYSTEM_UI_FLAG_LAYOUT_STABLE
            )
        }
    }

    /**
     * Disable fullscreen mode (when disconnected)
     */
    private fun disableFullscreenMode() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            window.insetsController?.show(WindowInsets.Type.statusBars() or WindowInsets.Type.navigationBars())
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_VISIBLE
        }
    }

    @SuppressLint("ClickableViewAccessibility")
    private fun setupSurface() {
        binding.surfaceView.holder.addCallback(
            object : SurfaceHolder.Callback {
                override fun surfaceCreated(holder: SurfaceHolder) {
                    mainDiag("surfaceCreated")
                    log("Surface created")
                }

                override fun surfaceChanged(
                    holder: SurfaceHolder,
                    format: Int,
                    width: Int,
                    height: Int,
                ) {
                    mainDiag("surfaceChanged: ${width}x$height")
                    log("Surface changed: ${width}x$height")
                    currentSurfaceHolder = holder
                    initializeDecoderForCurrentSurface()
                }

                override fun surfaceDestroyed(holder: SurfaceHolder) {
                    mainDiag("surfaceDestroyed")
                    log("Surface destroyed")
                    if (!decoderUsingTextureView) {
                        videoDecoder?.release()
                        videoDecoder = null
                    }
                    currentSurfaceHolder = null
                }
            },
        )

        binding.textureView.surfaceTextureListener =
            object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(
                    surface: SurfaceTexture,
                    width: Int,
                    height: Int,
                ) {
                    mainDiag("textureAvailable: ${width}x$height")
                    currentTextureSurface = Surface(surface)
                    initializeDecoderForCurrentSurface()
                }

                override fun onSurfaceTextureSizeChanged(
                    surface: SurfaceTexture,
                    width: Int,
                    height: Int,
                ) {
                    mainDiag("textureSizeChanged: ${width}x$height")
                    applyTextureTransform()
                }

                override fun onSurfaceTextureDestroyed(surface: SurfaceTexture): Boolean {
                    mainDiag("textureDestroyed")
                    if (decoderUsingTextureView) {
                        videoDecoder?.release()
                        videoDecoder = null
                    }
                    currentTextureSurface?.release()
                    currentTextureSurface = null
                    return true
                }

                override fun onSurfaceTextureUpdated(surface: SurfaceTexture) = Unit
            }

        if (binding.textureView.isAvailable && currentTextureSurface == null) {
            binding.textureView.surfaceTexture?.let { currentTextureSurface = Surface(it) }
        }

        listenForInput(binding.surfaceView)
        listenForInput(binding.textureView)
    }

    private fun setupUI() {
        binding.connectButton.setOnClickListener {
            if (reconnecting) {
                disconnect()
                return@setOnClickListener
            }
            var host =
                binding.hostInput.text
                    .toString()
                    .ifEmpty { "127.0.0.1" }
            val port =
                binding.portInput.text
                    .toString()
                    .toIntOrNull() ?: 54321

            // Convert localhost to 127.0.0.1 for better Android compatibility
            if (host.equals("localhost", ignoreCase = true)) {
                host = "127.0.0.1"
            }

            // Validate input
            if (host.isBlank()) {
                showError("Please enter a host address")
                return@setOnClickListener
            }

            updateStatus("Connecting...")
            connect(host, port)
        }

        binding.disconnectButton.setOnClickListener {
            disconnect()
        }

        // Advanced settings toggle
        var advancedVisible = false
        binding.showAdvanced.setOnClickListener {
            advancedVisible = !advancedVisible
            binding.advancedSettings.visibility = if (advancedVisible) View.VISIBLE else View.GONE
            binding.showAdvanced.text = if (advancedVisible) "Hide Advanced Settings" else "Advanced Settings"
        }

        binding.getMacAppLink.setOnClickListener {
            try {
                startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(MAC_APP_URL)))
            } catch (_: Exception) {
                showError("Open $MAC_APP_URL in a browser to get the Mac app.")
            }
        }
        binding.reportProblemLink.setOnClickListener {
            try {
                startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(REPORT_PROBLEM_URL)))
            } catch (_: Exception) {
                showError("Open $REPORT_PROBLEM_URL in a browser to report a problem.")
            }
        }

        // Initial status
        updateStatus("Ready to connect")
    }

    private fun showError(message: String) {
        runOnUiThread {
            // connect() fails on a background thread, often seconds after the user rotated
            // the tablet or left the app. By then this Activity is destroyed and Dialog.show()
            // throws BadTokenException (top crash on 1.0.2). The status line already says
            // "Connection failed", so just drop the dialog.
            if (isFinishing || isDestroyed) {
                mainDiag("showError skipped — activity gone: $message")
                return@runOnUiThread
            }
            try {
                android.app.AlertDialog
                    .Builder(this)
                    .setTitle("Connection Error")
                    .setMessage(message)
                    .setPositiveButton("OK", null)
                    .show()
            } catch (e: android.view.WindowManager.BadTokenException) {
                mainDiag("showError failed — no window token: ${e.message}")
            }
        }
    }

    private fun updateStatus(status: String) {
        runOnUiThread {
            binding.statusText.text = status
        }
    }

    @SuppressLint("ClickableViewAccessibility", "InflateParams")
    private fun setupDraggableOverlay() {
        binding.statusBar.setOnTouchListener { view, event ->
            when (event.action) {
                MotionEvent.ACTION_DOWN -> {
                    isDraggingOverlay = true
                    overlayDx = view.x - event.rawX
                    overlayDy = view.y - event.rawY
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    if (isDraggingOverlay) {
                        // Calculate new position
                        var newX = event.rawX + overlayDx
                        var newY = event.rawY + overlayDy

                        // Constrain to the parent. The overlay can be wider than a
                        // phone in portrait; OverlayBounds pins it instead of throwing.
                        val parent = view.parent as View
                        newX = OverlayBounds.clamp(newX, parent.width, view.width)
                        newY = OverlayBounds.clamp(newY, parent.height, view.height)

                        view
                            .animate()
                            .x(newX)
                            .y(newY)
                            .setDuration(0)
                            .start()
                    }
                    true
                }

                MotionEvent.ACTION_UP -> {
                    if (isDraggingOverlay) {
                        // Save position
                        prefs.overlayX = view.x
                        prefs.overlayY = view.y
                        isDraggingOverlay = false
                    }
                    true
                }

                else -> {
                    false
                }
            }
        }
    }

    private fun restoreOverlayPosition() {
        val x = prefs.overlayX
        val y = prefs.overlayY

        if (x >= 0 && y >= 0) {
            binding.statusBar.post {
                binding.statusBar.x = x
                binding.statusBar.y = y
            }
        }

        // Apply opacity to both overlay and settings button
        val opacity = prefs.overlayOpacity
        updateOverlayOpacity(opacity)
        updateSettingsButtonOpacity(opacity)

        // Apply visibility
        updateOverlayVisibility(prefs.showStatsOverlay)
    }

    private fun updateOverlayOpacity(opacity: Float) {
        binding.statusBar.alpha = opacity
    }

    private fun updateOverlayVisibility(show: Boolean) {
        if (streamClient != null && show) {
            binding.statusBar.visibility = View.VISIBLE
            // Restore position when showing
            val x = prefs.overlayX
            val y = prefs.overlayY
            if (x >= 0 && y >= 0) {
                binding.statusBar.post {
                    binding.statusBar.x = x
                    binding.statusBar.y = y
                }
            }
        } else {
            binding.statusBar.visibility = View.GONE
        }
    }

    @SuppressLint("InflateParams", "SetTextI18n")
    private fun showSettingsDialog() {
        val dialog = Dialog(this)
        dialog.requestWindowFeature(Window.FEATURE_NO_TITLE)
        dialog.setContentView(R.layout.dialog_settings)
        dialog.window?.setBackgroundDrawable(ColorDrawable(Color.TRANSPARENT))

        val view = dialog.findViewById<View>(android.R.id.content)
        val showStatsSwitch = view.findViewById<SwitchMaterial>(R.id.showStatsSwitch)
        val hideSettingsSwitch = view.findViewById<SwitchMaterial>(R.id.hideSettingsSwitch)
        val usbSwitch = view.findViewById<SwitchMaterial>(R.id.usbSwitch)
        val opacitySlider = view.findViewById<Slider>(R.id.opacitySlider)
        val opacityValue = view.findViewById<TextView>(R.id.opacityValue)
        val resetButton = view.findViewById<View>(R.id.resetPositionButton)
        val resetSettingsBtn = view.findViewById<View>(R.id.resetSettingsButton)
        val disconnectButton = view.findViewById<View>(R.id.disconnectSettingsButton)
        val closeButton = view.findViewById<View>(R.id.closeButton)

        // Only show Disconnect when actually streaming. Otherwise the button is
        // a no-op and confuses users into clicking it twice.
        disconnectButton.visibility = if (isConnected) View.VISIBLE else View.GONE
        settingsDialog = dialog
        dialog.setOnDismissListener { if (settingsDialog === dialog) settingsDialog = null }
        updateConnectionRow()

        // Position buttons (8 directions)
        val cornerTopLeft = view.findViewById<MaterialButton>(R.id.cornerTopLeft)
        val cornerTopRight = view.findViewById<MaterialButton>(R.id.cornerTopRight)
        val cornerBottomLeft = view.findViewById<MaterialButton>(R.id.cornerBottomLeft)
        val cornerBottomRight = view.findViewById<MaterialButton>(R.id.cornerBottomRight)
        val positionTopCenter = view.findViewById<MaterialButton>(R.id.positionTopCenter)
        val positionBottomCenter = view.findViewById<MaterialButton>(R.id.positionBottomCenter)
        val positionCenterLeft = view.findViewById<MaterialButton>(R.id.positionCenterLeft)
        val positionCenterRight = view.findViewById<MaterialButton>(R.id.positionCenterRight)

        // Load current settings
        showStatsSwitch.isChecked = prefs.showStatsOverlay
        hideSettingsSwitch.isChecked = prefs.hideSettingsButton
        usbSwitch.isChecked = prefs.switchToUsb
        opacitySlider.value = prefs.overlayOpacity
        opacityValue.text = "${(prefs.overlayOpacity * 100).toInt()}%"

        // Highlight current position selection (8 positions)
        // 0=BottomRight, 1=BottomLeft, 2=TopRight, 3=TopLeft
        // 4=TopCenter, 5=BottomCenter, 6=CenterLeft, 7=CenterRight
        fun updatePositionSelection(selectedPosition: Int) {
            val buttons =
                listOf(
                    cornerBottomRight,
                    cornerBottomLeft,
                    cornerTopRight,
                    cornerTopLeft,
                    positionTopCenter,
                    positionBottomCenter,
                    positionCenterLeft,
                    positionCenterRight,
                )
            buttons.forEachIndexed { index, button ->
                if (index == selectedPosition) {
                    button.backgroundTintList =
                        android.content.res.ColorStateList
                            .valueOf(0x334CAF50)
                } else {
                    button.backgroundTintList = null
                }
            }
        }
        updatePositionSelection(prefs.settingsButtonCorner)

        // Setup listeners
        showStatsSwitch.setOnCheckedChangeListener { _, isChecked ->
            prefs.showStatsOverlay = isChecked
            updateOverlayVisibility(isChecked)
        }

        hideSettingsSwitch.setOnCheckedChangeListener { _, isChecked ->
            prefs.hideSettingsButton = isChecked
            if (isConnected) {
                applySettingsButtonVisibility()
            }
            if (isChecked) {
                android.widget.Toast
                    .makeText(
                        this,
                        "Settings icon hidden — use the back gesture to reveal it",
                        android.widget.Toast.LENGTH_LONG,
                    ).show()
            }
        }

        usbSwitch.setOnCheckedChangeListener { _, isChecked -> prefs.switchToUsb = isChecked }

        opacitySlider.addOnChangeListener { _, value, _ ->
            prefs.overlayOpacity = value
            updateOverlayOpacity(value)
            updateSettingsButtonOpacity(value)
            opacityValue.text = "${(value * 100).toInt()}%"
        }

        resetButton.setOnClickListener {
            prefs.overlayX = -1f
            prefs.overlayY = -1f
            // Use displayMetrics for reliable positioning
            val dm = resources.displayMetrics
            binding.statusBar
                .animate()
                .x(dm.widthPixels - binding.statusBar.width - 48f)
                .y(48f)
                .setDuration(300)
                .start()
        }

        // Position button listeners (8 directions)
        cornerBottomRight.setOnClickListener {
            prefs.settingsButtonCorner = 0
            updatePositionSelection(0)
            updateSettingsButtonPosition(0)
        }

        cornerBottomLeft.setOnClickListener {
            prefs.settingsButtonCorner = 1
            updatePositionSelection(1)
            updateSettingsButtonPosition(1)
        }

        cornerTopRight.setOnClickListener {
            prefs.settingsButtonCorner = 2
            updatePositionSelection(2)
            updateSettingsButtonPosition(2)
        }

        cornerTopLeft.setOnClickListener {
            prefs.settingsButtonCorner = 3
            updatePositionSelection(3)
            updateSettingsButtonPosition(3)
        }

        positionTopCenter.setOnClickListener {
            prefs.settingsButtonCorner = 4
            updatePositionSelection(4)
            updateSettingsButtonPosition(4)
        }

        positionBottomCenter.setOnClickListener {
            prefs.settingsButtonCorner = 5
            updatePositionSelection(5)
            updateSettingsButtonPosition(5)
        }

        positionCenterLeft.setOnClickListener {
            prefs.settingsButtonCorner = 6
            updatePositionSelection(6)
            updateSettingsButtonPosition(6)
        }

        positionCenterRight.setOnClickListener {
            prefs.settingsButtonCorner = 7
            updatePositionSelection(7)
            updateSettingsButtonPosition(7)
        }

        resetSettingsBtn.setOnClickListener {
            prefs.settingsButtonCorner = 0
            updatePositionSelection(0)
            updateSettingsButtonPosition(0)
        }

        disconnectButton.setOnClickListener {
            dialog.dismiss()
            disconnect()
        }

        closeButton.setOnClickListener {
            dialog.dismiss()
        }

        dialog.show()

        // Full width; the height follows the content. Android keeps such a window inside
        // the visible screen and measures it again after a rotation, so the list always
        // scrolls to its end. A height fixed in pixels here went stale on rotation and
        // left the bottom rows off screen on small devices.
        dialog.window?.setLayout(WindowManager.LayoutParams.MATCH_PARENT, WindowManager.LayoutParams.WRAP_CONTENT)
    }

    /** "Connected over" in the settings panel. */
    private fun updateConnectionRow() {
        val dialog = settingsDialog ?: return
        val wireless = prefs.connectionMode == ConnectionMode.WIRELESS && !onCable
        val host = streamClient?.connectedHost?.takeIf { isConnected }
        dialog.findViewById<TextView>(R.id.connectionLink).text =
            when {
                host != null -> ConnectionLink.of(host, connectedWithCable).label
                reconnecting -> "Reconnecting…"
                else -> "Not connected"
            }
        val detail = dialog.findViewById<TextView>(R.id.connectionDetail)
        detail.text = if (host != null && wireless) "${wirelessController.currentName} at $host" else ""
        detail.visibility = if (detail.text.isEmpty()) View.GONE else View.VISIBLE
    }

    private fun updateSettingsButtonOpacity(opacity: Float) {
        binding.settingsButton.alpha = opacity
        binding.keyboardButton.alpha = opacity
        binding.soundButton.alpha = opacity
    }

    private fun setupTyping() {
        typing =
            TypingController(window, binding, { streamClient }) {
                updateSideButtons()
                // Showing the keyboard can bring the system bars back.
                if (isConnected && !typing.isOpen) enableFullscreenMode()
            }
        binding.keyboardButton.setOnClickListener { typing.toggle() }
        binding.soundButton.setOnClickListener {
            streamClient?.let { client -> client.chooseSoundOutput(onTablet = client.soundOnTablet != true) }
        }
    }

    /** Next to the settings icon, and hidden with it. */
    private fun updateSideButtons() {
        val show = isConnected && !typing.isOpen && binding.settingsButton.visibility == View.VISIBLE
        binding.keyboardButton.visibility = if (show && typing.isSupported) View.VISIBLE else View.GONE

        val soundOnTablet = streamClient?.soundOnTablet
        binding.soundButton.visibility = if (show && soundOnTablet != null) View.VISIBLE else View.GONE
        binding.soundIcon.setImageResource(
            if (soundOnTablet == true) R.drawable.ic_speaker else R.drawable.ic_speaker_off,
        )
        binding.soundButton.contentDescription =
            if (soundOnTablet == true) "Play sound on the Mac" else "Play sound on the tablet"
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean =
        (isConnected && typing.onPhysicalKey(event)) || super.dispatchKeyEvent(event)

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (!hasFocus) typing.onWindowFocusLost()
    }

    private fun setupSettingsButton() {
        // Simple click to show settings dialog
        // Position can be changed via corner buttons in settings
        binding.settingsButton.setOnClickListener {
            showSettingsDialog()
        }

        // Escape hatch for the hidden icon: the back gesture briefly reveals it
        // instead of leaving the app. Back is not forwarded to the Mac, so this
        // cannot conflict with streamed touch input.
        onBackPressedDispatcher.addCallback(
            this,
            object : androidx.activity.OnBackPressedCallback(true) {
                override fun handleOnBackPressed() {
                    if (typing.isOpen) {
                        typing.close()
                    } else if (isConnected && prefs.hideSettingsButton &&
                        binding.settingsButton.visibility != View.VISIBLE
                    ) {
                        revealSettingsButtonTemporarily()
                    } else {
                        isEnabled = false
                        onBackPressedDispatcher.onBackPressed()
                        isEnabled = true
                    }
                }
            },
        )
    }

    /** Streaming-time visibility of the settings icon, honoring the hide preference. */
    private fun applySettingsButtonVisibility() {
        binding.settingsButton.visibility =
            if (prefs.hideSettingsButton) View.GONE else View.VISIBLE
        updateSideButtons()
    }

    private val revealHandler = Handler(Looper.getMainLooper())
    private val hideSettingsButtonRunnable =
        Runnable {
            if (isConnected && prefs.hideSettingsButton) {
                binding.settingsButton.visibility = View.GONE
                updateSideButtons()
            }
        }

    private fun revealSettingsButtonTemporarily() {
        binding.settingsButton.visibility = View.VISIBLE
        updateSideButtons()
        revealHandler.removeCallbacks(hideSettingsButtonRunnable)
        revealHandler.postDelayed(hideSettingsButtonRunnable, 5_000L)
    }

    private fun restoreSettingsButtonPosition() {
        updateSettingsButtonPosition(prefs.settingsButtonCorner)
    }

    /**
     * Use ConstraintSet to position settings button - most reliable method
     * Works correctly with orientation changes
     * Supports 8 positions: 4 corners + 4 edges
     */
    private fun updateSettingsButtonPosition(position: Int) {
        val constraintLayout = binding.root as ConstraintLayout
        val constraintSet = ConstraintSet()
        constraintSet.clone(constraintLayout)

        val buttonId = binding.settingsButton.id
        val marginDp = (24 * resources.displayMetrics.density).toInt()

        // Clear all constraints first
        constraintSet.clear(buttonId, ConstraintSet.TOP)
        constraintSet.clear(buttonId, ConstraintSet.BOTTOM)
        constraintSet.clear(buttonId, ConstraintSet.START)
        constraintSet.clear(buttonId, ConstraintSet.END)

        when (position) {
            0 -> { // Bottom Right (default)
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.BOTTOM,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.BOTTOM,
                    marginDp,
                )
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, marginDp)
            }

            1 -> { // Bottom Left
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.BOTTOM,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.BOTTOM,
                    marginDp,
                )
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.START,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.START,
                    marginDp,
                )
            }

            2 -> { // Top Right
                constraintSet.connect(buttonId, ConstraintSet.TOP, ConstraintSet.PARENT_ID, ConstraintSet.TOP, marginDp)
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, marginDp)
            }

            3 -> { // Top Left
                constraintSet.connect(buttonId, ConstraintSet.TOP, ConstraintSet.PARENT_ID, ConstraintSet.TOP, marginDp)
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.START,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.START,
                    marginDp,
                )
            }

            4 -> { // Top Center
                constraintSet.connect(buttonId, ConstraintSet.TOP, ConstraintSet.PARENT_ID, ConstraintSet.TOP, marginDp)
                constraintSet.connect(buttonId, ConstraintSet.START, ConstraintSet.PARENT_ID, ConstraintSet.START, 0)
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, 0)
            }

            5 -> { // Bottom Center
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.BOTTOM,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.BOTTOM,
                    marginDp,
                )
                constraintSet.connect(buttonId, ConstraintSet.START, ConstraintSet.PARENT_ID, ConstraintSet.START, 0)
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, 0)
            }

            6 -> { // Center Left
                constraintSet.connect(buttonId, ConstraintSet.TOP, ConstraintSet.PARENT_ID, ConstraintSet.TOP, 0)
                constraintSet.connect(buttonId, ConstraintSet.BOTTOM, ConstraintSet.PARENT_ID, ConstraintSet.BOTTOM, 0)
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.START,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.START,
                    marginDp,
                )
            }

            7 -> { // Center Right
                constraintSet.connect(buttonId, ConstraintSet.TOP, ConstraintSet.PARENT_ID, ConstraintSet.TOP, 0)
                constraintSet.connect(buttonId, ConstraintSet.BOTTOM, ConstraintSet.PARENT_ID, ConstraintSet.BOTTOM, 0)
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, marginDp)
            }

            else -> { // Default to bottom right
                constraintSet.connect(
                    buttonId,
                    ConstraintSet.BOTTOM,
                    ConstraintSet.PARENT_ID,
                    ConstraintSet.BOTTOM,
                    marginDp,
                )
                constraintSet.connect(buttonId, ConstraintSet.END, ConstraintSet.PARENT_ID, ConstraintSet.END, marginDp)
            }
        }

        // Reset any absolute positioning that might have been set
        binding.settingsButton.translationX = 0f
        binding.settingsButton.translationY = 0f

        // The keyboard and speaker icons stand beside it, on the side with room.
        val keyboardId = binding.keyboardButton.id
        val gap = (12 * resources.displayMetrics.density).toInt()
        constraintSet.clear(keyboardId, ConstraintSet.START)
        constraintSet.clear(keyboardId, ConstraintSet.END)
        val soundId = binding.soundButton.id
        constraintSet.clear(soundId, ConstraintSet.START)
        constraintSet.clear(soundId, ConstraintSet.END)
        if (position in listOf(1, 3, 4, 5, 6)) {
            constraintSet.connect(keyboardId, ConstraintSet.START, buttonId, ConstraintSet.END, gap)
            constraintSet.connect(soundId, ConstraintSet.START, keyboardId, ConstraintSet.END, gap)
        } else {
            constraintSet.connect(keyboardId, ConstraintSet.END, buttonId, ConstraintSet.START, gap)
            constraintSet.connect(soundId, ConstraintSet.END, keyboardId, ConstraintSet.START, gap)
        }

        constraintSet.applyTo(constraintLayout)
    }

    /**
     * Display config from a new Mac always arrives AFTER codecSelected, so a
     * missing negotiation at this point proves the Mac app predates H.264
     * support — surface that instead of a silent black screen.
     */
    private fun warnIfAvcOnlyWithoutNegotiation() {
        if (!CodecCapabilities.hasHevcDecoder && streamClient?.codecNegotiated != true) {
            mainDiag("AVC-only device but Mac did not negotiate codec — Mac app too old")
            runOnUiThread {
                updateStatus("This device has no HEVC decoder. Update the Main Screen Mac app to enable H.264 support.")
            }
        }
    }

    /**
     * Recreate the decoder when the negotiated stream codec doesn't match the
     * decoder's mime. Display config and codecSelected can arrive in either
     * order on reconnect; without this, a decoder created with the default
     * HEVC mime keeps consuming the H.264 stream and never outputs a frame —
     * a permanent black screen on AVC-only devices (e.g. Unisoc tablets).
     */
    private fun onStreamCodecSelected(isHevc: Boolean) {
        val expectedMime =
            if (isHevc) MediaFormat.MIMETYPE_VIDEO_HEVC else MediaFormat.MIMETYPE_VIDEO_AVC
        runOnUiThread {
            val dec = videoDecoder
            when {
                dec == null -> {
                    mainDiag("Codec selected ($expectedMime) — initializing deferred decoder")
                    initializeDecoderForCurrentSurface()
                }
                dec.mime != expectedMime -> {
                    mainDiag("Stream codec is $expectedMime but decoder is ${dec.mime} — recreating")
                    dec.release()
                    videoDecoder = null
                    initializeDecoderForCurrentSurface()
                }
            }
        }
    }

    /**
     * Stream size first, since that is what the decoder and every other stat in this overlay
     * describe. The desktop size is appended only when it differs, so a scaled HiDPI desktop is
     * visible rather than silently standing in for the resolution actually being sent.
     */
    private fun updateResolutionOverlay() {
        if (displayWidth <= 0 || displayHeight <= 0) return
        val stream = "${displayWidth}x$displayHeight"
        val differs = desktopWidth > 0 && (desktopWidth != displayWidth || desktopHeight != displayHeight)
        binding.resolutionText.text =
            if (differs) "$stream (desktop ${desktopWidth}x$desktopHeight)" else stream
    }

    private fun shouldUseTextureView(): Boolean = displayFlipHorizontal || displayFlipVertical

    private fun activeVideoSurface(): Pair<Surface, Boolean>? {
        return if (shouldUseTextureView()) {
            currentTextureSurface?.takeIf { it.isValid }?.let { it to true }
        } else {
            currentSurfaceHolder?.surface?.takeIf { it.isValid }?.let { it to false }
        }
    }

    private fun initializeDecoderForCurrentSurface() {
        if (displayWidth <= 0 || displayHeight <= 0) {
            mainDiag("initializeDecoder skipped — no display config yet")
            return
        }
        // AVC-only device: an HEVC decoder can never decode the H.264 stream
        // the Mac will send — defer until codecSelected arrives, then
        // onStreamCodecSelected initializes with the correct mime.
        if (!CodecCapabilities.hasHevcDecoder && streamClient?.codecNegotiated != true) {
            mainDiag("initializeDecoder deferred — AVC-only device awaiting codec negotiation")
            return
        }

        val (surface, useTextureView) =
            activeVideoSurface() ?: run {
                val kind = if (shouldUseTextureView()) "TextureView" else "SurfaceView"
                mainDiag("initializeDecoder skipped — no valid $kind surface")
                return
            }

        if (videoDecoder != null && decoderUsingTextureView == useTextureView) {
            try {
                videoDecoder?.updateResolution(displayWidth, displayHeight)
                return
            } catch (e: Exception) {
                // Restarting the codec in place failed (crash on 1.0.1): build a fresh
                // decoder below instead, which reports failure in the UI rather than crashing.
                mainDiag("Decoder resize FAILED: ${e.message} — recreating")
            }
        }

        videoDecoder?.release()
        videoDecoder = null
        decoderUsingTextureView = useTextureView

        mainDiag(
            "initializeDecoder called, surface=$surface, valid=${surface.isValid}, " +
                "res=${displayWidth}x$displayHeight, texture=$useTextureView",
        )
        try {
            val displayObj =
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    display
                } else {
                    @Suppress("DEPRECATION")
                    windowManager.defaultDisplay
                }
            val mime =
                if (streamClient?.streamCodecIsHevc == false) {
                    MediaFormat.MIMETYPE_VIDEO_AVC
                } else {
                    MediaFormat.MIMETYPE_VIDEO_HEVC
                }
            videoDecoder = VideoDecoder(surface, displayObj, displayWidth, displayHeight, mime)
            videoDecoder?.onFrameDecoded = { buffer ->
                streamClient?.releaseBuffer(buffer)
            }
            videoDecoder?.onKeyframeRequired = { force, reason ->
                streamClient?.requestKeyframe(force = force, reason = reason)
            }
            videoDecoder?.onDecoderStalled = {
                // Black screen with live stats: tell the user why instead of
                // staying silent (issue #41). Toast renders above the (black)
                // SurfaceView; the settings panel is hidden while streaming.
                // The sustainable size, not the decoder's advertised one — that is typically far
                // above anything it can really output, which made this message actively misleading.
                val panel = PanelGeometry.of(displayObj)
                val cap =
                    panel?.let {
                        CodecCapabilities.maxStreamSize(
                            mime,
                            it.width,
                            it.height,
                            CodecCapabilities.REFERENCE_FPS,
                        )
                    }
                runOnUiThread {
                    val capText = cap?.let { " (max ~${it.first}×${it.second})" } ?: ""
                    android.widget.Toast
                        .makeText(
                            this,
                            "No video output — the stream resolution may exceed " +
                                "this tablet's decoder limit$capText. " +
                                "Lower the resolution or refresh rate, or disable HiDPI, on the Mac.",
                            android.widget.Toast.LENGTH_LONG,
                        ).show()
                }
            }
            streamClient?.requestKeyframe(force = true, reason = "decoder initialized")
            mainDiag("Decoder initialized OK ${displayWidth}x$displayHeight mime=$mime, texture=$useTextureView")
            log("✅ Decoder initialized ${displayWidth}x$displayHeight $mime (${displayObj?.refreshRate ?: 60f}Hz)")
        } catch (e: Exception) {
            decoderUsingTextureView = false
            mainDiag("Decoder init FAILED: ${e.message}")
            log("❌ Failed to initialize decoder: ${e.message}")
            runOnUiThread {
                updateStatus("Video decoder failed: ${e.message}")
                // The status text sits in the settings panel, hidden while streaming —
                // without this the user would just see a black screen.
                if (isConnected) {
                    android.widget.Toast
                        .makeText(
                            this,
                            "Video decoder failed — disconnect and reconnect to retry.",
                            android.widget.Toast.LENGTH_LONG,
                        ).show()
                }
            }
        }
    }

    /**
     * Wire up all StreamClient callbacks. Used by both USB connect() and wireless connectWireless().
     */
    private fun setupStreamClientCallbacks(client: StreamClient) {
        client.onFrameReceived = { frameData, frameSize, timestamp, isKeyframe ->
            val dec = videoDecoder
            if (dec != null) {
                dec.decode(frameData, frameSize, timestamp, isKeyframe)
            } else {
                // Normal while the app is in the background, and up to 120 times a second.
                if (framesWithoutDecoder++ % 600 == 0) mainDiag("FRAME DROPPED: videoDecoder is null!")
                client.releaseBuffer(frameData)
            }
        }

        videoDecoder?.onFrameDecoded = { buffer ->
            streamClient?.releaseBuffer(buffer)
        }

        client.onLatencyMeasured = { rttMs ->
            runOnUiThread {
                binding.latencyText.text = String.format("%.1f ms", rttMs)
            }
        }

        client.onConnectionStatus = { connected -> runOnUiThread { onConnectionStatus(client, connected) } }

        client.onDesktopSize = { w, h ->
            desktopWidth = w
            desktopHeight = h
            runOnUiThread { updateResolutionOverlay() }
        }

        client.onSoundOutput = { runOnUiThread { updateSideButtons() } }
        client.onTypingStatus = { status ->
            runOnUiThread {
                if (client === streamClient && !client.isClosed) {
                    macAnswersWhileBusy = true
                    typing.onStatus(status)
                }
            }
        }

        client.onCodecSelected = { isHevc -> onStreamCodecSelected(isHevc) }

        client.onDisplaySize = { width, height, rotation, flipHorizontal, flipVertical ->
            mainDiag("onDisplaySize: ${width}x$height @ $rotation°, h=$flipHorizontal, v=$flipVertical")
            warnIfAvcOnlyWithoutNegotiation()
            displayWidth = width
            displayHeight = height
            displayRotation = rotation
            displayFlipHorizontal = flipHorizontal
            displayFlipVertical = flipVertical
            runOnUiThread {
                updateResolutionOverlay()
                applyRotation(rotation, flipHorizontal, flipVertical)
                initializeDecoderForCurrentSurface()
            }
            log("Display: ${width}x$height @ $rotation°")
        }

        client.onStats = { fps, mbps ->
            runOnUiThread {
                binding.fpsText.text = String.format("%.1f", fps)
                binding.bitrateText.text = String.format("%.1f Mbps", mbps)
            }
        }
    }

    private fun onConnectionStatus(
        client: StreamClient,
        connected: Boolean,
    ) {
        // Late news from a connection that a newer one, or the user, has already replaced.
        if (client !== streamClient || (connected && client.isClosed)) return
        if (connected && !isConnected) connectedWithCable = hasCableToComputer() && isUsbDebuggingOn()
        isConnected = connected
        reviewPrompter.onConnectionChanged(connected)
        if (isDestroyed) return
        updateStatus(if (connected) "Connected - Streaming active" else "Disconnected")
        binding.connectButton.isEnabled = !connected
        binding.disconnectButton.isEnabled = connected
        binding.statusIndicator.setBackgroundResource(
            if (connected) android.R.color.holo_green_light else android.R.color.holo_red_light,
        )
        if (connected) {
            reconnecting = false
            startPingTimer()
            stopChecklistUpdates()
            enableFullscreenMode()
            binding.settingsPanel.visibility = View.GONE
            applySettingsButtonVisibility()
            restoreSettingsButtonPosition()
            updateOverlayVisibility(prefs.showStatsOverlay)
            // For wireless mode, transition controller to CONNECTED here —
            // not in MainActivity.connectWireless's coroutine after the
            // receive loop returns (that runs AFTER disconnect, causing
            // a stale CONNECTED transition that hides the saved Macs).
            if (prefs.connectionMode == ConnectionMode.WIRELESS && !onCable) {
                if (client.isEncrypted) acceptsUnencrypted = false
                wirelessController.onConnectSuccess(client.connectedHost, client.isEncrypted)
            }
        } else {
            stopPingTimer()
            typing.onDisconnected()
            disableFullscreenMode()
            resetOrientationToSensor()
            binding.settingsPanel.visibility = View.VISIBLE
            binding.settingsButton.visibility = View.GONE
            binding.statusBar.visibility = View.GONE
            onSessionEnded(client)
        }
        updateConnectionRow()
    }

    // ==================== Reconnecting ====================

    /** The user chose to go without encryption, which then also holds for reconnecting by itself. */
    private var acceptsUnencrypted = false

    private fun onSessionEnded(client: StreamClient) {
        if (switchingLink) return
        if (!wantsConnection) {
            showIdle()
            return
        }
        val wait = reconnectPolicy.onDropped(client.sessionEnd, client.sessionLengthMs)
        mainDiag("Connection dropped (${client.sessionEnd}), next attempt in $wait ms")
        if (wait != null) {
            if (onCable && client.sessionLengthMs < CableSwitch.HELD_MS) {
                // Back to what the user chose, and no new try for a while.
                onCable = false
                cableSwitch.onTrouble(SystemClock.elapsedRealtime())
            } else if (!hasCableToComputer()) {
                onCable = false
            }
            scheduleReconnect(wait)
        } else {
            disconnect()
            showError(
                if (client.sessionEnd == SessionEnd.REPLACED) {
                    "Another tablet is using this Mac now.\n\nTap Connect to use it here again."
                } else {
                    "The Mac keeps closing the connection.\n\n" +
                        "It serves one tablet at a time, so another one may be connected to it."
                },
            )
        }
    }

    private fun scheduleReconnect(waitMs: Long) {
        reconnecting = true
        // Its test connections would take the Mac's one place for a tablet.
        stopChecklistUpdates()
        if (prefs.connectionMode == ConnectionMode.WIRELESS) {
            wirelessController.showReconnecting()
        } else {
            updateStatus("Connection dropped. Reconnecting…")
            binding.connectButton.isEnabled = true
            binding.connectButton.text = "Cancel"
        }
        reconnectTimer?.cancel()
        // Nobody is looking: onResume picks it up again.
        if (!lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)) return
        reconnectTimer =
            lifecycleScope.launch {
                kotlinx.coroutines.delay(waitMs)
                reconnectNow()
            }
    }

    private fun reconnectNow() {
        if (onCable) {
            // The Mac bridges its own port, which the pairing knows.
            connect("127.0.0.1", wirelessController.reconnectTarget()?.port ?: usbPort, again = true)
            return
        }
        if (prefs.connectionMode == ConnectionMode.USB) {
            connect(usbHost, usbPort, again = true)
            return
        }
        val mac = wirelessController.reconnectTarget()
        if (mac == null) {
            disconnect()
        } else {
            connectWireless(
                mac,
                WirelessTabController.defaultDeviceName(applicationContext),
                again = true,
                mustEncrypt = mac.encrypts && !acceptsUnencrypted,
            )
        }
    }

    private fun watchCable() {
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) {
                while (true) {
                    checkCable()
                    kotlinx.coroutines.delay(CableSwitch.CHECK_MS)
                }
            }
        }
    }

    private suspend fun checkCable() {
        val cable = hasCableToComputer() && isUsbDebuggingOn()
        if (onCable) {
            if (isConnected && !cable) switchLink(toCable = false)
            return
        }
        val ask = cableSwitch.shouldAsk(cable, SystemClock.elapsedRealtime())
        if (!ask || !canMoveToCable()) return
        val port = wirelessController.reconnectTarget()?.port ?: return
        val answers = withContext(Dispatchers.IO) { checkServerRunning("127.0.0.1", port) }
        when {
            !answers -> cableSwitch.onNoAnswer(SystemClock.elapsedRealtime())
            canMoveToCable() -> switchLink(toCable = true)
        }
    }

    /** Also while wireless is being brought back: the cable may be what still works. */
    private fun canMoveToCable(): Boolean =
        prefs.switchToUsb &&
            !onCable &&
            prefs.connectionMode == ConnectionMode.WIRELESS &&
            wantsConnection &&
            (isConnected || reconnecting) &&
            macAnswersWhileBusy

    private fun switchLink(toCable: Boolean) {
        mainDiag(if (toCable) "Cable plugged in, switching to USB" else "Cable unplugged, switching to wireless")
        onCable = toCable
        reconnecting = true
        switchingLink = true
        streamClient?.disconnect()
        switchingLink = false
        wirelessController.showSwitching(toCable)
        reconnectNow()
    }

    /**
     * Makes [client] the one connection of this screen.
     *
     * @param again this attempt brings back a dropped connection; otherwise the user asked for it.
     */
    private fun beginConnection(
        client: StreamClient,
        again: Boolean,
    ) {
        reconnectTimer?.cancel()
        streamClient?.close()
        streamClient = client
        wantsConnection = true
        if (!again) {
            reconnecting = false
            onCable = false
            macAnswersWhileBusy = false
            reconnectPolicy.reset()
        }
        setupStreamClientCallbacks(client)
    }

    /**
     * [client] never got as far as streaming.
     *
     * @param canRetry whether the same attempt may work later
     * @param report tells the user, when this was not an attempt to bring back a dropped connection
     */
    private fun onConnectFailed(
        client: StreamClient,
        canRetry: Boolean,
        report: () -> Unit,
    ) {
        client.close()
        runOnUiThread {
            if (client !== streamClient || !wantsConnection || isDestroyed) return@runOnUiThread
            if (reconnecting && canRetry) {
                if (onCable) {
                    // The Mac app may only be restarting: soon ask over the cable again.
                    onCable = false
                    cableSwitch.onNoAnswer(SystemClock.elapsedRealtime())
                }
                scheduleReconnect(reconnectPolicy.onAttemptFailed())
            } else {
                disconnect()
                report()
            }
        }
    }

    /** The connect screen, with nothing going on. */
    private fun showIdle() {
        binding.connectButton.text = "Connect"
        binding.connectButton.isEnabled = true
        if (prefs.connectionMode == ConnectionMode.WIRELESS) {
            // Don't restart checklist (it conflicts with wireless on Mac).
            wirelessController.onStreamDisconnected()
        } else {
            startChecklistUpdates()
        }
    }

    /**
     * Code pairing (issue #35): manual host/port/code entry for tablets without
     * a camera. On success the Mac issues the real token and we connect through
     * the same path as a QR scan.
     */
    private fun showCodePairingDialog(prefill: SavedMac?) {
        val view = layoutInflater.inflate(R.layout.dialog_code_pairing, null)
        val hostField = view.findViewById<android.widget.EditText>(R.id.codePairHost)
        val portField = view.findViewById<android.widget.EditText>(R.id.codePairPort)
        val codeField = view.findViewById<android.widget.EditText>(R.id.codePairCode)
        val errorText = view.findViewById<android.widget.TextView>(R.id.codePairError)

        // Pairing a known Mac again: only the fresh code needs typing.
        prefill?.let {
            hostField.setText(it.host)
            portField.setText(it.port.toString())
        }

        val dialog =
            com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
                .setTitle("Pair with code")
                .setView(view)
                .setPositiveButton("Pair", null) // listener installed below so it doesn't auto-dismiss
                .setNegativeButton("Cancel", null)
                .create()

        dialog.setOnShowListener {
            val pairButton = dialog.getButton(android.app.AlertDialog.BUTTON_POSITIVE)
            pairButton.setOnClickListener {
                val host = hostField.text.toString().trim()
                val port = portField.text.toString().trim().toIntOrNull()
                val code = codeField.text.toString().filter { it.isDigit() }

                errorText.visibility = View.GONE
                when {
                    host.isEmpty() -> {
                        errorText.text = "Enter the Mac's address (shown as \"Listening\" under the QR)."
                        errorText.visibility = View.VISIBLE
                        return@setOnClickListener
                    }
                    port == null || port !in 1..65535 -> {
                        errorText.text = "Port must be between 1 and 65535."
                        errorText.visibility = View.VISIBLE
                        return@setOnClickListener
                    }
                    code.length != AuthHandshake.PAIR_CODE_LEN -> {
                        errorText.text = "The code is ${AuthHandshake.PAIR_CODE_LEN} digits."
                        errorText.visibility = View.VISIBLE
                        return@setOnClickListener
                    }
                }
                pairButton.isEnabled = false
                pairButton.text = "Pairing…"

                fun showPairError(message: String) {
                    runOnUiThread {
                        pairButton.isEnabled = true
                        pairButton.text = "Pair"
                        errorText.text = message
                        errorText.visibility = View.VISIBLE
                    }
                }

                val deviceName = WirelessTabController.defaultDeviceName(this@MainActivity)
                pairingJob =
                    lifecycleScope.launch(Dispatchers.IO) {
                        try {
                            val client = StreamClient(host, port!!, applicationContext)
                            val result = client.pairWithCode(code, deviceName, wirelessController.hasEncrypted(host))
                            // Dialog dismissed mid-flight (Cancel/back): drop the
                            // token instead of silently connecting.
                            ensureActive()
                            runOnUiThread {
                                dialog.dismiss()
                                wirelessController.onCodePairComplete(
                                    host,
                                    port,
                                    result.token,
                                    result.macName,
                                    result.encrypted,
                                )
                            }
                        } catch (e: StreamClient.PairingError) {
                            showPairError(
                                when (e) {
                                    is StreamClient.PairingError.CodeRejected ->
                                        "Code not accepted. Codes change after each use — " +
                                            "check the Mac for the current one."
                                    is StreamClient.PairingError.HostTooOld ->
                                        "Update Main Screen on the Mac to use code pairing."
                                },
                            )
                        } catch (e: StreamClient.WirelessConnectError) {
                            showPairError(
                                when (e) {
                                    is StreamClient.WirelessConnectError.NetworkUnreachable ->
                                        "No response from $host:$port. Check both devices are " +
                                            "on the same WiFi and the Mac app is running."
                                    is StreamClient.WirelessConnectError.NotEncrypted ->
                                        "This Mac encrypted the connection before, but not now. Update " +
                                            "its app, or delete it from the list and pair again."
                                    else -> "Connection error — try again."
                                },
                            )
                        } catch (e: kotlinx.coroutines.CancellationException) {
                            throw e
                        } catch (e: Exception) {
                            log("Code pairing failed unexpectedly: ${e.message}")
                            showPairError("Pairing failed — try again.")
                        }
                    }
            }
        }
        dialog.setOnDismissListener {
            pairingJob?.cancel()
            pairingJob = null
        }
        dialog.show()
    }

    private fun connectWireless(
        mac: SavedMac,
        deviceName: String,
        again: Boolean = false,
        mustEncrypt: Boolean = mac.encrypts,
    ) {
        if (!again) acceptsUnencrypted = !mustEncrypt
        val client = StreamClient(mac.host, mac.port, applicationContext, mac.altHosts)
        beginConnection(client, again)
        lifecycleScope.launch(Dispatchers.IO) {
            log("Connecting wirelessly to ${mac.host}:${mac.port}...")
            try {
                client.connectWireless(mac.token, deviceName, mustEncrypt)
                // NOTE: onConnectSuccess is fired from onConnectionStatus(true)
                // right after handshake OK — not here. This line runs AFTER the
                // receive loop exits, i.e. AFTER disconnect.
            } catch (e: kotlinx.coroutines.CancellationException) {
                client.close()
                throw e
            } catch (e: Exception) {
                log("Wireless connect failed: ${e.message}")
                val error =
                    e as? StreamClient.WirelessConnectError ?: StreamClient.WirelessConnectError.NetworkUnreachable
                onConnectFailed(client, error.mayPass) {
                    wirelessController.onConnectError(error)
                    if (error is StreamClient.WirelessConnectError.NotEncrypted) offerUnencrypted(mac, deviceName)
                }
            }
        }
    }

    /** This tablet may be the Mac's only screen, so the way in after going back to an older Mac app. */
    private fun offerUnencrypted(
        mac: SavedMac,
        deviceName: String,
    ) {
        com.google.android.material.dialog.MaterialAlertDialogBuilder(this)
            .setTitle("Connect without encryption?")
            .setMessage(
                "${mac.displayName} encrypted the connection before, but not now. That is expected if an older " +
                    "version of the Mac app is installed.\n\nIf not, someone on this network may be trying to get " +
                    "in: connecting would give them the pairing key.",
            )
            .setPositiveButton("Cancel", null)
            .setNegativeButton("Connect anyway") { _, _ -> connectWireless(mac, deviceName, mustEncrypt = false) }
            .show()
    }

    private fun connect(
        host: String,
        port: Int,
        again: Boolean = false,
    ) {
        usbHost = host
        usbPort = port
        val client = StreamClient(host, port, applicationContext)
        client.pairedTokens = { PairedHostStorage(applicationContext).all().map { it.token } }
        beginConnection(client, again)
        // Its test connections and this one would throw each other out.
        stopChecklistUpdates()
        lifecycleScope.launch(Dispatchers.IO) {
            log("Connecting to $host:$port...")
            try {
                client.connect()
            } catch (e: kotlinx.coroutines.CancellationException) {
                client.close()
                throw e
            } catch (e: Exception) {
                log("Connect failed: ${e.message}")
                onConnectFailed(client, canRetry = true) {
                    updateStatus("Connection failed")
                    showError(usbErrorMessage(e, port))
                }
            }
        }
    }

    private fun usbErrorMessage(
        e: Exception,
        port: Int,
    ): String =
        when {
            e is java.io.EOFException || e.message?.contains("ECONNREFUSED") == true -> {
                "Mac server is not running.\n\nPlease start Main Screen.app on your Mac first."
            }

            e.message?.contains("Network is unreachable") == true -> {
                "Cannot reach Mac.\n\n" +
                    "Make sure both devices are connected via USB cable and ADB reverse is configured."
            }

            e is java.net.SocketTimeoutException -> {
                "Connection timeout.\n\nCheck if Mac firewall is blocking port $port."
            }

            else -> {
                "Connection failed: ${e.message}\n\n" +
                    "Try:\n• Start Main Screen.app on Mac\n" +
                    "• Check USB connection\n• Run: adb reverse tcp:$port tcp:$port"
            }
        }

    /** The user is done with the connection, or with waiting for it. It stays off until they connect again. */
    private fun disconnect() {
        wantsConnection = false
        reconnecting = false
        onCable = false
        reconnectTimer?.cancel()
        reconnectPolicy.reset()
        stopPingTimer()
        val client = streamClient
        if (client != null && !client.isClosed) {
            client.disconnect()
        } else if (!isDestroyed) {
            updateStatus("Disconnected")
            showIdle()
        }
        updateConnectionRow()
        // Reset display config so next connect defers decoder init until config arrives
        displayWidth = 0
        displayHeight = 0
        desktopWidth = 0
        desktopHeight = 0
        displayFlipHorizontal = false
        displayFlipVertical = false
        runOnUiThread {
            binding.textureView.visibility = View.GONE
            applyTextureTransform()
        }
        log("Disconnected")
    }

    private fun startPingTimer() {
        stopPingTimer()
        pingJob =
            lifecycleScope.launch(Dispatchers.IO) {
                while (true) {
                    kotlinx.coroutines.delay(1000) // Ping every 1 second
                    streamClient?.sendPing()
                }
            }
    }

    private fun stopPingTimer() {
        pingJob?.cancel()
        pingJob = null
    }

    private fun cleanup() {
        try {
            disconnect()
            videoDecoder?.release()
            videoDecoder = null
            currentTextureSurface?.release()
            currentTextureSurface = null

            // Release wake lock safely
            try {
                if (wakeLock?.isHeld == true) {
                    wakeLock?.release()
                }
            } catch (e: Exception) {
                // Ignore wake lock release errors
            }
            wakeLock = null
            log("🎮 Performance mode DISABLED")
        } catch (e: Exception) {
            log("⚠️ Cleanup error: ${e.message}")
        }
    }

    private fun listenForInput(picture: View) {
        picture.setOnTouchListener { view, event ->
            typing.onStreamTouch(event)
            if (!handleMouse(view, event)) handleTouch(view, event)
            true
        }
        // A mouse's movement without a button, and its wheel, are not touches.
        picture.setOnHoverListener { view, event -> handleMouse(view, event) }
        picture.setOnGenericMotionListener { view, event -> handleMouse(view, event) }
    }

    /** @return false if this is not a mouse, or the Mac only knows touches */
    private fun handleMouse(
        view: View,
        event: MotionEvent,
    ): Boolean {
        val client = streamClient ?: return false
        if (!client.macTakesMouse || !event.isFromSource(InputDevice.SOURCE_MOUSE)) return false

        when (event.actionMasked) {
            // Two fingers on a touchpad arrive as a touch without a button; they scroll as touches do.
            MotionEvent.ACTION_DOWN -> {
                mouseHeld = event.buttonState and MouseWire.BUTTONS != 0
                if (!mouseHeld) return false
            }

            MotionEvent.ACTION_MOVE, MotionEvent.ACTION_POINTER_DOWN, MotionEvent.ACTION_POINTER_UP -> {
                if (!mouseHeld) return false
            }

            MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                if (!mouseHeld) return false
                mouseHeld = false
            }

            // Also sent when a button goes down, with nothing new in it.
            MotionEvent.ACTION_HOVER_EXIT -> {
                return true
            }
        }

        val x = event.x / view.width
        val y = event.y / view.height
        val scrolls = event.actionMasked == MotionEvent.ACTION_SCROLL
        client.sendMouse(
            x = if (displayFlipHorizontal) 1f - x else x,
            y = if (displayFlipVertical) 1f - y else y,
            // Not for a press on a button of this app that lies over the picture.
            buttons = if (mouseHeld) event.buttonState else 0,
            wheelX = if (scrolls) event.getAxisValue(MotionEvent.AXIS_HSCROLL) else 0f,
            wheelY = if (scrolls) event.getAxisValue(MotionEvent.AXIS_VSCROLL) else 0f,
        )
        return true
    }

    private fun handleTouch(
        view: View,
        event: MotionEvent,
    ) {
        val rawX = event.x / view.width.toFloat()
        val rawY = event.y / view.height.toFloat()
        val x = if (displayFlipHorizontal) 1f - rawX else rawX
        val y = if (displayFlipVertical) 1f - rawY else rawY
        val pointerCount = event.pointerCount.coerceAtMost(2)

        var x2 = 0f
        var y2 = 0f
        if (pointerCount >= 2) {
            val rawX2 = event.getX(1) / view.width.toFloat()
            val rawY2 = event.getY(1) / view.height.toFloat()
            x2 = if (displayFlipHorizontal) 1f - rawX2 else rawX2
            y2 = if (displayFlipVertical) 1f - rawY2 else rawY2
        }

        when (event.actionMasked) {
            MotionEvent.ACTION_DOWN -> {
                inputPredictor.reset()
                inputPredictor.addSample(x, y)
                streamClient?.sendTouch(x, y, 0, pointerCount, x2, y2)
            }

            MotionEvent.ACTION_POINTER_DOWN -> {
                streamClient?.sendTouch(x, y, 0, pointerCount, x2, y2)
            }

            MotionEvent.ACTION_MOVE -> {
                if (pointerCount == 1) {
                    inputPredictor.addSample(x, y)
                    val (px, py) = inputPredictor.predictPosition(12f)
                    streamClient?.sendTouch(px, py, 1, 1)
                } else {
                    streamClient?.sendTouch(x, y, 1, pointerCount, x2, y2)
                }
            }

            MotionEvent.ACTION_UP -> {
                inputPredictor.reset()
                streamClient?.sendTouch(x, y, 2, 1)
            }

            MotionEvent.ACTION_POINTER_UP -> {
                streamClient?.sendTouch(x, y, 2, pointerCount, x2, y2)
            }

            MotionEvent.ACTION_CANCEL -> {
                inputPredictor.reset()
                streamClient?.sendTouch(x, y, 2, 1)
            }
        }
    }

    private fun applyRotation(
        rotation: Int,
        flipHorizontal: Boolean,
        flipVertical: Boolean,
    ) {
        requestedOrientation =
            when (rotation) {
                90 -> ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                180 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
                270 -> ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
                else -> ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
            }

        binding.surfaceView.rotation = 0f
        binding.surfaceView.visibility = View.VISIBLE
        binding.textureView.visibility = if (flipHorizontal || flipVertical) View.VISIBLE else View.GONE
        applyTextureTransform()

        log(
            "🔄 Orientation: ${when (rotation) {
                90 -> "Portrait"
                180 -> "Landscape (flipped)"
                270 -> "Portrait (flipped)"
                else -> "Landscape"
            }}${if (flipHorizontal || flipVertical) " mirrored" else ""}",
        )
    }

    private fun applyTextureTransform() {
        val view = binding.textureView
        val matrix = Matrix()
        val centerX = view.width / 2f
        val centerY = view.height / 2f
        matrix.postScale(
            if (displayFlipHorizontal) -1f else 1f,
            if (displayFlipVertical) -1f else 1f,
            centerX,
            centerY,
        )
        view.setTransform(matrix)
    }

    /**
     * Reset orientation to follow device sensor (when disconnected)
     */
    private fun resetOrientationToSensor() {
        requestedOrientation = ActivityInfo.SCREEN_ORIENTATION_FULL_SENSOR
    }

    private fun log(message: String) {
        runOnUiThread {
            val current = binding.logText.text.toString()
            val lines = current.split("\n").takeLast(5)
            binding.logText.text = (lines + message).joinToString("\n")
        }
    }

    override fun onResume() {
        super.onResume()
        // Only nudge about updates while idle — never over a live stream.
        if (!isConnected && !reconnecting) appUpdater.checkForUpdate()
        // Back on screen: try at once, unless an attempt is already going on.
        if (reconnecting && streamClient?.isClosed != false) scheduleReconnect(0)
    }

    override fun onStop() {
        super.onStop()
        reconnectTimer?.cancel()
    }

    override fun onDestroy() {
        super.onDestroy()
        stopChecklistUpdates()
        cleanup()
    }

    // ==================== Connection Checklist ====================

    private fun startChecklistUpdates() {
        // Stop any existing runnable first to prevent duplicates
        checklistRunnable?.let {
            checklistHandler.removeCallbacks(it)
        }

        checklistRunnable =
            object : Runnable {
                override fun run() {
                    updateChecklist()
                    checklistHandler.postDelayed(this, 2000) // Update every 2 seconds
                }
            }
        checklistHandler.post(checklistRunnable!!)
    }

    private fun stopChecklistUpdates() {
        checklistRunnable?.let {
            checklistHandler.removeCallbacks(it)
            checklistRunnable = null
        }
    }

    private fun updateChecklist() {
        // Skip if connected (to prevent socket conflicts)
        if (isConnected) return

        // Check Developer Mode (if we can run this app with USB debugging, dev mode is enabled)
        val isDeveloperModeEnabled =
            Settings.Secure.getInt(
                contentResolver,
                Settings.Global.DEVELOPMENT_SETTINGS_ENABLED,
                0,
            ) == 1
        updateChecklistItem(binding.checkDeveloperMode, isDeveloperModeEnabled)

        // Check USB Debugging (ADB enabled)
        val isAdbEnabled = isUsbDebuggingOn()
        val hasCable = hasCableToComputer()

        // Check Mac Server (try to connect to port)
        lifecycleScope.launch(Dispatchers.IO) {
            // Double-check connection state before socket test
            if (isConnected) return@launch

            val port =
                binding.portInput.text
                    .toString()
                    .toIntOrNull() ?: 54321
            val isServerRunning = checkServerRunning("127.0.0.1", port)
            runOnUiThread {
                // Final check before updating UI
                if (isConnected) return@runOnUiThread

                updateChecklistItem(binding.checkMacServer, isServerRunning)

                // The Mac answers here only through adb: if not over a cable, that is wireless debugging.
                val overWireless = isServerRunning && !(hasCable && isAdbEnabled)
                updateChecklistItem(binding.checkUsbDebugging, isAdbEnabled || overWireless)
                binding.textUsbDebugging.text =
                    if (overWireless) "Wireless debugging enabled" else "USB debugging enabled"
                updateChecklistItem(binding.checkUsbConnected, hasCable || overWireless)
                binding.textUsbConnected.text =
                    when {
                        !overWireless -> "USB cable connected"
                        hasCable -> "Connected by wireless debugging, not the cable"
                        else -> "Connected by wireless debugging, no cable"
                    }

                // Update main status indicator based on all checklist items
                val allReady = isDeveloperModeEnabled && isServerRunning
                updateMainStatus(allReady)
            }
        }
    }

    private fun updateMainStatus(allReady: Boolean) {
        binding.statusIndicator.setBackgroundResource(
            if (allReady) {
                R.drawable.status_indicator_green
            } else {
                R.drawable.status_indicator_red
            },
        )
        binding.statusText.text = if (allReady) "Ready to connect" else "Not ready to connect"
    }

    private fun updateChecklistItem(
        indicator: View,
        isOk: Boolean,
    ) {
        indicator.setBackgroundResource(
            if (isOk) {
                R.drawable.status_indicator_green
            } else {
                R.drawable.status_indicator_red
            },
        )
    }

    /** Debugging over a cable. Android has a setting of its own for wireless debugging. */
    private fun isUsbDebuggingOn(): Boolean =
        Settings.Global.getInt(contentResolver, Settings.Global.ADB_ENABLED, 0) == 1

    /** True for a data cable to a computer; a charger, a keyboard or a mouse does not count. */
    private fun hasCableToComputer(): Boolean {
        // Android keeps the last one of these, so it can be read without waiting.
        val state = registerReceiver(null, IntentFilter("android.hardware.usb.action.USB_STATE"))
        return state?.getBooleanExtra("configured", false) == true
    }

    /**
     * Check if Mac server is actually running (not just ADB reverse)
     *
     * Problem: When `adb reverse tcp:8888 tcp:8888` is active, ADB daemon listens on port 8888.
     * A simple socket connect will succeed to ADB daemon, not the actual Mac server.
     *
     * Solution: After connecting, try to read data with a short timeout.
     * Mac server sends display config (type=1) immediately upon connection.
     * ADB daemon doesn't send anything, so read will timeout → false.
     */
    private fun checkServerRunning(
        host: String,
        port: Int,
    ): Boolean {
        var socket: Socket? = null
        return try {
            socket = Socket()
            socket.connect(InetSocketAddress(host, port), 300) // 300ms connect timeout
            socket.soTimeout = 200 // 200ms read timeout

            // Try to read - Mac server sends display config immediately
            // ADB daemon doesn't send anything, so read will timeout
            val input = socket.getInputStream()
            val firstByte = input.read() // Blocks up to soTimeout

            // If we got data (>= 0), it's the real Mac server
            // -1 means EOF (connection closed), anything else is data
            firstByte >= 0
        } catch (e: Exception) {
            // Timeout, connection refused, or other error = server not running
            false
        } finally {
            try {
                socket?.close()
            } catch (e: Exception) {
                // ignore
            }
        }
    }
}
