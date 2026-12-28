import Foundation

/// Resolve the CLI without invoking a shell or evaluating shell startup files.
struct DefaultCodexExecutableLocator: CodexExecutableLocating {
    private let environment: [String: String]
    private let home: URL

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) {
        self.environment = environment
        self.home = home
    }

    func findExecutableURL() throws -> URL {
        if let explicit = environment["CODEX_CLI_PATH"], !explicit.isEmpty {
            let path = explicit.hasPrefix("~/") ? home.appendingPathComponent(String(explicit.dropFirst(2))).path : explicit
            guard Self.safeAbsolutePath(path), isExecutable(at: path) else {
                throw CodexUsageError.codexExecutableNotFound
            }
            return URL(fileURLWithPath: path)
        }

        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            + [".local/bin", "Library/pnpm", ".local/share/pnpm", ".cargo/bin", ".bun/bin",
               "bin", ".volta/bin", ".npm-global/bin", ".local/share/mise/shims", ".asdf/shims"]
                .map { home.appendingPathComponent($0).path }
        var seen = Set<String>()
        for directory in directories where Self.safeAbsolutePath(directory) && seen.insert(directory).inserted {
            let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent("codex")
            if isExecutable(at: candidate.path) { return candidate }
        }

        // Finder may not inherit nvm's PATH. Prefer the newest installed version.
        let root = home.appendingPathComponent(".nvm/versions/node", isDirectory: true)
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for version in versions.sorted(by: { $0.compare($1, options: .numeric) == .orderedDescending }) {
            let candidate = root.appendingPathComponent(version).appendingPathComponent("bin/codex")
            if Self.safeAbsolutePath(candidate.path), isExecutable(at: candidate.path) { return candidate }
        }
        throw CodexUsageError.codexExecutableNotFound
    }

    static func safeAbsolutePath(_ path: String) -> Bool {
        let components = path.split(separator: "/")
        return path.hasPrefix("/") && !components.isEmpty
            && !components.contains(".") && !components.contains("..")
            && path.rangeOfCharacter(from: CharacterSet.controlCharacters.union(.newlines)) == nil
    }

    private func isExecutable(at path: String) -> Bool {
        // Homebrew and npm commonly use symlinks. Verify the target is a regular executable.
        guard FileManager.default.isExecutableFile(atPath: path) else { return false }
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
