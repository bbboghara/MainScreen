import Cocoa
import SwiftUI
import Combine
import ApplicationServices
import os.log
@preconcurrency import ScreenCaptureKit

// MARK: - Gesture State Machine

enum GestureState {
    case idle
    case pending          // Touch down, waiting to determine gesture
    case scrolling        // 1-finger scroll
    case longPressReady   // Long press detected, waiting for drag or release
    case dragging         // Long press + drag (left mouse drag)
    case twoFingerScroll  // 2-finger scroll
    case pinching         // Pinch zoom
}

struct GestureThresholds {
    static let tapMaxDistance: CGFloat = 15
    static let tapMaxTime: UInt64 = 250_000_000       // 250ms
    static let doubleTapMaxTime: UInt64 = 400_000_000  // 400ms
    static let doubleTapMaxDistance: CGFloat = 20
    static let longPressTime: UInt64 = 500_000_000     // 500ms
    static let scrollSensitivity: CGFloat = 1.2
    static let pinchMinDistance: CGFloat = 20
    static let minTouchInterval: UInt64 = 8_000_000    // ~120Hz
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var streamingServer: StreamingServer?
    var screenCapture: ScreenCapture?
    var virtualDisplayManager: VirtualDisplayManager?
    var settings = DisplaySettings()
    var settingsWindow: SettingsWindowController?
    var statusItem: NSStatusItem?
    let pairedDeviceStore = PairedDeviceStore()
    let deviceProfileStore = DeviceProfileStore()
    /// Profile key of the tablet currently streaming (nil when none, or when
    /// it is an older USB app that does not identify itself).
    private var activeProfileKey: String?
    /// True while prepareProfile copies a profile into `settings` and rebuilds
    /// the display: the observers that would restart the server or push a
    /// display config early stand down, the switch does that work itself.
    private var isSwitchingProfile = false
    /// Name of the wireless device currently streaming (nil when no wireless client is active).
    /// Used to roll its `lastConnected` timestamp forward every status refresh tick so the UI
    /// shows "just now" while connected and freezes at the disconnect moment afterward.
    private var currentWirelessDevice: String?
    private var cancellables = Set<AnyCancellable>()
    private var permissionCheckTimer: Timer?
    private var statusRefreshTimer: Timer?
    private var openAdbAttached = false
    /// Cables already chosen over wireless debugging.
    private var bridgedCables: Set<String> = []
    /// What attached devices said about themselves, asked once for each.
    private var adbDetails: [String: StatusDetector.Details] = [:]
    /// Counts the USB connections: only a check that began after the latest one
    /// can tell what carries it.
    private var usbSession = 0
    private var autoQuality: AutoQuality?
    private var autoIsWireless = false
    private var usbClientName = ""
    private var lastUSBStatus: String?
    /// Reentrancy latch for startServer() — a second Start (double-clicked menu
    /// item, auto-start racing a manual click) must not build a second virtual
    /// display / server. Main-actor confined.
    private var isStartingServer = false
    /// One adb status check at a time: a slow adb must not pile them up.
    private var isCheckingUSB = false
    /// Counts starts and stops, so that a retry planned before one is dropped.
    private var serverGeneration = 0
    private var failedStarts = 0
    /// The mode the server was started for.
    private var launchedMode: ConnectionMode?
    /// Profile switches run one after the other, and only the newest tablet
    /// is released to stream.
    private var profileSwitch: Task<Void, Never>?
    private var profileRequest = 0
    /// The effective refresh rate the running pipeline was built with — lets
    /// the refresh-rate observer skip restarts that would change nothing.
    private var lastAppliedRefreshRate: Int?
    var isDaemonMode = false // Deprecated: keeping variable for ABI compatibility but unused

    func applicationDidFinishLaunching(_ notification: Notification) {
        print("✅ App launched")

        // Create menu bar item
        setupMenuBar()

        // Setup settings window
        setupSettingsWindow()

        // Setup settings observers
        setupSettingsObservers()

        // Check permissions
        Task {
            await checkPermissions()
        }

        // Periodic status refresh for the per-mode checklist (ADB / WiFi / Listening IP).
        // In the common modes: a scheduled timer stands still while a menu is open or something is dragged.
        let refresh = Timer(timeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatusIndicators()
            }
        }
        RunLoop.main.add(refresh, forMode: .common)
        statusRefreshTimer = refresh
        // Initial refresh so the UI isn't blank for 2 seconds.
        Task { @MainActor in
            refreshStatusIndicators()
        }

        if #available(macOS 13.0, *) {
            if DaemonManager.shared.isEnabled {
                print("🚀 Launch at Login is enabled - starting silently in background")
                // Do not show settings window automatically.
                // applicationShouldHandleReopen will show it if the user manually launched the app.
            } else {
                showSettings()
            }
        } else {
            showSettings()
        }

        // Declarative auto-start (no Mac interaction): start the server in the
        // chosen Startup mode if enabled. No blocking permission modal here —
        // it cannot be acted on when the Mac is headless.
        let resume = settings.resumeAfterRestart
        settings.resumeAfterRestart = false
        if settings.autoStartStreamingOnLaunch || resume {
            // After the Restart button everything goes on as it was.
            if !resume { settings.connectionMode = settings.startupMode }
            Task {
                await self.checkPermissions()
                if self.settings.hasScreenRecordingPermission {
                    await self.startServer()
                } else {
                    debugLog("Auto-start skipped: Screen Recording permission not granted")
                }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            showSettings()
        }
        return true
    }

    @MainActor
    private func refreshStatusIndicators() {
        settings.adbInstalled = StatusDetector.adbInstalled()
        settings.wifiConnected = StatusDetector.wifiReachable()
        settings.listeningAddress = LANAddressResolver.primaryIPv4()
        let policy = connectionPolicy()
        applyWiFiAccess(policy)

        // "Displays have separate Spaces" off → any fullscreen app blanks the
        // virtual display (#50). Nothing we can do about it from capture side;
        // surface it so the user knows why the tablet went black.
        let separateSpaces = NSScreen.screensHaveSeparateSpaces
        if separateSpaces != settings.displaysHaveSeparateSpaces {
            settings.displaysHaveSeparateSpaces = separateSpaces
            if !separateSpaces {
                debugLog("WARNING: 'Displays have separate Spaces' is OFF — fullscreen apps on the Mac will blank the tablet (#50)")
            }
        }

        // While a wireless client is actively streaming, keep its lastConnected
        // rolling forward so the UI shows "just now". On disconnect, the
        // onClientDisconnected handler clears currentWirelessDevice — from that
        // point lastConnected stays frozen at the disconnect moment, so the
        // "X minutes ago" label counts up correctly.
        if let name = currentWirelessDevice {
            pairedDeviceStore.upsert(name: name, lastConnected: Date())
        }

        guard !isCheckingUSB else { return }
        isCheckingUSB = true
        let port = Int(settings.port)
        let session = usbSession
        let known = adbDetails
        Task.detached { [weak self] in
            let states = StatusDetector.usbDeviceStates()
            let usbStatus = StatusDetector.describe(states)
            let devices = StatusDetector.ready(states)
            // Every attached device needs its own reverse (see setupADBReverse).
            let reverseOK = !devices.isEmpty
                && devices.allSatisfy { StatusDetector.adbReverseConfigured(port: port, serial: $0) }
            var details = known.filter { devices.contains($0.key) }
            for serial in devices where details[serial] == nil {
                guard devices.count > 1 || StatusDetector.isOpenNetwork(serial) else { continue }
                details[serial] = StatusDetector.details(of: serial)
            }
            let found = details
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isCheckingUSB = false
                self.adbDetails = found

                let isConnected = !devices.isEmpty

                // Only on change: this runs every 2 seconds.
                if self.lastUSBStatus != usbStatus {
                    self.lastUSBStatus = usbStatus
                    debugLog("USB status: \(usbStatus)")
                }

                // A device that does not answer counts as not encrypted.
                let isOpen = { StatusDetector.isOpenNetwork($0) && found[$0]?.encrypts($0) != true }
                self.openAdbAttached = devices.contains(where: isOpen)
                self.streamingServer?.openAdbAttached = self.openAdbAttached
                self.settings.adbLink = AdbLink.of(devices, isOpen: isOpen)
                if self.settings.clientLink == .usb, self.settings.clientAdbLink == nil, session == self.usbSession {
                    let own = devices.filter { !self.usbClientName.isEmpty && found[$0]?.name == self.usbClientName }
                    self.settings.clientAdbLink = AdbLink.of(own.isEmpty ? devices : own, isOpen: isOpen)
                    if let link = self.settings.clientAdbLink {
                        debugLog("USB connection carried by: \(link.label)")
                    }
                }
                let cables = Set(devices.filter(StatusDetector.isCable))
                // The tablet can list one bridge for both links: a new cable then looks
                // bridged while wireless debugging still carries the connection.
                let newCable = !cables.subtracting(self.bridgedCables).isEmpty && cables.count < devices.count
                self.settings.adbReverseConfigured = reverseOK

                // Self-healing USB bridge (level-triggered, not edge-triggered):
                // whenever USB is in use with the server running and a
                // device present but adb reverse missing, (re)establish it.
                // Covers replug, adb-server restart, etc. The server lifecycle
                // is NOT tied to device events — it stays up and the tablet
                // reconnects via its own connect button.
                if policy.usesUSB
                    && isConnected
                    && self.settings.isRunning
                    && (!reverseOK || newCable) {
                    debugLog(reverseOK
                        ? "🔌 Cable plugged in next to wireless debugging — new USB connections use the cable"
                        : "🔌 USB bridge missing while running — (re)establishing adb reverse")
                    self.bridgedCables = cables
                    Task { await self.setupADBReverse(preferring: cables.count < devices.count ? cables : []) }
                } else {
                    self.bridgedCables.formIntersection(cables)
                }
            }
        }
    }

    private func connectionPolicy() -> ConnectionPolicy {
        ConnectionPolicy(
            mode: settings.connectionMode,
            fallbackEnabled: settings.wifiWithoutMonitor,
            hasMonitor: MonitorDetector.hasMonitor()
        )
    }

    /// Open or close Wi-Fi on the running server. Nothing restarts, and a
    /// tablet that is already streaming stays: closing only stops new ones.
    @MainActor
    private func applyWiFiAccess(_ policy: ConnectionPolicy) {
        let active = settings.isRunning ? policy : nil
        if settings.activePolicy != active { settings.activePolicy = active }

        guard settings.isRunning, let server = streamingServer,
              (server.expectedAuthToken != nil) != policy.acceptsWiFi else { return }
        server.expectedAuthToken = policy.acceptsWiFi ? WirelessAuth.loadOrCreate() : nil
        debugLog(policy.acceptsWiFi
            ? "No monitor connected — accepting paired tablets over Wi-Fi"
            : "Wi-Fi closed to new connections")
    }

    /// A reset has to lock out the old token now, not at the next start.
    private func resetWirelessToken() {
        let token = WirelessAuth.reset()
        // The disconnect below must not put the tablet back on the paired list.
        currentWirelessDevice = nil
        settings.currentWirelessDevice = nil
        guard let server = streamingServer else { return }
        let offersPairing = server.expectedPairingCode != nil
        server.revokeAuthToken(replacement: server.expectedAuthToken == nil ? nil : token)
        if offersPairing { rotatePairingCode(on: server) }
    }

    @MainActor
    private func handleConnectionModeChange(to mode: ConnectionMode) async {
        debugLog("Connection mode changed to: \(mode.rawValue)")
        // Disconnect any active client immediately (per spec §6 / fix #2).
        let wasRunning = settings.isRunning
        if wasRunning {
            stopServer()
        }
        if mode == .wireless {
            // Generate token if missing; the QR will reflect it.
            _ = WirelessAuth.loadOrCreate()
        }
        if wasRunning {
            await startServer()
        }
    }

    /// Check permissions on demand (called when settings window opens or manually)
    func refreshPermissions() {
        Task {
            await checkPermissions()
        }
    }

    func setupSettingsObservers() {
        // Anything that decides the quality, the kind of connection included.
        // Read after the pause, when all of it is stored.
        Publishers.MergeMany(
            settings.$gamingBoost.map { _ in }.eraseToAnyPublisher(),
            settings.$usbAuto.map { _ in }.eraseToAnyPublisher(),
            settings.$bitrate.map { _ in }.eraseToAnyPublisher(),
            settings.$quality.map { _ in }.eraseToAnyPublisher(),
            settings.$refreshRate.map { _ in }.eraseToAnyPublisher(),
            settings.$wireless.map { _ in }.eraseToAnyPublisher(),
            settings.$connectionMode.map { _ in }.eraseToAnyPublisher(),
            settings.$clientLink.map { _ in }.eraseToAnyPublisher(),
            settings.$clientAdbLink.map { _ in }.eraseToAnyPublisher()
        )
        // Not RunLoop.main: that waits for an open menu or a drag to end, and
        // the tablet may have just moved from the cable to a slow network.
        .debounce(for: .milliseconds(250), scheduler: DispatchQueue.main)
        .sink { [weak self] in self?.applyQuality() }
        .store(in: &cancellables)

        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.updateAutoQuality() }
            .store(in: &cancellables)

        Publishers.CombineLatest3(settings.$rotation, settings.$flipHorizontal, settings.$flipVertical)
            .dropFirst()
            .sink { [weak self] rotation, flipHorizontal, flipVertical in
                // A profile switch sends the config itself, once the codec is known.
                guard let self = self, self.settings.isRunning, !self.isSwitchingProfile else { return }
                print("🔄 Display transform changed: \(rotation)°, h=\(flipHorizontal), v=\(flipVertical)")
                self.streamingServer?.updateDisplayTransform(rotation: rotation, flipHorizontal: flipHorizontal, flipVertical: flipVertical)
            }
            .store(in: &cancellables)

        // Observer cho touch enable/disable - propagate to streaming server so
        // incoming touch frames from the client are dropped early when off.
        settings.$touchEnabled
            .dropFirst()
            .sink { [weak self] enabled in
                self?.streamingServer?.touchEnabled = enabled
                // The tablet's key-up would be refused from now on.
                if !enabled { self?.releaseHeldInput() }
            }
            .store(in: &cancellables)

        // Observer cho connection mode changes — restart server with new auth/ADB policy.
        settings.$connectionMode
            .dropFirst()
            .sink { [weak self] mode in
                guard let self = self else { return }
                Task { @MainActor in
                    await self.handleConnectionModeChange(to: mode)
                }
            }
            .store(in: &cancellables)

        // Observer cho resolution changes — the virtual display is created at
        // server start, so a new resolution (list row or custom Apply) needs a
        // stop/start cycle to take effect, same as a connection-mode change.
        // Without this, changing resolution mid-run silently did nothing.
        settings.$resolution
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] resolution in
                guard let self = self, !self.isSwitchingProfile else { return }
                self.restartRunningServer(reason: "Resolution changed to \(resolution)")
            }
            .store(in: &cancellables)

        // Refresh rate shapes the virtual display mode AND the capture
        // interval, so it needs the same rebuild as a resolution change.
        // Debounced: the custom-FPS slider (issue #41) emits continuously
        // while dragging — restart once the value settles. The effective-rate
        // guard skips no-op restarts (drag ends back on the applied value, or
        // Gaming Boost is pinning the rate to 120).
        Publishers.CombineLatest3(
            settings.$refreshRate, settings.$usbAuto, settings.$wireless.map(\.frameRate).removeDuplicates()
        )
            .dropFirst()
            .debounce(for: .seconds(1.2), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                Task { @MainActor in
                    let effective = self.settings.displayRefreshRate
                    guard effective != self.lastAppliedRefreshRate else { return }
                    self.restartRunningServer(reason: "Refresh rate changed to \(effective) Hz")
                }
            }
            .store(in: &cancellables)

        // Every settings change lands in the profile it belongs to (see
        // syncCurrentProfile). objectWillChange fires before the new value is
        // stored; the debounce reads it after.
        settings.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.syncCurrentProfile()
            }
            .store(in: &cancellables)
    }

    /// Stop-and-restart the server to rebuild the virtual display and capture
    /// pipeline. No-op while stopped.
    private func restartRunningServer(reason: String) {
        Task { @MainActor in
            guard self.settings.isRunning else { return }
            debugLog("\(reason) — restarting server to rebuild virtual display")
            self.stopServer()
            await self.startServer()
        }
    }

    func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)

        if let button = statusItem?.button {
            button.image = NSImage(systemSymbolName: "display.2", accessibilityDescription: "Main Screen")
        }

        // Items are rebuilt on every open (menuNeedsUpdate) so the menu always
        // reflects live server/connection state.
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem?.menu = menu

        // Dim the menu bar icon while the server is stopped — at-a-glance
        // state without opening the menu.
        settings.$isRunning
            .receive(on: DispatchQueue.main)
            .sink { [weak self] running in
                self?.statusItem?.button?.appearsDisabled = !running
            }
            .store(in: &cancellables)
    }

    @objc private func toggleServerFromMenu() {
        if settings.isRunning {
            stopServer()
        } else {
            Task { [weak self] in
                await self?.startServer()
            }
        }
    }

    @objc private func selectUSBMode() {
        guard settings.connectionMode != .usb else { return }
        settings.connectionMode = .usb
    }

    @objc private func selectWirelessMode() {
        guard settings.connectionMode != .wireless else { return }
        settings.connectionMode = .wireless
    }

    func setupSettingsWindow() {
        settingsWindow = SettingsWindowController(settings: settings)

        settings.onResetToken = { [weak self] in self?.resetWirelessToken() }
        settings.onSoundOutputChosen = { [weak self] in self?.sound.set(onTablet: $0) }

        settings.onToggleServer = { [weak self] in
            guard let self else { return }
            if self.settings.isRunning {
                self.stopServer()
            } else {
                Task { [weak self] in
                    await self?.startServer()
                }
            }
        }
    }

    @objc func showSettings() {
        settingsWindow?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func checkPermissions() async {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        debugLog("checkPermissions — macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)")

        // Check Screen Recording permission using CoreGraphics API
        let hasScreenCapture = CGPreflightScreenCaptureAccess()
        await MainActor.run {
            settings.hasScreenRecordingPermission = hasScreenCapture
        }
        if hasScreenCapture {
            debugLog("Screen recording permission granted (CGPreflight)")

            // On macOS 26+, also verify ScreenCaptureKit is actually functional
            if version.majorVersion >= 26 {
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                    debugLog("SCShareableContent verification OK — \(content.displays.count) displays found")
                } catch {
                    debugLog("WARNING: CGPreflight OK but SCShareableContent failed on macOS 26: \(error.localizedDescription)")
                    debugLog("CGDisplayStream fallback will likely activate at capture time")
                }
            }
        } else {
            debugLog("Screen recording permission not granted yet")
            CGRequestScreenCaptureAccess()
        }

        // Check Accessibility permission (required for touch/mouse injection)
        await checkAccessibilityPermission()
    }

    func checkAccessibilityPermission() async {
        let trusted = AXIsProcessTrusted()
        await MainActor.run {
            settings.hasAccessibilityPermission = trusted
        }
        if trusted {
            print("✅ Accessibility permission granted")
        } else {
            print("⚠️  Accessibility permission not granted - touch control will not work")
        }
    }

    @MainActor
    func promptAccessibilityPermission() {
        // This will show the system prompt to grant Accessibility permission
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        settings.hasAccessibilityPermission = trusted

        if !trusted {
            print("⚠️  User needs to grant Accessibility permission in System Settings")
        }
    }

    /// Setup ADB reverse port forwarding for USB connection
    /// `cables` are bridged again even if a bridge is listed: the last one made wins.
    func setupADBReverse(preferring cables: Set<String> = []) async {
        let port = settings.port
        debugLog("🔌 setupADBReverse() invoked for port \(port)...")

        await Task.detached(priority: .utility) {
            guard let adbPath = StatusDetector.adbExecutablePath() else {
                debugLog("⚠️  ADB not found - USB connection may not work")
                debugLog("💡 Install Android SDK or run manually: adb reverse tcp:\(port) tcp:\(port)")
                return
            }
            debugLog("📱 Found ADB at: \(adbPath)")

            // One reverse per attached device: a bare `adb reverse` fails with
            // "more than one device" as soon as a second tablet is plugged in.
            // Devices still waiting for USB-debugging authorization are not
            // listed yet; refreshStatusIndicators re-runs this once they are.
            let serials = StatusDetector.usbDevices()
            guard !serials.isEmpty else {
                debugLog("💡 No authorized Android device found — plug in via USB and allow debugging")
                return
            }
            // Cables last, so that they win over wireless debugging.
            for serial in serials.sorted(by: { StatusDetector.isNetwork($0) && !StatusDetector.isNetwork($1) }) {
                if !cables.contains(serial), StatusDetector.adbReverseConfigured(port: Int(port), serial: serial) {
                    debugLog("ADB reverse already configured for \(serial)")
                    continue
                }
                await Self.reverseWithRetry(adbPath: adbPath, serial: serial, port: port)
            }
        }.value
    }

    /// `adb -s <serial> reverse tcp:P tcp:P`, retried up to 3 times — handles
    /// the first-install authorization delay.
    private static func reverseWithRetry(adbPath: String, serial: String, port: UInt16) async {
        for attempt in 1...3 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: adbPath)
            process.arguments = ["-s", serial, "reverse", "tcp:\(port)", "tcp:\(port)"]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe

            do {
                try process.run()
                process.waitUntilExit(limit: 10)

                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""

                if process.terminationStatus == 0 {
                    debugLog("✅ ADB reverse setup successful for \(serial): tcp:\(port) -> tcp:\(port)")
                    return
                } else {
                    debugLog("⚠️  ADB reverse attempt \(attempt)/3 failed for \(serial): \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
                    if attempt < 3 {
                        try? await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            } catch {
                debugLog("⚠️  Failed to run ADB (attempt \(attempt)/3): \(error.localizedDescription)")
                if attempt < 3 {
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }

        debugLog("💡 Make sure Android device \(serial) is connected via USB with debugging enabled")
    }

    @MainActor
    func showPermissionAlert() {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let isMacOS26 = version.majorVersion >= 26

        let alert = NSAlert()
        if isMacOS26 {
            alert.messageText = "Screen & System Audio Recording Permission Required"
            alert.informativeText = "Please grant Screen & System Audio Recording permission in System Settings > Privacy & Security."
        } else {
            alert.messageText = "Screen Recording Permission Required"
            alert.informativeText = "Please grant Screen Recording permission in System Settings > Privacy & Security."
        }
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Open System Settings")
        alert.addButton(withTitle: "Later")

        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
        }
    }

    func startServer() async {
        let canStart = await MainActor.run { () -> Bool in
            guard !isStartingServer, !settings.isRunning else { return false }
            isStartingServer = true
            serverGeneration += 1
            return true
        }
        guard canStart else {
            debugLog("startServer() ignored — already starting or already running")
            return
        }
        await launchServer()
        await MainActor.run {
            isStartingServer = false
            // The mode was changed while the server was starting for the old one.
            if settings.isRunning, settings.connectionMode != launchedMode {
                restartRunningServer(reason: "Connection mode changed during start")
            }
        }
    }

    private func launchServer() async {
        debugLog("🚀 startServer() invoked. Check permission: \(settings.hasScreenRecordingPermission)")
        guard settings.hasScreenRecordingPermission else {
            debugLog("❌ startServer aborted: Missing Screen Recording permission")
            await showPermissionAlert()
            return
        }

        do {
            // Create virtual display and run ADB setup in parallel
            let manager = VirtualDisplayManager()
            virtualDisplayManager = manager
            try createVirtualDisplay(on: manager)

            await MainActor.run {
                settings.displayCreated = true
            }

            let policy = connectionPolicy()
            launchedMode = policy.mode

            // Not awaited: the server has to open for Wi-Fi even if adb hangs.
            // For wireless alone, skip ADB entirely — the auth handshake gates LAN connections instead.
            if policy.usesUSB {
                Task { await self.setupADBReverse() }
            } else {
                debugLog("Wireless mode: skipping ADB setup")
            }
            // Let macOS bring the new display up.
            try? await Task.sleep(nanoseconds: 500_000_000)

            manager.restoreDisplayPosition()
            screenCapture = try await makeCapture(for: manager)

            // Setup server
            streamingServer = StreamingServer(port: settings.port)
            streamingServer?.touchEnabled = settings.touchEnabled
            if policy.acceptsWiFi {
                streamingServer?.expectedAuthToken = WirelessAuth.loadOrCreate()
            }
            if policy.offersPairing {
                configurePairingCode(on: streamingServer)
            }
            // Always set: Wi-Fi can open later, when the monitor goes away.
            streamingServer?.onWirelessClientPaired = { [weak self, weak server = streamingServer] deviceName in
                guard let self = self else { return }
                Task { @MainActor in
                    guard let server = server, self.streamingServer === server else { return }
                    self.currentWirelessDevice = deviceName
                    self.settings.currentWirelessDevice = deviceName
                    self.pairedDeviceStore.upsert(name: deviceName, lastConnected: Date())
                }
            }
            configureDisplayGeometry(on: streamingServer, for: manager)
            streamingServer?.onPrepareForClient = { [weak self] key, name in
                guard let self = self, let key = key else { return true }
                Task { @MainActor in self.queueProfile(key: key, name: name) }
                return false
            }
            streamingServer?.onClientConnected = { [weak self, weak server = streamingServer] link in
                guard let self = self else { return }
                self.screenCapture?.requestKeyframeOrReplayCachedFrame(force: true)
                let name = server?.clientName ?? ""
                Task { @MainActor in
                    // Late news from a server that was stopped meanwhile.
                    guard let server = server, self.streamingServer === server else { return }
                    // Another tablet, or another way to it: Auto starts over.
                    self.autoQuality = nil
                    self.settings.clientAdbLink = nil
                    self.settings.clientLink = link
                    self.applyQuality()
                    if link == .usb {
                        self.usbSession += 1
                        self.usbClientName = name
                        self.refreshStatusIndicators()
                    }
                }
            }
            // Runs synchronously on the server's network queue BEFORE the
            // display config is sent, so the config below carries the right
            // dimensions for the negotiated codec.
            streamingServer?.onCodecNegotiated = { [weak self] codec in
                guard let self = self, let capture = self.screenCapture else { return }
                capture.negotiate(
                    codec: codec,
                    clientLimit: self.streamingServer?.clientDecodeLimits,
                    clientLimitTable: self.streamingServer?.clientDecodeLimitTable
                )
                let enc = capture.encodeSize(for: codec)
                // Whatever the codec negotiation settled on, this is what the
                // stream's SPS will carry, so it is what the client must size
                // its decoder for.
                let desktop = self.settings.resolutionSize
                self.streamingServer?.setDesktopSize(width: desktop.width, height: desktop.height)
                self.streamingServer?.setDisplaySize(width: enc.width, height: enc.height, rotation: self.settings.rotation, flipHorizontal: self.settings.flipHorizontal, flipVertical: self.settings.flipVertical)
            }
            streamingServer?.onSoundSupported = { [weak self] in
                DispatchQueue.main.async {
                    guard let self = self, TabletSound.isSupported else { return }
                    self.settings.canPlayOnTablet = true
                    self.sound.offer()
                }
            }
            streamingServer?.onSoundOutputChosen = { [weak self] in self?.sound.set(onTablet: $0) }
            streamingServer?.onLinkCaughtUp = { [weak self] in self?.screenCapture?.sendHeldFrame() }
            streamingServer?.onKeyframeRequested = { [weak self] force in
                self?.screenCapture?.requestKeyframeOrReplayCachedFrame(force: force)
            }

            streamingServer?.onClientDisconnected = { [weak self] in
                guard let self = self else { return }
                Task { @MainActor in
                    self.releaseHeldInput()
                    self.settings.clientLink = nil
                    self.closeActiveProfile()
                    // Final lastConnected snapshot at the disconnect moment, then
                    // freeze (currentWirelessDevice = nil stops the rolling update
                    // in refreshStatusIndicators).
                    if let name = self.currentWirelessDevice {
                        self.pairedDeviceStore.upsert(name: name, lastConnected: Date())
                        self.currentWirelessDevice = nil
                        self.settings.currentWirelessDevice = nil
                    }
                }
            }

            streamingServer?.onTouchEvent = { [weak self] x, y, action, pointerCount, x2, y2 in
                self?.handleTouch(x: x, y: y, action: action, pointerCount: pointerCount, x2: x2, y2: y2)
            }

            streamingServer?.onMouse = { [weak self, weak server = streamingServer] message in
                // Checked again, as for typing below: a button would stay down.
                guard let self = self, let server = server, self.streamingServer === server else { return }
                self.handleMouse(message)
            }

            streamingServer?.openAdbAttached = openAdbAttached
            streamingServer?.onTyping = { [weak self, weak server = streamingServer] input in
                // Checked again: a key that was on its way here when touch was
                // switched off or the server stopped would stay down.
                guard let self = self, self.settings.touchEnabled,
                      let server = server, self.streamingServer === server else { return }
                self.keyboard.handle(input)
            }

            streamingServer?.onStats = { [weak self] fps, mbps in
                let captured = self
                Task { @MainActor in
                    captured?.settings.currentFPS = fps
                    captured?.settings.currentBitrate = mbps
                }
            }

            guard let server = streamingServer else {
                throw NSError(
                    domain: "SideScreen.Startup",
                    code: 2,
                    userInfo: [NSLocalizedDescriptionKey: "The streaming server could not be created."]
                )
            }
            server.onListenerFailed = { [weak self, weak server] in
                Task { @MainActor in
                    // During start() the error itself is handled below.
                    guard let self = self, let server = server, self.streamingServer === server else { return }
                    self.restartRunningServer(reason: "The listener failed")
                }
            }
            try await server.start()
            startStreaming(to: server)

            await MainActor.run {
                settings.isRunning = true
                failedStarts = 0
                // A monitor may have come or gone during the start.
                applyWiFiAccess(connectionPolicy())
            }

            print("✅ Server started on port \(settings.port)")
        } catch {
            print("❌ Failed to start: \(error)")
            await MainActor.run {
                self.tearDownServerResources(saveDisplayPosition: false)
                // Nobody could see an alert, let alone press Start.
                guard MonitorDetector.hasMonitor() else {
                    debugLog("❌ Start failed without a monitor: \(error.localizedDescription)")
                    self.retryStart()
                    return
                }

                let alert = NSAlert()
                alert.messageText = "Failed to Start Server"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .critical
                alert.runModal()
            }
        }
    }

    /// Create the virtual display from the current settings, in extend mode.
    private func createVirtualDisplay(on manager: VirtualDisplayManager) throws {
        let size = settings.resolutionSize
        try manager.createDisplay(
            width: size.width,
            height: size.height,
            refreshRate: max(settings.usbAuto ? AutoQuality.fullFrameRate : settings.refreshRate, settings.wireless.frameRate),
            hiDPI: settings.hiDPI,
            name: "Main Screen"
        )

        // Disable mirror mode (may fail if already in extend mode)
        do {
            try manager.disableMirrorMode()
        } catch {
            // Not critical - continue anyway
        }
    }

    /// Capture for `manager`'s display, already positioned.
    private func makeCapture(for manager: VirtualDisplayManager) async throws -> ScreenCapture {
        // Verify display is registered in the system
        if !manager.verifyDisplayRegistered() {
            debugLog("WARNING: Virtual display not found in online display list — capture may fail")
        }

        guard let displayID = manager.displayID else {
            throw NSError(
                domain: "SideScreen.Startup",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "The virtual display was created without a display ID."]
            )
        }
        let capture = try await ScreenCapture()
        capture.onCaptureMethodChanged = { [weak self] method in
            guard let self = self else { return }
            debugLog("Capture method: \(method)")
            Task { @MainActor in
                self.settings.captureMethod = method
            }
        }
        capture.onStoppedByUser = { [weak self] in self?.stopServer() }
        lastAppliedRefreshRate = settings.displayRefreshRate
        try await capture.setupForVirtualDisplay(
            displayID, refreshRate: settings.displayRefreshRate, frameRate: streamValues().frameRate)
        return capture
    }

    private func configureDisplayGeometry(on server: StreamingServer?, for manager: VirtualDisplayManager) {
        guard let displayID = manager.displayID else { return }
        // displayConfig carries the ENCODED size, always. The client sizes and
        // selects its decoder from it, so a friendlier number here makes it
        // check capabilities against a resolution it will never receive. The
        // logical desktop travels separately, for display only.
        let size = settings.resolutionSize
        let initialEncode = ScreenCapture.physicalSize(for: displayID)
        server?.setDesktopSize(width: size.width, height: size.height)
        server?.setDisplaySize(width: initialEncode.width, height: initialEncode.height, rotation: settings.rotation, flipHorizontal: settings.flipHorizontal, flipVertical: settings.flipVertical)
    }

    private func startStreaming(to server: StreamingServer) {
        let values = streamValues()
        screenCapture?.startStreaming(
            to: server,
            bitrateMbps: values.mbps,
            quality: values.quality,
            gamingBoost: values.gamingBoost,
            frameRate: values.frameRate
        )
        screenCapture?.holdsFrames = autoQuality != nil
    }

    // MARK: - Quality

    /// What the encoder should do now: the settings, or what Auto has found.
    private func streamValues() -> (mbps: Int, quality: String, gamingBoost: Bool, frameRate: Int) {
        let (quality, gamingBoost) = settings.activeQuality
        if quality.auto {
            let wireless = settings.streamsWirelessly
            if autoQuality == nil || autoIsWireless != wireless {
                autoIsWireless = wireless
                autoQuality = AutoQuality(cable: !wireless)
            }
        } else {
            autoQuality = nil
        }
        return (
            autoQuality.map { Int($0.mbps.rounded()) } ?? quality.bitrate,
            // With Auto, only the bitrate limits how clear a picture gets.
            autoQuality == nil ? quality.quality : "high",
            gamingBoost, autoQuality?.frameRate ?? quality.refreshRate)
    }

    private func applyQuality() {
        guard settings.isRunning || streamingServer != nil else { return }
        let values = streamValues()
        screenCapture?.holdsFrames = autoQuality != nil
        screenCapture?.updateEncoderSettings(
            bitrateMbps: values.mbps, quality: values.quality,
            gamingBoost: values.gamingBoost, frameRate: values.frameRate)
        if autoQuality == nil, settings.autoStatus != nil { settings.autoStatus = nil }
    }

    /// Once a second.
    private func updateAutoQuality() {
        guard settings.clientConnected, var auto = autoQuality else {
            if settings.autoStatus != nil { settings.autoStatus = nil }
            return
        }
        var status = "Auto needs the newest tablet app to adjust. It stays at \(Int(auto.mbps)) Mbps."
        if let sample = streamingServer?.linkMeter.sample(at: StreamingServer.clock()) {
            let before = auto.mbps
            if auto.update(sample) {
                autoQuality = auto
                debugLog(String(
                    format: "Auto quality: %.0f -> %.0f Mbps, %d fps (delay %.0f ms, best %.0f ms, delivered %.1f Mbps)",
                    before, auto.mbps, auto.frameRate, sample.delay, sample.base, sample.deliveredMbps))
                applyQuality()
            } else {
                autoQuality = auto
            }
            status = "Now up to \(Int(auto.mbps.rounded())) Mbps and \(auto.frameRate) fps, delay \(Int(sample.delay.rounded())) ms"
        }
        if settings.autoStatus != status { settings.autoStatus = status }
    }

    /// Try again by itself, later each time: without a monitor the tablet is
    /// the only way to see this Mac, so giving up would leave it unreachable.
    @MainActor
    private func retryStart() {
        failedStarts += 1
        let wait = min(UInt64(failedStarts) * 5, 30)
        let generation = serverGeneration
        debugLog("Trying to start again in \(wait) s")
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: wait * 1_000_000_000)
            guard let self = self, self.serverGeneration == generation else { return }
            await self.startServer()
        }
    }

    // MARK: - Per-tablet profiles

    @MainActor
    private func queueProfile(key: String, name: String) {
        profileRequest += 1
        let request = profileRequest
        let previous = profileSwitch
        profileSwitch = Task { @MainActor [weak self] in
            await previous?.value
            guard let self = self, request == self.profileRequest else { return }
            await self.prepareProfile(key: key, name: name, request: request)
        }
    }

    /// A tablet identified itself and its stream is held until this returns
    /// it to the server. Its profile is applied first: nothing to do when it
    /// matches what is running, the display just moves when only the position
    /// differs, and the display and capture are rebuilt — with the client
    /// still connected — when anything that shapes them differs. A tablet
    /// without a profile starts from the current settings, i.e. the last
    /// profile used.
    @MainActor
    private func prepareProfile(key: String, name: String, request: Int) async {
        guard let server = streamingServer else { return }
        // A newer tablet is held for its own profile, which comes next.
        defer { if request == profileRequest { server.resumeProtocolStartup() } }

        // Flush whatever the current settings belong to (the last tablet, or
        // one that never disconnected cleanly) before they are replaced.
        virtualDisplayManager?.saveDisplayPosition()
        syncCurrentProfile()

        let current = settings.profileSettings
        let stored = deviceProfileStore.profile(id: key)
        let displayName = name.isEmpty ? (stored?.name ?? "Tablet") : name
        activeProfileKey = key
        deviceProfileStore.save(DeviceProfile(id: key, name: displayName, lastConnected: Date(), settings: stored?.settings ?? current))

        guard let target = stored?.settings, target != current else {
            debugLog("Profile \(displayName): \(stored == nil ? "new tablet, starting from the last profile" : "matches, nothing to apply")")
            return
        }

        isSwitchingProfile = true
        defer { isSwitchingProfile = false }
        settings.apply(target)

        if target.displayShape != current.displayShape {
            debugLog("Profile \(displayName): rebuilding display for \(target.resolution) @ \(target.refreshRate)Hz")
            lastAppliedRefreshRate = settings.displayRefreshRate
            do {
                try await rebuildDisplay(for: server)
            } catch {
                // Stopped in the meantime: that is why it failed.
                guard streamingServer === server else { return }
                debugLog("❌ Profile switch failed: \(error) — restarting server")
                restartRunningServer(reason: "Profile switch failed")
            }
        } else {
            debugLog("Profile \(displayName): applied live")
            if target.positionX != current.positionX || target.positionY != current.positionY {
                virtualDisplayManager?.restoreDisplayPosition()
            }
        }
    }

    /// Swap the virtual display and capture for ones built from the current
    /// settings while `server` and its client stay up.
    @MainActor
    private func rebuildDisplay(for server: StreamingServer) async throws {
        guard let manager = virtualDisplayManager else { return }
        screenCapture?.stopStreaming()
        screenCapture = nil

        try createVirtualDisplay(on: manager)
        try? await Task.sleep(nanoseconds: 500_000_000)
        manager.restoreDisplayPosition()
        let capture = try await makeCapture(for: manager)
        guard streamingServer === server else { return }
        screenCapture = capture
        configureDisplayGeometry(on: server, for: manager)
        startStreaming(to: server)
    }

    /// The streaming tablet went away: keep where its display ended up and
    /// what it was set to, then stop tracking it.
    private func closeActiveProfile() {
        guard activeProfileKey != nil else { return }
        // Mid-switch the display is a fresh one not yet moved into place.
        if !isSwitchingProfile {
            virtualDisplayManager?.saveDisplayPosition()
        }
        syncCurrentProfile()
        activeProfileKey = nil
    }

    /// Copy the current settings into the profile they belong to: the
    /// streaming tablet, or — while none is — the one used last, so a change
    /// made between sessions is not undone when that tablet comes back.
    private func syncCurrentProfile() {
        guard let key = activeProfileKey ?? deviceProfileStore.mostRecent()?.id else { return }
        deviceProfileStore.updateSettings(settings.profileSettings, for: key)
    }

    /// Code pairing (issue #35): issue a fresh one-time code for this wireless
    /// session. The server consumes/invalidates the code atomically on its
    /// network queue (one-time use, 5-attempt budget); these callbacks only
    /// install the replacement.
    private func configurePairingCode(on server: StreamingServer?) {
        guard let server = server else { return }
        rotatePairingCode(on: server)
        server.pairingMacName = Host.current().localizedName ?? "Mac"
        server.onPairingSuccess = { [weak self, weak server] deviceName in
            guard let self = self else { return }
            self.rotatePairingCode(on: server)
            Task { @MainActor in
                self.pairedDeviceStore.upsert(name: deviceName, lastConnected: Date())
            }
        }
        server.onPairingCodeExhausted = { [weak self, weak server] in
            // Without a pause the code could be guessed by trying for hours.
            debugLog("Pairing attempt budget exhausted — new code in 30 s")
            Task { @MainActor in
                self?.settings.pairingCode = nil
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                guard let self = self, let server = server, self.streamingServer === server,
                      server.expectedPairingCode == nil else { return }
                self.rotatePairingCode(on: server)
            }
        }
    }

    private func rotatePairingCode(on server: StreamingServer?) {
        let code = PairingCode.generate()
        server?.expectedPairingCode = code
        Task { @MainActor in
            // A rotation queued just before Stop must not resurrect the code
            // in the UI after stopServer() cleared it.
            guard self.settings.isRunning || self.isStartingServer else { return }
            self.settings.pairingCode = code
        }
    }

    private func tearDownServerResources(saveDisplayPosition: Bool) {
        if saveDisplayPosition {
            virtualDisplayManager?.saveDisplayPosition()
        }
        settings.pairingCode = nil
        streamingServer?.expectedPairingCode = nil

        screenCapture?.stopStreaming()
        streamingServer?.stop()
        // stop() does not report the client as disconnected.
        releaseHeldInput()
        virtualDisplayManager?.destroyDisplay()

        screenCapture = nil
        streamingServer = nil
        virtualDisplayManager = nil
        currentWirelessDevice = nil

        settings.isRunning = false
        // Not at once: changing the display restarts the server, and the Mac
        // would play out loud in between. It stays through a lost connection too.
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
            guard let self = self, self.streamingServer == nil, self.settings.canPlayOnTablet else { return }
            self.settings.canPlayOnTablet = false
            self.sound.withdraw()
        }
        settings.activePolicy = nil
        settings.displayCreated = false
        settings.clientLink = nil
        settings.currentWirelessDevice = nil
        settings.currentFPS = 0
        settings.currentBitrate = 0
    }

    func stopServer() {
        serverGeneration += 1
        tearDownServerResources(saveDisplayPosition: true)
        syncCurrentProfile()
        activeProfileKey = nil

        print("⏹️ Server stopped")
    }

    // MARK: - Gesture Properties

    private let eventSource = CGEventSource(stateID: .hidSystemState)
    private lazy var keyboard = KeyboardInjector(source: eventSource)
    private lazy var sound: TabletSound = {
        let sound = TabletSound()
        sound.onPacket = { [weak self] in self?.streamingServer?.sendSound($0) }
        sound.onChange = { [weak self] onTablet in
            self?.settings.soundOnTablet = onTablet
            self?.streamingServer?.sendSoundOutput(onTablet: onTablet)
        }
        sound.onProblem = { [weak self] in self?.settings.soundProblem = $0 }
        return sound
    }()
    private var mouse = MouseTracker()
    private var accessibilityWarningShown = false
    private var gestureState: GestureState = .idle
    private var lastTouchTime: UInt64 = 0

    // Touch tracking
    private var touchStartPosition: CGPoint = .zero
    private var touchLastPosition: CGPoint = .zero
    private var touchStartTime: UInt64 = 0
    private var touchLastMoveTime: UInt64 = 0
    private var lastScrollDeltaX: CGFloat = 0
    private var lastScrollDeltaY: CGFloat = 0

    // Double tap tracking
    private var lastTapTime: UInt64 = 0
    private var lastTapPosition: CGPoint = .zero

    // Long press timer
    private var longPressTimer: DispatchWorkItem?

    // 2-finger tracking
    private var initialPinchDistance: CGFloat = 0
    private var lastPinchDistance: CGFloat = 0

    // Momentum scrolling
    private var momentumTimer: Timer?
    private var momentumVelocityX: CGFloat = 0
    private var momentumVelocityY: CGFloat = 0
    private var lastMomentumPosition: CGPoint = .zero

    // MARK: - Touch Entry Point

    func handleTouch(x: Float, y: Float, action: Int, pointerCount: Int = 1, x2: Float = 0, y2: Float = 0) {
        guard let bounds = inputBounds() else { return }

        let p1 = CGPoint(
            x: bounds.origin.x + CGFloat(x) * bounds.width,
            y: bounds.origin.y + CGFloat(y) * bounds.height
        )
        let p2 = CGPoint(
            x: bounds.origin.x + CGFloat(x2) * bounds.width,
            y: bounds.origin.y + CGFloat(y2) * bounds.height
        )

        if pointerCount >= 2 {
            handleTwoFingerTouch(p1: p1, p2: p2, action: action)
        } else {
            handleOneFingerTouch(at: p1, action: action)
        }
    }

    /// The tablet's display; nil when the tablet may not control the Mac.
    private func inputBounds() -> CGRect? {
        guard settings.touchEnabled else { return nil }

        if !AXIsProcessTrusted() {
            if !accessibilityWarningShown {
                accessibilityWarningShown = true
                print("⚠️  Accessibility not granted - touch ignored")
                Task { @MainActor in
                    settings.hasAccessibilityPermission = false
                }
            }
            return nil
        }

        return virtualDisplayManager?.displayID.map { CGDisplayBounds($0) }
    }

    // MARK: - Mouse

    private func handleMouse(_ message: MouseMessage) {
        guard let bounds = inputBounds() else { return }
        // The far edges belong to the next display, or to none.
        let point = CGPoint(
            x: min(bounds.minX + CGFloat(message.x) * bounds.width, bounds.maxX - 1),
            y: min(bounds.minY + CGFloat(message.y) * bounds.height, bounds.maxY - 1)
        )
        let actions = mouse.actions(for: message, at: point, pointer: CGEvent(source: nil)?.location, time: ProcessInfo.processInfo.systemUptime,
                                    doubleClickInterval: NSEvent.doubleClickInterval)
        if actions.contains(where: { $0 != .move }) { stopMomentumScroll() }
        actions.forEach(perform)
    }

    private func perform(_ action: MouseAction) {
        switch action {
        case .move:
            moveCursor(to: mouse.position)
        case .scroll(let x, let y):
            injectScrollEvent(deltaX: CGFloat(x), deltaY: CGFloat(y), at: mouse.position)
        case .down(let button, let clicks):
            let types: [MouseTracker.Button: CGEventType] =
                [.left: .leftMouseDown, .right: .rightMouseDown, .middle: .otherMouseDown]
            postMouse(types[button]!, button, clicks: clicks)
        case .up(let button, let clicks):
            let types: [MouseTracker.Button: CGEventType] =
                [.left: .leftMouseUp, .right: .rightMouseUp, .middle: .otherMouseUp]
            postMouse(types[button]!, button, clicks: clicks)
        case .drag(let button):
            let types: [MouseTracker.Button: CGEventType] =
                [.left: .leftMouseDragged, .right: .rightMouseDragged, .middle: .otherMouseDragged]
            postMouse(types[button]!, button, clicks: 1)
        }
    }

    private func postMouse(_ type: CGEventType, _ button: MouseTracker.Button, clicks: Int) {
        let buttons: [MouseTracker.Button: CGMouseButton] = [.left: .left, .right: .right, .middle: .center]
        guard let event = CGEvent(mouseEventSource: eventSource, mouseType: type,
                                  mouseCursorPosition: mouse.position, mouseButton: buttons[button]!) else { return }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(clicks))
        event.post(tap: .cghidEventTap)
    }

    /// The tablet can no longer say that a key or button went up.
    private func releaseHeldInput() {
        keyboard.releaseAll()
        mouse.releaseAll().forEach(perform)
        cancelLongPressTimer()
        if gestureState == .dragging { injectMouseUp(at: touchLastPosition) }
        gestureState = .idle
    }

    // MARK: - 1-Finger Gesture State Machine

    private func handleOneFingerTouch(at point: CGPoint, action: Int) {
        switch action {
        case 0: oneFingerDown(at: point)
        case 1: oneFingerMove(to: point)
        case 2: oneFingerUp(at: point)
        default: break
        }
    }

    private func oneFingerDown(at point: CGPoint) {
        stopMomentumScroll()
        cancelLongPressTimer()

        touchStartPosition = point
        touchLastPosition = point
        touchStartTime = DispatchTime.now().uptimeNanoseconds
        touchLastMoveTime = touchStartTime
        gestureState = .pending

        // Move cursor to touch position (absolute)
        moveCursor(to: point)

        // Start long press timer
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.gestureState == .pending else { return }
            self.gestureState = .longPressReady
        }
        longPressTimer = timer
        DispatchQueue.main.asyncAfter(
            deadline: .now() + .nanoseconds(Int(GestureThresholds.longPressTime)),
            execute: timer
        )
    }

    private func oneFingerMove(to point: CGPoint) {
        let now = DispatchTime.now().uptimeNanoseconds
        if now - lastTouchTime < GestureThresholds.minTouchInterval { return }
        lastTouchTime = now

        let deltaX = point.x - touchLastPosition.x
        let deltaY = point.y - touchLastPosition.y
        let totalDistance = hypot(point.x - touchStartPosition.x, point.y - touchStartPosition.y)

        switch gestureState {
        case .pending:
            if totalDistance > GestureThresholds.tapMaxDistance {
                cancelLongPressTimer()
                gestureState = .scrolling
                let sx = deltaX * GestureThresholds.scrollSensitivity
                let sy = deltaY * GestureThresholds.scrollSensitivity
                injectScrollEvent(deltaX: sx, deltaY: sy, at: point)
                lastScrollDeltaX = sx
                lastScrollDeltaY = sy
            }

        case .longPressReady:
            if totalDistance > GestureThresholds.tapMaxDistance {
                // Long press + drag → left mouse drag
                gestureState = .dragging
                injectMouseDown(at: touchStartPosition)
                injectMouseDragged(to: point)
            }

        case .scrolling:
            let sx = deltaX * GestureThresholds.scrollSensitivity
            let sy = deltaY * GestureThresholds.scrollSensitivity
            injectScrollEvent(deltaX: sx, deltaY: sy, at: point)
            let timeDelta = now - touchLastMoveTime
            if timeDelta > 0 && timeDelta < 100_000_000 {
                lastScrollDeltaX = sx
                lastScrollDeltaY = sy
            }

        case .dragging:
            injectMouseDragged(to: point)

        default:
            break
        }

        touchLastPosition = point
        touchLastMoveTime = now
    }

    private func oneFingerUp(at point: CGPoint) {
        cancelLongPressTimer()
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = now - touchStartTime
        let distance = hypot(point.x - touchStartPosition.x, point.y - touchStartPosition.y)

        switch gestureState {
        case .pending:
            // Quick release, no movement → tap or double tap
            if distance < GestureThresholds.tapMaxDistance && elapsed < GestureThresholds.tapMaxTime {
                // Check double tap
                let timeSinceLastTap = now - lastTapTime
                let distFromLastTap = hypot(point.x - lastTapPosition.x, point.y - lastTapPosition.y)

                if timeSinceLastTap < GestureThresholds.doubleTapMaxTime
                    && distFromLastTap < GestureThresholds.doubleTapMaxDistance {
                    performDoubleClick(at: point)
                    lastTapTime = 0  // Reset so triple tap doesn't trigger
                } else {
                    performClick(at: point)
                    lastTapTime = now
                    lastTapPosition = point
                }
            }

        case .longPressReady:
            // Held long but didn't drag → right click
            performRightClick(at: point)

        case .scrolling:
            // Check momentum
            let timeSinceLastMove = now - touchLastMoveTime
            if timeSinceLastMove < 50_000_000 {
                let threshold: CGFloat = 2.0
                if abs(lastScrollDeltaX) > threshold || abs(lastScrollDeltaY) > threshold {
                    startMomentumScroll(
                        velocityX: lastScrollDeltaX * 6.0,
                        velocityY: lastScrollDeltaY * 6.0,
                        at: point
                    )
                }
            }

        case .dragging:
            injectMouseUp(at: point)

        default:
            break
        }

        gestureState = .idle
    }

    // MARK: - 2-Finger Gestures

    private func handleTwoFingerTouch(p1: CGPoint, p2: CGPoint, action: Int) {
        let distance = hypot(p2.x - p1.x, p2.y - p1.y)
        let midpoint = CGPoint(x: (p1.x + p2.x) / 2, y: (p1.y + p2.y) / 2)

        switch action {
        case 0: // Down
            cancelLongPressTimer()
            stopMomentumScroll()
            gestureState = .idle  // Reset so 2-finger detection starts fresh
            initialPinchDistance = distance
            lastPinchDistance = distance
            touchLastPosition = midpoint

        case 1: // Move
            let distanceChange = abs(distance - initialPinchDistance)
            let midDelta = hypot(midpoint.x - touchLastPosition.x, midpoint.y - touchLastPosition.y)

            // Determine mode if not yet decided
            if gestureState != .twoFingerScroll && gestureState != .pinching {
                if distanceChange > GestureThresholds.pinchMinDistance {
                    gestureState = .pinching
                } else if midDelta > GestureThresholds.tapMaxDistance {
                    gestureState = .twoFingerScroll
                }
            }

            switch gestureState {
            case .twoFingerScroll:
                let dx = (midpoint.x - touchLastPosition.x) * GestureThresholds.scrollSensitivity
                let dy = (midpoint.y - touchLastPosition.y) * GestureThresholds.scrollSensitivity
                injectScrollEvent(deltaX: dx, deltaY: dy, at: midpoint)

            case .pinching:
                let scaleDelta = distance - lastPinchDistance
                // Cmd + scroll = zoom in most Mac apps
                let zoomAmount = Int32(scaleDelta * 0.5)
                if zoomAmount != 0 {
                    injectZoomEvent(delta: zoomAmount, at: midpoint)
                }
                lastPinchDistance = distance

            default:
                break
            }

            touchLastPosition = midpoint

        case 2: // Up
            gestureState = .idle
            // Reset 1-finger tracking so leftover moves don't trigger scroll
            touchStartPosition = .zero
            touchLastPosition = .zero

        default:
            break
        }
    }

    // MARK: - Event Injection

    private func moveCursor(to point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .mouseMoved, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }

    private func performClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 1)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 1)
            up.post(tap: .cghidEventTap)
        }
    }

    private func performDoubleClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            down.setIntegerValueField(.mouseEventClickState, value: 2)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            up.setIntegerValueField(.mouseEventClickState, value: 2)
            up.post(tap: .cghidEventTap)
        }
    }

    private func performRightClick(at point: CGPoint) {
        if let down = CGEvent(mouseEventSource: eventSource, mouseType: .rightMouseDown, mouseCursorPosition: point, mouseButton: .right) {
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(mouseEventSource: eventSource, mouseType: .rightMouseUp, mouseCursorPosition: point, mouseButton: .right) {
            up.post(tap: .cghidEventTap)
        }
    }

    private func injectMouseDown(at point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDown, mouseCursorPosition: point, mouseButton: .left) {
            event.setIntegerValueField(.mouseEventClickState, value: 1)
            event.post(tap: .cghidEventTap)
        }
    }

    private func injectMouseDragged(to point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseDragged, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }

    private func injectMouseUp(at point: CGPoint) {
        if let event = CGEvent(mouseEventSource: eventSource, mouseType: .leftMouseUp, mouseCursorPosition: point, mouseButton: .left) {
            event.post(tap: .cghidEventTap)
        }
    }

    private func injectScrollEvent(deltaX: CGFloat, deltaY: CGFloat, at position: CGPoint) {
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(deltaY),
            wheel2: Int32(deltaX),
            wheel3: 0
        ) else { return }
        scrollEvent.location = position
        scrollEvent.post(tap: .cghidEventTap)
    }

    private func injectZoomEvent(delta: Int32, at position: CGPoint) {
        guard let scrollEvent = CGEvent(
            scrollWheelEvent2Source: eventSource,
            units: .pixel,
            wheelCount: 1,
            wheel1: delta,
            wheel2: 0,
            wheel3: 0
        ) else { return }
        scrollEvent.location = position
        // Set Cmd flag for zoom
        scrollEvent.flags = .maskCommand
        scrollEvent.post(tap: .cghidEventTap)
    }

    // MARK: - Long Press Timer

    private func cancelLongPressTimer() {
        longPressTimer?.cancel()
        longPressTimer = nil
    }

    // MARK: - Momentum Scrolling

    private func startMomentumScroll(velocityX: CGFloat, velocityY: CGFloat, at position: CGPoint) {
        stopMomentumScroll()
        momentumVelocityX = velocityX
        momentumVelocityY = velocityY
        lastMomentumPosition = position
        momentumTimer = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] _ in
            self?.momentumTick()
        }
    }

    private func momentumTick() {
        let decay: CGFloat = 0.92
        let minVelocity: CGFloat = 0.5

        if abs(momentumVelocityX) < minVelocity && abs(momentumVelocityY) < minVelocity {
            stopMomentumScroll()
            return
        }

        injectScrollEvent(deltaX: momentumVelocityX, deltaY: momentumVelocityY, at: lastMomentumPosition)
        momentumVelocityX *= decay
        momentumVelocityY *= decay
    }

    private func stopMomentumScroll() {
        momentumTimer?.invalidate()
        momentumTimer = nil
        momentumVelocityX = 0
        momentumVelocityY = 0
    }

    @objc private func toggleSound() {
        sound.set(onTablet: !settings.soundOnTablet)
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Stop momentum scrolling
        stopMomentumScroll()

        // Stop server and cleanup
        stopServer()
        if settings.canPlayOnTablet { sound.withdraw() }

        // Cancel all combine subscriptions
        cancellables.removeAll()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return false
    }
}

// MARK: - Menu bar quick actions

extension AppDelegate: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        // Live status line. Opens the settings: a line that does nothing has to be
        // disabled, and macOS draws those too faint to read.
        let statusTitle: String
        if settings.isRunning {
            if let link = settings.clientLinkLabel {
                let device = settings.currentWirelessDevice ?? "tablet"
                statusTitle = "🟢 Connected over \(link) — \(device)"
            } else {
                let ways = settings.activePolicy.map { " over \($0.openWays)" } ?? ""
                statusTitle = "🟡 Waiting for tablet\(ways) on port \(settings.port)"
            }
        } else {
            statusTitle = "⚪️ Server stopped"
        }
        let statusLine = NSMenuItem(title: statusTitle, action: #selector(showSettings), keyEquivalent: "")
        statusLine.target = self
        menu.addItem(statusLine)
        menu.addItem(.separator())

        // Start / Stop
        let toggle = NSMenuItem(
            title: settings.isRunning ? "Stop Streaming" : "Start Streaming",
            action: #selector(toggleServerFromMenu),
            keyEquivalent: "t"
        )
        toggle.target = self
        // Mirror the settings-window Start button: starting needs the Screen
        // Recording permission, stopping is always allowed.
        toggle.isEnabled = settings.isRunning || settings.hasScreenRecordingPermission
        menu.addItem(toggle)

        // Connection mode (switching while running restarts the server, same
        // as changing it in the settings window)
        let modeMenu = NSMenu()
        modeMenu.autoenablesItems = false
        let usb = NSMenuItem(title: "USB", action: #selector(selectUSBMode), keyEquivalent: "")
        usb.target = self
        usb.state = settings.connectionMode == .usb ? .on : .off
        modeMenu.addItem(usb)
        let wireless = NSMenuItem(title: "Wireless", action: #selector(selectWirelessMode), keyEquivalent: "")
        wireless.target = self
        wireless.state = settings.connectionMode == .wireless ? .on : .off
        modeMenu.addItem(wireless)
        let modeItem = NSMenuItem(title: "Connection Mode", action: nil, keyEquivalent: "")
        modeItem.submenu = modeMenu
        menu.addItem(modeItem)

        if settings.canPlayOnTablet {
            let soundItem = NSMenuItem(title: "Sound on the Tablet", action: #selector(toggleSound), keyEquivalent: "")
            soundItem.target = self
            soundItem.state = settings.soundOnTablet ? .on : .off
            menu.addItem(soundItem)
        }

        menu.addItem(.separator())

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: "s")
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Main Screen", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }
}
