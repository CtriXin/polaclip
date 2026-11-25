import SwiftUI
import AVFoundation

struct QRPairingView: View {
    @EnvironmentObject private var sync: PolaClipSyncClient
    @State private var code = ""
    @State private var status = "扫描 polaclip:// 二维码，或粘贴配对内容"

    var body: some View {
        Form {
            Section {
                QRScannerView { raw in apply(raw) }
                    .frame(height: 260)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
            }
            Section("手动配对") {
                TextEditor(text: $code).frame(minHeight: 90).font(.system(.footnote, design: .monospaced))
                Button("连接") { apply(code) }
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
            Section("支持格式") {
                Text("polaclip://pair?hub=…&token=…\npolaclip:// / clipsync:// + base64 JSON\nhttp(s)://host:port/#pair=<token>")
                    .font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("配对设备")
    }

    private func apply(_ raw: String) {
        if let p = PolaClipPairing.parse(raw), sync.pair(from: raw) { status = "已配对 \(p.hub)"; sync.start() }
        else { status = "无法识别配对内容" }
    }
}

struct QRScannerView: UIViewControllerRepresentable {
    let onCode: (String) -> Void
    func makeUIViewController(context: Context) -> ScannerController { let c = ScannerController(); c.onCode = onCode; return c }
    func updateUIViewController(_ uiViewController: ScannerController, context: Context) {}
}

final class ScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private var preview: AVCaptureVideoPreviewLayer?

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
        let s = session
        if !s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.startRunning() } }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        let s = session
        if s.isRunning { DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() } }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let value = (metadataObjects.first as? AVMetadataMachineReadableCodeObject)?.stringValue else { return }
        onCode?(value)
    }
}
