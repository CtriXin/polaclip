import Foundation

// Host-side (macOS swiftc) tests for the iOS Shared Protocol v3 code.
// Usage: shared-logic-tests <spec/v3/vectors.json> <android/tests/pairing_vectors.tsv> <polaclip-relay binary> <ios dir>
// Run via ios/tests/run-tests.sh.

@MainActor
func runAll() async -> Int32 {
    let args = CommandLine.arguments
    guard args.count >= 3 else { print("usage: \(args[0]) vectors.json pairing_vectors.tsv [relay]"); return 2 }
    var suites: [Suite] = []

    do {
        var v = try V3VectorsTests(vectorsPath: args[1])
        let s = v.run()
        suites.append(s)
        print("Gate 1 — V3VectorsTests: \(v.vectorsPassed)/87 vectors, \(v.negativePassed)/20 negative tamper tests")
    } catch {
        print("FAIL  cannot load \(args[1]): \(error)")
        return 1
    }
    suites.append(Build10Tests().run())
    suites.append(SharedLogicTests(legacyVectorsPath: args[2]).run())

    // Main-app 常驻库 Vault v2 + the keyboard isolation guard (needs the ios/ source tree to inspect).
    guard args.count >= 5 else { print("FAIL  PinboardTests need the ios/ directory (5th argument)"); return 1 }
    suites.append(PinboardTests(iosRoot: args[4]).run())
    suites.append(PinSyncVectorsTests(path: args[4] + "/../spec/pin-sync-vectors.json").run())

    suites.append(await Track3Tests(iosRoot: args[4]).run())

    if args.count >= 4 {
        let interop = await V3RelayInteropTests(relayBinary: args[3]).run()
        suites.append(interop)
    } else {
        print("FAIL  Gate 2 needs the polaclip-relay binary")
        return 1
    }

    var failed = 0, passed = 0
    for s in suites { print(s.summary()); failed += s.failed; passed += s.passed }
    print(failed == 0 ? "ALL PASS (\(passed) checks)" : "\(failed) FAILED of \(passed + failed) checks")
    return failed == 0 ? 0 : 1
}

let rc = await runAll()
exit(rc)
