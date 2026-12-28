import SwiftUI

struct RouterMenuView: View {
    @ObservedObject var model: HelperModel
    let checkForUpdates: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            statusSection

            Divider()
                .padding(.horizontal, 12)

            accountsSection

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 2) {
                MenuActionButton("Open Dashboard", systemImage: "rectangle.on.rectangle") {
                    model.openDashboard()
                }
                .disabled(!model.configured)

                ForEach(model.status.accounts.filter(\.needsSignIn), id: \.displayID) { account in
                    MenuActionButton("Sign In Again as \(account.maskedEmail)…", systemImage: "key") {
                        model.signInAgain(account: account)
                    }
                    .disabled(!remoteActionsAvailable || model.accountLoginInProgress)
                    .help("OpenAI ended this sign-in. Signing in again keeps the account's history, primary flag and order.")
                }

                MenuActionButton(model.accountLoginInProgress ? "OpenAI Login in Progress…" : "Add OpenAI Account…", systemImage: "person.badge.plus") {
                    model.addOpenAIAccount()
                }
                .disabled(!remoteActionsAvailable || model.accountLoginInProgress)

                MenuActionButton("Launch ChatGPT", systemImage: "bubble.left.and.bubble.right") {
                    model.openChatGPTWithoutRouting()
                }
                .help("Launch ChatGPT without routing. Quit ChatGPT first if it is already running.")

                if let setup = model.claudeSetup, !setup.installed {
                    MenuActionButton("Connect Claude Code…", systemImage: "terminal") {
                        model.connectClaudeCode()
                    }
                    .disabled(!remoteActionsAvailable || model.claudeOperationInProgress)
                }
            }
            .padding(8)

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 2) {
                MenuActionButton("Refresh Allowances", systemImage: "arrow.clockwise") {
                    model.refreshQuotas()
                }
                .disabled(!remoteActionsAvailable)

                MenuActionButton("Refresh Model Catalog", systemImage: "square.stack.3d.up") {
                    model.refreshCatalog()
                }
                .disabled(!remoteActionsAvailable)

                if model.configured && !model.status.connected {
                    MenuActionButton("Retry Connection", systemImage: "network") {
                        model.retryConnection()
                    }
                }

                MenuActionButton("Copy Codex Configuration", systemImage: "doc.on.doc") {
                    model.copyConfiguration()
                }
                .disabled(!remoteActionsAvailable)
            }
            .padding(8)

            Divider()
                .padding(.horizontal, 12)

            VStack(spacing: 2) {
                if #available(macOS 14.0, *) {
                    OpenSettingsButton()
                } else {
                    MenuActionButton("Settings…", systemImage: "gearshape") {
                        NSApp.activate(ignoringOtherApps: true)
                        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                    }
                }

                MenuActionButton("Check for Updates…", systemImage: "arrow.down.circle") {
                    checkForUpdates()
                }

                HStack(spacing: 0) {
                    MenuIconTitle("Launch at Login", systemImage: "play")
                    Spacer(minLength: 12)
                    Toggle("Launch at Login", isOn: Binding(
                        get: { model.launchAtLogin },
                        set: { model.setLaunchAtLogin($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)

                MenuActionButton("Quit OpenCDX Router", systemImage: "power") {
                    model.quit()
                }
            }
            .padding(8)
        }
        .frame(width: 360)
        .padding(.vertical, 6)
    }

    private var remoteActionsAvailable: Bool {
        routerOperationsAvailable(configured: model.configured, connected: model.status.connected)
    }

    private var statusSection: some View {
        VStack(spacing: 9) {
            StatusSummaryRow(
                title: "Router",
                value: model.routerStatusLabel,
                systemImage: routerStatusIcon,
                color: routerStatusColor
            )

            if model.configured {
                StatusSummaryRow(
                    title: "Catalog",
                    value: catalogDisplay.label,
                    systemImage: catalogDisplay.systemImage,
                    color: catalogStatusColor,
                    actionTitle: catalogAction?.title,
                    actionHelp: catalogAction?.help,
                    action: catalogAction?.run
                )
            }

            ForEach(statusProblems, id: \.self) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(problem)
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }

            if !model.operation.isEmpty {
                Text(model.operation)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    private var accountsSection: some View {
        AccountAllowanceSection(accounts: model.status.accounts, claudeAccounts: model.status.claudeAccounts, claudeCode: model.status.claudeCode, connected: model.status.connected, resetInProgress: model.resetAccountID != nil, onReset: model.consumeReset)
    }

    private var routerStatusIcon: String {
        if !model.configured { return "gearshape.fill" }
        if model.inferenceActive { return "waveform.circle.fill" }
        if model.status.connected { return "checkmark.circle.fill" }
        if model.status.state == "connecting" { return "arrow.clockwise.circle" }
        return "exclamationmark.circle.fill"
    }

    private var routerStatusColor: Color {
        if !model.configured || model.status.state == "connecting" { return .secondary }
        return model.status.connected ? .accentColor : .red
    }

    private var catalogDisplay: CatalogSyncDisplay {
        catalogSyncDisplay(model.status)
    }

    private var catalogStatusColor: Color {
        switch catalogDisplay.tone {
        case .pending: return .secondary
        case .synchronized: return .accentColor
        case .attention: return .orange
        }
    }

    private var restartAcknowledgeable: Bool {
        model.status.restartRequired && model.status.catalogError.isEmpty
    }

    private var catalogAction: (title: String, help: String, run: () -> Void)? {
        guard restartAcknowledgeable else { return nil }
        if model.status.codexAppServer {
            return ("Restart", "Restart the Codex app server so Codex loads the updated catalog.", { model.restartCodexAppServer() })
        }
        return ("Done", "Use after restarting Codex to clear the catalog reminder.", { model.acknowledgeCodexRestart() })
    }

    private var statusProblems: [String] {
        statusProblemMessages(model.status)
    }

}

struct AccountAllowanceSection: View {
    let accounts: [AccountAllowanceStatus]
    var claudeAccounts: [AccountAllowanceStatus] = []
    var claudeCode = ClaudeCodeReportingStatus()
    let connected: Bool
    var resetInProgress = false
    var onReset: ((AccountAllowanceStatus, AccountResetTicket) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if accounts.isEmpty && claudeAccounts.isEmpty {
                Text(connected ? "No OpenAI accounts connected." : "Account allowances are unavailable while disconnected.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !accounts.isEmpty {
                AccountAllowanceList(accounts: accounts, canReset: connected && !resetInProgress, onReset: onReset)
            }
            if !claudeAccounts.isEmpty {
                AccountAllowanceList(accounts: claudeAccounts) {
                    claudeAllowanceProblem(claudeCode: claudeCode, observedAt: $0.observedAt)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct StatusSummaryRow: View {
    let title: String
    let value: String
    let systemImage: String
    let color: Color
    let actionTitle: String?
    let actionHelp: String?
    let action: (() -> Void)?

    init(
        title: String,
        value: String,
        systemImage: String,
        color: Color,
        actionTitle: String? = nil,
        actionHelp: String? = nil,
        action: (() -> Void)? = nil
    ) {
        self.title = title
        self.value = value
        self.systemImage = systemImage
        self.color = color
        self.actionTitle = actionTitle
        self.actionHelp = actionHelp
        self.action = action
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .foregroundStyle(color)
                .frame(width: 16, alignment: .center)
            Text(title)
                .fontWeight(.medium)
            Spacer(minLength: 16)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                    .help(actionHelp ?? "")
            }
        }
        .font(.system(size: 13))
    }
}

struct AccountAllowanceList: View {
    let accounts: [AccountAllowanceStatus]
    var canReset = false
    var onReset: ((AccountAllowanceStatus, AccountResetTicket) -> Void)?
    var problem: ((AccountAllowanceStatus) -> ClaudeAllowanceProblem?)?

    var body: some View {
        VStack(spacing: 12) {
            ForEach(accounts, id: \.displayID) { account in
                AccountAllowanceRow(account: account, canReset: canReset, onReset: onReset, problem: problem?(account))
            }
        }
    }
}

struct AccountAllowanceRow: View {
    let account: AccountAllowanceStatus
    var canReset = false
    var onReset: ((AccountAllowanceStatus, AccountResetTicket) -> Void)?
    var problem: ClaudeAllowanceProblem?
    @State private var selectedTicket: AccountResetTicket?
    @State private var showingResetConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                HStack(spacing: 6) {
                    ProviderLogo(provider: account.accountProvider)
                        .foregroundStyle(.secondary)
                    Text(account.maskedEmail.isEmpty ? (account.accountProvider == .claude ? "Claude subscription" : "OpenAI account") : account.maskedEmail)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let tickets = account.availableResetTickets(at: timeline.date)
                    HStack(spacing: 8) {
                        if !tickets.isEmpty {
                            HStack(spacing: 2) {
                                ForEach(Array(tickets.enumerated()), id: \.offset) { index, ticket in
                                    Button {
                                        selectedTicket = ticket
                                        showingResetConfirmation = true
                                    } label: {
                                        Image(systemName: "ticket.fill")
                                            .font(.system(size: 13))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 22, height: 24)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!canReset || account.id.isEmpty || onReset == nil)
                                    .help(ticket.expiresAt.map { "Apply one reset · expires \($0.formatted())" } ?? "Apply one banked reset")
                                    .accessibilityLabel("Reset ticket \(index + 1) of \(tickets.count) for \(account.maskedEmail)")
                                }
                            }
                        }
                        if let credits = account.credits {
                            HStack(spacing: 3) {
                                Image(systemName: "centsign.circle.fill")
                                    .font(.system(size: 13))
                                if let amount = credits.amount {
                                    Text(amount)
                                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                }
                            }
                            .foregroundStyle(Color.accentColor)
                            .lineLimit(1)
                            .help("\(credits.label) · used after the allowance runs out")
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("\(credits.label) for \(account.maskedEmail)")
                        }
                    }
                }

                .popover(isPresented: $showingResetConfirmation, arrowEdge: .bottom) {
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        VStack(alignment: .leading, spacing: 12) {
                            Label("Apply one reset?", systemImage: "ticket.fill")
                                .font(.headline)
                            Text("Use one banked reset for \(account.maskedEmail).")
                                .fixedSize(horizontal: false, vertical: true)
                            Text("This uses one ticket to reset an eligible Codex allowance.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            HStack {
                                Spacer()
                                Button("Cancel") { showingResetConfirmation = false }
                                    .keyboardShortcut(.cancelAction)
                                Button("Apply Reset") {
                                    showingResetConfirmation = false
                                    if let ticket = selectedTicket { onReset?(account, ticket) }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(!canReset || !account.availableResetTickets(at: timeline.date).contains(where: { $0.id == selectedTicket?.id }))
                            }
                        }
                        .padding(16)
                        .frame(width: 280)
                    }
                }
                Spacer(minLength: 10)
                HStack(spacing: 4) {
                    accountTypeText
                        .font(.caption2)
                        .lineLimit(1)
                    if account.primary {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(Color.accentColor)
                            .help("Primary account")
                            .accessibilityLabel("Primary")
                    }
                }
            }

            if let problem {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(LocalizedStringKey(problem.menuText))
                        .foregroundStyle(.secondary)
                }
                .font(.caption)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }

            if let mainWindow {
                AllowanceWindowRow(
                    window: mainWindow,
                    tint: allowanceColor(for: clampedRemaining(mainWindow)),
                    height: 1,
                    resetDescription: resetDescription(for: mainWindow.resetAt),
                    accessibilityName: "\(account.maskedEmail) \(mainWindow.label) allowance"
                )

                ForEach(Array(secondaryWindows.enumerated()), id: \.offset) { _, window in
                    AllowanceWindowRow(
                        window: window,
                        tint: allowanceColor(for: clampedRemaining(window)),
                        height: 1,
                        resetDescription: resetDescription(for: window.resetAt),
                        accessibilityName: "\(account.maskedEmail) \(window.label) allowance"
                    )
                }
            } else {
                Text("Allowance unavailable")
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
    }

    private var displayedWindows: [AccountQuotaWindowStatus] {
        var windows = account.quotaWindows
        if windows.isEmpty, let resetAt = account.quotaResetAt {
            windows = [AccountQuotaWindowStatus(label: "Allowance", remaining: account.quotaRemaining, resetAt: resetAt)]
        }
        // A stale reading has no meaningful pace.
        if problem != nil {
            for index in windows.indices { windows[index].paceStatus = "" }
        }
        return windows
    }

    private var mainWindow: AccountQuotaWindowStatus? { displayedWindows.first }
    private var secondaryWindows: ArraySlice<AccountQuotaWindowStatus> { displayedWindows.dropFirst() }

    private func clampedRemaining(_ window: AccountQuotaWindowStatus) -> Double {
        min(max(window.remaining, 0), 100)
    }

    private func allowanceColor(for remaining: Double) -> Color {
        if account.paused || problem != nil { return .secondary }
        if remaining <= 10 { return .red }
        if remaining <= 25 { return .orange }
        return .accentColor
    }

    private var accountTypeDescription: String {
        var parts: [String] = []
        if !account.plan.isEmpty { parts.append(account.plan.uppercased()) }
        if account.paused {
            parts.append("PAUSED")
        } else if account.needsSignIn {
            parts.append("SIGN-IN NEEDED")
        } else if !account.status.isEmpty && account.status != "ready" {
            parts.append(account.status.uppercased())
        }
        return parts.joined(separator: " · ")
    }

    /// The reading's age turns orange while the allowance is not updating.
    private var accountTypeText: Text {
        let description = Text(accountTypeDescription).foregroundColor(.secondary)
        guard let observedAt = account.observedAt else { return description }
        var age = Text(observationAge(since: observedAt))
        age = problem == nil ? age.foregroundColor(.secondary) : age.foregroundColor(.orange).fontWeight(.semibold)
        return accountTypeDescription.isEmpty ? age : description + Text(" · ").foregroundColor(.secondary) + age
    }

    private func resetDescription(for resetAt: Date?) -> String? {
        guard let resetAt else { return nil }
        let interval = resetAt.timeIntervalSinceNow
        guard interval > 0 else { return "Reset pending" }

        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        formatter.zeroFormattingBehavior = .dropAll
        if interval >= 24 * 60 * 60 {
            formatter.allowedUnits = [.day, .hour]
        } else if interval >= 60 * 60 {
            formatter.allowedUnits = [.hour, .minute]
        } else {
            formatter.allowedUnits = [.minute]
        }
        guard let duration = formatter.string(from: max(interval, 60)) else { return nil }
        return "Reset \(duration)"
    }
}

private struct AllowanceWindowRow: View {
    let window: AccountQuotaWindowStatus
    let tint: Color
    let height: CGFloat
    let resetDescription: String?
    let accessibilityName: String

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Text(displayLabel)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(Int(clampedRemaining.rounded()))% available")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .center)
                Text(resetDescription ?? "")
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)

            AllowanceProgressBar(
                window: window,
                tint: tint,
                height: height,
                accessibilityName: accessibilityName
            )
        }
    }

    private var clampedRemaining: Double {
        min(max(window.remaining, 0), 100)
    }

    private var displayLabel: String {
        switch window.label.lowercased() {
        case "5 hours", "5 hour", "5-hour": return "5-HOUR"
        case "spark · 5 hours": return "SPARK · 5-HOUR"
        default: return window.label.uppercased()
        }
    }
}

private struct AllowanceProgressBar: View {
    let window: AccountQuotaWindowStatus
    let tint: Color
    let height: CGFloat
    let accessibilityName: String

    var body: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 0)
            ZStack(alignment: .leading) {
                Rectangle().fill(Color.secondary.opacity(0.22))
                Rectangle()
                    .fill(tint)
                    .frame(width: width * CGFloat(clamped(window.remaining)) / 100)
            }
            .frame(height: height)
            .overlay(alignment: .leading) {
                if !window.paceStatus.isEmpty, let marker = window.paceMarkerPercent {
                    Rectangle()
                        .fill(Color.primary.opacity(0.9))
                        .frame(width: markerWidth, height: max(height + 5, 7))
                        .offset(x: markerOffset(marker, width: width))
                        .accessibilityHidden(true)
                }
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(accessibilityValue)
        .help(paceDescription)
    }

    private var accessibilityValue: String {
        var value = "\(Int(clamped(window.remaining).rounded())) percent remaining"
        if window.paceStatus == "on_pace" { value += ", on pace" }
        if window.paceStatus == "too_fast" { value += ", going fast" }
        return value
    }

    private var paceDescription: String {
        guard !window.paceStatus.isEmpty, let marker = window.paceMarkerPercent else {
            return "Pace unavailable without a current reset time and window duration."
        }
        return String(format: "Ideal remaining: %.1f%% · Usage buffer: %+.1f percentage points", marker, window.paceBufferPercent)
    }

    private func markerOffset(_ marker: Double, width: CGFloat) -> CGFloat {
        guard width > markerWidth else { return 0 }
        let position = width * CGFloat(clamped(marker)) / 100
        return min(max(position - markerWidth / 2, 0), width - markerWidth)
    }

    private var markerWidth: CGFloat { 1.5 }

    private func clamped(_ value: Double) -> Double {
        min(max(value, 0), 100)
    }
}

@available(macOS 14.0, *)
private struct OpenSettingsButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        MenuActionButton("Settings…", systemImage: "gearshape") {
            // Opening the menu-bar HUD does not activate the app. Activate it
            // explicitly so Settings appears in front of other apps' windows.
            NSApp.activate(ignoringOtherApps: true)
            openSettings()
        }
    }
}

private struct MenuActionButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void

    init(_ title: String, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            MenuActionLabel(title, systemImage: systemImage)
        }
        .buttonStyle(.plain)
    }
}

private struct MenuActionLabel: View {
    let title: String
    let systemImage: String

    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovering = false

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 0) {
            MenuIconTitle(title, systemImage: systemImage)
            Spacer(minLength: 8)
        }
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovering && isEnabled ? Color.primary.opacity(0.08) : .clear)
        }
        .contentShape(Rectangle())
        .opacity(isEnabled ? 1 : 0.42)
        .onHover { isHovering = $0 }
    }
}

private struct MenuIconTitle: View {
    let title: String
    let systemImage: String

    init(_ title: String, systemImage: String) {
        self.title = title
        self.systemImage = systemImage
    }

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .regular))
                .symbolRenderingMode(.monochrome)
                .frame(width: 18, height: 18, alignment: .center)
            Text(title)
        }
    }
}

#if DEBUG
@MainActor
private struct RouterMenuViewPreviews: PreviewProvider {
    static var previews: some View {
        Group {
            RouterMenuView(model: mixedWindowsModel, checkForUpdates: {})
                .previewDisplayName("Weekly-only Pro and two-window Plus")
            RouterMenuView(model: edgeCasesModel, checkForUpdates: {})
                .previewDisplayName("Going fast and unavailable")
        }
    }

    private static var mixedWindowsModel: HelperModel {
        let now = Date()
        let model = HelperModel()
        var status = previewStatus()
        status.accounts = [
            previewAccount(
                email: "h***o@t***.com",
                plan: "pro",
                primary: true,
                windows: [
                    AccountQuotaWindowStatus(
                        label: "Weekly", remaining: 97, durationMinutes: 10_080,
                        resetAt: now.addingTimeInterval(6 * 24 * 60 * 60 + 5 * 60 * 60),
                        paceStatus: "on_pace", paceMarkerPercent: 88.7, paceBufferPercent: 8.3
                    ),
                    AccountQuotaWindowStatus(
                        label: "Spark · 5 hours", remaining: 75, durationMinutes: 300,
                        resetAt: now.addingTimeInterval(3 * 60 * 60),
                        paceStatus: "on_pace", paceMarkerPercent: 60, paceBufferPercent: 15
                    )
                ]
            ),
            previewAccount(
                email: "s***a@q***.com",
                plan: "plus",
                windows: [
                    AccountQuotaWindowStatus(
                        label: "Weekly", remaining: 100, durationMinutes: 10_080,
                        resetAt: now.addingTimeInterval(6 * 24 * 60 * 60 + 5 * 60 * 60),
                        paceStatus: "on_pace", paceMarkerPercent: 88.7, paceBufferPercent: 11.3
                    ),
                    AccountQuotaWindowStatus(
                        label: "5 hours", remaining: 64, durationMinutes: 300,
                        resetAt: now.addingTimeInterval(2 * 60 * 60 + 13 * 60),
                        paceStatus: "on_pace", paceMarkerPercent: 44.3, paceBufferPercent: 19.7
                    )
                ]
            )
        ]
        var claude = previewAccount(
            email: "b***s@g***.com",
            plan: "",
            windows: [
                AccountQuotaWindowStatus(
                    label: "Weekly", remaining: 36, durationMinutes: 10_080,
                    resetAt: now.addingTimeInterval(4 * 24 * 60 * 60),
                    paceStatus: "too_fast", paceMarkerPercent: 54, paceBufferPercent: -18
                ),
                AccountQuotaWindowStatus(
                    label: "5 hours", remaining: 91, durationMinutes: 300,
                    resetAt: now.addingTimeInterval(4 * 60 * 60),
                    paceStatus: "on_pace", paceMarkerPercent: 83.7, paceBufferPercent: 7.3
                )
            ]
        )
        claude.observedAt = now.addingTimeInterval(-4 * 60)
        claude.provider = AccountProvider.claude.rawValue
        status.claudeAccounts = [claude]
        model.applyPreviewStatus(status)
        return model
    }

    private static var edgeCasesModel: HelperModel {
        let now = Date()
        let model = HelperModel()
        var status = previewStatus()
        status.accounts = [
            previewAccount(
                email: "long-account-name@example.com",
                plan: "plus",
                primary: true,
                windows: [
                    AccountQuotaWindowStatus(
                        label: "Weekly", remaining: 61, durationMinutes: 10_080,
                        resetAt: now.addingTimeInterval(5 * 24 * 60 * 60),
                        paceStatus: "too_fast", paceMarkerPercent: 71.4, paceBufferPercent: -10.4
                    ),
                    AccountQuotaWindowStatus(label: "5 hours", remaining: 82)
                ]
            ),
            previewAccount(email: "no-windows@example.com", plan: "pro", windows: [])
        ]
        var claude = previewAccount(
            email: "s***a@g***.com",
            plan: "",
            windows: [
                AccountQuotaWindowStatus(label: "Weekly", remaining: 100, durationMinutes: 10_080),
                AccountQuotaWindowStatus(label: "5 hours", remaining: 100, durationMinutes: 300)
            ]
        )
        claude.observedAt = now.addingTimeInterval(-3 * 24 * 60 * 60)
        claude.provider = AccountProvider.claude.rawValue
        status.claudeAccounts = [claude]
        status.claudeCode.usageCheckError = "the Claude Code command line tool is signed out; run claude auth login"
        status.claudeCode.usageCheckIssue = "signed_out"
        model.applyPreviewStatus(status)
        return model
    }

    private static func previewStatus() -> HelperStatus {
        var status = HelperStatus()
        status.state = "connected"
        status.connected = true
        status.catalogSynced = true
        status.provider = "openai"
        status.model = "gpt-5.6-terra"
        return status
    }

    private static func previewAccount(
        email: String,
        plan: String,
        primary: Bool = false,
        windows: [AccountQuotaWindowStatus]
    ) -> AccountAllowanceStatus {
        var account = AccountAllowanceStatus()
        account.maskedEmail = email
        account.plan = plan
        account.status = "ready"
        account.primary = primary
        account.quotaWindows = windows
        return account
    }
}
#endif
