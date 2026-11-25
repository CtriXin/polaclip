import Foundation

// Minimal assertion harness for the host-side (macOS swiftc) iOS Shared tests.

final class Suite {
    let name: String
    private(set) var passed = 0
    private(set) var failed = 0
    private(set) var skipped = 0

    init(_ name: String) { self.name = name; print("== \(name)") }

    @discardableResult
    func check(_ ok: Bool, _ label: @autoclosure () -> String) -> Bool {
        if ok { passed += 1 } else { failed += 1; print("FAIL  [\(name)] \(label())") }
        return ok
    }

    func eq<T: Equatable>(_ got: T, _ want: T, _ label: @autoclosure () -> String) {
        if got == want { passed += 1 } else { failed += 1; print("FAIL  [\(name)] \(label()): got \(got) want \(want)") }
    }

    func skip(_ why: String) { skipped += 1; print("SKIP  [\(name)] \(why)") }

    func summary() -> String { "\(name): \(passed) passed, \(failed) failed" + (skipped > 0 ? ", \(skipped) skipped" : "") }
}

struct TestTimeout: Error, CustomStringConvertible { let what: String; var description: String { "timed out: \(what)" } }

/// Polls `cond` on the main actor until true or the deadline passes.
@MainActor
func until(_ what: String, timeout: TimeInterval = 15, _ cond: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !cond() {
        if Date() > deadline { throw TestTimeout(what: what) }
        try await Task.sleep(nanoseconds: 50_000_000)
    }
}

func bytes(_ start: UInt8, _ count: Int) -> Data { Data((0..<count).map { start &+ UInt8($0) }) }
func hx(_ s: String) -> Data { V3.hexDecode(s)! }
