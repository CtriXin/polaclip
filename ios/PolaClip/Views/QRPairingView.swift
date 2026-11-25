import SwiftUI
import AVFoundation
import UIKit

struct QRPairingView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    @State private var code = ""
    @State private var status = "扫描 polaclip:// 二维码，或粘贴配对内容"
    @State private var pending: PendingPairing?
    /// Bumped to re-arm the scanner after a cancelled / failed confirmation.
    @State private var scanGeneration = 0
    @State private var revealed = false
    @State private var revealTask: Task<Void, Never>?
    @AppStorage(PolaClipSyncClient.syncSecretsKey, store: PolaClipSharedStore.defaults) private var syncSecrets = false

    var body: some View {
        Form {
            if let problem = sync.authProblem {
                Section { Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red) }
            }
            Section {
                QRScannerView(generation: scanGeneration) { raw in intake(raw) }
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            Section("手动配对") {
                TextEditor(text: $code).frame(minHeight: 90).font(.system(.footnote, design: .monospaced))
                Button("连接") { _ = intake(code) }
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            if sync.isPaired {
                Section("当前配对") {
                    Text(sync.hubCandidates.joined(separator: "\n")).font(.system(.caption, design: .monospaced))
                    Text(revealed ? sync.pairingCode : PolaClipSecurity.fullMask)
                        .font(.system(.caption2, design: .monospaced)).textSelection(.disabled)
                    HStack {
                        Button(revealed ? "隐藏" : "显示 \(Int(PolaClipSecurity.pairingRevealSeconds)) 秒") { revealed ? mask() : reveal() }
                        Spacer()
                        Button("复制配对码") {
                            status = sync.copyPairingCode() ? "已复制（仅本机，60 秒后自动清除）" : "尚未配对"
                        }
                    }
                    .buttonStyle(.borderless)
                    Text("配对码含 Token，仅发给自己的设备。").font(.caption2).foregroundStyle(.secondary)
                }
            }
            Section("隐私") {
                Toggle("同步密钥类内容（密码 / API Key / Token）", isOn: $syncSecrets)
                Text("关闭（默认）：识别为密钥的内容不会发送到其它设备，也不会进入键盘扩展。")
                    .font(.caption2).foregroundStyle(.secondary)
            }
            Section("支持格式") {
                Text("polaclip://pair?hub=…&token=…\npolaclip:// / clipsync:// + base64 JSON\nhttp(s)://host:port/#pair=<token>")
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("配对设备")
        .pairingConfirmation($pending, sync: sync) { ok, p in
            if ok { status = "已配对 \(p.hub)" } else { status = "已取消，未更改配对"; scanGeneration += 1 }
        }
        .onDisappear { mask() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in mask() }
    }

    /// @return true when `raw` was a pairing payload (the scanner then stops delivering frames).
    @discardableResult
    private func intake(_ raw: String) -> Bool {
        switch PairingIntake.evaluate(raw) {
        case .pending(let p):
            pending = p
            return true
        case .notice(let n):
            status = n
            return PolaClipPairing.isE2EEInvite(raw)
        }
    }

    private func reveal() {
        // No FLAG_SECURE on iOS: refuse to reveal while the screen is being recorded / mirrored.
        if Self.screenIsCaptured {
            status = "正在录屏或投屏，已拒绝显示配对码"
            return
        }
        revealed = true
        revealTask?.cancel()
        revealTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(PolaClipSecurity.pairingRevealSeconds))
            if !Task.isCancelled { revealed = false }
        }
    }

    private func mask() {
        revealTask?.cancel()
        revealed = false
    }

    private static var screenIsCaptured: Bool {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .contains { $0.traitCollection.sceneCaptureState == .active }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    /// Changing it re-arms a scanner that already delivered a code.
    let generation: Int
    /// Returns true when the code was accepted: the scanner then stops (no repeated pair() / start() per frame).
    let onCode: (String) -> Bool
    func makeUIViewController(context: Context) -> ScannerController {
        let c = ScannerController()
        c.onCode = onCode
        c.generation = generation
        return c
    }
    func updateUIViewController(_ c: ScannerController, context: Context) {
        c.onCode = onCode
        if c.generation != generation {
            c.generation = generation
            c.rearm()
        }
    }
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Bool)?
    var generation = 0
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?
    /// Set on the first accepted code; every later frame is ignored until `rearm()`.
    private var delivered = false
    private var lastRejected: String?

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .secondarySystemBackground
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else { return }
        session.addInput(input)
        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else { return }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        view.layer.addSublayer(layer)
        preview = layer
    }

    override func viewDidLayoutSubviews() { super.viewDidLayoutSubviews(); preview?.frame = view.bounds }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !delivered { startSession() }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopSession()
    }

    func rearm() {
        delivered = false
        lastRejected = nil
        if view.window != nil { startSession() }
    }

    private func startSession() {
        let s = session
        if !s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.startRunning() } }
    }

    private func stopSession() {
        let s = session
        if s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !delivered, let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue,
              value != lastRejected else { return }
        if onCode?(value) == true {
            delivered = true                   // first valid scan wins; stop the camera at once
            stopSession()
        } else {
            lastRejected = value               // do not re-report the same foreign QR every frame
        }
    }
}
