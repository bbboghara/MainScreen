import XCTest
@testable import SideScreen

final class ConnectionPolicyTests: XCTestCase {
    private func policy(_ mode: ConnectionMode, on: Bool, monitor: Bool) -> ConnectionPolicy {
        ConnectionPolicy(mode: mode, fallbackEnabled: on, hasMonitor: monitor)
    }

    func testChosenModeRulesWithAMonitorOrWithTheSettingOff() {
        for (on, monitor) in [(true, true), (false, true), (false, false)] {
            let usb = policy(.usb, on: on, monitor: monitor)
            XCTAssertTrue(usb.usesUSB)
            XCTAssertFalse(usb.acceptsWiFi)
            let wifi = policy(.wireless, on: on, monitor: monitor)
            XCTAssertFalse(wifi.usesUSB)
            XCTAssertTrue(wifi.acceptsWiFi)
        }
    }

    func testBothAreOpenWithoutAMonitor() {
        for mode in ConnectionMode.allCases {
            let open = policy(mode, on: true, monitor: false)
            XCTAssertTrue(open.usesUSB)
            XCTAssertTrue(open.acceptsWiFi)
        }
        XCTAssertFalse(policy(.usb, on: true, monitor: false).offersPairing, "the fallback never offers a pairing code")
    }

    func testOpenWaysNameWhatIsOpenNotWhatIsSelected() {
        XCTAssertEqual(policy(.usb, on: true, monitor: false).openWays, "USB and Wi‑Fi")
        XCTAssertEqual(policy(.usb, on: true, monitor: true).openWays, "USB")
        XCTAssertEqual(policy(.wireless, on: false, monitor: false).openWays, "Wi‑Fi")
    }

    func testOwnVirtualDisplayIsNotAMonitor() {
        XCTAssertFalse(MonitorDetector.hasMonitor(vendorIDs: []))
        XCTAssertFalse(MonitorDetector.hasMonitor(vendorIDs: [VirtualDisplayManager.vendorID]))
        XCTAssertTrue(MonitorDetector.hasMonitor(vendorIDs: [VirtualDisplayManager.vendorID, 0x10AC]))
    }

    func testTheUSBConnectionIsNamedAfterWhatCarriesIt() {
        XCTAssertNil(AdbLink.of([]))
        XCTAssertEqual(AdbLink.of(["HA1ABCDE"]), .cable)
        XCTAssertEqual(AdbLink.of(["100.100.1.2:41000"]), .wirelessDebugging)
        XCTAssertEqual(AdbLink.of(["adb-AAA-x._adb-tls-connect._tcp"]), .wirelessDebugging)
        XCTAssertEqual(AdbLink.of(["10.0.0.5:5555"]), .openNetwork)
        XCTAssertEqual(AdbLink.of(["100.100.1.2:41000", "HA1ABCDE"]), .cable, "the cable is preferred")
        XCTAssertEqual(AdbLink.of(["10.0.0.5:41000"], isOpen: { _ in false }), .wirelessDebugging, "it said so")
        XCTAssertNil(AdbLink.of(["emulator-5554"]), "not a tablet on a cable")
        XCTAssertEqual(AdbLink.of(["emulator-5554", "100.100.1.2:41000"]), .wirelessDebugging)
    }

    func testOnlyTheDeviceKnowsWhetherALocalAddressIsEncrypted() throws {
        let wireless = try XCTUnwrap(StatusDetector.Details(output: "41000\n\n\nMy Tab\n"))
        XCTAssertTrue(wireless.encrypts("10.0.0.5:41000"))
        XCTAssertEqual(wireless.name, "My Tab")
        let unreadable = try XCTUnwrap(StatusDetector.Details(output: "\r\n0\r\n-1\r\nnull\r\n"))
        XCTAssertTrue(unreadable.encrypts("10.0.0.5:41000"), "adb tcpip is off, so it can only be the other")
        XCTAssertEqual(unreadable.name, "")
        let both = try XCTUnwrap(StatusDetector.Details(output: "41000\n5555\n\nTab\n"))
        XCTAssertFalse(both.encrypts("10.0.0.5:5555"))
        XCTAssertTrue(both.encrypts("10.0.0.5:41000"))
        XCTAssertFalse(try XCTUnwrap(StatusDetector.Details(output: "\n\n5555\nTab\n")).encrypts("10.0.0.5:5555"))
        XCTAssertNil(StatusDetector.Details(output: "error"))
    }

    func testTheClientLabelSaysCableOrWirelessDebugging() {
        let settings = DisplaySettings()
        XCTAssertNil(settings.clientLinkLabel)
        settings.clientLink = .usb
        XCTAssertEqual(settings.clientLinkLabel, "USB")
        settings.clientAdbLink = .wirelessDebugging
        XCTAssertEqual(settings.clientLinkLabel, "Wireless debugging")
        settings.clientLink = .vpn
        XCTAssertEqual(settings.clientLinkLabel, ClientLink.vpn.label, "adb says nothing about Wi-Fi")
    }
}
