import Foundation

/// Appends dated lines to a file and keeps a few older files, so that the log
/// of a failed session is still there after the app or the Mac restarts.
final class DebugLogFile {
    static let shared = DebugLogFile(
        url: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/SideScreen/sidescreen.log"))

    let url: URL
    private let maxBytes: UInt64
    private let keptFiles: Int
    private let lock = NSLock()
    private let formatter: DateFormatter

    /// The streaming statistics write one line a second, about 6 MB a day, so
    /// the defaults hold roughly three days of non-stop streaming.
    init(url: URL, maxBytes: UInt64 = 5_000_000, keptFiles: Int = 3) {
        self.url = url
        self.maxBytes = maxBytes
        self.keptFiles = keptFiles
        formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
    }

    func write(_ message: String, date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        let data = Data("[\(formatter.string(from: date))] \(message)\n".utf8)
        guard let handle = openForAppending() else { return }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.write(contentsOf: data)
        if size + UInt64(data.count) >= maxBytes { rotate() }
    }

    private func openForAppending() -> FileHandle? {
        if let handle = try? FileHandle(forWritingTo: url) { return handle }
        let files = FileManager.default
        // Never replace a file that exists but could not be opened.
        guard !files.fileExists(atPath: url.path) else { return nil }
        try? files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        return try? FileHandle(forWritingTo: url)
    }

    /// sidescreen.log → sidescreen.log.1 → … ; the oldest one is dropped.
    private func rotate() {
        let files = FileManager.default
        try? files.removeItem(at: rotated(keptFiles))
        for index in stride(from: keptFiles - 1, through: 1, by: -1) {
            try? files.moveItem(at: rotated(index), to: rotated(index + 1))
        }
        try? files.moveItem(at: url, to: rotated(1))
    }

    private func rotated(_ index: Int) -> URL {
        url.appendingPathExtension(String(index))
    }
}

/// Prints the message and writes it to ~/Library/Logs/SideScreen/sidescreen.log.
func debugLog(_ message: String) {
    print(message)
    DebugLogFile.shared.write(message)
}
