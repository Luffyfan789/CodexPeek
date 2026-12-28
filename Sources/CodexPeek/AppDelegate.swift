import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var controller: AppController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let demo = CommandLine.arguments.contains("--demo")
        let isolated = ProcessInfo.processInfo.environment["CODEXPEEK_TEST_ROOT"] != nil
        if demo, let index = CommandLine.arguments.firstIndex(of: "--demo-appearance"),
           index + 1 < CommandLine.arguments.count {
            switch CommandLine.arguments[index + 1] {
            case "light": NSApp.appearance = NSAppearance(named: .aqua)
            case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
            default: break
            }
        }
        if !demo && !isolated {
            if let id = Bundle.main.bundleIdentifier,
               let peer = NSRunningApplication.runningApplications(withBundleIdentifier: id)
                .first(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
                peer.activate(options: [])
                NSApp.terminate(nil)
                return
            }
        }
        if !demo {
            do {
                try AccountProfileStore.prepareSupportDirectory()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open private storage"
                alert.informativeText = "Check the permissions on the CodexPeek Community folder in Application Support. No accounts were loaded."
                alert.runModal()
                NSApp.terminate(nil)
                return
            }
        }
        let preferences = demo || isolated ? UserDefaults(suiteName: "CodexPeek.Fixture.\(UUID().uuidString)")! : .standard
        if isolated { preferences.register(defaults: ["didShowWelcome": true]) }
        let controller = AppController(accountStore: AccountProfileStore(), defaults: preferences, demo: demo)
        self.controller = controller
        controller.start()
    }
}
