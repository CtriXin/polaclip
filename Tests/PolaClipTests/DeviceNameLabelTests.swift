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

/// Editing the device name while sync is on reconnects once, after a debounce,
/// so every peer sees the new name without toggling sync off and on.
@MainActor
final class CrossSyncDeviceNameDebounceTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!
    private var tokenDir: URL!

    override func setUp() async throws {
        suiteName = "io.github.ctrixin.polaclip.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
        tokenDir = FileManager.default.temporaryDirectory.appendingPathComponent("polaclip-tests-\(UUID().uuidString)")
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        if let tokenDir { try? FileManager.default.removeItem(at: tokenDir) }
    }

    /// `restart()` logs "restart candidates=" for each client-mode reconnect.
    private func restartCount(_ sync: CrossSync) -> Int {
        sync.diagnosticReport().components(separatedBy: "restart candidates=").count - 1
    }

    private func makeSync() -> CrossSync {
        let sync = CrossSync(defaults: defaults, tokenDirectory: tokenDir, observeSystem: false)
        sync.hubURL = "http://127.0.0.1:9"
        sync.token = "debounce-token"
        return sync
    }

    func testDebounceConstant() {
        XCTAssertEqual(CrossSync.deviceNameDebounceSeconds, 0.8, accuracy: 0.0001)
    }

    func testRenameReconnectsOnceAfterDebounce() async throws {
        let sync = makeSync()
        sync.isEnabled = true
        let baseline = restartCount(sync)
        XCTAssertEqual(baseline, 1)

        // Typing burst: three edits in quick succession.
        sync.deviceName = "M"
        sync.deviceName = "Mac"
        sync.deviceName = "Macmini-M4"
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(restartCount(sync), baseline, "must not reconnect while still inside the debounce window")

        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(restartCount(sync), baseline + 1, "exactly one reconnect for the whole burst")
        XCTAssertTrue(sync.diagnosticReport().contains("device=Macmini-M4"))
        sync.isEnabled = false
    }

    func testRenameWhileDisabledDoesNothing() async throws {
        let sync = makeSync()
        sync.deviceName = "Quiet-Mac"
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(restartCount(sync), 0)
        XCTAssertEqual(sync.state, .disabled)
        XCTAssertEqual(defaults.string(forKey: "sync.deviceName"), "Quiet-Mac")
    }

    func testStopCancelsPendingRename() async throws {
        let sync = makeSync()
        sync.isEnabled = true
        let baseline = restartCount(sync)
        sync.deviceName = "Soon-Gone"
        sync.isEnabled = false   // stop() cancels the pending reconnect
        try await Task.sleep(nanoseconds: 1_100_000_000)
        XCTAssertEqual(restartCount(sync), baseline)
        XCTAssertEqual(sync.state, .disabled)
    }
}
