import AppKit
import SwiftUI

/// User-selected UI language. `system` follows the first preferred language:
/// Chinese (any Chinese locale) resolves to Simplified Chinese, everything else to English.
enum AppLanguage: String, CaseIterable, Identifiable, Hashable, Codable {
    case system = "system"
    case simplifiedChinese = "zh-Hans"
    case english = "en"

    var id: String { rawValue }

    var resolved: ResolvedAppLanguage {
        switch self {
        case .simplifiedChinese: return .simplifiedChinese
        case .english: return .english
        case .system: return Self.systemResolved()
        }
    }

    static func systemResolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedAppLanguage {
        guard let first = preferredLanguages.first?.lowercased() else { return .english }
        return first.hasPrefix("zh") ? .simplifiedChinese : .english
    }

    /// Native language names are intentionally stable across both UI languages.
    var nativeTitle: String {
        switch self {
        case .system: return L10n.tr("跟随系统")
        case .simplifiedChinese: return "简体中文"
        case .english: return "English"
        }
    }
}

enum ResolvedAppLanguage: String, Hashable {
    case simplifiedChinese = "zh-Hans"
    case english = "en"
}

/// PolaClip's small, dependency-free localization runtime.
///
/// Chinese source strings remain the stable lookup keys so existing business logic and
/// persisted data keep their exact v1.0.0 behavior. English translations live in
/// `L10nEnglish.swift`; untranslated internal strings deliberately fall back to Chinese.
enum L10n {
    static let defaultsKey = "ui.appLanguage"

    /// Test-only override. Production code must never set this directly.
    static var overrideForTesting: AppLanguage?

    static var preferredLanguage: AppLanguage {
        if let overrideForTesting { return overrideForTesting }
        let raw = AppIdentity.defaults.string(forKey: defaultsKey) ?? AppLanguage.system.rawValue
        return AppLanguage(rawValue: raw) ?? .system
    }

    static var resolvedLanguage: ResolvedAppLanguage { preferredLanguage.resolved }
    static var isEnglish: Bool { resolvedLanguage == .english }

    /// Translates an exact Chinese UI string. Unknown keys are returned unchanged;
    /// this is intentional for non-user-facing identifiers, regex fragments and sample content.
    static func tr(_ chinese: String) -> String {
        guard isEnglish else { return chinese }
        if let exact = L10nEnglish.exact[chinese] { return exact }
        if let patterned = L10nEnglish.translateInterpolated(chinese) { return patterned }
        return chinese
    }

    /// Format helper for new or manually converted dynamic strings.
    /// The Chinese key is a printf-style template; the English table supplies the matching template.
    static func fmt(_ chineseTemplate: String, _ args: CVarArg...) -> String {
        let template = tr(chineseTemplate)
        var out = ""
        var argIndex = 0
        var i = template.startIndex
        while i < template.endIndex {
            if template[i] == "%", template.index(after: i) < template.endIndex {
                let n = template.index(after: i)
                if template[n] == "@" {
                    if argIndex < args.count { out += String(describing: args[argIndex]) }
                    argIndex += 1
                    i = template.index(after: n)
                    continue
                }
                if template[n] == "%" {
                    out.append("%")
                    i = template.index(after: n)
                    continue
                }
            }
            out.append(template[i])
            i = template.index(after: i)
        }
        return out
    }

    /// Display translation for canonical built-in pinboard group keys. The canonical
    /// keys themselves remain Chinese in storage and sync; only presentation uses this.
    static func pinGroup(_ canonical: String) -> String {
        guard isEnglish else { return canonical }
        switch canonical {
        case "常用": return "Pinned"
        case "密钥": return "Secrets"
        default: return canonical
        }
    }
}

/// Forces a SwiftUI root tree to rebuild when the language preference changes.
/// Apply only at window/root boundaries; ordinary child views already re-render with it.
private struct PolaLocalizedRootModifier: ViewModifier {
    @ObservedObject private var settings = PolaSettings.shared
    func body(content: Content) -> some View {
        content.id(settings.appLanguage)
    }
}

extension View {
    func polaLocalizedRoot() -> some View {
        modifier(PolaLocalizedRootModifier())
    }
}
