import Foundation

/// Foundation-only list promotion used by the main app and host-side tests.
/// The keyboard extension can compile this file without importing sync code.
enum PolaClipDedup {
    static func normalizedText(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func promote<T>(
        _ item: T,
        in items: inout [T],
        hash: String,
        hashOf: (T) -> String?,
        limit: Int
    ) {
        items.removeAll { hashOf($0) == hash }
        items.insert(item, at: 0)
        if items.count > limit {
            items = Array(items.prefix(limit))
        }
    }
}
