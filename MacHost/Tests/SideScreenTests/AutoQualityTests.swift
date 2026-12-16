import XCTest
@testable import SideScreen

final class AutoQualityTests: XCTestCase {
    /// A link with a speed, a delay and a queue in front of it, fed by an
    /// encoder that uses all it may, or only `demand`.
    private struct Link {
        var meter = LinkMeter()
        var auto: AutoQuality
        var speed: Double
        var demand = 1000.0
        var delay = 0.02
        var now = 100.0
        var queued = 0.0
        private var answers: [(id: UInt64, at: Double)] = []
        var held = 0
        var worst = 0.0

        init(auto: AutoQuality, speed: Double) {
            self.auto = auto
            self.speed = speed
            meter.start()
        }

        mutating func run(_ seconds: Int) {
            worst = 0
            for _ in 0..<seconds {
                for step in 0..<60 {
                    now += 1.0 / 60
                    queued = max(0, queued - speed / 60)
                    while let first = answers.first, first.at <= now {
                        meter.answered(first.id, at: first.at)
                        answers.removeFirst()
                    }
                    if meter.isBehind(at: now) {
                        held += 1
                    } else {
                        let megabits = min(auto.mbps, demand) / 60
                        queued += megabits
                        meter.sent(Int(megabits * 1_000_000 / 8))
                    }
                    if step % 15 == 0, let id = meter.probe(at: now) {
                        answers.append((id, now + delay + queued / speed))
                    }
                    worst = max(worst, queued / speed)
                }
                if let sample = meter.sample(at: now) { _ = auto.update(sample) }
            }
        }
    }

    private func link(_ speed: Double, cable: Bool = false) -> Link {
        Link(auto: AutoQuality(cable: cable), speed: speed)
    }

    func testItGrowsIntoAFastLink() {
        var link = link(300)
        link.run(60)
        XCTAssertEqual(link.auto.mbps, 200, "the most for wireless")
        XCTAssertEqual(link.auto.frameRate, 60)
        XCTAssertEqual(link.held, 0)
    }

    func testItSettlesBelowASlowLink() {
        var link = link(10)
        link.run(60)
        link.run(60)
        XCTAssertLessThan(link.auto.mbps, 13)
        XCTAssertGreaterThan(link.auto.mbps, 4)
        XCTAssertLessThan(link.worst, 0.5, "seconds of video waiting")
    }

    func testItFollowsALinkThatGetsWorseAndBetter() {
        var link = link(100)
        link.run(60)
        XCTAssertGreaterThan(link.auto.mbps, 50)
        link.speed = 5
        link.run(15)
        XCTAssertLessThan(link.auto.mbps, 7)
        XCTAssertEqual(link.auto.frameRate, 30, "fewer, clearer pictures")
        link.run(15)
        XCTAssertLessThan(link.worst, 0.8)
        link.speed = 100
        link.run(120)
        XCTAssertGreaterThan(link.auto.mbps, 40)
        XCTAssertEqual(link.auto.frameRate, 60)
    }

    func testAStillScreenIsNoReasonToGrowOrShrink() {
        var link = link(8)
        link.demand = 1
        link.run(120)
        XCTAssertEqual(link.auto.mbps, 20)
    }

    func testAFarAwayMacIsNotASlowOne() {
        var link = link(300)
        link.delay = 0.25
        link.run(60)
        XCTAssertGreaterThan(link.auto.mbps, 100)
        XCTAssertEqual(link.held, 0)
    }

    /// From Wi-Fi to mobile data: every answer takes longer, with nothing in the way.
    func testAnotherNetworkIsNotASlowOne() {
        for delay in [0.09, 0.2, 0.45] {
            var link = link(300)
            link.delay = 0.006
            link.run(20)
            link.delay = delay
            link.run(8)
            let held = link.held
            link.run(22)
            XCTAssertGreaterThan(link.auto.mbps, 19, "delay \(delay)")
            XCTAssertEqual(link.held, held, "frames left out at delay \(delay)")
        }
    }

    func testAnotherNetworkThatIsAlsoSlow() {
        var link = link(300)
        link.delay = 0.006
        link.run(20)
        link.delay = 0.1
        link.speed = 8
        link.run(20)
        link.run(60)
        XCTAssertGreaterThan(link.auto.mbps, 3.5)
        XCTAssertLessThan(link.auto.mbps, 11)
        XCTAssertLessThan(link.worst, 0.6)
    }

    /// Video that waits all the time must not pass for the delay of the link.
    func testALinkBelowTheMinimumStaysHeldBack() {
        var link = link(2)
        link.run(60)
        link.run(60)
        XCTAssertEqual(link.auto.mbps, AutoQuality.minimum, accuracy: 1.6)
        XCTAssertLessThan(link.worst, 1)
    }

    func testOneLateAnswerChangesNothing() {
        let meter = LinkMeter()
        meter.start()
        for (index, delay) in [0.01, 0.01, 0.4, 0.01].enumerated() {
            let sent = 10 + Double(index) * 0.5
            meter.answered(meter.probe(at: sent)!, at: sent + delay)
        }
        XCTAssertEqual(meter.sample(at: 11.6)!.delay, 10, accuracy: 0.1)
    }

    func testATabletThatDoesNotAnswerIsNotMeasured() {
        let meter = LinkMeter()
        XCTAssertNil(meter.probe(at: 1))
        meter.start()
        let id = meter.probe(at: 1)!
        XCTAssertFalse(meter.isBehind(at: 1.5))
        XCTAssertTrue(meter.isBehind(at: 2.1))
        meter.reset()
        meter.answered(id, at: 2.2)
        XCTAssertNil(meter.sample(at: 2.2))
        XCTAssertFalse(meter.isBehind(at: 9))
    }

    func testTheFrameRateIsItsOwnChoice() {
        var set = StreamQuality(auto: true, bitrate: 20, refreshRate: 30, quality: "low")
        XCTAssertEqual(set.frameRate, 60, "not what was set for the time without Auto")
        set.auto = false
        XCTAssertEqual(set.frameRate, 30)

        var auto = AutoQuality(cable: false)
        XCTAssertEqual(auto.frameRate, 60)
        for _ in 0..<20 { _ = auto.update(LinkSample(delay: 900, base: 10, deliveredMbps: 1)) }
        XCTAssertEqual(auto.mbps, AutoQuality.minimum)
        XCTAssertEqual(auto.frameRate, 30)
    }
}
