import ScreenCaptureKit
import XCTest
@testable import SideScreen

final class CaptureRecoveryTests: XCTestCase {
    func testOnlyStopSharingCountsAsTheUsersChoice() {
        func error(_ domain: String, _ code: Int) -> NSError { NSError(domain: domain, code: code) }
        XCTAssertTrue(ScreenCapture.isStoppedByUser(error(SCStreamErrorDomain, -3817)))
        XCTAssertFalse(ScreenCapture.isStoppedByUser(error(SCStreamErrorDomain, -3815)), "the display went away")
        XCTAssertFalse(ScreenCapture.isStoppedByUser(error("another", -3817)))
    }

    func testRetriesSoonAndNeverRarely() {
        XCTAssertEqual(ScreenCapture.retryDelay(after: 0), 1)
        XCTAssertEqual(ScreenCapture.retryDelay(after: 3), 5)
        XCTAssertEqual(ScreenCapture.retryDelay(after: 1_000_000), 5)
    }
}
