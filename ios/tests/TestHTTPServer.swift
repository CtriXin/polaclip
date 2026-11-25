import Darwin
import Foundation

/// A tiny blocking HTTP/1.1 server for the host tests: stands in for a
/// desktop LAN inbox (`/api/lan/hello`, `POST /api/clip`, §9.3–§9.5) or a
/// legacy hub that reports `protocol: 2` (§15.3).
final class TestHTTPServer: @unchecked Sendable {
    struct Request: Sendable { let method: String; let path: String; let query: String; let headers: [String: String]; let body: Data }
    typealias Handler = @Sendable (Request) -> (Int, Data)

    let port: Int
    private let fd: Int32
    private let handler: Handler
    private var running = true

    init?(bindAll: Bool, handler: @escaping Handler) {
        self.handler = handler
        let s = socket(AF_INET, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var yes: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = bindAll ? INADDR_ANY : inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let b = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, len) } }
        guard b == 0, listen(s, 16) == 0 else { close(s); return nil }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) } }
        fd = s
        port = Int(UInt16(bigEndian: addr.sin_port))
        let t = Thread { [self] in self.loop() }
        t.start()
    }

    func stop() { running = false; shutdown(fd, SHUT_RDWR); close(fd) }

    private func loop() {
        while running {
            let c = accept(fd, nil, nil)
            if c < 0 { if running { continue } else { return } }
            serve(c)
            close(c)
        }
    }

    private func serve(_ c: Int32) {
        var buf = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        var headerEnd: Range<Data.Index>?
        while headerEnd == nil {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            buf.append(contentsOf: chunk[0..<n])
            headerEnd = buf.range(of: Data("\r\n\r\n".utf8))
            if buf.count > 1 << 20 { return }
        }
        guard let he = headerEnd, let head = String(data: buf[..<he.lowerBound], encoding: .utf8) else { return }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2 else { return }
        var headers: [String: String] = [:]
        for l in lines { if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) } }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        var body = Data(buf[he.upperBound...])
        while body.count < length {
            let n = read(c, &chunk, chunk.count)
            if n <= 0 { return }
            body.append(contentsOf: chunk[0..<n])
        }
        let target = String(first[1])
        let parts = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let req = Request(method: String(first[0]), path: String(parts[0]), query: parts.count > 1 ? String(parts[1]) : "", headers: headers, body: body)
        let (status, out) = handler(req)
        let resp = "HTTP/1.1 \(status) X\r\nContent-Type: application/json\r\nContent-Length: \(out.count)\r\nConnection: close\r\n\r\n"
        var all = Data(resp.utf8)
        all.append(out)
        _ = all.withUnsafeBytes { write(c, $0.baseAddress, $0.count) }
    }

    /// First private IPv4 of this host (for a LAN inbox the iOS LAN rules accept), or nil.
    static func privateIPv4() -> String? {
        var ifap: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifap) == 0, let first = ifap else { return nil }
        defer { freeifaddrs(ifap) }
        var p: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = p {
            defer { p = cur.pointee.ifa_next }
            guard let sa = cur.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(sa, socklen_t(sa.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(cString: host)
            if ip.hasPrefix("192.168.") || ip.hasPrefix("10.") || (ip.hasPrefix("172.") && V3.lanHostOK(ip)) { return ip }
        }
        return nil
    }
}
