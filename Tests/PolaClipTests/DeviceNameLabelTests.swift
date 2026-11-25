import XCTest
@testable import PolaClip

/// Drawer pills show each device's real name, not a generic platform label.
@MainActor
final class DevicePillLabelTests: XCTestCase {
    private func device(_ name: String, platform: String = "mac", id: String? = "dev-1") -> CrossSync.RemoteDevice {
        CrossSync.RemoteDevice(deviceID: id, name: name, platform: platform, connected_at: nil)
    }

    func testAliasWinsOverRealName() {
        let dev = device("Macmini-M4")
        XCTAssertEqual(DevicePortsBar.displayLabel(for: dev, aliases: ["dev-1": "客厅 Mini"]), "客厅 Mini")
    }

    func testRealNameShownInsteadOfGenericMac() {
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("Macmini-M4"), aliases: [:]), "Macmini-M4")
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("Macmini-24G-Home", id: "dev-2"), aliases: [:]),
                       "Macmini-24G-Home")
        XCTAssertNotEqual(DevicePortsBar.displayLabel(for: device("Macmini-M4"), aliases: [:]), "Mac")
    }

    func testBlankAliasFallsBackToRealName() {
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("Macmini-M4"), aliases: ["dev-1": "   "]), "Macmini-M4")
    }

    func testLongNamesTruncatedWithEllipsis() {
        let label = DevicePortsBar.displayLabel(for: device("Xin MacBook Pro 16-inch (Work)"), aliases: [:])
        XCTAssertEqual(label.count, DevicePortsBar.maxPillLabelLength)
        XCTAssertTrue(label.hasSuffix("…"))
        XCTAssertEqual(label, "Xin MacBook Pro 1…")
        // Exactly at the limit is left alone.
        let exact = String(repeating: "a", count: DevicePortsBar.maxPillLabelLength)
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device(exact), aliases: [:]), exact)
        // "Xin MacBook Pro 16" is 18 chars: shown in full.
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("Xin MacBook Pro 16"), aliases: [:]), "Xin MacBook Pro 16")
    }

    func testBlankNameFallsBackToPlatformLabel() {
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("  "), aliases: [:]), "Mac")
        XCTAssertEqual(DevicePortsBar.displayLabel(for: device("", platform: "windows"), aliases: [:]), "Win")
    }
}
