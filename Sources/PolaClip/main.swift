import AppKit

MainActor.assumeIsolated {
    let app = NSApplication.shared
    // `--demo`: the hero-video stage, isolated from the installed app (DemoMode).
    if DemoMode.isActive { DemoMode.bootstrap(app) }
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    withExtendedLifetime(delegate) { app.run() }
}
