import AppKit
import CryptoKit
import Darwin
import SwiftUI
import XCTest
@testable import PolaClip

final class AppUpdaterVisualHighlightsTests: XCTestCase {

    func testReleaseNoteEntryDecodesWithAndWithoutHighlights() throws {
        let json = """
        {
          "schema": 1,
          "releases": [
            {
              "version": "1.0.0",
              "build": 48,
              "date": "2026-12-02",
              "features": ["暗房标注器新增指针工具与悬浮样式面板"],
              "improvements": ["4 款画廊相纸文字卡去灰雾并提升对比度"],
              "fixes": ["修复 OCR 框选点击命中错位"],
              "highlights": [
                {
                  "title": "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底",
                  "caption": "顶部主栏大幅留白并保留 Shift 直线引导，颜色、字号与线宽收入悬浮子面板，落笔即收。",
                  "imageUrl": "https://polaclip.evilsngx.ccwu.cc/downloads/releases/b48/annotator-popover.png",
                  "badge": "新体验"
                }
              ]
            },
            {
              "version": "1.0.0",
              "build": 47,
              "date": "2026-12-02",
              "features": ["4 款画廊相纸风格自由切换"]
            }
          ]
        }
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        XCTAssertEqual(manifest.releases.count, 2)
        XCTAssertEqual(manifest.releases[0].highlights.count, 1)
        XCTAssertEqual(manifest.releases[0].highlights[0].badge, "新体验")
        XCTAssertEqual(manifest.releases[0].highlights[0].title, "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底")
        // Legacy release entries without highlights decode cleanly to empty array
        XCTAssertTrue(manifest.releases[1].highlights.isEmpty)
    }

    @MainActor
    func testVisualReleaseNotesViewRendersCrispPreviewCards() throws {
        let rawDir = "/Users/xin/auto-skills/polaclip/media-kit/raw-ui"
        let img1 = URL(fileURLWithPath: "\(rawDir)/raw-annotator-popover-text.png").absoluteString
        let img2 = URL(fileURLWithPath: "\(rawDir)/raw-photo-pocket-text-4styles.png").absoluteString

        let entry = ReleaseNoteEntry(
            version: "1.0.0",
            build: 48,
            date: "2026-12-02",
            features: [
                "图片便利贴支持原地 OCR 识字与分词炸词，无需返回顶栏暗盒",
                "暗房标注器新增指针工具（V），支持拖拽移动、右下角无级缩放、双击重编辑"
            ],
            improvements: [
                "4 款画廊相纸文字卡去显影灰雾，纯白与柔彩纸面通透清晰"
            ],
            fixes: [
                "修复 OCR 框选浮层点击上方文字块错位高亮底部的问题"
            ],
            highlights: [
                ReleaseHighlight(
                    title: "暗房标注器：悬浮样式条 + 指针缩放 + 仅文字无底",
                    caption: "顶部主栏大幅留白并常驻保留 Shift 直线引导；颜色、字号（A- / A+）与仅文字/胶囊底收入悬浮子面板，落笔即自动收起。",
                    imageUrl: img1,
                    badge: "新体验"
                ),
                ReleaseHighlight(
                    title: "4 款画廊相纸文字卡：通透无灰雾、高对比墨水",
                    caption: "徕卡白、暗房黑、复古拍立得与柔彩相纸同步联动，正文与来源标头清晰锐利。",
                    imageUrl: img2,
                    badge: "视觉升级"
                )
            ]
        )

        let view = VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                BrandMark().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("更新到 v1.0.0")
                            .font(.system(size: 16, weight: .bold))
                        Text("Build 48")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(Paper.vermilion)
                            .padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(Capsule().fill(Paper.vermilion.opacity(0.12)))
                    }
                    Text("自 v1.0.0 (Build 47) 以来的更新内容")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            Divider()
            ReleaseNotesListView(releases: [entry]).releaseBodyContent
        }
        .frame(width: 580)
        .background(Color(NSColor.windowBackgroundColor))

        let renderer = ImageRenderer(content: view)
        renderer.scale = 2.0
        renderer.proposedSize = ProposedViewSize(width: 580, height: nil)
        let cg = try XCTUnwrap(renderer.cgImage)
        XCTAssertGreaterThan(cg.width, 1000)

        if let outDir = ProcessInfo.processInfo.environment["POLACLIP_EXPORT_ANNOTATOR_UI"] {
            let dirURL = URL(fileURLWithPath: outDir, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            if let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
                try png.write(to: dirURL.appendingPathComponent("whats_new_visual_preview.png"))
            }
        }
    }

    @MainActor
    func testAutoDownloadUpdatesDefaultsToOnAndPersists() {
        let suiteName = "polaclip.test.autodl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let s1 = PolaSettings(defaults: defaults)
        XCTAssertTrue(s1.autoDownloadUpdates, "自动静默下载更新开关必须默认开启")
        s1.autoDownloadUpdates = false

        let s2 = PolaSettings(defaults: defaults)
        XCTAssertFalse(s2.autoDownloadUpdates, "关闭自动静默下载更新应正确持久化")
    }

    func testResumableFileDownloaderHandlesTCPDropWithRange206AndCacheReuse() async throws {
        // Build deterministic 128 KB payload + SHA-256
        let totalSize = 128 * 1024
        let cutAt = 48 * 1024
        var payload = Data(count: totalSize)
        payload.withUnsafeMutableBytes { raw in
            let p = raw.bindMemory(to: UInt8.self)
            for i in 0..<totalSize { p[i] = UInt8((i * 31 + 17) & 0xFF) }
        }
        let expectedSha = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        // Minimal local POSIX TCP server on ephemeral loopback port
        let listenFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listenFD, 0)
        var yes: Int32 = 1
        setsockopt(listenFD, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listenFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bindRC, 0)
        XCTAssertEqual(Darwin.listen(listenFD, 8), 0)

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(listenFD, $0, &boundLen)
            }
        }
        let port = Int(UInt16(bigEndian: boundAddr.sin_port))
        XCTAssertGreaterThan(port, 0)

        final class ServerState: @unchecked Sendable {
            let lock = NSLock()
            var seenRanges: [String] = []
            var requestCount: Int = 0
            func record(range: String) -> Int {
                lock.lock()
                defer { lock.unlock() }
                requestCount += 1
                seenRanges.append(range)
                return requestCount
            }
        }
        let srvState = ServerState()

        let serverQueue = DispatchQueue(label: "polaclip.test.range-server")
        serverQueue.async {
            for _ in 0..<2 {
                let clientFD = Darwin.accept(listenFD, nil, nil)
                if clientFD < 0 { break }
                var reqBuf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(clientFD, &reqBuf, reqBuf.count)
                let reqStr = n > 0 ? String(decoding: reqBuf[0..<n], as: UTF8.self) : ""
                var rangeHeader = ""
                for line in reqStr.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("range:") {
                        rangeHeader = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
                    }
                }
                let seq = srvState.record(range: rangeHeader)
                func sendAll(_ data: Data) {
                    data.withUnsafeBytes { raw in
                        guard let base = raw.baseAddress else { return }
                        var offset = 0
                        while offset < data.count {
                            let w = Darwin.write(clientFD, base.advanced(by: offset), data.count - offset)
                            if w <= 0 { break }
                            offset += w
                        }
                    }
                }
                if seq == 1 {
                    // Simulate realistic mid-stream TCP drop after client receives & flushes first 48 KB
                    let header = "HTTP/1.1 200 OK\r\nContent-Length: \(totalSize)\r\nAccept-Ranges: bytes\r\nConnection: close\r\n\r\n"
                    sendAll(Data(header.utf8))
                    sendAll(payload.prefix(cutAt))
                    usleep(120_000)
                    Darwin.close(clientFD)
                } else {
                    // Parse requested byte offset and serve 206 Partial Content
                    let startOffset: Int = {
                        let clean = rangeHeader.lowercased()
                            .replacingOccurrences(of: "bytes=", with: "")
                            .split(separator: "-").first.flatMap { Int($0) }
                        return clean ?? 0
                    }()
                    let remaining = payload.subdata(in: startOffset..<totalSize)
                    let header = "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes \(startOffset)-\(totalSize - 1)/\(totalSize)\r\nContent-Length: \(remaining.count)\r\nConnection: close\r\n\r\n"
                    sendAll(Data(header.utf8))
                    sendAll(remaining)
                    Darwin.close(clientFD)
                }
            }
            Darwin.close(listenFD)
        }

        let cacheDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("polaclip-resume-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let url = URL(string: "http://127.0.0.1:\(port)/PolaClip-test.dmg")!
        let first = try await ResumableFileDownloader.downloadWithResume(
            url: url,
            cacheDir: cacheDir,
            fileName: "PolaClip-test.dmg",
            expectedSha256: expectedSha,
            expectedTotalBytes: Int64(totalSize),
            maxAttempts: 4,
            stallTimeoutSeconds: 5,
            retryDelayBaseSeconds: 0.05
        )
        XCTAssertEqual(first.attempts, 2, "Must recover from first mid-stream drop on attempt 2")
        XCTAssertFalse(first.resumedFromCache)
        XCTAssertEqual(first.resumedFromPartBytes, Int64(cutAt))
        XCTAssertEqual(first.totalBytes, Int64(totalSize))
        XCTAssertEqual(first.actualSha256, expectedSha)
        XCTAssertEqual(srvState.seenRanges.count, 2)
        XCTAssertEqual(srvState.seenRanges[0], "")
        XCTAssertEqual(srvState.seenRanges[1], "bytes=\(cutAt)-")
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheDir.appendingPathComponent("PolaClip-test.dmg.part").path))

        // Second call against same cache dir must hit verified cache with 0 HTTP requests
        let second = try await ResumableFileDownloader.downloadWithResume(
            url: url,
            cacheDir: cacheDir,
            fileName: "PolaClip-test.dmg",
            expectedSha256: expectedSha,
            expectedTotalBytes: Int64(totalSize),
            maxAttempts: 2,
            stallTimeoutSeconds: 5,
            retryDelayBaseSeconds: 0.05
        )
        XCTAssertTrue(second.resumedFromCache)
        XCTAssertEqual(second.attempts, 0)
        XCTAssertEqual(second.actualSha256, expectedSha)
        XCTAssertEqual(srvState.requestCount, 2, "Verified cache hit must make 0 additional HTTP requests")
    }
}
