import XCTest
@testable import SideScreen

final class DebugLogTests: XCTestCase {
    private var folder: URL!

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("DebugLogTests-\(UUID().uuidString)")
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: folder)
    }

    private func text(_ name: String) -> String? {
        try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
    }

    func testCreatesFolderAndKeepsLinesAcrossInstances() throws {
        let url = folder.appendingPathComponent("a.log")
        DebugLogFile(url: url).write("first")
        DebugLogFile(url: url).write("second")
        let lines = try XCTUnwrap(text("a.log")).split(separator: "\n")
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasSuffix("] first"))
        XCTAssertTrue(lines[1].hasSuffix("] second"))
    }

    func testRotatesAndDropsTheOldest() throws {
        let log = DebugLogFile(url: folder.appendingPathComponent("a.log"), maxBytes: 1, keptFiles: 2)
        for message in ["one", "two", "three"] { log.write(message) }
        XCTAssertTrue(try XCTUnwrap(text("a.log.1")).contains("three"))
        XCTAssertTrue(try XCTUnwrap(text("a.log.2")).contains("two"))
        XCTAssertNil(text("a.log.3"))
    }

    func testConcurrentWritesLoseNothing() throws {
        let log = DebugLogFile(url: folder.appendingPathComponent("a.log"))
        DispatchQueue.concurrentPerform(iterations: 500) { log.write("line \($0)") }
        XCTAssertEqual(try XCTUnwrap(text("a.log")).split(separator: "\n").count, 500)
    }
}

final class USBDeviceStateTests: XCTestCase {
    func testParsesStatesAndKeepsOnlyReadyDevices() {
        let states = StatusDetector.parseDevices("List of devices attached\nAAA\tdevice\nBBB\tunauthorized\n\n")
        XCTAssertEqual(StatusDetector.ready(states), ["AAA"])
        XCTAssertEqual(StatusDetector.describe(states), "AAA device, BBB unauthorized")
    }

    func testTellsNoDeviceFromNoAdb() {
        XCTAssertTrue(StatusDetector.describe([]).hasPrefix("no device"))
        XCTAssertTrue(StatusDetector.describe(nil).hasPrefix("adb is missing"))
    }
}
