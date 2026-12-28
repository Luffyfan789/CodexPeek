import AppKit
import ServiceManagement
import SwiftUI

enum PopoverProvider: String, CaseIterable, Identifiable {
    case codex
    case claude

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        }
    }

    var shortName: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    var accentColor: Color {
        switch self {
        case .codex: HistorySource.codex.color
        case .claude: HistorySource.claude.color
        }
    }

    static var menuBarProviders: [PopoverProvider] { allCases }
}

enum PopoverTab: Equatable, Hashable {
    case all
    case provider(PopoverProvider)
}

struct PopoverAccountChoice: Identifiable, Equatable {
    let id: String
    let title: String
    let subtitle: String?
    let isActive: Bool
}

@MainActor
final class PopoverViewModel: ObservableObject {
    @Published var selectedTab: PopoverTab = .all
    @Published var primaryProvider: PopoverProvider = .codex
    @Published var codexEnabled = true
    @Published var claudeEnabled = false
    @Published var isDemo = false
    @Published var priceUpdatesEnabled = false
    @Published var billingDetails: BillingDetails?
    @Published var billingAvailable = false
    @Published var codexTokenFailed = false
    @Published var showAccountEmail = false
    @Published var launchAtLoginStatus = SMAppService.Status.notRegistered

    // Codex
    @Published var codexSnapshot: CodexUsageSnapshot?
    @Published var codexTokenReport: TokenUsageReport?
    @Published var codexTokenRefreshing = false
    @Published var codexRefreshState: RefreshState = .idle
    @Published var codexAccountStatus: String?
    @Published var codexProfileLabel: String = "Default Account"
    @Published var codexAccounts: [PopoverAccountChoice] = []
    @Published var codexSignedIn = false
    @Published var codexCanRemoveAccount = false
    @Published var codexActionsEnabled = true

    // Claude
    @Published var claudeSnapshot: ClaudeCodeUsageSnapshot?
    @Published var claudeTokenReport: TokenUsageReport?
    @Published var claudeTokenRefreshing = false
    @Published var claudeTokenFailed = false
    @Published var claudeUsageRefreshing = false
    @Published var claudeUsageError: String?
    @Published var claudeBridgeEnabled = false
    @Published var claudeConfigExists = true
    @Published var claudePlan: String?

    @Published var copiedDebugFeedback = false

    var enabledProviders: [PopoverProvider] {
        // The primary service leads; the rest keep the usual order.
        let enabled = [(PopoverProvider.codex, codexEnabled), (.claude, claudeEnabled)]
            .filter(\.1).map(\.0)
        return enabled.filter { $0 == primaryProvider } + enabled.filter { $0 != primaryProvider }
    }

    var isAnyRefreshing: Bool {
        codexRefreshState == .refreshing || claudeUsageRefreshing || codexTokenRefreshing
    }

    func ensureValidTab() {
        let enabled = enabledProviders
        if enabled.count == 1, let only = enabled.first {
            if selectedTab != .provider(only) { selectedTab = .provider(only) }
            return
        }
        if case .provider(let p) = selectedTab, !enabled.contains(p) {
            selectedTab = .all
        }
    }

    // Callbacks wired by AppController
    var onRefreshAll: (() -> Void)?
    var onRefreshClaude: (() -> Void)?
    var onOpenHistory: (() -> Void)?
    var onSelectPrimary: ((PopoverProvider) -> Void)?
    var onToggleProvider: ((PopoverProvider) -> Void)?
    var onToggleShowEmail: (() -> Void)?
    var onToggleLaunchAtLogin: (() -> Void)?
    var onCopyDebugInfo: (() -> Void)?
    var onSelectCodexAccount: ((String) -> Void)?
    var onAddCodexAccount: (() -> Void)?
    var onSignInCodexAccount: (() -> Void)?
    var onRemoveCodexAccount: (() -> Void)?
    var onOpenCodex: (() -> Void)?
    var onTogglePrices: (() -> Void)?
    var onBilling: (() -> Void)?
    var onEnableClaudeBridge: (() -> Void)?
    var onQuit: (() -> Void)?
    var onPreferredSizeChange: (() -> Void)?
}

struct UsagePopoverView: View {
    @ObservedObject var vm: PopoverViewModel

    static let popoverWidth: CGFloat = 374

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider().opacity(0.45)

            Group {
                switch vm.selectedTab {
                case .all:
                    overviewContent
                case .provider(.codex):
                    codexDetailContent
                case .provider(.claude):
                    claudeDetailContent
                }
            }

            footerBar
        }
        .frame(width: Self.popoverWidth)
        .onChange(of: vm.selectedTab) { _, _ in
            vm.onPreferredSizeChange?()
        }
    }

    // MARK: - Top Segmented Bar

    private var topBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                if vm.enabledProviders.count > 1 {
                    tabButton(tab: .all) {
                        Text("All")
                            .font(.system(size: 11, weight: vm.selectedTab == .all ? .semibold : .medium))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                }

                ForEach(vm.enabledProviders) { provider in
                    tabButton(tab: .provider(provider)) {
                        HStack(spacing: 3.5) {
                            Circle()
                                .fill(provider.accentColor)
                                .frame(width: 6, height: 6)
                            Text(provider.shortName)
                                .font(.system(size: 11, weight: vm.selectedTab == .provider(provider) ? .semibold : .medium))
                                .lineLimit(1)
                            tabIndicator(for: provider)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(2)
            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            Button {
                vm.onRefreshAll?()
            } label: {
                // A timeline, not a repeatForever animation: that transaction also animated
                // layout changes made mid-refresh, so the icon bobbed up and down forever.
                TimelineView(.animation(paused: !vm.isAnyRefreshing)) { context in
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(vm.isAnyRefreshing
                            ? context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 0.8) / 0.8 * 360
                            : 0))
                }
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
            }
            .buttonStyle(PopoverIconButtonStyle())
            .disabled(vm.isAnyRefreshing)
            .accessibilityLabel("Refresh all providers")
        }
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }

    @ViewBuilder
    private func tabButton<Label: View>(tab: PopoverTab, @ViewBuilder label: () -> Label) -> some View {
        let selected = vm.selectedTab == tab
        Button {
            vm.selectedTab = tab
        } label: {
            label()
                .foregroundStyle(selected ? .primary : .secondary)
                .padding(.horizontal, tab == .all ? 9 : 5)
                .padding(.vertical, 5)
                .frame(maxWidth: tab == .all ? nil : .infinity)
                .background(
                    selected ? Color.primary.opacity(0.13) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func tabIndicator(for provider: PopoverProvider) -> some View {
        switch provider {
        case .codex:
            if let pct = vm.codexSnapshot?.weeklyWindow?.remainingPercent ?? vm.codexSnapshot?.sessionWindow?.remainingPercent {
                Text("\(pct)%")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(pct <= 10 || vm.codexSnapshot?.isWeeklyExhausted == true ? Color.red : Color.secondary)
            } else if case .failed = vm.codexRefreshState {
                Circle().fill(Color.orange).frame(width: 5, height: 5)
            }
        case .claude:
            if vm.claudeUsageError != nil {
                Circle().fill(Color.orange).frame(width: 5, height: 5)
            } else if let pct = vm.claudeSnapshot?.sevenDay?.remainingPercent ?? vm.claudeSnapshot?.fiveHour?.remainingPercent {
                Text("\(pct)%")
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(pct <= 10 ? Color.red : Color.secondary)
            }
        }
    }

    // MARK: - Overview (All Tab)

    private var overviewContent: some View {
        VStack(spacing: 0) {
            ForEach(vm.enabledProviders) { provider in
                overviewRow(for: provider)
                Divider().opacity(0.4)
            }

            combinedCostStrip
            Divider().opacity(0.4)
        }
    }

    @ViewBuilder
    private func overviewRow(for provider: PopoverProvider) -> some View {
        switch provider {
        case .codex:
            let sessionWindow = vm.codexSnapshot?.sessionWindow
            let weeklyWindow = vm.codexSnapshot?.weeklyWindow
            overviewProviderRow(
                provider: .codex,
                meta: codexOverviewMeta,
                badge: codexOverviewBadge,
                leftTitle: shortWindowLabel(sessionWindow, fallback: "5-hour"),
                leftWindow: sessionWindow,
                rightTitle: shortWindowLabel(weeklyWindow, fallback: "Weekly"),
                rightWindow: weeklyWindow,
                isLeftDimmed: vm.codexSnapshot?.isWeeklyExhausted == true
            )
        case .claude:
            overviewProviderRow(
                provider: .claude,
                meta: claudeOverviewMeta,
                badge: claudeOverviewBadge,
                leftTitle: "5-hour",
                leftWindow: vm.claudeSnapshot?.fiveHour,
                rightTitle: "Weekly",
                rightWindow: vm.claudeSnapshot?.sevenDay,
                isLeftDimmed: false
            )
        }
    }

    private func overviewProviderRow(
        provider: PopoverProvider,
        meta: String?,
        badge: StatusBadge?,
        leftTitle: String,
        leftWindow: RateLimitWindowSnapshot?,
        rightTitle: String,
        rightWindow: RateLimitWindowSnapshot?,
        isLeftDimmed: Bool
    ) -> some View {
        Button {
            vm.selectedTab = .provider(provider)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 7) {
                    Circle()
                        .fill(provider.accentColor)
                        .frame(width: 6.5, height: 6.5)
                    Text(provider.displayName)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    if let meta, !meta.isEmpty {
                        Text(meta)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 6)
                    if let badge {
                        StatusBadgeView(badge: badge)
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }

                if leftWindow == nil, let rightWindow {
                    miniGauge(
                        title: rightTitle,
                        window: rightWindow,
                        tint: provider.accentColor,
                        dimmed: false
                    )
                } else {
                    HStack(spacing: 12) {
                        miniGauge(
                            title: leftTitle,
                            window: leftWindow,
                            tint: provider.accentColor,
                            dimmed: isLeftDimmed
                        )
                        miniGauge(
                            title: rightTitle,
                            window: rightWindow,
                            tint: provider.accentColor,
                            dimmed: false
                        )
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(PopoverRowButtonStyle())
    }

    private func miniGauge(title: String, window: RateLimitWindowSnapshot?, tint: Color, dimmed: Bool) -> some View {
        let pct = window?.remainingPercent
        let isCrit = (pct ?? 100) <= 10
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(title)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Text(pct.map { "\($0)% left" } ?? "—")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(pct == nil ? AnyShapeStyle(.tertiary) : (isCrit ? AnyShapeStyle(Color.red) : AnyShapeStyle(.primary)))
            }
            UsageProgressBar(
                fraction: pct.map { Double($0) / 100.0 },
                pace: window?.remainingPace(),
                tint: tint,
                slim: true
            )
            Text(window?.resetsAt.map { UIFormatters.shortResetCountdownString(from: $0) } ?? (window == nil ? "—" : "no reset"))
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .opacity(dimmed ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    private var combinedCostStrip: some View {
        let reports = enabledTokenReports
        let weekTotal = reports.reduce(Decimal(0)) { $0 + $1.week.estimatedCostUSD }
        let monthTotal = reports.reduce(Decimal(0)) { $0 + $1.month.estimatedCostUSD }
        let allTotal = reports.reduce(Decimal(0)) { $0 + $1.allTime.estimatedCostUSD }
        let hasData = reports.contains(where: \.hasUsage)

        return HStack(spacing: 8) {
            Text("API estimate")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if hasData {
                HStack(spacing: 6) {
                    Text("7d \(compactCurrency(weekTotal))")
                    Text("·").foregroundStyle(.tertiary)
                    Text("30d \(compactCurrency(monthTotal))")
                    Text("·").foregroundStyle(.tertiary)
                    Text("All \(compactCurrency(allTotal))")
                }
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .foregroundStyle(.primary)
            } else {
                Text(vm.codexTokenRefreshing || vm.claudeTokenRefreshing ? "Calculating…" : "No local logs yet")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 9)
    }

    // MARK: - Codex Detail

    private var codexDetailContent: some View {
        let snap = vm.codexSnapshot
        let sessionWindow = snap?.sessionWindow
        let weeklyWindow = snap?.weeklyWindow
        let hasBoth = sessionWindow != nil && weeklyWindow != nil
        let isExhausted = snap?.isWeeklyExhausted == true

        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Menu {
                        if vm.isDemo {
                            Text("The demo uses a sample account.")
                        } else {
                            ForEach(vm.codexAccounts) { acct in
                                Button {
                                    vm.onSelectCodexAccount?(acct.id)
                                } label: {
                                    HStack {
                                        Text(acct.subtitle.map { "\(acct.title) · \($0)" } ?? acct.title)
                                        if acct.isActive { Image(systemName: "checkmark") }
                                    }
                                }
                                .disabled(!vm.codexActionsEnabled)
                            }
                            Divider()
                            Button("Add Account…") { vm.onAddCodexAccount?() }
                                .disabled(!vm.codexActionsEnabled)
                            Button(vm.codexSignedIn ? "Reauthenticate Current Account…" : "Sign In Current Account…") {
                                vm.onSignInCodexAccount?()
                            }
                            .disabled(!vm.codexActionsEnabled)
                            if vm.codexCanRemoveAccount {
                                Divider()
                                Button("Remove Current Account…", role: .destructive) { vm.onRemoveCodexAccount?() }
                                    .disabled(!vm.codexActionsEnabled)
                            }
                        }
                    } label: {
                        Text(vm.codexProfileLabel)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .font(.system(size: 12.5, weight: .semibold))
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)
                    // AppKit flattens a Menu label to a single title and icon.
                    // Keep the plan and renewal outside it so both stay visible.
                    Text(codexHeaderSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                liveStatusPill(
                    isWarn: {
                        if case .failed = vm.codexRefreshState { return true }
                        return snap?.isStale == true || snap?.hasLiveRestriction == true || vm.codexAccountStatus != nil
                    }(),
                    text: codexLiveText
                )
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            Divider().opacity(0.4)

            if let bannerText = codexBannerMessage {
                alertBanner(title: bannerText.title, subtitle: bannerText.detail, actionTitle: bannerText.actionTitle) {
                    if vm.codexSignedIn || codexRefreshFailed || vm.codexSnapshot?.hasLiveRestriction == true {
                        vm.onRefreshAll?()
                    } else {
                        vm.onSignInCodexAccount?()
                    }
                }
            }

            VStack(spacing: 10) {
                if hasBoth {
                    detailUsageRow(
                        title: UIFormatters.rateLimitWindowTitle(for: sessionWindow, fallback: "5-hour window"),
                        window: sessionWindow,
                        tint: PopoverProvider.codex.accentColor,
                        dimmed: isExhausted,
                        overrideDetail: isExhausted ? "Weekly limit reached · resumes after reset" : nil
                    )
                    detailUsageRow(
                        title: UIFormatters.rateLimitWindowTitle(for: weeklyWindow, fallback: "Weekly window"),
                        window: weeklyWindow,
                        tint: PopoverProvider.codex.accentColor
                    )
                } else {
                    let single = weeklyWindow ?? sessionWindow ?? snap?.primary
                    detailUsageRow(
                        title: UIFormatters.rateLimitWindowTitle(for: single, fallback: single?.isWeekly == true ? "Weekly window" : "5-hour window"),
                        window: single,
                        tint: PopoverProvider.codex.accentColor
                    )
                }

                if let spark = snap?.spark {
                    detailUsageRow(
                        title: spark.title,
                        window: spark.primary,
                        tint: PopoverProvider.codex.accentColor,
                        overrideDetail: spark.isWeeklyExhausted ? "Weekly limit reached" : nil,
                        trailingNote: spark.secondary.map { "\($0.remainingPercent)% week left" }
                    )
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 8)

            billingRow
            costBreakdownCard(report: vm.codexTokenReport, isRefreshing: vm.codexTokenRefreshing, failed: vm.codexTokenFailed, sourceName: "Codex")

            if !vm.isDemo {
                Button {
                    vm.onOpenCodex?()
                } label: {
                    Label("Open Codex", systemImage: "arrow.up.right.square")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5.5)
                }
                .buttonStyle(PopoverActionButtonStyle())
                .help("Open the desktop app with its existing login")
                .padding(.horizontal, 13)
                .padding(.bottom, 10)
            }
            Divider().opacity(0.4)
        }
    }

    private var billingRow: some View {
        HStack(spacing: 6) {
            Menu {
                if let details = vm.billingDetails {
                    Text(details.organization)
                    Text("Saved \(details.checkedAt.formatted(date: .abbreviated, time: .shortened))")
                    Divider()
                }
                if vm.isDemo {
                    Text("Sample balance for this demo")
                } else {
                    Button("Update Billing Details…") { vm.onBilling?() }
                        .disabled(!vm.billingAvailable)
                    if !vm.billingAvailable { Text("Sign in with a ChatGPT account to save a balance.") }
                    Divider()
                    Link("Open API Billing…", destination: URL(string: "https://platform.openai.com/settings/organization/billing/overview")!)
                    Link("Open ChatGPT Billing…", destination: URL(string: "https://chatgpt.com/settings/billing")!)
                }
            } label: {
                Label("API credits", systemImage: "creditcard")
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            Spacer(minLength: 4)
            if let details = vm.billingDetails {
                Text(details.formattedBalance).monospacedDigit().fontWeight(.semibold)
                Text("saved \(details.checkedAt.formatted(.dateTime.month().day()))")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            } else if vm.billingAvailable {
                Button("Add balance…") { vm.onBilling?() }
                    .buttonStyle(.link)
            } else {
                Text("No saved balance").foregroundStyle(.secondary)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .help("Manually saved balance, separate from token estimates")
    }

    // MARK: - Claude Detail

    private var claudeDetailContent: some View {
        let snap = vm.claudeSnapshot
        return VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Claude Code")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(([vm.claudePlan].compactMap { $0 } + [vm.claudeBridgeEnabled ? "Local status line" : "Local logs"]).joined(separator: " · "))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                liveStatusPill(
                    isWarn: vm.claudeUsageError != nil || snap?.isStale == true,
                    text: claudeLiveText
                )
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            Divider().opacity(0.4)

            if let error = vm.claudeUsageError {
                alertBanner(
                    title: claudeShortErrorTitle(error),
                    subtitle: error,
                    actionTitle: "Refresh"
                ) {
                    vm.onRefreshClaude?()
                }
            }

            VStack(spacing: 10) {
                if snap?.fiveHour != nil || snap?.sevenDay != nil {
                    if let five = snap?.fiveHour {
                        detailUsageRow(
                            title: UIFormatters.rateLimitWindowTitle(for: five, fallback: "5-hour window"),
                            window: five,
                            tint: PopoverProvider.claude.accentColor
                        )
                    }
                    if let week = snap?.sevenDay {
                        detailUsageRow(
                            title: UIFormatters.rateLimitWindowTitle(for: week, fallback: "Weekly window"),
                            window: week,
                            tint: PopoverProvider.claude.accentColor
                        )
                    }
                } else {
                    emptyQuotaPlaceholder(
                        text: vm.claudeBridgeEnabled ? "Use Claude Code in a terminal to update your limits." : (vm.claudeConfigExists ? "Enable the local status line to see quota readings." : "Set up Claude Code first to see its usage here.")
                    )
                }
            }
            .padding(.horizontal, 13)
            .padding(.top, 10)
            .padding(.bottom, 8)

            costBreakdownCard(report: vm.claudeTokenReport, isRefreshing: vm.claudeTokenRefreshing, failed: vm.claudeTokenFailed, sourceName: "Claude Code")

            if !vm.isDemo && vm.claudeConfigExists && (!vm.claudeBridgeEnabled || vm.claudeUsageError != nil) {
                HStack(spacing: 6) {
                    Button {
                        vm.onEnableClaudeBridge?()
                    } label: {
                        Text(vm.claudeBridgeEnabled ? "Reinstall local usage bridge" : "Enable Claude local usage")
                            .font(.system(size: 11.5, weight: .medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5.5)
                    }
                    .buttonStyle(PopoverActionButtonStyle())
                }
                .padding(.horizontal, 13)
                .padding(.bottom, 10)
            }

            Divider().opacity(0.4)
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 6) {
            Button {
                vm.onOpenHistory?()
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chart.bar.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Text("Usage History…")
                        .font(.system(size: 12, weight: .medium))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(PopoverGhostButtonStyle())

            Spacer(minLength: 4)

            if vm.isDemo {
                Label("Demo", systemImage: "flask")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
            } else {
                settingsMenu
            }
            Button {
                vm.onQuit?()
            } label: {
                Text("Quit")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PopoverGhostButtonStyle())
            .keyboardShortcut("q", modifiers: .command)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 7)
    }

    private var settingsMenu: some View {
        Menu {
            Section("Menu Bar Icon") {
                ForEach(PopoverProvider.menuBarProviders) { provider in
                    Button {
                        vm.onSelectPrimary?(provider)
                    } label: {
                        HStack {
                            Text(provider.displayName)
                            if vm.primaryProvider == provider { Image(systemName: "checkmark") }
                        }
                    }
                }
            }

            Section("Show Providers") {
                providerToggleMenuItem(.codex, enabled: vm.codexEnabled)
                providerToggleMenuItem(.claude, enabled: vm.claudeEnabled)
            }

            Divider()

            Button {
                vm.onToggleShowEmail?()
            } label: {
                HStack {
                    Text("Show Account Email")
                    if vm.showAccountEmail { Image(systemName: "checkmark") }
                }
            }

            Button {
                vm.onTogglePrices?()
            } label: {
                HStack {
                    Text("Update Model Prices from GitHub")
                    if vm.priceUpdatesEnabled { Image(systemName: "checkmark") }
                }
            }

            Button {
                vm.onToggleLaunchAtLogin?()
            } label: {
                HStack {
                    Text(vm.launchAtLoginStatus == .requiresApproval ? "Launch at Login (Approve in Settings…)" : "Launch at Login")
                    if vm.launchAtLoginStatus == .enabled { Image(systemName: "checkmark") }
                }
            }

            Divider()

            Button(vm.copiedDebugFeedback ? "Debug Info Copied" : "Copy Debug Info") {
                vm.onCopyDebugInfo?()
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Settings")
    }

    private func providerToggleMenuItem(_ provider: PopoverProvider, enabled: Bool) -> some View {
        Button {
            vm.onToggleProvider?(provider)
        } label: {
            HStack {
                Text(provider.displayName)
                if enabled { Image(systemName: "checkmark") }
            }
        }
        .disabled(vm.primaryProvider == provider)
    }

    // MARK: - Shared Components

    private func detailUsageRow(
        title: String,
        window: RateLimitWindowSnapshot?,
        tint: Color,
        dimmed: Bool = false,
        overrideDetail: String? = nil,
        trailingNote: String? = nil
    ) -> some View {
        let pct = window?.remainingPercent
        let pace = window?.remainingPace()
        let isCrit = (pct ?? 100) <= 10
        let detail = overrideDetail ?? (window?.resetsAt.map { UIFormatters.usageResetCountdownString(from: $0) } ?? (window == nil ? "Unavailable" : "Reset unavailable"))
        let paceText = trailingNote ?? paceDescription(remainingPercent: pct, pace: pace)

        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                if let pct {
                    HStack(alignment: .firstTextBaseline, spacing: 2) {
                        Text("\(pct)%")
                            .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(isCrit ? Color.red : Color.primary)
                        Text("left")
                            .font(.system(size: 10.5))
                            .foregroundStyle(Color.primary.opacity(0.68))
                    }
                } else {
                    Text("—")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color.primary.opacity(0.68))
                }
            }

            UsageProgressBar(
                fraction: pct.map { Double($0) / 100.0 },
                pace: pace,
                tint: tint,
                slim: false
            )

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(detail)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(Color.primary.opacity(0.68))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let paceText {
                    Text(paceText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(Color.primary.opacity(0.68))
                        .lineLimit(1)
                }
            }
        }
        .opacity(dimmed ? 0.45 : 1)
        .accessibilityElement(children: .combine)
    }

    private func costBreakdownCard(report: TokenUsageReport?, isRefreshing: Bool, failed: Bool, sourceName: String) -> some View {
        Group {
            if let report, report.hasUsage {
                let fmt: (TokenUsageSummary) -> String = {
                    $0.hasUsage && $0.pricedSessionCount == 0 && $0.estimatedCostUSD == 0 ? "unpriced" : compactCurrency($0.estimatedCostUSD)
                }
                let allPrefix = report.legacyStats == nil ? "" : "≈"
                VStack(alignment: .leading, spacing: 7) {
                    Text("Estimated API value")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 8) {
                        costCell(label: "7 days", value: fmt(report.week))
                        costCell(label: "30 days", value: fmt(report.month))
                        costCell(label: "All time", value: "\(allPrefix)\(fmt(report.allTime))")
                    }
                }
            } else {
                HStack {
                    Text(failed ? "Could not read local \(sourceName) logs" : (isRefreshing ? "Scanning local \(sourceName) logs…" : "No recorded local token usage"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .padding(.horizontal, 13)
        .padding(.bottom, 10)
    }

    private func costCell(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func alertBanner(title: String, subtitle: String, actionTitle: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.orange)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.orange.opacity(0.32), lineWidth: 1))
                .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.orange.opacity(0.24), lineWidth: 1))
        .padding(.horizontal, 13)
        .padding(.top, 9)
    }

    private func liveStatusPill(isWarn: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isWarn ? Color.orange : Color.green)
                .frame(width: 6, height: 6)
            Text(text)
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private func emptyQuotaPlaceholder(text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }

    // MARK: - Formatting & Computed Copy

    private var enabledTokenReports: [TokenUsageReport] {
        var list: [TokenUsageReport] = []
        if vm.codexEnabled, let r = vm.codexTokenReport { list.append(r) }
        if vm.claudeEnabled, let r = vm.claudeTokenReport { list.append(r) }
        return list
    }

    private var codexHeaderSubtitle: String {
        if let snap = vm.codexSnapshot {
            var parts = [snap.account.planType.displayName]
            if let renewal = snap.account.nextRenewal() {
                let date = UIFormatters.accountRenewalString(from: renewal.date)
                parts.append("renews \(date)" + (renewal.estimated ? " (est.)" : ""))
            }
            if snap.isWeeklyExhausted { parts.append("weekly limit reached") }
            if snap.isStale { parts.append("estimate") }
            return parts.joined(separator: " · ")
        }
        return vm.codexAccountStatus ?? "Waiting for Codex data"
    }

    private var codexOverviewMeta: String? {
        if let spark = vm.codexSnapshot?.spark?.primary?.remainingPercent {
            return "Spark \(spark)% left"
        }
        if vm.showAccountEmail, let email = vm.codexSnapshot?.account.email {
            return email.components(separatedBy: "@").first
        }
        return nil
    }

    private var codexOverviewBadge: StatusBadge? {
        if vm.codexSnapshot?.hasLiveRestriction == true {
            return StatusBadge(text: "Restricted", kind: .critical)
        }
        if vm.codexSnapshot?.isWeeklyExhausted == true {
            return StatusBadge(text: "Limit reached", kind: .critical)
        }
        if (vm.codexSnapshot?.sessionWindow?.usedPercent ?? 0) >= 90 {
            return StatusBadge(text: "Near limit", kind: .critical)
        }
        if case .failed = vm.codexRefreshState {
            return StatusBadge(text: "Refresh failed", kind: .warning)
        }
        if vm.codexSnapshot?.isStale == true { return StatusBadge(text: "Estimate", kind: .warning) }
        if let plan = vm.codexSnapshot?.account.planType, plan != .unknown {
            return StatusBadge(text: plan.displayName, kind: .subtle)
        }
        return nil
    }

    private var claudeOverviewMeta: String? {
        vm.claudeBridgeEnabled ? "Status line" : "Local logs"
    }

    private var claudeOverviewBadge: StatusBadge? {
        if let err = vm.claudeUsageError {
            return StatusBadge(text: claudeShortErrorTitle(err), kind: .warning)
        }
        if (vm.claudeSnapshot?.fiveHour?.usedPercent ?? 0) >= 90 || (vm.claudeSnapshot?.sevenDay?.usedPercent ?? 0) >= 90 {
            return StatusBadge(text: "Near limit", kind: .critical)
        }
        if vm.claudeSnapshot?.isStale == true {
            return StatusBadge(text: "Stale", kind: .warning)
        }
        return vm.claudePlan.map { StatusBadge(text: $0, kind: .subtle) }
    }

    private var codexLiveText: String {
        if vm.codexRefreshState == .refreshing { return "Refreshing…" }
        if vm.codexSnapshot?.hasLiveRestriction == true { return "Restricted" }
        if let snap = vm.codexSnapshot {
            let prefix = vm.isDemo ? "Demo" : snap.source == .live ? "Live" : "Estimate"
            return "\(prefix) · \(UIFormatters.usageUpdatedShortString(from: snap.lastUpdatedAt))"
        }
        return "Idle"
    }

    private var claudeLiveText: String {
        if vm.claudeUsageRefreshing { return "Scanning…" }
        if let snap = vm.claudeSnapshot {
            let prefix = vm.isDemo ? "Demo" : snap.isStale ? "Stale" : "Local"
            return "\(prefix) · \(UIFormatters.usageUpdatedShortString(from: snap.updatedAt))"
        }
        return vm.claudeUsageError != nil ? "Error" : "Idle"
    }

    private var codexRefreshFailed: Bool {
        if case .failed = vm.codexRefreshState { return true }
        return false
    }

    private var codexBannerMessage: (title: String, detail: String, actionTitle: String)? {
        if case .failed(let message) = vm.codexRefreshState {
            if message == CodexUsageError.codexExecutableNotFound.errorDescription {
                return ("Codex CLI not found", "Install the Codex CLI, then retry.", "Retry")
            }
            return ("Codex refresh failed", message, "Retry")
        }
        if vm.codexSnapshot?.hasLiveRestriction == true {
            return ("Included usage unavailable", "Codex reports a usage restriction. Remaining percentages describe the individual windows.", "Refresh")
        }
        if let status = vm.codexAccountStatus {
            return ("Codex account", status, vm.codexSignedIn ? "Refresh" : "Sign In")
        }
        return nil
    }

    private func claudeShortErrorTitle(_ message: String) -> String {
        let lower = message.lowercased()
        if lower.contains("expired") { return "Sign-in expired" }
        if lower.contains("not signed in") { return "Not signed in" }
        if lower.contains("rate limit") { return "Rate limited" }
        return "Refresh failed"
    }

    private func shortWindowLabel(_ window: RateLimitWindowSnapshot?, fallback: String) -> String {
        guard let mins = window?.windowDurationMins else { return fallback }
        if mins >= 10080 { return "Weekly" }
        if mins == 1440 { return "24h" }
        if mins % 60 == 0 { return "\(mins / 60)-hour" }
        return "\(mins)m"
    }

    private func paceDescription(remainingPercent: Int?, pace: Double?) -> String? {
        guard let remainingPercent, let pace else { return nil }
        let difference = Double(remainingPercent) - pace * 100
        if abs(difference) <= 4 { return "On pace" }
        return difference > 0 ? "Room to spare" : "Using faster than pace"
    }

    private func compactCurrency(_ value: Decimal) -> String {
        let d = NSDecimalNumber(decimal: value).doubleValue
        if d >= 10_000 {
            return String(format: "$%.1fk", d / 1_000)
        }
        return UIFormatters.costString(value)
    }
}

// MARK: - Native-Styled Progress Bar with Pace Notch

struct UsageProgressBar: View {
    let fraction: Double?
    let pace: Double?
    let tint: Color
    let slim: Bool

    var body: some View {
        let barHeight: CGFloat = slim ? 5 : 6
        let totalHeight: CGFloat = barHeight + 4

        Canvas { context, size in
            let rect = CGRect(x: 0, y: (size.height - barHeight) / 2, width: size.width, height: barHeight)
            let radius = barHeight / 2
            let trackPath = Path(roundedRect: rect, cornerRadius: radius)

            context.fill(trackPath, with: .color(Color.primary.opacity(0.11)))
            context.stroke(Path(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), cornerRadius: radius), with: .color(Color.primary.opacity(0.08)), lineWidth: 0.5)

            if let fraction, fraction > 0 {
                let clamped = min(max(fraction, 0), 1)
                let fillWidth = max(rect.width * clamped, barHeight)
                let fillRect = CGRect(x: rect.minX, y: rect.minY, width: min(fillWidth, rect.width), height: rect.height)
                context.fill(Path(roundedRect: fillRect, cornerRadius: radius), with: .color(tint))
            }

            if let pace {
                let clamped = min(max(pace, 0.03), 0.97)
                let x = ((rect.width - 2) * clamped).rounded()
                let cutout = Path(roundedRect: CGRect(x: x - 1.5, y: 0, width: 5, height: size.height), cornerRadius: 2.5)
                context.blendMode = .clear
                context.fill(cutout, with: .color(.black))
                context.blendMode = .normal
                let tick = Path(roundedRect: CGRect(x: x, y: 0, width: 2, height: size.height), cornerRadius: 1)
                context.fill(tick, with: .color(.primary))
            }
        }
        .frame(height: totalHeight)
        .accessibilityHidden(true)
    }
}

private struct StatusBadge {
    enum Kind { case subtle, warning, critical }
    let text: String
    let kind: Kind
}

private struct StatusBadgeView: View {
    let badge: StatusBadge

    var body: some View {
        let bg: Color = {
            switch badge.kind {
            case .subtle: Color.primary.opacity(0.07)
            case .warning: Color.orange.opacity(0.16)
            case .critical: Color.red.opacity(0.16)
            }
        }()
        let fg: Color = {
            switch badge.kind {
            case .subtle: .secondary
            case .warning: .orange
            case .critical: .red
            }
        }()
        Text(badge.text)
            .font(.system(size: 10, weight: badge.kind == .subtle ? .medium : .semibold))
            .foregroundStyle(fg)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(bg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .lineLimit(1)
    }
}

// MARK: - Subtle Hover Button Styles

@MainActor
private final class HoverFlag: ObservableObject {
    @Published var isHovering = false
}

private struct HoverBackdrop<Content: View>: View {
    let isPressed: Bool
    let radius: CGFloat
    let idleOpacity: Double
    let hoverOpacity: Double
    let pressedOpacity: Double
    let borderOpacity: Double
    let content: Content
    @StateObject private var hover = HoverFlag()

    var body: some View {
        let opacity = isPressed ? pressedOpacity : (hover.isHovering ? hoverOpacity : idleOpacity)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(Color.primary.opacity(opacity), in: shape)
            .overlay {
                if borderOpacity > 0 {
                    shape.stroke(Color.primary.opacity(borderOpacity), lineWidth: 1)
                }
            }
            .onHover { hover.isHovering = $0 }
    }
}

private struct PopoverRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBackdrop(isPressed: configuration.isPressed, radius: 0, idleOpacity: 0, hoverOpacity: 0.055, pressedOpacity: 0.09, borderOpacity: 0, content: configuration.label)
    }
}

private struct PopoverIconButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBackdrop(isPressed: configuration.isPressed, radius: 7, idleOpacity: 0, hoverOpacity: 0.08, pressedOpacity: 0.12, borderOpacity: 0, content: configuration.label)
    }
}

private struct PopoverGhostButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBackdrop(isPressed: configuration.isPressed, radius: 7, idleOpacity: 0, hoverOpacity: 0.065, pressedOpacity: 0.1, borderOpacity: 0, content: configuration.label)
    }
}

private struct PopoverActionButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        HoverBackdrop(isPressed: configuration.isPressed, radius: 7, idleOpacity: 0.055, hoverOpacity: 0.09, pressedOpacity: 0.13, borderOpacity: 0.11, content: configuration.label)
    }
}
