import Foundation
import AppKit
import CoreGraphics
import CGVirtualDisplayBridge

/// Which screen has the menu bar and the Dock when a tablet's screen is among them.
enum MainScreenRule {
    /// The one that has to become main instead of `current`, or nil if all is well.
    /// A monitor comes first. Between tablets' screens, the one that was there
    /// first stays main: a later one must not take all windows with it.
    static func mainToRestore(
        current: CGDirectDisplayID, own: CGDirectDisplayID, monitors: [CGDirectDisplayID],
        earlierTablets: [CGDirectDisplayID], wasMain: Bool
    ) -> CGDirectDisplayID? {
        if let monitor = monitors.first { return current == own ? monitor : nil }
        if current == own { return earlierTablets.first }
        return wasMain && !earlierTablets.contains(current) ? own : nil
    }
}

/// Manages virtual display creation and lifecycle using CGVirtualDisplay API
class VirtualDisplayManager {
    /// Marks our display, so MonitorDetector can tell it from a real one.
    static let vendorID: UInt32 = 0xEEEE
    private static let minimumRefreshRate = 30

    private var virtualDisplay: CGVirtualDisplay?
    private var displayDescriptor: CGVirtualDisplayDescriptor?
    private var displaySettings: CGVirtualDisplaySettings?
    private var screenParamsObserver: NSObjectProtocol?

    /// Screens of other tablets, from another app like this one.
    private var tabletsAtStart: [CGDirectDisplayID] = []
    private var knownTablets: Set<CGDirectDisplayID> = []
    private var wasMain = false
    /// macOS arranges a new screen for a moment. After that the user may choose
    /// another main one in the Displays settings, and that stays.
    private var settlesUntil = DispatchTime.now()
    private static let settlingTime = 10.0

    var displayID: CGDirectDisplayID? {
        return virtualDisplay?.displayID
    }

    var isActive: Bool {
        return virtualDisplay != nil
    }

    /// Create a virtual display with specified configuration
    /// - Parameters:
    ///   - width: Display width in pixels
    ///   - height: Display height in pixels
    ///   - refreshRate: Refresh rate in Hz (default: 60)
    ///   - hiDPI: Enable HiDPI mode (default: false)
    ///   - name: Display name (default: "Virtual Display")
    func createDisplay(
        width: Int,
        height: Int,
        refreshRate: Int = 60,
        hiDPI: Bool = false,
        name: String = "Virtual Display"
    ) throws {
        // Clean up existing display if any
        destroyDisplay()

        // macOS refuses a 15 Hz display, which left the server without one. The
        // stream still runs at the rate that was chosen; only the display is faster.
        let refreshRate = max(refreshRate, Self.minimumRefreshRate)

        // Physical pixels = 2x logical when HiDPI, 1x otherwise
        let physW = hiDPI ? width * 2 : width
        let physH = hiDPI ? height * 2 : height

        // Create display descriptor
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.name = name
        descriptor.maxPixelsWide = UInt32(physW)
        descriptor.maxPixelsHigh = UInt32(physH)

        // HiDPI needs high PPI so macOS recognises as Retina (≥200 PPI threshold)
        // non-HiDPI stays at 110 PPI (typical tablet assumption)
        let ppi: Double = hiDPI ? 220.0 : 110.0
        descriptor.sizeInMillimeters = CGSize(
            width: Double(physW) * 25.4 / ppi,
            height: Double(physH) * 25.4 / ppi
        )

        // Set vendor/product IDs
        // Use width * 10000 + height so (3840,2400) ≠ (2400,3840) — avoids portrait/landscape collision
        descriptor.productID = UInt32((physW * 10000 + physH) & 0xFFFFFFFF)
        descriptor.vendorID = Self.vendorID
        descriptor.serialNum = 0x0001

        self.displayDescriptor = descriptor

        // Create display settings
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = hiDPI ? 1 : 0

        // HiDPI: anchor mode (physical) + logical mode
        // The anchor tells macOS "this display is high-density" → unlocks HiDPI for logical mode
        // non-HiDPI: single mode at requested resolution
        var modes: [CGVirtualDisplayMode] = []
        if hiDPI {
            modes.append(CGVirtualDisplayMode(
                width: UInt32(physW),
                height: UInt32(physH),
                refreshRate: Double(refreshRate)
            ))
        }
        modes.append(CGVirtualDisplayMode(
            width: UInt32(width),
            height: UInt32(height),
            refreshRate: Double(refreshRate)
        ))
        settings.modes = modes

        self.displaySettings = settings

        tabletsAtStart = otherTablets()
        knownTablets = Set(tabletsAtStart)
        wasMain = false
        settlesUntil = .now() + Self.settlingTime

        // Create virtual display
        guard let display = CGVirtualDisplay(descriptor: descriptor) else {
            throw VirtualDisplayError.creationFailed("Failed to create CGVirtualDisplay")
        }

        self.virtualDisplay = display

        // Apply settings
        let result = display.apply(settings)
        if !result {
            destroyDisplay()
            throw VirtualDisplayError.settingsApplyFailed("Failed to apply settings")
        }

        let modeDesc = hiDPI ? "\(width)x\(height) HiDPI (physical \(physW)x\(physH))" : "\(width)x\(height)"
        print("✅ Virtual display created: \(modeDesc) @ \(refreshRate)Hz (ID: \(display.displayID))")

        registerScreenParamsObserver()
    }

    /// Re-assert the physical-main invariant on every display-topology change:
    /// WindowServer can re-adopt the virtual display as main from a remembered
    /// arrangement at any point after creation (issue #39), not only during
    /// the one-shot restore — e.g. when a physical display is hot-plugged.
    /// Our own re-arrangement re-fires the notification, but the main-display
    /// guard in ensureRightMainScreen makes that pass a no-op.
    private func registerScreenParamsObserver() {
        guard screenParamsObserver == nil else { return }
        screenParamsObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.screensChanged()
        }
    }

    private func removeScreenParamsObserver() {
        if let token = screenParamsObserver {
            NotificationCenter.default.removeObserver(token)
            screenParamsObserver = nil
        }
    }

    /// Clone the main display configuration
    func cloneMainDisplay() throws {
        guard let mainDisplay = CGMainDisplayID() as CGDirectDisplayID? else {
            throw VirtualDisplayError.mainDisplayNotFound
        }

        let width = Int(CGDisplayPixelsWide(mainDisplay))
        let height = Int(CGDisplayPixelsHigh(mainDisplay))

        // Get refresh rate
        var refreshRate = 60
        if let mode = CGDisplayCopyDisplayMode(mainDisplay) {
            refreshRate = Int(mode.refreshRate)
        }

        try createDisplay(
            width: width,
            height: height,
            refreshRate: refreshRate,
            name: "Virtual Display (Clone)"
        )
    }

    /// Enable mirror mode with main display
    func enableMirrorMode() throws {
        guard let display = virtualDisplay else {
            throw VirtualDisplayError.displayNotCreated
        }

        let mainDisplay = CGMainDisplayID()

        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)

        guard beginResult == CGError.success, let config = config else {
            throw VirtualDisplayError.configurationFailed("Failed to begin display configuration")
        }

        let mirrorResult = CGConfigureDisplayMirrorOfDisplay(
            config,
            display.displayID,
            mainDisplay
        )

        if mirrorResult != CGError.success {
            CGCancelDisplayConfiguration(config)
            throw VirtualDisplayError.mirrorModeFailed("Failed to configure mirror mode: \(mirrorResult)")
        }

        let completeResult = CGCompleteDisplayConfiguration(config, .permanently)

        if completeResult != CGError.success {
            throw VirtualDisplayError.mirrorModeFailed("Failed to complete mirror configuration: \(completeResult)")
        }

        print("✅ Mirror mode enabled")
    }

    /// Disable mirror mode (extend mode)
    func disableMirrorMode() throws {
        guard let display = virtualDisplay else {
            throw VirtualDisplayError.displayNotCreated
        }

        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)

        guard beginResult == CGError.success, let config = config else {
            throw VirtualDisplayError.configurationFailed("Failed to begin display configuration")
        }

        // Setting mirror to kCGNullDirectDisplay disables mirroring
        let mirrorResult = CGConfigureDisplayMirrorOfDisplay(
            config,
            display.displayID,
            CGDirectDisplayID(kCGNullDirectDisplay)
        )

        if mirrorResult != CGError.success {
            CGCancelDisplayConfiguration(config)
            throw VirtualDisplayError.mirrorModeFailed("Failed to disable mirror mode: \(mirrorResult)")
        }

        let completeResult = CGCompleteDisplayConfiguration(config, .permanently)

        if completeResult != CGError.success {
            throw VirtualDisplayError.mirrorModeFailed("Failed to complete configuration: \(completeResult)")
        }

        print("✅ Extend mode enabled (mirror disabled)")
    }

    /// Get current display position (origin)
    func getDisplayPosition() -> CGPoint? {
        guard let displayID = displayID else { return nil }
        let bounds = CGDisplayBounds(displayID)
        return bounds.origin
    }

    /// Set display position in arrangement
    func setDisplayPosition(x: Int32, y: Int32) throws {
        guard let display = virtualDisplay else {
            throw VirtualDisplayError.displayNotCreated
        }

        var config: CGDisplayConfigRef?
        let beginResult = CGBeginDisplayConfiguration(&config)

        guard beginResult == CGError.success, let config = config else {
            throw VirtualDisplayError.configurationFailed("Failed to begin display configuration")
        }

        let originResult = CGConfigureDisplayOrigin(config, display.displayID, x, y)

        if originResult != CGError.success {
            CGCancelDisplayConfiguration(config)
            throw VirtualDisplayError.configurationFailed("Failed to set display origin: \(originResult)")
        }

        // Session-scoped on purpose: position is persisted via UserDefaults, and
        // baking the virtual display into WindowServer's permanent prefs lets the
        // system re-adopt it as main on later startups (#39).
        let completeResult = CGCompleteDisplayConfiguration(config, .forSession)

        if completeResult != CGError.success {
            throw VirtualDisplayError.configurationFailed("Failed to complete configuration: \(completeResult)")
        }

        print("📍 Display position set to (\(x), \(y))")
    }

    /// Save current display position to UserDefaults
    func saveDisplayPosition() {
        guard let position = getDisplayPosition() else { return }
        let defaults = UserDefaults.standard
        defaults.set(Int(position.x), forKey: "SideScreen_positionX")
        defaults.set(Int(position.y), forKey: "SideScreen_positionY")
        defaults.set(true, forKey: "SideScreen_hasPosition")
        print("💾 Saved display position: (\(Int(position.x)), \(Int(position.y)))")
    }

    /// Restore saved display position
    func restoreDisplayPosition() {
        // Run the main-display safety net on every path, including early
        // returns: WindowServer can re-adopt the virtual display as main from
        // its own remembered arrangement even when we restore nothing.
        defer { screensChanged() }

        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "SideScreen_hasPosition") else {
            print("📍 No saved display position found")
            return
        }

        let x = defaults.integer(forKey: "SideScreen_positionX")
        let y = defaults.integer(forKey: "SideScreen_positionY")

        // A position saved while the tablet was the Mac's only screen is the
        // main slot (0,0). Re-applying it with a physical display attached
        // moves the menu bar and all input focus onto a screen that may not be
        // visible anywhere — e.g. right after the tablet was unpaired (#39).
        if x == 0 && y == 0 && !onlinePhysicalDisplays().isEmpty {
            print("🛟 Skipping saved main-slot position — a physical display is attached")
            return
        }
        if x == 0 && y == 0 && isSettling && !earlierTablets().isEmpty {
            debugLog("Another tablet's screen is the main one — this one goes beside it")
            return
        }

        do {
            try setDisplayPosition(x: Int32(x), y: Int32(y))
            print("📍 Restored display position: (\(x), \(y))")
        } catch {
            print("⚠️  Failed to restore display position: \(error)")
        }
    }

    /// All screens but this one.
    private func otherDisplays() -> [CGDirectDisplayID] {
        var online = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(16, &online, &count) == .success else { return [] }
        return online.prefix(Int(count)).filter { $0 != displayID }
    }

    /// By the vendor ID of our descriptor, so that a screen left over from a
    /// previous instance is not mistaken for a physical one.
    private func onlinePhysicalDisplays() -> [CGDirectDisplayID] {
        otherDisplays().filter { CGDisplayVendorNumber($0) != Self.vendorID }
    }

    private func otherTablets() -> [CGDirectDisplayID] {
        otherDisplays().filter { CGDisplayVendorNumber($0) == Self.vendorID }
    }

    private func earlierTablets() -> [CGDirectDisplayID] {
        let online = otherTablets()
        return tabletsAtStart.filter(online.contains)
    }

    private var isSettling: Bool { DispatchTime.now() < settlesUntil }

    private func screensChanged() {
        let tablets = Set(otherTablets())
        if !tablets.isSubset(of: knownTablets) { settlesUntil = .now() + Self.settlingTime }
        knownTablets = tablets
        ensureRightMainScreen()
        if tablets.isEmpty || !isSettling { wasMain = CGMainDisplayID() == displayID }
    }

    /// Safety net: the menu bar, Dock and keyboard focus must not move to a screen
    /// that nobody looks at, which presents as a completely unresponsive Mac.
    /// Does nothing while this is the only screen.
    func ensureRightMainScreen() {
        guard let displayID = displayID else { return }
        let current = CGMainDisplayID()
        let monitors = onlinePhysicalDisplays()
        // Between tablets only while a new screen finds its place.
        guard !monitors.isEmpty || isSettling,
              let main = MainScreenRule.mainToRestore(
                current: current, own: displayID, monitors: monitors,
                earlierTablets: earlierTablets(), wasMain: wasMain) else { return }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == CGError.success, let config = config else { return }

        // The right one gets the main slot, and the one that had it goes beside it.
        var result = CGConfigureDisplayOrigin(config, main, 0, 0)
        if result == CGError.success {
            result = CGConfigureDisplayOrigin(config, current, Int32(CGDisplayBounds(main).width), 0)
        }
        guard result == CGError.success else {
            CGCancelDisplayConfiguration(config)
            debugLog("The screens could not be rearranged: \(result.rawValue)")
            return
        }

        if CGCompleteDisplayConfiguration(config, .forSession) == CGError.success {
            debugLog("Main screen: \(main == displayID ? "taken back from a newer one" : "left to the one that was there")")
        }
    }

    /// Verify the virtual display is registered in the system display list
    func verifyDisplayRegistered() -> Bool {
        guard let displayID = displayID else {
            debugLog("verifyDisplayRegistered: no displayID set")
            return false
        }

        var onlineDisplays = [CGDirectDisplayID](repeating: 0, count: 16)
        var displayCount: UInt32 = 0
        let err = CGGetOnlineDisplayList(16, &onlineDisplays, &displayCount)

        guard err == .success else {
            debugLog("verifyDisplayRegistered: CGGetOnlineDisplayList failed with \(err)")
            return false
        }

        let onlineIDs = Array(onlineDisplays.prefix(Int(displayCount)))
        let found = onlineIDs.contains(displayID)
        debugLog("verifyDisplayRegistered: displayID \(displayID) \(found ? "FOUND" : "NOT FOUND") in online displays \(onlineIDs)")
        return found
    }

    /// Destroy the virtual display
    func destroyDisplay() {
        removeScreenParamsObserver()
        if virtualDisplay != nil {
            virtualDisplay = nil
            displayDescriptor = nil
            displaySettings = nil
            print("🗑️  Virtual display destroyed")
        }
    }

    deinit {
        destroyDisplay()
    }
}

// MARK: - Error Types
enum VirtualDisplayError: Error, LocalizedError {
    case creationFailed(String)
    case settingsApplyFailed(String)
    case displayNotCreated
    case mainDisplayNotFound
    case configurationFailed(String)
    case mirrorModeFailed(String)

    var errorDescription: String? {
        switch self {
        case .creationFailed(let msg):
            return "Virtual display creation failed: \(msg)"
        case .settingsApplyFailed(let msg):
            return "Settings apply failed: \(msg)"
        case .displayNotCreated:
            return "Virtual display has not been created"
        case .mainDisplayNotFound:
            return "Main display not found"
        case .configurationFailed(let msg):
            return "Display configuration failed: \(msg)"
        case .mirrorModeFailed(let msg):
            return "Mirror mode operation failed: \(msg)"
        }
    }
}
