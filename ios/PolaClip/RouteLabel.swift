import Foundation

/// 「传输路径」 copy for the current-group card, split by direction (mirrors Android).
///
/// A phone never opens a listening port, so inbound traffic always arrives over the channel the phone itself
/// dialled (the encrypted relay, or the owner's host for a LAN-only group), while outbound traffic goes
/// straight to every peer that currently answers on the local network and through the relay for the rest.
/// Showing one "current route" for both directions made the card contradict the ⚡ rows under it.
enum PolaClipRouteLabel {
    static let title = "传输路径"

    /// - Parameters:
    ///   - lanReachable: peers with a local-network address right now.
    ///   - hasRelay: the group has a relay (false = LAN-only group).
    ///   - relayAvailable: the relay is reachable (not 「跨网络暂不可用」, not closed).
    static func send(lanReachable: Int, hasRelay: Bool, relayAvailable: Bool) -> String {
        let n = max(lanReachable, 0)
        if !hasRelay {
            return n > 0 ? "发送：⚡ 局域网直连（\(n) 台可达）· 其余经主机局域网通道"
                         : "发送：⚡ 主机局域网通道（暂无可直连设备）"
        }
        if n > 0 {
            return relayAvailable ? "发送：⚡ 局域网直连（\(n) 台可达）· 其余经 ☁️ 加密中继"
                                  : "发送：⚡ 局域网直连（\(n) 台可达）· 其余暂不可达（☁️ 中继不可用）"
        }
        return relayAvailable ? "发送：☁️ 加密中继（暂无局域网可直连设备）"
                              : "发送：暂不可达（☁️ 中继不可用，且无局域网可直连设备）"
    }

    static func receive(hasRelay: Bool, relayAvailable: Bool) -> String {
        if !hasRelay { return "接收：⚡ 主机局域网通道（手机不开放监听端口，全程端到端加密）" }
        return relayAvailable ? "接收：☁️ 加密中继（手机不开放监听端口，全程端到端加密）"
                              : "接收：☁️ 加密中继暂不可用（手机不开放监听端口，恢复后继续接收）"
    }
}
