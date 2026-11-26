import AppIntents

struct SendClipboardToPolaClipIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let title: LocalizedStringResource = "Send Text to PolaClip"
    static let description = IntentDescription("Send text to your PolaClip device drawer.")
    @Parameter(title: "Text") var text: String

    @MainActor
    func perform() async throws -> some IntentResult {
        try await PolaClipSyncClient().send(text: text)
        return .result()
    }
}

struct FetchLatestFromMacIntent: AppIntent {
    static var authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    static let title: LocalizedStringResource = "Fetch Latest from PolaClip"
    static let description = IntentDescription("Return the latest text card received from your other devices.")

    func perform() async throws -> some ReturnsValue<String> {
        .result(value: PolaClipSharedStore.recent().first?.text ?? "No recent text")
    }
}

struct PolaClipShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: FetchLatestFromMacIntent(), phrases: ["Fetch latest from \(.applicationName)"],
                    shortTitle: "Latest card", systemImageName: "photo.on.rectangle")
    }
}
