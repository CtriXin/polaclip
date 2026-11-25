import Foundation

/// Pairing payload shared with macOS / Windows / Android.
/// Accepted formats (all produce the same `hub` + `token`):
///   - `polaclip://pair?hub=<url>&token=<token>`
///   - `polaclip://<base64 JSON {"hub","token"}>` and `polaclip://pair?data=<base64 JSON>`
///   - `clipsync://<base64 JSON>` (Clipline-era)
///   - `http(s)://host:port/#pair=<token>` (hub mini web page) and legacy `?pair=<token>`
///   - raw JSON `{"hub":"…","token":"…"}`
///   - a bare hub URL plus the token after whitespace / on the next line
/// `polaclip://e2ee?…` relay invites are recognised (`isE2EEInvite`) but are not a hub pairing: `parse` returns nil.
/// The canonical vectors in `android/tests/pairing_vectors.tsv` are checked by `ios/tests/run-tests.sh`.
struct PolaClipPairing: Codable, Equatable {
    let hub: String
    let token: String

    /// Hub URLs to try in order (a pairing code may carry several, comma-separated).
    var hubCandidates: [String] { hub.split(separator: ",").map { String($0) } }

    private static let stripSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'<>`"))

    /// `polaclip://e2ee?relay=…&room=…&auth=…&key=…` — needs an E2EE-capable client; never applied as a hub pairing.
    static func isE2EEInvite(_ raw: String?) -> Bool {
        guard let raw else { return false }
        let s = raw.trimmingCharacters(in: stripSet).lowercased()
        return s.hasPrefix("polaclip://e2ee?") || s.hasPrefix("polaclip://e2ee/?") || s == "polaclip://e2ee"
    }

    static func parse(_ raw: String?) -> PolaClipPairing? {
        guard let raw else { return nil }
        let s = raw.trimmingCharacters(in: stripSet)
        guard !s.isEmpty, s.count <= 4096, !isE2EEInvite(s) else { return nil }
        let lower = s.lowercased()

        if s.hasPrefix("{") { return decodeJSON(Data(s.utf8)) }

        // "http://host:8765 TOKEN" / two lines: a bare hub URL plus its token.
        let parts = s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "\r" }).map(String.init)
        if parts.count == 2, parts[0].lowercased().hasPrefix("http://") || parts[0].lowercased().hasPrefix("https://") {
            return make(hub: parts[0], token: parts[1])
        }
        guard parts.count == 1 else { return nil }

        for scheme in ["polaclip://", "clipsync://"] where lower.hasPrefix(scheme) {
            let rest = String(s.dropFirst(scheme.count))
            if rest.lowercased().hasPrefix("pair?") || rest.lowercased().hasPrefix("pair/?") {
                let query = String(rest.drop(while: { $0 != "?" }).dropFirst())
                let items = URLComponents(string: "x://x?\(query)")?.queryItems ?? []
                if let hub = items.first(where: { $0.name == "hub" })?.value,
                   let tok = items.first(where: { $0.name == "token" })?.value {
                    return make(hub: hub, token: tok)
                }
                if let b64 = items.first(where: { $0.name == "data" })?.value, let data = decodeBase64(b64) {
                    return decodeJSON(data)
                }
                return nil
            }
            guard let data = decodeBase64(rest) else { return nil }
            return decodeJSON(data)
        }

        if let comps = URLComponents(string: s), let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https",
           let host = comps.host, !host.isEmpty {
            var token: String?
            if let frag = comps.fragment, !frag.isEmpty {
                token = URLComponents(string: "x://x?\(frag)")?.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            if (token ?? "").isEmpty {
                token = comps.queryItems?.first(where: { $0.name == "pair" })?.value
            }
            guard let token else { return nil }
            let port = comps.port.map { ":\($0)" } ?? ""
            let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let hub = "\(scheme)://\(host)\(port)" + (path.isEmpty ? "" : "/\(path)")
            return make(hub: hub, token: token)
        }
        return nil
    }

    /// `nil` unless every hub is plain http(s) without credentials and the token has no whitespace.
    static func make(hub: String, token: String) -> PolaClipPairing? {
        let tok = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !tok.isEmpty, tok.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else { return nil }
        let hubs = hub.split(separator: ",").compactMap { normalizeHub(String($0)) }
        guard !hubs.isEmpty, hubs.count == hub.split(separator: ",").count else { return nil }
        return PolaClipPairing(hub: hubs.joined(separator: ","), token: tok)
    }

    static func normalizeHub(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
        return s
    }

    private static func decodeJSON(_ data: Data) -> PolaClipPairing? {
        guard let p = try? JSONDecoder().decode(PolaClipPairing.self, from: data) else { return nil }
        return make(hub: p.hub, token: p.token)
    }

    private static func decodeBase64(_ s: String) -> Data? {
        var b = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)
    }
}
