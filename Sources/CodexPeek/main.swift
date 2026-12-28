import AppKit
import Darwin

// Writing to a child that already exited must fail with EPIPE, not kill the app.
signal(SIGPIPE, SIG_IGN)
// Snapshots, session indexes, and billing entries are private to this macOS user.
umask(0o077)

if CommandLine.arguments.contains("--claude-statusline") {
    do {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        if let snapshot = try ClaudeCodeStatusLine.capture(data), !CommandLine.arguments.contains("--quiet") {
            let windows = [snapshot.fiveHour.map { "5h: \($0.remainingPercent)% left" }, snapshot.sevenDay.map { "7d: \($0.remainingPercent)% left" }].compactMap { $0 }
            print("Claude • " + windows.joined(separator: " • "))
        }
    } catch {
        // Keep terminal output quiet; the app shows the last valid reading and its age.
        exit(1)
    }
} else if CommandLine.arguments.contains("--setup-claude-statusline") {
    do {
        guard let executableURL = Bundle.main.executableURL else { exit(1) }
        try ClaudeCodeStatusLine.install(executableURL: executableURL)
        print("Claude local usage enabled. Readings appear after Claude Code activity.")
    } catch {
        fputs("Could not enable Claude local usage: \(error.localizedDescription)\n", stderr)
        exit(1)
    }
} else if CommandLine.arguments.contains("--self-test") {
    let semaphore = DispatchSemaphore(value: 0)
    var exitCode: Int32 = 0

    Task.detached {
        do {
            try await SelfTestRunner().run()
        } catch {
            fputs("Self-test failed: \(error.localizedDescription)\n", stderr)
            exitCode = 1
        }
        semaphore.signal()
    }

    semaphore.wait()
    exit(exitCode)
} else if CommandLine.arguments.contains("--help") {
    print("""
    CodexPeek · macOS menu bar
    --demo                    Open the menu with synthetic data, no accounts or network
    --demo-appearance MODE    Preview light or dark appearance in --demo only
    --self-test               Run offline regression checks
    --claude-statusline       Accept a Claude Code status line on stdin (--quiet suppresses output)
    --setup-claude-statusline Back up and update the local Claude Code status-line settings
    """)
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.accessory)
    app.run()
}
