import Foundation
import XCTest
@testable import SideScreen

final class ProcessTimeoutTests: XCTestCase {
    private func run(_ path: String, _ args: [String], limit: Double) throws -> (Process, TimeInterval) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        let start = Date()
        try process.run()
        process.waitUntilExit(limit: limit)
        return (process, Date().timeIntervalSince(start))
    }

    func testAHangingProcessIsEnded() throws {
        let (process, took) = try run("/bin/sleep", ["20"], limit: 0.5)
        XCTAssertLessThan(took, 5)
        XCTAssertEqual(process.terminationReason, .uncaughtSignal)
    }

    func testAQuickProcessIsLeftAlone() throws {
        let (process, _) = try run("/usr/bin/true", [], limit: 5)
        XCTAssertEqual(process.terminationReason, .exit)
        XCTAssertEqual(process.terminationStatus, 0)
    }
}
