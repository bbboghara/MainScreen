import CoreGraphics

/// How the streaming tablet is connected right now, which without a monitor
/// need not be the chosen mode.
enum ClientLink {
    case usb, wifi, vpn

    var label: String {
        switch self {
        case .usb: return "USB"
        case .wifi: return "Wi‑Fi"
        case .vpn: return "Wi‑Fi (VPN)"
        }
    }
}

/// What carries the "USB" connection. It goes through adb, which a cable or
/// Android's wireless debugging can provide.
enum AdbLink {
    case cable, wirelessDebugging, openNetwork

    var label: String {
        switch self {
        case .cable: return "USB cable"
        case .wirelessDebugging: return "Wireless debugging"
        case .openNetwork: return "Network debugging"
        }
    }

    /// Goes through the air, so it has the quality set for wireless.
    var isWireless: Bool { self != .cable }

    /// The Mac sends new connections through the cable when there is one.
    static func of(_ serials: [String], isOpen: (String) -> Bool = StatusDetector.isOpenNetwork) -> AdbLink? {
        if serials.contains(where: StatusDetector.isCable) { return .cable }
        let network = serials.filter(StatusDetector.isNetwork)
        if network.isEmpty { return nil }
        return network.contains(where: isOpen) ? .openNetwork : .wirelessDebugging
    }
}

/// What the running server accepts. Normally that is the chosen connection
/// mode; with the fallback switched on and no monitor attached, a tablet may
/// be the only way to see this Mac, so both ways in are open. The fallback
/// never offers a pairing code: only tablets that already hold the token.
struct ConnectionPolicy: Equatable {
    let mode: ConnectionMode
    let fallbackEnabled: Bool
    let hasMonitor: Bool

    var fallbackActive: Bool { fallbackEnabled && !hasMonitor }
    var usesUSB: Bool { mode == .usb || fallbackActive }
    var acceptsWiFi: Bool { mode == .wireless || fallbackActive }
    var offersPairing: Bool { mode == .wireless }

    var openWays: String {
        fallbackActive ? "USB and Wi‑Fi" : (mode == .usb ? "USB" : "Wi‑Fi")
    }
}

enum MonitorDetector {
    /// True when a display other than our own virtual one is online. A monitor
    /// that is switched off but still plugged in may count as online.
    static func hasMonitor() -> Bool {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        // If the list cannot be read, assume a monitor: stay closed.
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &count) == .success else { return true }
        return hasMonitor(vendorIDs: ids.prefix(Int(count)).map { CGDisplayVendorNumber($0) })
    }

    static func hasMonitor(vendorIDs: [UInt32]) -> Bool {
        vendorIDs.contains { $0 != VirtualDisplayManager.vendorID }
    }
}
