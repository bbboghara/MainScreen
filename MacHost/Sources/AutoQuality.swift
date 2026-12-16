import Foundation

/// How a tablet is streamed to. USB and wireless each have their own.
struct StreamQuality: Codable, Equatable {
    var auto: Bool
    /// Most Mbps; with `auto`, the link decides instead.
    var bitrate: Int
    /// Frames per second; with `auto`, see frameRate.
    var refreshRate: Int
    var quality: String

    /// The most this can ask for.
    var frameRate: Int { auto ? AutoQuality.fullFrameRate : refreshRate }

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
    /// The shortest round trip of the last minute, or since the network changed:
    /// the link with nothing waiting.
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
    private var lastBehind = -Double.infinity
    private var pause: (clear: Double, end: Double)?
    private var pauseRead = true

    /// Another tablet, or none.
    func reset() {
        lock.withLock {
            active = false
            bytes = 0
            waiting = []
            answers = []
            lastBehind = -.infinity
            pause = nil
            pauseRead = true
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

    /// On another network every answer takes longer, and by about the same. Video
    /// that waits does not look like that: it piles up, or it clears once less is
    /// sent. What came before then says nothing about this link.
    private func forgetOldNetwork(at now: Double) {
        if let pause, !pauseRead {
            guard now >= pause.end else { return }
            pauseRead = true
            if answers.contains(where: { $0.time > pause.clear }) { answers.removeAll { $0.time <= pause.clear } }
            return
        }
        let best = (0..<4).map { second in
            answers.filter { $0.time > now - Double(second + 1) && $0.time <= now - Double(second) }.map(\.delay).min()
        }.compactMap { $0 }
        guard best.count == 4, let low = best.min(), let high = best.max(), let base = answers.map(\.delay).min(),
              low > base + 30 else { return }
        if lastBehind <= now - 4 {
            if high - low < max(25, low / 5) { answers.removeAll { $0.time <= now - 4 } }
        } else if now > (pause?.end ?? -.infinity) + 30, low < 1000 {
            // With frames held back all the time, only a moment with nothing sent
            // shows the delay of the link itself.
            pauseRead = false
            pause = (clear: now + low / 1000, end: now + min(2, low / 1000 * 2 + 0.3))
        }
    }

    /// Nil until there is something to go by, and always for a tablet that does not answer.
    func sample(at now: Double) -> LinkSample? {
        lock.withLock {
            forgetOldNetwork(at: now)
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

    /// Nothing has come back for a while: the link is down or stuck.
    func isFarBehind(at now: Double) -> Bool {
        lock.withLock { waiting.first.map { now - $0.sent > 1.5 } ?? false }
    }

    /// So much is on its way that another frame would only arrive late.
    func isBehind(at now: Double) -> Bool {
        lock.withLock {
            if let pause, now < pause.end { return true }
            guard let first = waiting.first else { return false }
            let base = answers.map(\.delay).min() ?? 700
            guard (now - first.sent) * 1000 > base + 300 else { return false }
            lastBehind = now
            return true
        }
    }
}

/// Finds the bitrate a link can take: down at once when frames start to wait,
/// up step by step while they do not. Fed once a second.
struct AutoQuality {
    static let minimum = 3.0
    /// Smooth, and most tablets still decode it at their full resolution.
    static let fullFrameRate = 60

    let start: Double
    let maximum: Double

    private(set) var mbps: Double
    private(set) var frameRate: Int
    /// About what the link carried when it was too much.
    private var ceiling: Double?
    private var sinceCongestion = 0
    private var quiet = 0
    private var settling = 0
    private var busiest = 0.0
    private var lastBase: Double?
    /// The bitrate before it went down.
    private var beforeDrop: Double?

    init(cable: Bool) {
        start = cable ? 200 : 20
        maximum = cable ? 1000 : 200
        mbps = start
        frameRate = Self.fullFrameRate
    }

    /// True when the encoder needs the new values.
    mutating func update(_ sample: LinkSample) -> Bool {
        let before = (mbps, frameRate)
        sinceCongestion += 1
        // Forgotten after a minute, or once more than that has gone well.
        if let last = lastBase, sample.base > last + 30, let dropped = beforeDrop {
            // Another network, not a slow one: no reason to start from the bottom.
            mbps = max(mbps, min(start, dropped) / 2)
            ceiling = nil
            beforeDrop = nil
        }
        lastBase = sample.base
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
            if beforeDrop == nil { beforeDrop = mbps }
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
                beforeDrop = nil
            }
        }
        if mbps < 6 { frameRate = 30 } else if mbps >= 8 { frameRate = Self.fullFrameRate }
        return before != (mbps, frameRate)
    }
}
