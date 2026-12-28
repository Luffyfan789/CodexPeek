import Foundation
import Testing
@testable import CodexPeek

@Suite("Account storage and Codex launch")
struct ProfileTests {
    private struct Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        var state: URL { root.appendingPathComponent("accounts.json") }
        var profiles: URL { root.appendingPathComponent("Profiles", isDirectory: true) }
        var store: AccountProfileStore {
            AccountProfileStore(stateURL: state, managedProfilesRootURL: profiles)
        }

        init() throws {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }

        func mode(_ url: URL) throws -> Int {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            let number = try #require(attributes[.posixPermissions] as? NSNumber)
            return number.intValue
        }
    }

    @Test func isolatedSupportAndAbsoluteDefaultHome() {
        let support = AccountProfileStore.baseSupportURL()
        #expect(support.lastPathComponent == "CodexPeek Community")
        #expect(support == AccountProfileStore.baseSupportURL())
        let fixture = support.deletingLastPathComponent()
        #expect(AccountProfileStore.defaultProfile().homeURL.path == fixture.appendingPathComponent(".codex").path)
        let home = URL(fileURLWithPath: "/FixtureHome", isDirectory: true)
        for bad in ["", "/", "//", "/.", ".", "../other", "~/relative", "/tmp/../elsewhere", "/tmp/bad\nname"] {
            let result = AccountProfileStore.codexHome(environment: ["CODEX_HOME": bad], homeDirectory: home)
            #expect(result.path == home.appendingPathComponent(".codex").path)
        }
        let custom = AccountProfileStore.codexHome(environment: ["CODEX_HOME": "/Volumes/Work Tools/Codex"],
                                                   homeDirectory: home)
        #expect(custom.path == "/Volumes/Work Tools/Codex")
    }

    @Test func normalizeIDsAndIgnoreUntrustedHomePaths() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let id = UUID().uuidString.lowercased()
        let profiles = [id, id.uppercased(), "default", "", "malformed", "../outside", "a/b"].map {
            AccountProfile(id: $0, name: nil, homePath: "/tmp/untrusted", kind: .managed)
        } + [
            AccountProfile(id: "default", homePath: "/tmp/untrusted", kind: .systemDefault),
            AccountProfile(id: "default", homePath: "/tmp/untrusted", kind: .systemDefault)
        ]
        let malicious = AccountProfilesState(profiles: profiles, activeProfileID: id.uppercased())
        try JSONEncoder().encode(malicious).write(to: fixture.state)
        let result = try fixture.store.loadState()
        #expect(result.profiles.map(\.id) == ["default", id])
        #expect(result.profiles.first == AccountProfileStore.defaultProfile())
        #expect(result.activeProfile()?.homeURL.path == fixture.profiles.appendingPathComponent(id).path)
        #expect(try fixture.store.loadState() == result)
        #expect(throws: CodexUsageError.self) { try fixture.store.deleteManagedProfile(id: "default") }
        #expect(throws: CodexUsageError.self) { try fixture.store.setActiveProfileID("../outside") }
    }

    @Test func privatePermissionsAndProfileRemoval() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let store = fixture.store
        let loaded = try store.createManagedProfile(activate: true)
        let profile = try #require(loaded.activeProfile())
        #expect(profile.kind == .managed)
        #expect(profile.codexConfigurationArguments == ["-c", #"cli_auth_credentials_store="file""#])
        #expect(AccountProfileStore.defaultProfile().codexConfigurationArguments.isEmpty)
        try Data("fixture".utf8).write(to: profile.authURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: profile.authURL.path)
        _ = try store.loadState()
        for directory in [fixture.root, fixture.profiles, profile.homeURL] {
            #expect(try fixture.mode(directory) == 0o700)
        }
        for file in [fixture.state, profile.authURL] {
            #expect(try fixture.mode(file) == 0o600)
        }
        let remaining = try store.deleteManagedProfile(id: profile.id)
        #expect(remaining.activeProfileID == "default")
        #expect(!FileManager.default.fileExists(atPath: profile.homePath))
    }

    @Test(arguments: ["accounts.json", "Profiles", "home", "auth.json", "config.toml", "sessions", "archived_sessions"])
    func rejectLinksBeforeUsingOrDeletingProfiles(_ name: String) throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let manager = FileManager.default
        let store = fixture.store
        let loaded = try store.createManagedProfile(activate: true)
        let profile = try #require(loaded.activeProfile())
        let outside = fixture.root.appendingPathComponent("untouched", isDirectory: true)
        try manager.createDirectory(at: outside, withIntermediateDirectories: false)
        let sentinel = outside.appendingPathComponent("marker")
        try Data("unchanged".utf8).write(to: sentinel)
        let originalMode = try fixture.mode(outside)
        let link: URL
        switch name {
        case "accounts.json": link = fixture.state
        case "Profiles": link = fixture.profiles
        case "home": link = profile.homeURL
        default: link = profile.homeURL.appendingPathComponent(name)
        }
        if manager.fileExists(atPath: link.path) {
            try manager.moveItem(at: link, to: fixture.root.appendingPathComponent("saved"))
        }
        let target = name.hasSuffix(".json") || name.hasSuffix(".toml") ? sentinel : outside
        try manager.createSymbolicLink(at: link, withDestinationURL: target)
        #expect(throws: CodexUsageError.self) { try store.loadState() }
        #expect(throws: CodexUsageError.self) { try store.deleteManagedProfile(id: profile.id) }
        #expect(try Data(contentsOf: sentinel) == Data("unchanged".utf8))
        #expect(try fixture.mode(outside) == originalMode)
    }

    @Test func rejectDanglingAncestorBeforeCreatingDirectories() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let target = fixture.root.appendingPathComponent("missing")
        let alias = fixture.root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        let nested = alias.appendingPathComponent("nested")
        let store = AccountProfileStore(stateURL: nested.appendingPathComponent("accounts.json"),
                                        managedProfilesRootURL: nested.appendingPathComponent("Profiles"))
        #expect(throws: CodexUsageError.self) { try store.loadState() }
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    @Test func rejectLinkedStateWithoutChangingReferencedFile() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let original = fixture.root.appendingPathComponent("unrelated")
        try Data("example".utf8).write(to: original)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: original.path)
        try FileManager.default.linkItem(at: original, to: fixture.state)
        #expect(throws: CodexUsageError.self) { try fixture.store.loadState() }
        #expect(try fixture.mode(original) == 0o644)
        #expect(try Data(contentsOf: original) == Data("example".utf8))
    }

    @Test func safeExecutableLookup() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let binary = fixture.root.appendingPathComponent("codex")
        try Data("fixture".utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let path = ".:relative:\(fixture.root.path)"
        let lookup = DefaultCodexExecutableLocator(environment: ["PATH": path], home: fixture.root)
        #expect(try lookup.findExecutableURL().path == binary.path)
        for invalid in ["./codex", fixture.root.path, binary.path + "\n", binary.path + "-missing"] {
            let explicit = DefaultCodexExecutableLocator(environment: ["CODEX_CLI_PATH": invalid, "PATH": path],
                                                         home: fixture.root)
            #expect(throws: CodexUsageError.codexExecutableNotFound) { try explicit.findExecutableURL() }
        }
    }

    @Test func standardLoginLetsTheCLIInitializeItsOwnHome() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
        let tool = URL(fileURLWithPath: "/example/bin/codex")
        var profile = AccountProfile(id: "default", homePath: home.path, kind: .systemDefault)
        let standard = try CodexAppOpener.loginCommand(profile: profile, executable: tool)
        #expect(standard.contains("'-u' 'CODEX_HOME'"))
        #expect(!standard.contains("cli_auth_credentials_store"))
        profile.homePath = "/custom/my codex"
        let custom = try CodexAppOpener.loginCommand(profile: profile, executable: tool)
        #expect(custom.contains("'CODEX_HOME=/custom/my codex'"))
        #expect(!custom.contains("cli_auth_credentials_store"))
    }

    @Test func loginCommandTreatsPathsAsData() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        // Only execute this synthetic program. No Terminal, real Codex, or credentials.
        let tool = fixture.root.appendingPathComponent("test 'codex' tool")
        let script = """
        #!/bin/sh
        printf '%s\\n' "$CODEX_HOME" "$@" "${OPENAI_API_KEY-absent}"
        """
        try Data(script.utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        var profile = AccountProfile(id: UUID().uuidString.lowercased(),
                                     homePath: "/tmp/Pat's Home $(echo expanded) ; $HOME", kind: .managed)
        let command = try CodexAppOpener.loginCommand(profile: profile, executable: tool)
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/sh")
        shell.arguments = ["-c", command]
        shell.environment = ["PATH": "/usr/bin:/bin", "OPENAI_API_KEY": "synthetic"]
        let pipe = Pipe()
        shell.standardOutput = pipe
        try shell.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        let expected = [profile.homePath] + profile.codexConfigurationArguments + ["login", "absent", ""]
        #expect(String(decoding: output, as: UTF8.self) == expected.joined(separator: "\n"))
        profile.homePath = "/tmp/invalid\ninput"
        #expect(throws: CodexUsageError.self) { try CodexAppOpener.loginCommand(profile: profile, executable: tool) }
        #expect(!CodexAppOpener.isOfficialDesktopApp(tool))
    }
}
