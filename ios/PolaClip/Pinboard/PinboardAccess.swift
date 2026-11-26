import Combine
import LocalAuthentication
import UIKit
import UniformTypeIdentifiers

// PolaClip iOS 常驻库 — the device side of 一键复制: Face ID / Touch ID / passcode, the pasteboard, haptics.
// MAIN APP TARGET ONLY. The decision logic itself is `PinboardAuthGate` (PinboardPolicy.swift, unit-tested).

extension UTType {
    /// `.pcvault` — declared in the main app's Info.plist (`UTExportedTypeDeclarations`, see project.yml).
    static let pcvault = UTType(exportedAs: "io.github.ctrixin.polaclip.pcvault")
}

@MainActor
final class PinboardAccess: ObservableObject {
    enum AuthResult: Equatable {
        case authorized
        /// The device has no passcode, so nothing could be verified; the action went ahead.
        case unprotected
        case denied

        var allowsAction: Bool { self != .denied }
    }

    /// 每次验证 / 5 分钟内免验证（默认）/ 免验证 — kept in the app's own defaults, not the App Group.
    @Published var mode: PinboardAuthMode {
        didSet {
            guard mode != oldValue else { return }
            prefs.set(mode.rawValue, forKey: PinboardAuthMode.prefKey)
            gate.mode = mode
            gate.invalidate()   // changing the rule never inherits an old grace window
        }
    }

    private var gate: PinboardAuthGate
    private var copyGuard = PinboardCopyGuard()
    private let prefs: UserDefaults

    init(prefs: UserDefaults = .standard) {
        self.prefs = prefs
        let saved = PinboardAuthMode(rawValue: prefs.string(forKey: PinboardAuthMode.prefKey) ?? "") ?? .default
        mode = saved
        gate = PinboardAuthGate(mode: saved)
    }

    // MARK: Authentication

    var capability: PinboardAuthCapability {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) { return .biometrics }
        if context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) { return .passcodeOnly }
        return .none
    }

    /// "Face ID" / "Touch ID" / "锁屏密码" / "无" for the settings hint.
    var methodName: String {
        let context = LAContext()
        var error: NSError?
        if context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error) {
            switch context.biometryType {
            case .faceID: return "Face ID"
            case .touchID: return "Touch ID"
            case .opticID: return "Optic ID"
            default: return "生物识别"
            }
        }
        return context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) ? "锁屏密码" : "无"
    }

    /// Runs the gate. `fresh` ignores the grace window (显影 puts plaintext on screen, so it always re-verifies).
    func authorize(reason: String, fresh: Bool = false) async -> AuthResult {
        switch gate.decision(now: Date(), capability: capability, fresh: fresh) {
        case .allow:
            return .authorized
        case .allowUnprotected:
            return .unprotected
        case .authenticate:
            let context = LAContext()
            context.localizedCancelTitle = "取消"
            let result = await withCheckedContinuation { (done: CheckedContinuation<AuthResult, Never>) in
                // Biometrics first, falling back to the device passcode (also covers a biometry lockout).
                context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, error in
                    if success { done.resume(returning: .authorized) }
                    else if (error as? LAError)?.code == .passcodeNotSet { done.resume(returning: .unprotected) }
                    else { done.resume(returning: .denied) }
                }
            }
            if result == .authorized { gate.recordSuccess(now: Date()) }
            return result
        }
    }

    // MARK: Pasteboard

    /// 一键复制 for a secret: local-only (never Universal Clipboard), gone after 60 s, and remembered (by hash)
    /// so 「发送剪贴板」 refuses to echo it to other devices. The value is never shown on screen.
    func copyConcealed(_ text: String) {
        PolaClipSyncClient.writePasteboard(text: text, expiresAfter: PinboardCopy.concealedTTL)
        noteConcealedCopy(text)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Ordinary (non-secret) entry: local-only, no expiry.
    func copyPlain(_ text: String) {
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// Marks `text` as a concealed copy made elsewhere (a masked feed card) so it is not echoed either.
    func noteConcealedCopy(_ text: String) {
        copyGuard.remember(text, now: Date(), ttl: PinboardCopy.concealedTTL)
    }

    /// True while the pasteboard still holds what 一键复制 put there.
    func isConcealedEcho(_ text: String?) -> Bool {
        copyGuard.isConcealedEcho(text, now: Date())
    }

    /// Authenticates per the user's setting, then copies. Returns nil when the user cancelled.
    func copySecret(_ text: String, title: String) async -> AuthResult {
        let result = await authorize(reason: "复制「\(title)」")
        if result != .denied { copyConcealed(text) }
        return result
    }
}

extension PinboardStore {
    /// The app's pinboard: the encrypted vault in the main app's sandbox, or an in-memory demo board when the
    /// DEBUG Simulator is launched with `-polaclip-demo` (so screenshots never touch a real vault).
    static func makeForApp() -> PinboardStore {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-polaclip-demo") {
            let demo = PinboardStore(vault: nil)
            demo.loadDebugDemo()
            return demo
        }
        if ProcessInfo.processInfo.arguments.contains("-polaclip-pinboard-seed") {
            let seeded = PinboardStore(vault: PinboardVault())
            seeded.loadDebugDemo()
            return seeded
        }
        #endif
        return PinboardStore(vault: PinboardVault())
    }
}
