import Foundation

/// How a tablet is streamed to. USB and wireless each have their own.
struct StreamQuality: Codable, Equatable {
    var auto: Bool
    /// Most Mbps; with `auto`, the link decides instead.
    var bitrate: Int
    /// Most frames per second, also with `auto`.
    var refreshRate: Int
    var quality: String

    /// For a Mac that had one setting for everything: what was chosen goes on
    /// for the cable, and wireless follows the link.
    static func wirelessDefault(refreshRate: Int, quality: String) -> StreamQuality {
        StreamQuality(auto: true, bitrate: 20, refreshRate: min(refreshRate, 60), quality: quality)
    }
}

/// What the last second said about the way to the tablet.
struct LinkSample: Equatable {
    /// Round trip in ms, including everything that waits in front of it.
    var delay: Double
    /// The shortest round trip of the last minute: the link with nothing waiting.
    var base: Double
    /// Zero also when nothing came back in that second.
    var deliveredMbps: Double
    /// Sent, but not known to have arrived.
    var waitingMegabits = 0.0
}

/// Measures the link with small messages sent between the frames, which the
/// tablet returns. One that is late has video waiting in front of it, wherever
/// on the way that is. Safe from any thread; times are in seconds.
final class LinkMeter {
    static let interval = 0.25
    private static let window = 1.1

    private struct Probe { let id: UInt64, sent: Double, bytes: Int }
    private struct Answer { let time: Double, delay: Double, bytes: Int }

    private let lock = NSLock()
    private var active = false
    private var nextID: UInt64 = 1
    private var bytes = 0
    private var waiting: [Probe] = []
    private var answers: [Answer] = []

    /// Another tablet, or none.
    func reset() {
        lock.withLock {
            active = false
            bytes = 0
            waiting = []
            answers = []
        }
    }

    /// The tablet answers probes.
    func start() { lock.withLock { active = true } }

    func sent(_ count: Int) { lock.withLock { bytes += count } }

    /// The number to send now, or nil while too many are on their way.
    func probe(at now: Double) -> UInt64? {
        lock.withLock {
            guard active, waiting.count < 40 else { return nil }
            defer { nextID += 1 }
            waiting.append(Probe(id: nextID, sent: now, bytes: bytes))
            return nextID
        }
    }

    func answered(_ id: UInt64, at now: Double) {
        lock.withLock {
            guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
            let probe = waiting[index]
            waiting.removeFirst(index + 1)
            answers.removeAll { $0.time < now - 60 }
            answers.append(Answer(time: now, delay: (now - probe.sent) * 1000, bytes: probe.bytes))
        }
    }

    /// Nil until there is something to go by, and always for a tablet that does not answer.
    func sample(at now: Double) -> LinkSample? {
        lock.withLock {
            guard let base = answers.map(\.delay).min() else { return nil }
            let recent = answers.filter { $0.time > now - Self.window }
            let late = waiting.first.map { (now - $0.sent) * 1000 } ?? 0
            // The best of several: one slow answer on Wi-Fi means nothing.
            let delay = max(recent.map(\.delay).min() ?? late, late - Self.interval * 1000)
            var mbps = 0.0
            if let first = recent.first, let last = recent.last, last.time - first.time > 0.1 {
                mbps = Double(last.bytes - first.bytes) * 8 / (last.time - first.time) / 1_000_000
            }
            let arrived = answers.last?.bytes ?? 0
            return LinkSample(
                delay: delay, base: base, deliveredMbps: mbps,
                waitingMegabits: Double(bytes - arrived) * 8 / 1_000_000)
        }
    }

    /// So much is on its way that another frame would only arrive late.
    func isBehind(at now: Double) -> Bool {
        lock.withLock {
            guard let first = waiting.first else { return false }
            let base = answers.map(\.delay).min() ?? 700
            return (now - first.sent) * 1000 > base + 300
        }
    }
}

/// Finds the bitrate a link can take: down at once when frames start to wait,
/// up step by step while they do not. Fed once a second.
struct AutoQuality {
    static let minimum = 3.0

    let start: Double
    let maximum: Double
    let fullFrameRate: Int

    private(set) var mbps: Double
    private(set) var frameRate: Int
    /// About what the link carried when it was too much.
    private var ceiling: Double?
    private var sinceCongestion = 0
    private var quiet = 0
    private var settling = 0
    private var busiest = 0.0

    init(cable: Bool, fullFrameRate: Int) {
        start = cable ? 200 : 20
        maximum = cable ? 1000 : 200
        self.fullFrameRate = fullFrameRate
        mbps = start
        frameRate = fullFrameRate
    }

    /// True when the encoder needs the new values.
    mutating func update(_ sample: LinkSample) -> Bool {
        let before = (mbps, frameRate)
        sinceCongestion += 1
        // Forgotten after a minute, or once more than that has gone well.
        if sinceCongestion > 60 || (quiet >= 3 && mbps > ceiling ?? mbps) { ceiling = nil }

        if sample.delay - sample.base > max(60, sample.base / 2) {
            quiet = 0
            // What already waits has to arrive before a change shows.
            if settling > 0 { settling -= 1; return false }
            let carried = min(mbps, sample.deliveredMbps)
            // A link that stalls while little is sent says little about its speed.
            let isFull = sample.waitingMegabits > max(0.5, carried / 4)
            let least = mbps / (isFull ? 8 : 2)
            ceiling = max(carried, least)
            sinceCongestion = 0
            mbps = max(Self.minimum, least, carried * 0.8)
            settling = 2
            busiest = 0
        } else {
            settling = 0
            quiet += 1
            busiest = max(busiest, sample.deliveredMbps)
            let nearCeiling = ceiling.map { mbps > $0 * 0.6 } ?? false
            // A still screen does not show what the link can take.
            let inUse = busiest > mbps * 0.4 || mbps < start
            // Each step up makes the encoder start over, so not too often.
            if inUse, mbps < maximum, quiet >= (nearCeiling ? 8 : 4) {
                mbps = min(maximum, mbps * (nearCeiling ? 1.25 : 1.5))
                quiet = 0
                busiest = 0
            }
        }
        if mbps < 6 { frameRate = min(fullFrameRate, 30) } else if mbps >= 8 { frameRate = fullFrameRate }
        return before != (mbps, frameRate)
    }
}
