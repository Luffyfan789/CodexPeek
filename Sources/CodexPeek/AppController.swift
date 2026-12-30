@preconcurrency import AppKit
import Foundation
import ServiceManagement
import SwiftUI

@MainActor
final class AppController: NSObject, NSPopoverDelegate {
    private static let refreshInterval = RefreshPolicy.interval
    private static let refreshTolerance: TimeInterval = 30

    private let accountStore: AccountProfileStore
    private let defaults: UserDefaults
    private var primaryProvider: PopoverProvider {
        PopoverProvider(rawValue: defaults.string(forKey: "primaryProvider") ?? "") ?? .codex
    }
    // The primary provider is always tracked; the stored flag remembers the choice for when it is secondary.
    private var codexEnabled: Bool { primaryProvider == .codex || defaults.bool(forKey: "codexEnabled") }
    private var claudeEnabled: Bool { primaryProvider == .claude || defaults.bool(forKey: "claudeEnabled") }
    private var showAccountEmail: Bool { defaults.bool(forKey: "showAccountEmail") }

    /// True only on a brand-new install: no provider preference saved and no account state on disk.
    private let isFirstRun: Bool

    private let statusItem: NSStatusItem
    private let popover = NSPopover()
    private let popoverViewModel = PopoverViewModel()
    private var popoverHostController: NSHostingController<UsagePopoverView>?
    private var outsideClickMonitor: Any?

    private let iconRenderer = StatusIconRenderer()
    private let launchAtLoginController = LaunchAtLoginController()
    private var launchAtLoginStatus = SMAppService.Status.notRegistered
    private let codexAppOpener = CodexAppOpener()
    private let authFileWatcher = AuthFileWatcher()
    private let claudeUsageWatcher = AuthFileWatcher()
    private let billingStore = BillingDetailsStore()
    private var priceRefreshTask: Task<Void, Never>?
    private var priceUpdatesEnabled: Bool { defaults.bool(forKey: "updateModelPrices") }
    private let isDemo: Bool
    private var tokenReportFailed = false

    private var repository: UsageRepository?
    private var tokenUsageSource: TokenUsageSource?
    private var tokenReportStore: TokenUsageReportStoring?
    private let claudeTokenSource = ClaudeCodeTokenUsageSource(indexStore: TokenUsageSessionIndexStore(
        cacheURL: AccountProfileStore.baseSupportURL().appendingPathComponent("claude-token-index.json")
    ))
    private let claudeTokenStore = TokenUsageReportCacheStore(
        cacheURL: AccountProfileStore.baseSupportURL().appendingPathComponent("claude-token-report.json")
    )
    private var claudeTokenReport: TokenUsageReport?
    private var claudeTokenTask: Task<Void, Never>?
    private var pendingClaudeTokenRefresh = false
    private var lastClaudeTokenAttempt: Date?
    private var claudeTokenFailed = false

    private var claudePlan: String?

    private var refreshTimer: Timer?
    private var refreshTask: Task<Void, Never>?
    private var refreshPolicy = RefreshPolicy()
    private var tokenReportTask: Task<Void, Never>?
    private var lastTokenReportAttempt: Date?
    private var pendingTokenReportRefresh = false
    private var tokenReportGeneration = 0
    private var claudeSnapshot: ClaudeCodeUsageSnapshot?
    private var claudeBridgeEnabled = false
    private var claudeUsageError: String?
    private var snapshot: CodexUsageSnapshot?
    private var tokenReport: TokenUsageReport?
    private var planHistory = PlanUsageHistory()
    private var planHistoryStore: PlanUsageHistoryStore?
    private var usageHistoryWindowController: UsageHistoryWindowController?
    private var refreshState: RefreshState = .idle
    private var wakeObserver: NSObjectProtocol?

    private var accountState: AccountProfilesState?
    private var activeProfile: AccountProfile?
    private var accountSnapshotsByProfileID: [String: CodexAccountSnapshot] = [:]
    private var pendingLoginProfileID: String?
    private var loginMonitorTask: Task<Void, Never>?

    init(accountStore: AccountProfileStore, defaults: UserDefaults = .standard, demo: Bool = false) {
        isDemo = demo
        self.accountStore = accountStore
        self.defaults = defaults
        // Saved account state also marks an existing install that never touched the provider settings.
        isFirstRun = !demo && ["primaryProvider", "codexEnabled", "claudeEnabled"].allSatisfy { defaults.object(forKey: $0) == nil }
            && !FileManager.default.fileExists(atPath: AccountProfileStore.defaultStateURL().path)
        defaults.register(defaults: [
            "codexEnabled": true,
            "claudeEnabled": false,
            "updateModelPrices": false,
            "showAccountEmail": false
        ])
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        super.init()
    }

    /// Opens the popover once on the very first launch, so a new user sees where the app lives.
    private func showWelcomeOnce() {
        guard !defaults.bool(forKey: "didShowWelcome") else { return }
        defaults.set(true, forKey: "didShowWelcome")
        guard isFirstRun else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard let self, !self.popover.isShown else { return }
            self.togglePopover(nil)
        }
    }

    func start() {
        configureStatusItem()
        configurePopover()
        if isDemo {
            startDemo()
            return
        }
        if claudeEnabled { claudeTokenReport = try? claudeTokenStore.load() }
        installWakeObserver()
        watchClaudeUsage()
        scheduleRefreshTimer()

        do {
            if codexEnabled { try syncAccountStateFromDisk() }
        } catch {
            refreshState = .failed("Failed to load account profiles")
        }
        // Codex off still shows its cached history; nothing scans, polls or watches Codex.
        if !codexEnabled, let profileID = try? accountStore.loadState().activeProfileID {
            tokenReport = try? TokenUsageReportCacheStore(cacheURL: TokenUsageReportCacheStore.defaultCacheURL(profileID: profileID)).load()
        }

        render()

        schedulePriceRefresh()
        Task { [weak self] in
            guard let self else { return }

            if let repository = self.repository, let cached = await repository.loadCachedSnapshot(),
               repository === self.repository, self.codexEnabled {
                self.snapshot = cached
                self.render()
            }

            self.triggerRefresh(reason: "startup")
            // The cached totals may come from an older app's pricing rules.
            self.refreshTokenReports(force: true)
            self.refreshClaudeUsage()
        }
        showWelcomeOnce()
    }

    func popoverWillOpen() {
        guard !isDemo else { return }
        do {
            if codexEnabled { try syncAccountStateFromDisk() }
        } catch {
            refreshState = .failed("Failed to load account profiles")
        }

        launchAtLoginStatus = launchAtLoginController.status
        refreshClaudeUsage()
        render()
        syncPopover()
    }

    func popoverDidClose(_ notification: Notification) {
        stopOutsideClickMonitor()
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            closePopover()
            return
        }
        guard let button = statusItem.button else { return }
        popoverWillOpen()
        updatePopoverSize()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        if popover.behavior == .transient { startOutsideClickMonitor() }
    }

    private func closePopover() {
        popover.performClose(nil)
        stopOutsideClickMonitor()
    }

    private func startOutsideClickMonitor() {
        stopOutsideClickMonitor()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.popover.isShown else { return }
                self.closePopover()
            }
        }
    }

    private func stopOutsideClickMonitor() {
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    private func updatePopoverSize() {
        guard let host = popoverHostController else { return }
        host.view.layoutSubtreeIfNeeded()
        let fitting = host.view.fittingSize
        if fitting.height > 80 {
            popover.contentSize = NSSize(width: UsagePopoverView.popoverWidth, height: fitting.height)
        }
    }

    @objc private func refreshNow() {
        if isDemo { loadDemoReadings(); return }
        refreshTimer?.fireDate = Date().addingTimeInterval(Self.refreshInterval)
        triggerRefresh(reason: "manual", force: true)
        refreshTokenReports(force: true)
        refreshClaudeUsage()
    }

    private func refreshTokenReports(force: Bool) {
        refreshTokenReportIfNeeded(force: force)
        refreshClaudeTokenReportIfNeeded(force: force)
    }

    private func schedulePriceRefresh() {
        priceRefreshTask?.cancel()
        priceRefreshTask = nil
        guard priceUpdatesEnabled, !isDemo else { return }
        priceRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                if await PriceFeed.refreshIfStale(), !Task.isCancelled {
                    self?.refreshTokenReports(force: true)
                }
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
    }

    func selectPrimary(_ provider: PopoverProvider) {
        guard PopoverProvider.menuBarProviders.contains(provider) else { return }
        updateProviders { defaults.set(provider.rawValue, forKey: "primaryProvider") }
    }

    func toggleProvider(_ provider: PopoverProvider) {
        guard primaryProvider != provider else { return }
        switch provider {
        case .codex:
            updateProviders { defaults.set(!defaults.bool(forKey: "codexEnabled"), forKey: "codexEnabled") }
        case .claude:
            updateProviders { defaults.set(!defaults.bool(forKey: "claudeEnabled"), forKey: "claudeEnabled") }
        }
    }

    private func toggleShowAccountEmail() {
        defaults.set(!showAccountEmail, forKey: "showAccountEmail")
        render()
    }

    private func updateProviders(_ change: () -> Void) {
        let wasCodex = codexEnabled, wasClaude = claudeEnabled
        change()
        if codexEnabled != wasCodex {
            if codexEnabled {
                triggerRefresh(reason: "provider-enabled", force: true)
                if let activeProfile { installAuthFileWatcher(for: activeProfile) }
                refreshTokenReportIfNeeded(force: true)
            } else {
                authFileWatcher.stop()
                loginMonitorTask?.cancel()
                refreshTask?.cancel()
                tokenReportTask?.cancel()
                refreshPolicy.cancelPending()
                pendingTokenReportRefresh = false
                refreshState = .idle
            }
        }
        if claudeEnabled != wasClaude {
            if claudeEnabled {
                watchClaudeUsage()
                refreshClaudeUsage()
                refreshClaudeTokenReportIfNeeded(force: true)
            } else {
                claudeUsageWatcher.stop()
                claudeTokenTask?.cancel()
                pendingClaudeTokenRefresh = false
            }
        }
        popoverViewModel.selectedTab = .all
        render()
    }

    private func enableClaudeLocalUsage() {
        closePopover()
        let prompt = NSAlert()
        prompt.messageText = "Enable the local Claude status line?"
        prompt.informativeText = "QuotaMile will install a helper in your Claude configuration folder and update settings.json. It keeps a backup of existing settings and chains your previous status line. Claude Code sends quota readings to the helper during use."
        prompt.addButton(withTitle: "Cancel")
        prompt.addButton(withTitle: "Enable")
        guard prompt.runModal() == .alertSecondButtonReturn else { return }
        do {
            guard let executableURL = Bundle.main.executableURL else { return }
            try ClaudeCodeStatusLine.install(executableURL: executableURL)
            watchClaudeUsage()
            refreshClaudeUsage()
        } catch {
            claudeUsageError = "Could not enable local Claude usage"
            render()
        }
    }

    func openUsageHistory() {
        closePopover()
        if usageHistoryWindowController == nil {
            usageHistoryWindowController = UsageHistoryWindowController(
                onRefresh: { [weak self] in self?.refreshNow() },
                onClose: { [weak self] in self?.usageHistoryWindowController = nil }
            )
        }
        usageHistoryWindowController?.show(
            report: tokenReport,
            claudeReport: claudeTokenReport,
            planHistory: planHistory,
            snapshot: isDemo ? snapshot : displaySnapshot,
            accountPlan: activeAccountSnapshot?.planType ?? .unknown
        )
    }

    private func toggleLaunchAtLogin() {
        if launchAtLoginStatus != .requiresApproval {
            do {
                try launchAtLoginController.setEnabled(launchAtLoginStatus != .enabled)
            } catch {
                closePopover()
                let alert = NSAlert()
                alert.messageText = "Couldn't change Launch at Login"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                alert.runModal()
            }
            launchAtLoginStatus = launchAtLoginController.status
        }
        if launchAtLoginStatus == .requiresApproval {
            // macOS wants the user to switch QuotaMile on in Login Items.
            closePopover()
            SMAppService.openSystemSettingsLoginItems()
        }
        render()
    }

    private func openCodex() {
        closePopover()
        Task { [weak self] in
            do {
                try await self?.codexAppOpener.openCodex()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Couldn’t open the Codex desktop app"
                alert.informativeText = "Check that the official app is installed. Opening it uses the desktop app’s existing login."
                alert.runModal()
            }
        }
    }

    private func copyDebugInfo() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(debugSummary(), forType: .string)
        popoverViewModel.copiedDebugFeedback = true
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1.8))
            await MainActor.run {
                self?.popoverViewModel.copiedDebugFeedback = false
            }
        }
    }

    private func selectAccountProfile(id profileID: String) {
        guard refreshTask == nil else { return }
        do {
            let state = try accountStore.setActiveProfileID(profileID)
            updateAccountState(state)
            guard let profile = state.activeProfile() else {
                throw CodexUsageError.invalidResponse("missing active account profile")
            }

            switchToProfile(profile, loadCachedSnapshot: true, refreshReason: "account-switch")
        } catch {
            refreshState = .failed(error.localizedDescription)
            render()
        }
    }

    private func addAccount() {
        guard refreshTask == nil else { return }
        do {
            let state = try accountStore.createManagedProfile(activate: true)
            updateAccountState(state)
            guard let profile = state.activeProfile() else {
                throw CodexUsageError.invalidResponse("missing active account profile")
            }

            switchToProfile(profile, loadCachedSnapshot: false, refreshReason: nil)
            try startLogin(for: profile)
        } catch {
            refreshState = .failed(error.localizedDescription)
            render()
        }
    }

    private func signInCurrentAccount() {
        guard refreshTask == nil, let activeProfile else { return }
        do {
            try startLogin(for: activeProfile)
        } catch {
            refreshState = .failed(error.localizedDescription)
            render()
        }
    }

    private func removeCurrentAccount() {
        guard refreshTask == nil,
              let activeProfile,
              activeProfile.kind == .managed else {
            return
        }

        let label = privacySafeProfileLabel(for: activeProfile, snapshot: activeAccountSnapshot)
        let alert = NSAlert()
        alert.messageText = "Remove \(label)?"
        alert.informativeText = "This deletes the managed Codex home, including its local login, session files and settings. Your default Codex home stays in place. This cannot be undone."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Remove")

        guard alert.runModal() == .alertSecondButtonReturn else { return }

        do {
            guard self.activeProfile?.id == activeProfile.id, refreshTask == nil else { return }
            if let email = billingEmail {
                try billingStore.remove(profileID: activeProfile.id, accountEmail: email)
            }
            let state = try accountStore.deleteManagedProfile(id: activeProfile.id)
            pendingLoginProfileID = pendingLoginProfileID == activeProfile.id ? nil : pendingLoginProfileID
            updateAccountState(state)
            guard let profile = state.activeProfile() else {
                throw CodexUsageError.invalidResponse("missing active account profile")
            }

            switchToProfile(profile, loadCachedSnapshot: true, refreshReason: "account-remove")
        } catch {
            refreshState = .failed(error.localizedDescription)
            render()
        }
    }

    private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func configureStatusItem() {
        guard let button = statusItem.button else { return }
        button.imagePosition = .imageOnly
        // Never set `toolTip` on NSStatusBarButton: in LSUIElement menu bar apps, macOS's
        // NSToolTipManager can leave the floating tooltip window stuck across all Spaces until clicked.
        button.toolTip = nil
        button.target = self
        button.action = #selector(togglePopover(_:))
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    func configurePopover() {
        popover.behavior = .transient
        popover.animates = true
        popover.delegate = self

        let host = NSHostingController(rootView: UsagePopoverView(vm: popoverViewModel))
        if isDemo, let appearance = NSApp.appearance {
            // A menu bar item can inherit a different appearance from its display.
            popover.appearance = appearance
            host.view.appearance = appearance
        }
        host.sizingOptions = [.preferredContentSize]
        popoverHostController = host
        popover.contentViewController = host

        popoverViewModel.onRefreshAll = { [weak self] in self?.refreshNow() }
        popoverViewModel.onOpenHistory = { [weak self] in self?.openUsageHistory() }
        popoverViewModel.onQuit = { [weak self] in self?.quit() }
        popoverViewModel.onPreferredSizeChange = { [weak self] in
            DispatchQueue.main.async { self?.updatePopoverSize() }
        }
        guard !isDemo else { return }
        popoverViewModel.onBilling = { [weak self] in self?.editBillingDetails() }
        popoverViewModel.onTogglePrices = { [weak self] in
            guard let self else { return }
            self.defaults.set(!self.priceUpdatesEnabled, forKey: "updateModelPrices")
            self.schedulePriceRefresh()
            self.render()
        }
        popoverViewModel.onRefreshClaude = { [weak self] in
            self?.refreshClaudeUsage()
            self?.refreshClaudeTokenReportIfNeeded(force: true)
        }
        popoverViewModel.onSelectPrimary = { [weak self] in self?.selectPrimary($0) }
        popoverViewModel.onToggleProvider = { [weak self] in self?.toggleProvider($0) }
        popoverViewModel.onToggleShowEmail = { [weak self] in self?.toggleShowAccountEmail() }
        popoverViewModel.onToggleLaunchAtLogin = { [weak self] in self?.toggleLaunchAtLogin() }
        popoverViewModel.onCopyDebugInfo = { [weak self] in self?.copyDebugInfo() }
        popoverViewModel.onSelectCodexAccount = { [weak self] in self?.selectAccountProfile(id: $0) }
        popoverViewModel.onAddCodexAccount = { [weak self] in self?.addAccount() }
        popoverViewModel.onSignInCodexAccount = { [weak self] in self?.signInCurrentAccount() }
        popoverViewModel.onRemoveCodexAccount = { [weak self] in self?.removeCurrentAccount() }
        popoverViewModel.onOpenCodex = { [weak self] in self?.openCodex() }
        popoverViewModel.onEnableClaudeBridge = { [weak self] in self?.enableClaudeLocalUsage() }
    }

    private func installWakeObserver() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshClaudeUsage()
            }
        }
    }

    private func installAuthFileWatcher(for profile: AccountProfile) {
        guard codexEnabled else { return }
        authFileWatcher.start(watching: profile.authURL) { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.codexEnabled else { return }
                let previousAccount = self.activeAccountSnapshot
                let previousProfileID = self.activeProfile?.id
                do {
                    try self.syncAccountStateFromDisk()
                } catch {
                    self.refreshState = .failed("Failed to reload account profile")
                    self.render()
                    return
                }
                let accountChanged = previousAccount?.email?.lowercased() != self.activeAccountSnapshot?.email?.lowercased()
                    || previousAccount?.accountID != self.activeAccountSnapshot?.accountID
                    || previousAccount?.authMode != self.activeAccountSnapshot?.authMode
                    || previousProfileID != self.activeProfile?.id
                if accountChanged { self.snapshot = nil }
                self.render()
            }
        }
    }

    private func scheduleRefreshTimer() {
        refreshTimer = Timer.scheduledTimer(withTimeInterval: Self.refreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerRefresh(reason: "timer")
                self?.refreshTokenReports(force: false)
                self?.refreshClaudeUsage()
            }
        }
        refreshTimer?.tolerance = Self.refreshTolerance
    }

    private func triggerRefresh(reason: String, force: Bool = false) {
        guard codexEnabled else { return }
        do {
            try syncAccountStateFromDisk()
        } catch {
            refreshState = .failed("Failed to sync account profiles")
            render()
            return
        }

        guard let repository, let activeProfile else { return }
        let now = Date()
        guard refreshPolicy.start(reason: reason, forced: force, now: now) else { return }
        refreshTimer?.fireDate = now.addingTimeInterval(Self.refreshInterval)
        let profileID = activeProfile.id
        refreshState = .refreshing
        render()

        refreshTask = Task { [weak self] in
            guard let self else { return }

            defer {
                self.refreshTask = nil
                let pendingReason = self.refreshPolicy.finish()
                self.render()
                if let pendingReason {
                    self.triggerRefresh(reason: pendingReason, force: true)
                }
            }

            do {
                let snapshot = try await repository.refresh()
                guard !Task.isCancelled, self.codexEnabled, self.activeProfile?.id == profileID else { return }
                self.snapshot = snapshot
                if !snapshot.isStale, let store = self.planHistoryStore {
                    self.planHistory = store.record(snapshot)
                }
                self.refreshState = .idle
                try self.syncAccountStateFromDisk()
            } catch {
                guard !Task.isCancelled, self.codexEnabled, self.activeProfile?.id == profileID else { return }
                self.refreshState = .failed(CodexUsageError.refreshMessage(for: error))
            }
        }
    }

    private func render() {
        if isDemo { return }
        let isWeeklyExhausted = snapshot?.isWeeklyExhausted == true
        switch primaryProvider {
        case .codex:
            statusItem.button?.image = iconRenderer.render(
                provider: .codex,
                primaryPercent: snapshot?.hasLiveRestriction == true ? nil : snapshot?.primary?.usedPercent,
                secondaryPercent: snapshot?.hasLiveRestriction == true ? nil : snapshot?.secondary?.usedPercent,
                refreshState: refreshState,
                isWeeklyExhausted: isWeeklyExhausted
            )
            statusItem.button?.setAccessibilityLabel(snapshot?.hasLiveRestriction == true
                ? "Codex included usage unavailable" : "Codex allowance remaining")
        case .claude:
            statusItem.button?.image = iconRenderer.render(
                provider: .claude,
                primaryPercent: claudeSnapshot?.fiveHour?.usedPercent,
                secondaryPercent: claudeSnapshot?.sevenDay?.usedPercent,
                refreshState: claudeTokenTask != nil ? .refreshing : .idle,
                isWeeklyExhausted: claudeSnapshot?.sevenDay?.isExhausted == true
            )
            statusItem.button?.setAccessibilityLabel("Claude Code allowance remaining")
        }
        statusItem.button?.toolTip = nil

        // A closed popover keeps its window, and every view-model change re-lays it out; it syncs on open.
        if popover.isShown { syncPopover() }

        usageHistoryWindowController?.update(
            report: tokenReport,
            claudeReport: claudeTokenReport,
            planHistory: planHistory,
            snapshot: isDemo ? snapshot : displaySnapshot,
            accountPlan: activeAccountSnapshot?.planType ?? .unknown
        )
    }

    private func syncPopover() {
        let vm = popoverViewModel
        vm.primaryProvider = primaryProvider
        vm.codexEnabled = codexEnabled
        vm.claudeEnabled = claudeEnabled
        vm.showAccountEmail = showAccountEmail
        vm.launchAtLoginStatus = launchAtLoginStatus

        vm.priceUpdatesEnabled = priceUpdatesEnabled
        vm.billingDetails = billingDetails
        vm.billingAvailable = billingEmail != nil
        vm.codexSnapshot = displaySnapshot
        vm.codexTokenFailed = tokenReportFailed
        vm.codexTokenReport = tokenReport
        vm.codexTokenRefreshing = tokenReportTask != nil
        vm.codexRefreshState = refreshState
        vm.codexAccountStatus = accountStatusMessage()
        if let activeProfile {
            vm.codexProfileLabel = privacySafeProfileLabel(for: activeProfile, snapshot: snapshot?.account ?? activeAccountSnapshot)
        } else {
            vm.codexProfileLabel = "Codex Account"
        }
        vm.codexSignedIn = currentAccount?.isSignedIn == true
        vm.codexCanRemoveAccount = activeProfile?.kind == .managed
        vm.codexActionsEnabled = refreshTask == nil
        vm.codexAccounts = buildAccountChoices()

        vm.claudeSnapshot = claudeSnapshot
        vm.claudeTokenReport = claudeTokenReport
        vm.claudeTokenRefreshing = claudeTokenTask != nil
        vm.claudeTokenFailed = claudeTokenFailed
        vm.claudeUsageRefreshing = claudeTokenTask != nil
        vm.claudeUsageError = claudeUsageError
        vm.claudeBridgeEnabled = claudeBridgeEnabled
        vm.claudeConfigExists = claudeEnabled && FileManager.default.fileExists(
            atPath: ClaudeCodeTokenUsageSource.defaultProjectsRoot().deletingLastPathComponent().path)
        vm.claudePlan = claudePlan

        vm.ensureValidTab()
        if popover.isShown {
            DispatchQueue.main.async { [weak self] in self?.updatePopoverSize() }
        }
    }

    /// Privacy-aware label for the header, account picker and removal dialog.
    func privacySafeProfileLabel(for profile: AccountProfile, snapshot: CodexAccountSnapshot?) -> String {
        if showAccountEmail {
            if let snapshot, snapshot.isSignedIn {
                if profile.kind == .managed, let name = profile.name, !name.isEmpty {
                    return name
                }
                return snapshot.displayName
            }
            return profile.displayName
        }

        if profile.kind == .systemDefault {
            return "Default Account"
        }
        if let name = profile.name?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty,
           !name.contains("@") {
            return name
        }
        let managed = (accountState?.profiles ?? []).filter { $0.kind == .managed }
        if managed.count > 1, let idx = managed.firstIndex(where: { $0.id == profile.id }) {
            return "Managed Account \(idx + 1)"
        }
        return "Managed Account"
    }

    private func buildAccountChoices() -> [PopoverAccountChoice] {
        guard let accountState else { return [] }
        return accountState.profiles.map { profile in
            let snap = accountSnapshotsByProfileID[profile.id]
            let baseLabel = privacySafeProfileLabel(for: profile, snapshot: snap)
            let title: String
            if snap?.isSignedIn == true || (profile.id == activeProfile?.id && currentAccount?.isSignedIn == true) {
                title = baseLabel
            } else if pendingLoginProfileID == profile.id {
                title = "\(baseLabel) · Finish sign-in"
            } else {
                title = "\(baseLabel) · Not signed in"
            }
            let plan = (snap?.planType != .unknown ? snap?.planType.displayName : nil)
            return PopoverAccountChoice(
                id: profile.id,
                title: title,
                subtitle: plan,
                isActive: profile.id == accountState.activeProfileID
            )
        }
    }

    private func syncAccountStateFromDisk() throws {
        let state = try accountStore.loadState()
        guard state.activeProfile() != nil else {
            throw CodexUsageError.invalidResponse("missing active account profile")
        }

        updateAccountState(state)
        guard let currentState = accountState,
              let currentProfile = currentState.activeProfile() else {
            throw CodexUsageError.invalidResponse("missing active account profile")
        }

        if activeProfile?.id != currentProfile.id || activeProfile?.homePath != currentProfile.homePath || repository == nil {
            configureActiveProfile(currentProfile)
        } else {
            activeProfile = currentProfile
        }
    }

    private func updateAccountState(_ state: AccountProfilesState) {
        accountState = state
        accountSnapshotsByProfileID = Dictionary(
            uniqueKeysWithValues: state.profiles.compactMap { profile in
                let authURL = profile.authURL
                let snapshot = try? AuthJSONAccountInfoSource(authURL: authURL).loadAccountSnapshot()
                guard let snapshot else { return nil }
                return (profile.id, snapshot)
            }
        )
    }

    private func configureActiveProfile(_ profile: AccountProfile) {
        snapshot = nil
        tokenReportGeneration += 1
        tokenReportTask?.cancel()
        tokenReportTask = nil
        lastTokenReportAttempt = nil
        pendingTokenReportRefresh = false
        tokenReportFailed = false
        activeProfile = profile
        repository = makeRepository(for: profile)
        tokenUsageSource = CodexTokenUsageSource(
            sessionsRootURL: profile.sessionsURL,
            indexStore: TokenUsageSessionIndexStore(cacheURL: TokenUsageSessionIndexStore.defaultCacheURL(profileID: profile.id))
        )
        tokenReportStore = TokenUsageReportCacheStore(cacheURL: TokenUsageReportCacheStore.defaultCacheURL(profileID: profile.id))
        tokenReport = try? tokenReportStore?.load()
        planHistoryStore = PlanUsageHistoryStore(fileURL: PlanUsageHistoryStore.defaultURL(profileID: profile.id))
        planHistory = planHistoryStore?.load() ?? PlanUsageHistory()
        installAuthFileWatcher(for: profile)
    }

    private func switchToProfile(_ profile: AccountProfile, loadCachedSnapshot: Bool, refreshReason: String?) {
        snapshot = nil
        refreshState = .idle
        configureActiveProfile(profile)
        render()

        Task { [weak self] in
            guard let self else { return }

            if loadCachedSnapshot, let repository = self.repository, let cached = await repository.loadCachedSnapshot() {
                guard self.activeProfile?.id == profile.id else { return }
                self.snapshot = cached
                self.render()
            }

            if let refreshReason, self.activeProfile?.id == profile.id {
                self.triggerRefresh(reason: refreshReason, force: true)
            }
        }
    }

    private func makeRepository(for profile: AccountProfile) -> UsageRepository {
        UsageRepository(
            liveSource: CodexCLIProtocolClient(
                arguments: profile.codexConfigurationArguments + ["app-server", "--listen", "stdio://"],
                environment: codexEnvironment(for: profile)
            ),
            sessionLogSource: CodexSessionLogUsageSource(sessionsRootURL: profile.sessionsURL),
            cacheStore: SnapshotCacheStore(cacheURL: SnapshotCacheStore.defaultCacheURL(profileID: profile.id)),
            accountInfoSource: AuthJSONAccountInfoSource(authURL: profile.authURL)
        )
    }

    private func refreshTokenReportIfNeeded(force: Bool) {
        guard codexEnabled, let tokenUsageSource,
              let tokenReportStore,
              let activeProfile else {
            return
        }

        if tokenReportTask != nil {
            pendingTokenReportRefresh = pendingTokenReportRefresh || force
            return
        }

        let lastAttempt = lastTokenReportAttempt ?? (tokenReport?.historyIncludesAllRetainedSessions == true ? tokenReport?.generatedAt : nil)
        if !force, let lastAttempt, Date().timeIntervalSince(lastAttempt) < Self.refreshInterval {
            return
        }

        lastTokenReportAttempt = Date()
        let profileID = activeProfile.id
        let generation = tokenReportGeneration

        tokenReportTask = Task { [weak self, profileID, generation, tokenUsageSource, tokenReportStore] in
            let report: TokenUsageReport?
            if Task.isCancelled {
                report = nil
            } else {
                let scan = Task.detached(priority: .utility) {
                    // Large log scans release their heap allocations; ask malloc to reclaim idle pages.
                    defer { malloc_zone_pressure_relief(nil, 0) }
                    try Task.checkCancellation()
                    let report = try tokenUsageSource.usageReport()
                    try Task.checkCancellation()
                    try? tokenReportStore.save(report)
                    return report
                }
                report = try? await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: { scan.cancel() }
            }
            self?.finishTokenReportRefresh(profileID: profileID, generation: generation, report: Task.isCancelled ? nil : report)
        }
        render()
    }

    private func finishTokenReportRefresh(profileID: String, generation: Int, report: TokenUsageReport?) {
        guard tokenReportGeneration == generation else { return }
        tokenReportTask = nil
        tokenReportFailed = codexEnabled && report == nil
        if codexEnabled, activeProfile?.id == profileID, let report {
            tokenReport = report
        }
        render()
        guard pendingTokenReportRefresh, activeProfile?.id == profileID else {
            pendingTokenReportRefresh = false
            return
        }
        pendingTokenReportRefresh = false
        refreshTokenReportIfNeeded(force: true)
    }

    private func refreshClaudeTokenReportIfNeeded(force: Bool) {
        guard claudeEnabled else { return }
        guard claudeTokenTask == nil else {
            pendingClaudeTokenRefresh = pendingClaudeTokenRefresh || force
            return
        }
        let lastAttempt = lastClaudeTokenAttempt ?? (claudeTokenReport?.historyIncludesAllRetainedSessions == true ? claudeTokenReport?.generatedAt : nil)
        if !force, let lastAttempt, Date().timeIntervalSince(lastAttempt) < Self.refreshInterval { return }
        lastClaudeTokenAttempt = Date()
        let source = claudeTokenSource
        let store = claudeTokenStore
        claudeTokenTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.claudeTokenTask = nil
                self.render()
                if self.pendingClaudeTokenRefresh {
                    self.pendingClaudeTokenRefresh = false
                    self.refreshClaudeTokenReportIfNeeded(force: true)
                }
            }
            do {
                let scan = Task.detached(priority: .utility) {
                    // Large log scans release their heap allocations; ask malloc to reclaim idle pages.
                    defer { malloc_zone_pressure_relief(nil, 0) }
                    try Task.checkCancellation()
                    let report = try source.usageReport()
                    try Task.checkCancellation()
                    try? store.save(report)
                    return report
                }
                let report = try await withTaskCancellationHandler {
                    try await scan.value
                } onCancel: { scan.cancel() }
                guard !Task.isCancelled, self.claudeEnabled else { return }
                self.claudeTokenReport = report
                self.claudeTokenFailed = false
            } catch {
                guard !Task.isCancelled, self.claudeEnabled else { return }
                self.claudeTokenFailed = true
            }
        }
        render()
    }

    private func codexEnvironment(for profile: AccountProfile) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if profile.kind == .managed {
            for key in ["OPENAI_API_KEY", "CODEX_API_KEY", "CODEX_ACCESS_TOKEN", "CHATGPT_ACCESS_TOKEN"] {
                environment.removeValue(forKey: key)
            }
        }
        environment["CODEX_HOME"] = profile.homeURL.path
        return environment
    }

    private func startLogin(for profile: AccountProfile) throws {
        try codexAppOpener.launchLoginInTerminal(profile: profile)
        pendingLoginProfileID = profile.id
        refreshState = .idle
        try syncAccountStateFromDisk()
        render()
        monitorLogin(for: profile)
    }

    private func monitorLogin(for profile: AccountProfile) {
        loginMonitorTask?.cancel()
        loginMonitorTask = Task { [weak self] in
            guard let self else { return }

            for _ in 0..<120 {
                if Task.isCancelled { return }
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled, self.codexEnabled else { return }

                do {
                    try self.syncAccountStateFromDisk()
                    if self.accountSnapshotsByProfileID[profile.id]?.isSignedIn == true {
                        self.pendingLoginProfileID = nil
                        self.render()
                        if self.activeProfile?.id == profile.id {
                            self.triggerRefresh(reason: "login", force: true)
                        }
                        return
                    }

                    self.render()
                } catch {
                    self.refreshState = .failed(error.localizedDescription)
                    self.render()
                    return
                }
            }

            if self.pendingLoginProfileID == profile.id {
                self.pendingLoginProfileID = nil
                self.render()
            }
        }
    }

    private func accountStatusMessage() -> String? {
        guard let activeProfile else { return nil }
        if pendingLoginProfileID == activeProfile.id {
            return "Finish sign-in in Terminal"
        }
        guard currentAccount?.isSignedIn != true else { return nil }
        return "Sign in to see this account's Codex limits."
    }

    private var activeAccountSnapshot: CodexAccountSnapshot? {
        guard let activeProfile else { return nil }
        return accountSnapshotsByProfileID[activeProfile.id] ?? nil
    }

    /// Keep clipboard diagnostics useful without disclosing paths, account details, or usage.
    func debugSummary() -> String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        return [
            "QuotaMile \(version)",
            "macOS \(os)",
            "Codex enabled: \(codexEnabled)",
            "Codex source: \(snapshot?.source.displayName ?? "unavailable")",
            "Codex stale: \(snapshot?.isStale == true)",
            "Claude enabled: \(claudeEnabled)",
            "Claude bridge: \(claudeBridgeEnabled)",
            "Claude stale: \(claudeSnapshot?.isStale == true)",
            "Price updates: \(priceUpdatesEnabled)"
        ].joined(separator: "\n")
    }

    private var currentAccount: CodexAccountSnapshot? {
        if let activeAccountSnapshot, activeAccountSnapshot.isSignedIn { return activeAccountSnapshot }
        guard snapshot?.source == .live, snapshot?.isStale == false else { return nil }
        return snapshot?.account
    }

    private var billingEmail: String? {
        guard codexEnabled, let email = currentAccount?.email, !email.isEmpty else { return nil }
        if let shown = snapshot?.account.email, email.caseInsensitiveCompare(shown) != .orderedSame { return nil }
        return email
    }

    private var billingDetails: BillingDetails? {
        guard let profile = activeProfile, let email = billingEmail else { return nil }
        return billingStore.load(profileID: profile.id, accountEmail: email)
    }

    private var displaySnapshot: CodexUsageSnapshot? {
        guard var display = snapshot else { return nil }
        if let details = billingDetails {
            display.account = details.applying(to: display.account)
        }
        return display
    }

    private func editBillingDetails() {
        guard let activeProfile, let email = billingEmail else { return }
        closePopover()
        BillingEditor.present(details: billingDetails, email: email) { [weak self] details in
            guard let self else { throw BillingEditor.AccountChanged() }
            try self.syncAccountStateFromDisk()
            guard self.activeProfile?.id == activeProfile.id,
                  self.billingEmail?.caseInsensitiveCompare(email) == .orderedSame else {
                throw BillingEditor.AccountChanged()
            }
            if let details {
                try self.billingStore.save(details, profileID: activeProfile.id)
            } else {
                try self.billingStore.remove(profileID: activeProfile.id, accountEmail: email)
            }
            self.render()
        }
    }

    private func watchClaudeUsage() {
        guard claudeEnabled else { return }
        Task { [weak self] in
            let plan = await Task.detached(priority: .utility) { ClaudeCodePlan.load() }.value
            guard let self, self.claudeEnabled else { return }
            self.claudePlan = plan
            self.render()
        }
        claudeUsageWatcher.start(watching: ClaudeCodeStatusLine.cacheURL) { [weak self] in
            Task { @MainActor [weak self] in self?.refreshClaudeUsage() }
        }
    }

    private func refreshClaudeUsage() {
        guard claudeEnabled else { return }
        do {
            let cached = try ClaudeCodeStatusLine.load()
            if cached != nil { claudeUsageError = nil }
            claudeSnapshot = cached
            if claudeUsageError != nil { claudeSnapshot?.isStale = true }
        } catch {
            claudeSnapshot?.isStale = true
            let now = Date()
            if (claudeSnapshot?.fiveHour?.resetsAt ?? .distantFuture) <= now { claudeSnapshot?.fiveHour = nil }
            if (claudeSnapshot?.sevenDay?.resetsAt ?? .distantFuture) <= now { claudeSnapshot?.sevenDay = nil }
            claudeUsageError = "Could not read local Claude usage"
        }
        // Separate from the cache load: an unparseable settings.json must not make fresh data look broken.
        claudeBridgeEnabled = (try? ClaudeCodeStatusLine.isInstalled()) ?? false
        render()
    }
}

// MARK: - Isolated demo

extension AppController {
    private func loadDemoReadings() {
        let example = DemoReadings()
        snapshot = example.codex
        tokenReport = example.codexReport
        claudeTokenReport = example.claudeReport
        let vm = popoverViewModel
        vm.isDemo = true
        vm.codexSnapshot = example.codex
        vm.codexTokenReport = example.codexReport
        vm.billingDetails = example.billing
        vm.codexSignedIn = true
        vm.codexProfileLabel = "Sample account"
        vm.claudeEnabled = true
        vm.claudeBridgeEnabled = true
        vm.claudeSnapshot = example.claude
        vm.claudeTokenReport = example.claudeReport
        vm.claudePlan = "Pro"
        usageHistoryWindowController?.update(report: tokenReport, claudeReport: claudeTokenReport,
                                             planHistory: planHistory, snapshot: snapshot)
        statusItem.button?.image = iconRenderer.render(provider: .codex,
            primaryPercent: snapshot?.primary?.usedPercent, secondaryPercent: snapshot?.secondary?.usedPercent,
            refreshState: .idle, isWeeklyExhausted: false)
        statusItem.button?.setAccessibilityLabel("QuotaMile demo")
    }

    private func startDemo() {
        loadDemoReadings()
        let arguments = CommandLine.arguments
        let capture = arguments.firstIndex(of: "--capture-demo")
        if capture != nil {
            popover.animates = false
            popover.behavior = .applicationDefined
        }
        Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(400))
            if !self.popover.isShown { self.statusItem.button?.performClick(nil) }
            guard let capture else { return }
            do {
                guard capture + 1 < arguments.count, arguments[capture + 1].hasPrefix("/") else {
                    throw DemoCapture.Failure.invalidDestination
                }
                try await self.captureDemo(in: URL(fileURLWithPath: arguments[capture + 1], isDirectory: true))
                print("Demo passed: native status item, three tabs, refresh and history.")
                self.quit()
            } catch {
                fputs("Demo capture failed: \(error)\n", stderr)
                exit(1)
            }
        }
    }

    private func captureDemo(in directory: URL) async throws {
        guard isDemo, statusItem.button?.image != nil, popover.isShown else { throw DemoCapture.Failure.missingView }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let tabs: [(PopoverTab, String)] = [(.all, "overview"), (.provider(.codex), "codex"), (.provider(.claude), "claude")]
        let vm = popoverViewModel
        vm.onRefreshAll?()
        for (tab, name) in tabs {
            vm.selectedTab = tab
            try await Task.sleep(for: .milliseconds(220))
            updatePopoverSize()
            try await Task.sleep(for: .milliseconds(200))
            try DemoCapture.save(popoverHostController?.view, to: directory.appendingPathComponent("\(name).png"))
        }
        vm.onOpenHistory?()
        guard let history = usageHistoryWindowController else { throw DemoCapture.Failure.missingView }
        for _ in 0..<50 {
            if case .ready = history.sessionState.content { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard case .ready(let summary) = history.sessionState.content, summary.tokens > 0,
              summary.days.count == 7, history.window?.isVisible == true else { throw DemoCapture.Failure.noHistory }
        try await Task.sleep(for: .milliseconds(540))
        try DemoCapture.save(history.window?.contentView, to: directory.appendingPathComponent("history.png"))
        history.close()
    }
}
