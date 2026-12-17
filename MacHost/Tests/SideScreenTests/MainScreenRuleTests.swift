import XCTest
@testable import SideScreen

final class MainScreenRuleTests: XCTestCase {
    private func main(
        _ current: UInt32, monitors: [UInt32] = [], earlier: [UInt32] = [], wasMain: Bool = false
    ) -> UInt32? {
        MainScreenRule.mainToRestore(
            current: current, own: 5, monitors: monitors, earlierTablets: earlier, wasMain: wasMain)
    }

    func testAloneItStaysAsItIs() {
        XCTAssertNil(main(5))
        XCTAssertNil(main(5, wasMain: true))
    }

    func testAMonitorIsAlwaysMain() {
        XCTAssertEqual(main(5, monitors: [1], wasMain: true), 1)
        XCTAssertEqual(main(5, monitors: [1], earlier: [3]), 1)
        XCTAssertNil(main(1, monitors: [1], wasMain: true))
    }

    func testALaterScreenLeavesTheMainSlotToTheFirst() {
        XCTAssertEqual(main(5, earlier: [3]), 3)
        XCTAssertNil(main(3, earlier: [3]))
    }

    func testTheFirstTakesItBackFromALaterOne() {
        XCTAssertEqual(main(7, wasMain: true), 5)
        XCTAssertNil(main(7), "it was not main before")
        XCTAssertNil(main(3, earlier: [3], wasMain: true), "the other one was there first")
    }
}
