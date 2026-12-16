import Foundation
import SystemConfiguration

extension Process {
    /// Waits for the process, and ends it if it takes longer than `limit`
    /// seconds: adb can hang, and what waits for it would hang with it.
    func waitUntilExit(limit: Double) {
        let timeout = DispatchWorkItem { [self] in
            guard isRunning else { return }
            debugLog("\(executableURL?.lastPathComponent ?? "Process") took over \(Int(limit)) s — ending it")
            kill(processIdentifier, SIGKILL)
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + limit, execute: timeout)
        waitUntilExit()
        timeout.cancel()
    }
}

enum StatusDetector {
    static func adbInstalled() -> Bool {
        return adbExecutablePath() != nil
    }

    static func wifiReachable() -> Bool {
        guard let reach = SCNetworkReachabilityCreateWithName(nil, "1.1.1.1") else { return false }
        var flags = SCNetworkReachabilityFlags()
        guard SCNetworkReachabilityGetFlags(reach, &flags) else { return false }
        return flags.contains(.reachable) && !flags.contains(.connectionRequired)
    }

    /// One line of `adb devices`: the serial and its state, such as `device`,
    /// `unauthorized` (USB debugging not yet allowed on the tablet) or `offline`.
    struct USBDeviceState: Equatable {
        let serial: String
        let state: String
    }

    /// Run `adb devices`. Nil when adb is missing or the command fails.
    static func usbDeviceStates() -> [USBDeviceState]? {
        guard let adbPath = adbExecutablePath() else { return nil }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: adbPath)
        task.arguments = ["devices"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
            task.waitUntilExit(limit: 10)
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard task.terminationStatus == 0 else { return nil }
        return parseDevices(String(data: data, encoding: .utf8) ?? "")
    }

    static func parseDevices(_ output: String) -> [USBDeviceState] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "\t").map(String.init)
            guard parts.count == 2 else { return nil }
            return USBDeviceState(serial: parts[0], state: parts[1])
        }
    }

    /// Serials of the devices that can be used, in `device` state.
    static func ready(_ states: [USBDeviceState]?) -> [String] {
        (states ?? []).filter { $0.state == "device" }.map(\.serial)
    }

    /// adb over any network, known by an address with a port or a Bonjour name.
    /// A cable shows the tablet's serial number.
    static func isNetwork(_ serial: String) -> Bool {
        if serial.hasSuffix("._tcp") { return true }
        guard let colon = serial.lastIndex(of: ":") else { return false }
        return Int(serial[serial.index(after: colon)...]) != nil
    }

    /// adb over a network that is not encrypted: `adb tcpip`, unlike Android's
    /// own wireless debugging when it was found by name, or Tailscale (100.64/10).
    static func isOpenNetwork(_ serial: String) -> Bool {
        if serial.hasSuffix("._adb-tls-connect._tcp") { return false }
        if serial.hasSuffix("._adb._tcp") { return true }
        guard let colon = serial.lastIndex(of: ":"), Int(serial[serial.index(after: colon)...]) != nil else { return false }
        let host = serial[..<colon]
        if host == "localhost" || host.hasPrefix("127.") { return false }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        return !(octets.count == 4 && octets[0] == 100 && (64...127).contains(octets[1]))
    }

    static func usbDevices() -> [String] {
        ready(usbDeviceStates())
    }

    /// For the log: why USB can or cannot work right now.
    static func describe(_ states: [USBDeviceState]?) -> String {
        guard let states else { return "adb is missing or not answering" }
        guard !states.isEmpty else {
            return "no device (cable unplugged, charge-only, or USB debugging off)"
        }
        return states.map { "\($0.serial) \($0.state)" }.sorted().joined(separator: ", ")
    }

    /// Heuristic: parse `adb reverse --list` for `tcp:<port> tcp:<port>`.
    /// `serial` targets one device; without it adb refuses as soon as two
    /// devices are attached ("more than one device").
    static func adbReverseConfigured(port: Int, serial: String? = nil) -> Bool {
        guard let adbPath = adbExecutablePath() else { return false }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: adbPath)
        task.arguments = (serial.map { ["-s", $0] } ?? []) + ["reverse", "--list"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit(limit: 10)
        } catch {
            return false
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(data: data, encoding: .utf8) ?? ""
        return output.contains("tcp:\(port) tcp:\(port)")
    }

    private static var cachedAdbPath: String?
    private static var lastAdbCacheCheck: Date = .distantPast

    static func adbExecutablePath() -> String? {
        // Re-resolve every 5 s so install/uninstall is reflected.
        if let cached = cachedAdbPath, Date().timeIntervalSince(lastAdbCacheCheck) < 5.0 {
            return cached
        }
        let candidatePaths = [
            "/opt/homebrew/bin/adb",
            "/usr/local/bin/adb",
            "\(NSHomeDirectory())/Library/Android/sdk/platform-tools/adb"
        ]
        for path in candidatePaths where FileManager.default.isExecutableFile(atPath: path) {
            cachedAdbPath = path
            lastAdbCacheCheck = Date()
            return path
        }
        // Fallback: ask `which adb` (covers PATH-installed setups).
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/which")
        task.arguments = ["adb"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()
        do {
            try task.run()
            task.waitUntilExit(limit: 10)
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let out = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !out.isEmpty,
               FileManager.default.isExecutableFile(atPath: out) {
                cachedAdbPath = out
                lastAdbCacheCheck = Date()
                return out
            }
        } catch {
            // ignore
        }
        cachedAdbPath = nil
        lastAdbCacheCheck = Date()
        return nil
    }
}
