import XCTest
@testable import SideScreen

final class MouseInputTests: XCTestCase {
    private var tracker = MouseTracker()

    private func send(_ buttons: UInt8 = 0, x: CGFloat = 10, wheelX: Float = 0, wheelY: Float = 0,
                      time: TimeInterval = 0) -> [MouseAction] {
        tracker.actions(for: MouseMessage(x: 0, y: 0, buttons: buttons, wheelX: wheelX, wheelY: wheelY),
                        at: CGPoint(x: x, y: 10), time: time, doubleClickInterval: 0.5)
    }

    /// The tablet's MouseWireTest writes the same bytes.
    func testReadsWhatTheTabletWrites() {
        let body = Data([2, 0, 0, 0, 63, 0, 0, 128, 62, 0, 0, 128, 191, 0, 0, 0, 64])
        XCTAssertEqual(MouseMessage.parse(body), MouseMessage(x: 0.5, y: 0.25, buttons: 2, wheelX: -1, wheelY: 2))
    }

    func testNonsenseIsRefusedOrLimited() {
        XCTAssertNil(MouseMessage.parse(Data([0, 0, 0, 192, 127] + [UInt8](repeating: 0, count: 12))), "not a number")
        let huge = MouseMessage.parse(Data([0] + [UInt8]([255, 255, 127, 127]) + [UInt8](repeating: 0, count: 8)
                                           + [255, 255, 127, 127]))
        XCTAssertEqual(huge, MouseMessage(x: 1, y: 0, wheelY: 50))
    }

    func testMovingAndDragging() {
        XCTAssertEqual(send(), [.move])
        XCTAssertEqual(send(), [], "nothing new")
        XCTAssertEqual(send(1), [.down(.left, clicks: 1)])
        XCTAssertEqual(send(1, x: 60), [.drag(.left)])
        XCTAssertEqual(send(0, x: 60), [.up(.left, clicks: 1)])
    }

    func testADoubleClickIsQuickAndInOnePlace() {
        _ = send()
        XCTAssertEqual(send(1, time: 1), [.down(.left, clicks: 1)])
        _ = send(0, time: 1.1)
        XCTAssertEqual(send(1, time: 1.3), [.down(.left, clicks: 2)])
        XCTAssertEqual(send(0, time: 1.4), [.up(.left, clicks: 2)])
        XCTAssertEqual(send(2, time: 1.5), [.down(.right, clicks: 1)], "another button")
        _ = send(0, time: 1.6)
        XCTAssertEqual(send(2, time: 3), [.down(.right, clicks: 1)], "too late")
        _ = send(0, time: 3.1)
        XCTAssertEqual(send(2, x: 40, time: 3.2), [.move, .down(.right, clicks: 1)], "elsewhere")
    }

    func testTheWheelScrollsAndKeepsPartsOfAPixel() {
        _ = send()
        XCTAssertEqual(send(wheelY: 1), [.scroll(x: 0, y: 60)])
        XCTAssertEqual(send(wheelX: 1, wheelY: -1), [.scroll(x: -60, y: -60)])
        XCTAssertEqual(send(wheelY: 0.0125), [], "three quarters of a pixel")
        XCTAssertEqual(send(wheelY: 0.0125), [.scroll(x: 0, y: 1)])
    }

    func testThePointerIsFetchedBackAfterAFingerMovedIt() {
        _ = send()
        let wheel = MouseMessage(x: 0, y: 0, wheelY: 1), here = CGPoint(x: 10, y: 10)
        XCTAssertEqual(tracker.actions(for: wheel, at: here, pointer: CGPoint(x: 500, y: 10), time: 0,
                                       doubleClickInterval: 0.5), [.move, .scroll(x: 0, y: 60)])
        XCTAssertEqual(tracker.actions(for: wheel, at: here, pointer: CGPoint(x: 11, y: 10), time: 0,
                                       doubleClickInterval: 0.5), [.scroll(x: 0, y: 60)], "only rounded")
    }

    func testNoButtonStaysDown() {
        _ = send(5)
        XCTAssertEqual(tracker.releaseAll(), [.up(.left, clicks: 1), .up(.middle, clicks: 1)])
        XCTAssertEqual(tracker.releaseAll(), [])
    }
}
