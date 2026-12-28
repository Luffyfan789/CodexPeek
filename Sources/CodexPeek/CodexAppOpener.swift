import AppKit
import Foundation
import Security

struct CodexAppOpener: Sendable {
    private let executableLocator: CodexExecutableLocating

    init(executableLocator: CodexExecutableLocating = DefaultCodexExecutableLocator()) {
        self.executableLocator = executableLocator
    }

    /// Launch Services can locate both Codex.app and its renamed ChatGPT.app.
    /// Opening it must never change the desktop client's account or workspace.
    @MainActor
    func openCodex() async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.openai.codex") else {
            throw CodexUsageError.processFailed("Install the official ChatGPT desktop app to open Codex.")
        }
        let verified = await Task.detached(priority: .userInitiated) { Self.isOfficialDesktopApp(app) }.value
        guard verified else {
            throw CodexUsageError.processFailed("Could not verify the OpenAI desktop app signature.")
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        configuration.activates = true
        _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
    }

    static func isOfficialDesktopApp(_ url: URL) -> Bool {
        // OpenAI's published Apple Developer Team ID survives certificate rotation.
        let rule = #"anchor apple generic and identifier "com.openai.codex" and certificate leaf[subject.OU] = "2DC432GLL2""#
        let flags = SecCSFlags(rawValue: 0)
        var requirement: SecRequirement?
        var code: SecStaticCode?
        guard SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
              let requirement,
              SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess,
              let code else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    func launchLoginInTerminal(profile: AccountProfile) throws {
        if profile.kind == .managed {
            try AccountProfileStore.validateLoginHome(profile)
        }
        let command = try Self.loginCommand(profile: profile, executable: executableLocator.findExecutableURL())
        // Pass user-controlled paths as argv data, never as AppleScript source.
        let script = """
        on run argv
            set loginCommand to item 1 of argv
            tell application id "com.apple.Terminal"
                activate
                do script loginCommand
            end tell
        end run
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, command]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 15) == .timedOut {
            process.terminate()
            throw CodexUsageError.timedOut
        }
        guard process.terminationStatus == 0 else {
            throw CodexUsageError.processFailed("Allow Terminal automation in System Settings → Privacy & Security → Automation.")
        }
    }

    static func loginCommand(profile: AccountProfile, executable: URL) throws -> String {
        guard executable.isFileURL, DefaultCodexExecutableLocator.safeAbsolutePath(executable.path),
              DefaultCodexExecutableLocator.safeAbsolutePath(profile.homePath) else {
            throw CodexUsageError.invalidResponse("Sign-in requires absolute, single-line paths.")
        }
        var words = ["/usr/bin/env"]
        if profile.kind == .managed {
            for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "CHATGPT_ACCESS_TOKEN"] {
                words += ["-u", key]
            }
        }
        // Explicit CODEX_HOME must already exist. Let Codex bootstrap its normal
        // directory on the user's first sign-in, even if Terminal has a custom home.
        let standardHome = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        if profile.kind == .systemDefault, profile.homePath == standardHome.path {
            words += ["-u", "CODEX_HOME"]
        } else {
            words.append("CODEX_HOME=\(profile.homePath)")
        }
        words.append(executable.path)
        words += profile.codexConfigurationArguments + ["login"]
        return words.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
    }
}
