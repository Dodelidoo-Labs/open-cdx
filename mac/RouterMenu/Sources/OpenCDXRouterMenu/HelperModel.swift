import AppKit
import Combine
import Foundation
import ServiceManagement

let openCDXApplicationIdentifier = "com.dodelidoo.opencdx"

func isOpenCDXOAuthURL(_ url: URL) -> Bool {
    url.scheme == openCDXApplicationIdentifier && url.host == "oauth" && url.path == "/openai/start"
}

struct AccountQuotaWindowStatus: Codable {
    var label = "Allowance"
    var remaining = 0.0
    var durationMinutes = 0
    var resetAt: Date?
    var paceStatus = ""
    var paceMarkerPercent: Double?
    var paceBufferPercent = 0.0

    enum CodingKeys: String, CodingKey {
        case label, remaining
        case durationMinutes = "duration_minutes"
        case resetAt = "reset_at"
        case paceStatus = "pace_status"
        case paceMarkerPercent = "pace_marker_percent"
        case paceBufferPercent = "pace_buffer_percent"
    }

    init(
        label: String = "Allowance",
        remaining: Double = 0,
        durationMinutes: Int = 0,
        resetAt: Date? = nil,
        paceStatus: String = "",
        paceMarkerPercent: Double? = nil,
        paceBufferPercent: Double = 0
    ) {
        self.label = label
        self.remaining = remaining
        self.durationMinutes = durationMinutes
        self.resetAt = resetAt
        self.paceStatus = paceStatus
        self.paceMarkerPercent = paceMarkerPercent
        self.paceBufferPercent = paceBufferPercent
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        label = try container.decodeIfPresent(String.self, forKey: .label) ?? "Allowance"
        remaining = try container.decodeIfPresent(Double.self, forKey: .remaining) ?? 0
        durationMinutes = try container.decodeIfPresent(Int.self, forKey: .durationMinutes) ?? 0
        resetAt = try container.decodeIfPresent(Date.self, forKey: .resetAt)
        paceStatus = try container.decodeIfPresent(String.self, forKey: .paceStatus) ?? ""
        paceMarkerPercent = try container.decodeIfPresent(Double.self, forKey: .paceMarkerPercent)
        paceBufferPercent = try container.decodeIfPresent(Double.self, forKey: .paceBufferPercent) ?? 0
    }
}

struct AccountResetTicket: Codable {
    var id: String?
    var expiresAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case expiresAt = "expires_at"
    }
}

/// Codex credits that keep an account usable after its allowance runs out.
struct AccountCredits: Codable, Equatable {
    var unlimited = false
    var balance: String?

    enum CodingKeys: String, CodingKey {
        case unlimited, balance
    }

    init(unlimited: Bool = false, balance: String? = nil) {
        self.unlimited = unlimited
        self.balance = balance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        unlimited = try container.decodeIfPresent(Bool.self, forKey: .unlimited) ?? false
        balance = try container.decodeIfPresent(String.self, forKey: .balance)
    }

    /// Compact amount shown beside the credits icon: grouped digits, "∞" for
    /// unlimited, or nil when OpenAI does not disclose the balance.
    var amount: String? {
        if unlimited { return "∞" }
        guard let balance, !balance.isEmpty else { return nil }
        return Int(balance).map { $0.formatted(.number) } ?? balance
    }

    var label: String {
        if unlimited { return "Unlimited Codex credits" }
        switch amount {
        case "1", "<1": return "\(amount ?? "") Codex credit"
        case let amount?: return "\(amount) Codex credits"
        default: return "Codex credits available"
        }
    }
}

struct AccountAllowanceStatus: Codable {
    var id = ""
    var provider = AccountProvider.openAI.rawValue
    var accountProvider: AccountProvider { AccountProvider(rawValue: provider) ?? .openAI }
    var resetTickets: [AccountResetTicket]?
    var credits: AccountCredits?
    var displayID: String { id.isEmpty ? maskedEmail : id }
    /// OpenAI ended this account's sign-in (for example an expired refresh
    /// token on a 2FA account); only a new login can bring it back.
    var needsSignIn: Bool { accountProvider == .openAI && status == "reauthentication_required" }

    func availableResetTickets(at date: Date) -> [AccountResetTicket] {
        let tickets = resetTickets ?? Array(repeating: AccountResetTicket(), count: min(1000, max(0, resetCredits)))
        return tickets.filter { $0.expiresAt.map { $0 > date } ?? true }
    }
    var maskedEmail = ""
    var plan = ""
    var status = ""
    var paused = false
    var primary = false
    var quotaRemaining = 0.0
    var quotaResetAt: Date?
    var quotaWindows: [AccountQuotaWindowStatus] = []
    var resetCredits = 0
    /// Set for observed Claude subscriptions, whose readings arrive only while
    /// Claude Code is in use.
    var observedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, provider, plan, status, paused, primary
        case resetTickets = "reset_tickets"
        case credits
        case maskedEmail = "masked_email"
        case quotaRemaining = "quota_remaining"
        case quotaResetAt = "quota_reset_at"
        case quotaWindows = "quota_windows"
        case resetCredits = "reset_credits"
        case observedAt = "observed_at"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? AccountProvider.openAI.rawValue
        resetTickets = try container.decodeIfPresent([AccountResetTicket].self, forKey: .resetTickets)
        credits = try container.decodeIfPresent(AccountCredits.self, forKey: .credits)
        maskedEmail = try container.decodeIfPresent(String.self, forKey: .maskedEmail) ?? ""
        plan = try container.decodeIfPresent(String.self, forKey: .plan) ?? ""
        status = try container.decodeIfPresent(String.self, forKey: .status) ?? ""
        paused = try container.decodeIfPresent(Bool.self, forKey: .paused) ?? false
        primary = try container.decodeIfPresent(Bool.self, forKey: .primary) ?? false
        quotaRemaining = try container.decodeIfPresent(Double.self, forKey: .quotaRemaining) ?? 0
        quotaResetAt = try container.decodeIfPresent(Date.self, forKey: .quotaResetAt)
        quotaWindows = try container.decodeIfPresent([AccountQuotaWindowStatus].self, forKey: .quotaWindows) ?? []
        resetCredits = try container.decodeIfPresent(Int.self, forKey: .resetCredits) ?? 0
        observedAt = try container.decodeIfPresent(Date.self, forKey: .observedAt)
    }
}

struct ClaudeCodeReportingStatus: Codable {
    var lastTelemetryAt: Date?
    var lastStatusLineAt: Date?
    var lastUploadAt: Date?
    var pendingRequests = 0
    var lastError = ""
    var lastUsageCheckAt: Date?
    var usageCheckError = ""
    var usageCheckIssue = ""

    enum CodingKeys: String, CodingKey {
        case lastTelemetryAt = "last_telemetry_at"
        case lastStatusLineAt = "last_status_line_at"
        case lastUploadAt = "last_upload_at"
        case pendingRequests = "pending_requests"
        case lastError = "last_error"
        case lastUsageCheckAt = "last_usage_check_at"
        case usageCheckError = "usage_check_error"
        case usageCheckIssue = "usage_check_issue"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lastTelemetryAt = try container.decodeIfPresent(Date.self, forKey: .lastTelemetryAt)
        lastStatusLineAt = try container.decodeIfPresent(Date.self, forKey: .lastStatusLineAt)
        lastUploadAt = try container.decodeIfPresent(Date.self, forKey: .lastUploadAt)
        pendingRequests = try container.decodeIfPresent(Int.self, forKey: .pendingRequests) ?? 0
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        lastUsageCheckAt = try container.decodeIfPresent(Date.self, forKey: .lastUsageCheckAt)
        usageCheckError = try container.decodeIfPresent(String.self, forKey: .usageCheckError) ?? ""
        usageCheckIssue = try container.decodeIfPresent(String.self, forKey: .usageCheckIssue) ?? ""
    }

    var lastActivityAt: Date? {
        [lastTelemetryAt, lastStatusLineAt].compactMap { $0 }.max()
    }
}

struct HelperStatus: Codable {
    var state = "disconnected"
    var connected = false
    var enrollmentRequired = false
    var activeRequests = 0
    var routerURL = ""
    var deviceName = ""
    var accounts: [AccountAllowanceStatus] = []
    var provider = ""
    var model = ""
    var account = ""
    var quotaRemaining = 0.0
    var quotaResetAt: Date?
    var catalogSynced = false
    var catalogUpdated: Date?
    var catalogError = ""
    var catalogErrorAt: Date?
    var restartRequired = false
    /// Codex's app-server daemon is running; it, not the codex command, has to
    /// restart to load a new catalog.
    var codexAppServer = false
    var catalogChanged: Bool?
    var lastRequestAt: Date?
    var lastError = ""
    var claudeAccounts: [AccountAllowanceStatus] = []
    var claudeCode = ClaudeCodeReportingStatus()

    enum CodingKeys: String, CodingKey {
        case state, connected, accounts, provider, model, account
        case claudeAccounts = "claude_accounts"
        case claudeCode = "claude_code"
        case activeRequests = "active_requests"
        case enrollmentRequired = "enrollment_required"
        case routerURL = "router_url"
        case deviceName = "device_name"
        case quotaRemaining = "quota_remaining"
        case quotaResetAt = "quota_reset_at"
        case catalogSynced = "catalog_synced"
        case catalogUpdated = "catalog_updated_at"
        case catalogError = "catalog_error"
        case catalogErrorAt = "catalog_error_at"
        case restartRequired = "codex_restart_required"
        case codexAppServer = "codex_app_server"
        case catalogChanged = "catalog_changed"
        case lastRequestAt = "last_request_at"
        case lastError = "last_error"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        state = try container.decodeIfPresent(String.self, forKey: .state) ?? "disconnected"
        connected = try container.decodeIfPresent(Bool.self, forKey: .connected) ?? false
        enrollmentRequired = try container.decodeIfPresent(Bool.self, forKey: .enrollmentRequired) ?? false
        activeRequests = try container.decodeIfPresent(Int.self, forKey: .activeRequests) ?? 0
        routerURL = try container.decodeIfPresent(String.self, forKey: .routerURL) ?? ""
        deviceName = try container.decodeIfPresent(String.self, forKey: .deviceName) ?? ""
        accounts = try container.decodeIfPresent([AccountAllowanceStatus].self, forKey: .accounts) ?? []
        provider = try container.decodeIfPresent(String.self, forKey: .provider) ?? ""
        model = try container.decodeIfPresent(String.self, forKey: .model) ?? ""
        account = try container.decodeIfPresent(String.self, forKey: .account) ?? ""
        quotaRemaining = try container.decodeIfPresent(Double.self, forKey: .quotaRemaining) ?? 0
        quotaResetAt = try container.decodeIfPresent(Date.self, forKey: .quotaResetAt)
        catalogSynced = try container.decodeIfPresent(Bool.self, forKey: .catalogSynced) ?? false
        catalogUpdated = try container.decodeIfPresent(Date.self, forKey: .catalogUpdated)
        catalogError = try container.decodeIfPresent(String.self, forKey: .catalogError) ?? ""
        catalogErrorAt = try container.decodeIfPresent(Date.self, forKey: .catalogErrorAt)
        restartRequired = try container.decodeIfPresent(Bool.self, forKey: .restartRequired) ?? false
        codexAppServer = try container.decodeIfPresent(Bool.self, forKey: .codexAppServer) ?? false
        catalogChanged = try container.decodeIfPresent(Bool.self, forKey: .catalogChanged)
        lastRequestAt = try container.decodeIfPresent(Date.self, forKey: .lastRequestAt)
        lastError = try container.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        claudeAccounts = try container.decodeIfPresent([AccountAllowanceStatus].self, forKey: .claudeAccounts) ?? []
        claudeCode = try container.decodeIfPresent(ClaudeCodeReportingStatus.self, forKey: .claudeCode) ?? ClaudeCodeReportingStatus()
    }
}

func enrollmentRouterIdentity(_ value: String) -> String? {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var url = URLComponents(string: trimmed),
          let scheme = url.scheme?.lowercased(), ["https", "http"].contains(scheme),
          let host = url.host?.lowercased(), !host.isEmpty,
          url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
    url.scheme = scheme
    url.host = host
    if (scheme == "https" && url.port == 443) || (scheme == "http" && url.port == 80) { url.port = nil }
    while url.path.hasSuffix("/") { url.path.removeLast() }
    return url.string
}

func enrollmentRequestAllowed(routerURL: String, configuredRouterURL: String, deviceID: String,
                              status: HelperStatus, inProgress: Bool) -> Bool {
    guard !inProgress, let target = enrollmentRouterIdentity(routerURL) else { return false }
    if target == enrollmentRouterIdentity(status.routerURL), status.connected { return false }
    guard !deviceID.isEmpty, target == enrollmentRouterIdentity(configuredRouterURL) else { return true }
    // A timeout or daemon restart does not mean the server removed this enrollment.
    return target == enrollmentRouterIdentity(status.routerURL) && status.enrollmentRequired
}

func operationAfterApplyingStatus(_ operation: String, status: HelperStatus) -> String {
    if status.connected && (operation == "Device approved. Connecting…" || operation == "Helper updated. Reconnecting…") {
        return ""
    }
    return operation
}

func catalogRefreshMessage(changed: Bool?, restartRequired: Bool, appServer: Bool = false) -> String {
    let changed = changed ?? restartRequired
    let restart = appServer ? "Restart the Codex app server" : "Restart Codex"
    if changed {
        return restartRequired
            ? "Catalog refreshed; changes found. \(restart) to load them."
            : "Catalog refreshed; changes found."
    }
    return restartRequired
        ? "Catalog refreshed; no new changes found. \(restart) to load pending changes."
        : "Catalog refreshed; no changes found."
}

enum CatalogSyncTone: Equatable {
    case pending, synchronized, attention
}

struct CatalogSyncDisplay: Equatable {
    let label: String
    let systemImage: String
    let tone: CatalogSyncTone
}

/// A failed sync outranks the restart reminder: Codex keeps the last good
/// catalog, so restarting would not bring in anything new.
func catalogSyncDisplay(_ status: HelperStatus) -> CatalogSyncDisplay {
    if !status.catalogError.isEmpty {
        return CatalogSyncDisplay(label: "Not updating", systemImage: "exclamationmark.triangle.fill", tone: .attention)
    }
    if !status.catalogSynced {
        return CatalogSyncDisplay(label: "Pending", systemImage: "clock", tone: .pending)
    }
    if status.restartRequired {
        return CatalogSyncDisplay(
            label: status.codexAppServer ? "Restart app server" : "Restart Codex",
            systemImage: "exclamationmark.triangle.fill",
            tone: .attention
        )
    }
    return CatalogSyncDisplay(label: "Synchronized", systemImage: "checkmark.circle.fill", tone: .synchronized)
}

/// Problems shown under the status rows, each once. A forced refresh reports
/// its catalog failure in both fields.
func statusProblemMessages(_ status: HelperStatus) -> [String] {
    var messages: [String] = []
    for message in [status.lastError, status.catalogError] {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty && !messages.contains(trimmed) {
            messages.append(trimmed)
        }
    }
    return messages
}

func routerOperationsAvailable(configured: Bool, connected: Bool) -> Bool {
    configured && connected
}

struct UsageHistoryPreview: Decodable, Equatable {
    let filesScanned: Int
    let eventsImported: Int
    let rowsFound: Int
    let routedRequests: Int64
    let nativeRequests: Int64
    let duplicateEvents: Int
    let malformedLines: Int

    enum CodingKeys: String, CodingKey {
        case filesScanned = "files_scanned"
        case eventsImported = "events_imported"
        case rowsFound = "rows_found"
        case routedRequests = "routed_requests"
        case nativeRequests = "native_requests"
        case duplicateEvents = "duplicate_events_skipped"
        case malformedLines = "malformed_lines_skipped"
    }
}

func defaultCodexHomePath(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> String {
    homeDirectory.appendingPathComponent(".codex", isDirectory: true).standardizedFileURL.path
}

func usageHistoryHelperArguments(codexHome: String, preview: Bool) -> [String] {
    var arguments = ["reconcile-usage", "--codex-home", codexHome]
    if preview { arguments.append("--preview-json") }
    return arguments
}

func usageHistoryPreviewMessage(_ preview: UsageHistoryPreview, codexHome: String) -> String {
    var message = """
    Source: \(codexHome)

    Scanned \(preview.filesScanned.formatted()) rollout files and found \(preview.eventsImported.formatted()) usage events across \(preview.rowsFound.formatted()) usage rows:
    • \(preview.routedRequests.formatted()) routed
    • \(preview.nativeRequests.formatted()) native (not routed)
    """
    if preview.duplicateEvents > 0 || preview.malformedLines > 0 {
        message += "\n\nSkipped copied events: \(preview.duplicateEvents.formatted()) · malformed records: \(preview.malformedLines.formatted())."
    }
    message += "\n\nOnly aggregate dates, providers, models, routing classifications, request counts, and token counters will be sent. Only this Mac’s router telemetry will be replaced. Other machines’ history will be preserved; prompts, responses, paths, credentials, and account identifiers are never imported."
    return message
}

struct ClaudeSetupPreview: Decodable, Equatable {
    var settingsPath = ""
    var action = "install"
    var installed = false
    var alreadyApplied = false
    var changes: [String] = []
    var conflicts: [String] = []
    var wrapsStatusLine = ""
    var restartReminder = ""

    enum CodingKeys: String, CodingKey {
        case action, installed, changes, conflicts
        case settingsPath = "settings_path"
        case alreadyApplied = "already_applied"
        case wrapsStatusLine = "wraps_status_line"
        case restartReminder = "restart_reminder"
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        settingsPath = try container.decodeIfPresent(String.self, forKey: .settingsPath) ?? ""
        action = try container.decodeIfPresent(String.self, forKey: .action) ?? "install"
        installed = try container.decodeIfPresent(Bool.self, forKey: .installed) ?? false
        alreadyApplied = try container.decodeIfPresent(Bool.self, forKey: .alreadyApplied) ?? false
        changes = try container.decodeIfPresent([String].self, forKey: .changes) ?? []
        conflicts = try container.decodeIfPresent([String].self, forKey: .conflicts) ?? []
        wrapsStatusLine = try container.decodeIfPresent(String.self, forKey: .wrapsStatusLine) ?? ""
        restartReminder = try container.decodeIfPresent(String.self, forKey: .restartReminder) ?? ""
    }
}

struct ClaudeHistoryPreview: Decodable, Equatable {
    let home: String
    let filesScanned: Int
    let requests: Int
    let models: Int
    let inputTokens: Int64
    let outputTokens: Int64

    enum CodingKeys: String, CodingKey {
        case home, requests, models
        case filesScanned = "files_scanned"
        case inputTokens = "input_tokens"
        case outputTokens = "output_tokens"
    }
}

enum ClaudeCodeReporting: Equatable {
    case notConnected, waiting, reporting, uploadPending

    var label: String {
        switch self {
        case .notConnected: return "Not Connected"
        case .waiting: return "Waiting for Usage"
        case .reporting: return "Reporting"
        case .uploadPending: return "Upload Pending"
        }
    }
}

/// Claude Code reports only while a session is active, so a quiet period is
/// normal and is not treated as an error.
func claudeCodeReporting(installed: Bool, status: HelperStatus, now: Date = Date()) -> ClaudeCodeReporting {
    guard installed else { return .notConnected }
    if !status.claudeCode.lastError.isEmpty && status.claudeCode.pendingRequests > 0 { return .uploadPending }
    if let last = status.claudeCode.lastActivityAt, now.timeIntervalSince(last) < 15 * 60 { return .reporting }
    return .waiting
}

/// Why the Claude allowance stopped updating. The helper's usage check failed
/// and no other source, such as a terminal session's status line, has kept
/// the reading fresh.
struct ClaudeAllowanceProblem: Equatable {
    let issue: String
    let error: String

    var menuText: String {
        switch issue {
        case "signed_out": return "Not updating: the Claude command line tool is signed out. Run `claude auth login` in Terminal."
        case "no_plan": return "Not updating: Claude Code is signed in without a Pro or Max plan."
        case "not_installed": return "Not updating: the Claude command line tool is not installed."
        case "unrecognized": return "Not updating: this Claude Code version prints the allowance in a form OpenCDX cannot read yet."
        default: return "Not updating: the Claude usage check failed."
        }
    }

    var settingsText: String {
        switch issue {
        case "signed_out": return "The Claude command line tool is signed out. Run `claude auth login` in Terminal, then choose Check Now."
        case "no_plan": return "Claude Code is signed in without a Pro or Max plan. Run `claude auth login` with your plan account, then choose Check Now."
        case "not_installed": return "The Claude command line tool is not installed. Install Claude Code, sign in with `claude`, then choose Check Now."
        case "unrecognized": return "This Claude Code version prints the allowance in a form OpenCDX cannot read yet. Check for an OpenCDX update."
        default: return "The usage check failed: \(error)"
        }
    }
}

/// A failed check matters only once the reading is older than 15 minutes.
func claudeAllowanceProblem(claudeCode: ClaudeCodeReportingStatus, observedAt: Date?, now: Date = Date()) -> ClaudeAllowanceProblem? {
    guard !claudeCode.usageCheckError.isEmpty else { return nil }
    if let observedAt, now.timeIntervalSince(observedAt) < 15 * 60 { return nil }
    return ClaudeAllowanceProblem(issue: claudeCode.usageCheckIssue, error: claudeCode.usageCheckError)
}

func claudeSetupConfirmationMessage(_ preview: ClaudeSetupPreview) -> String {
    var message = "Settings file: \(preview.settingsPath)\n\n" + preview.changes.map { "• \($0)" }.joined(separator: "\n")
    if preview.action == "install" {
        if !preview.wrapsStatusLine.isEmpty {
            message += "\n\nYour current status line keeps showing exactly as before."
        }
        message += "\n\nOpenCDX receives only model IDs, request IDs, token counts, and plan allowance percentages. Prompts, responses, file paths, and Claude credentials are never read or sent. The previous file is kept next to it as settings.json.opencdx-backup."
        if !preview.restartReminder.isEmpty { message += "\n\n" + preview.restartReminder }
    }
    return message
}

func claudeHistoryPreviewMessage(_ preview: ClaudeHistoryPreview) -> String {
    """
    Source: \(preview.home)

    Found \(preview.requests.formatted()) Claude Code requests across \(preview.models.formatted()) models in \(preview.filesScanned.formatted()) transcript files.

    Only request IDs, timestamps, model IDs, and token counts will be sent. Requests the server already recorded are skipped, so importing again never double-counts. Prompts, responses, paths, and credentials are never imported.
    """
}

@MainActor
final class HelperModel: ObservableObject {
    @Published var status = HelperStatus()
    @Published private(set) var operation = ""
    @Published var routerURL = UserDefaults.standard.string(forKey: "routerURL") ?? "https://router.example.com"
    @Published var deviceName = UserDefaults.standard.string(forKey: "deviceName") ?? (Host.current().localizedName ?? "Codex Mac")
    @Published var insecureDevelopment = UserDefaults.standard.bool(forKey: "insecureDevelopment")
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled
    @Published private(set) var configured = false
    @Published private(set) var accountLoginInProgress = false
    @Published private(set) var resetAccountID: String?
    @Published private(set) var activityPulsePhase = false
    @Published private(set) var usageReconciliationInProgress = false
    @Published private(set) var telemetryResetInProgress = false
    @Published private(set) var enrollmentInProgress = false
    @Published private(set) var configuredRouterURL = ""
    @Published private(set) var configuredDeviceID = ""
    @Published private(set) var claudeSetup: ClaudeSetupPreview?
    @Published private(set) var claudeOperationInProgress = false

    private var timer: AnyCancellable?
    private var activityTimer: AnyCancellable?
    private var activityRequestInFlight = false
    private var helperHealthURL: URL?
    private var daemonProcess: Process?
    private var pairing = UserDefaults.standard.bool(forKey: "pairingPending")
    private var restartingDaemon = false
    private var started = false
    private var historyPromptVisible = false
    private var operationGeneration: UInt = 0
    private var resetStatusGeneration: UInt = 0
    private let historyImportDecisionKey = "usageHistoryImportDecisionMade"
    private var claudeSetupCheckedAt = Date.distantPast
    private var bundledHelperBuild: String?
    private var bundledHelperBuildRequested = false
    private var staleDaemonReplaced = false

    private static let confirmationDuration: TimeInterval = 7
    private static let errorDuration: TimeInterval = 12

    var inferenceActive: Bool { status.activeRequests > 0 }

    var claudeReporting: ClaudeCodeReporting {
        claudeCodeReporting(installed: claudeSetup?.installed ?? false, status: status)
    }

    var routerStatusLabel: String {
        if !configured { return "Setup Required" }
        if inferenceActive { return "Responding" }
        return status.connected ? "Connected" : status.state.capitalized
    }

    func start() {
        guard !started else { return }
        started = true
        configured = helperConfigurationExists
        updateHelperHealthURL()
        if configured {
            startDaemon()
            status.state = "connecting"
            status.lastError = ""
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                self?.refreshStatus()
                self?.refreshClaudeSetup()
            }
        } else {
            markSetupRequired()
        }
        timer = Timer.publish(every: 8, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.tick() }
        activityTimer = Timer.publish(every: 0.75, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in self?.activityTick() }
    }

#if DEBUG
    func applyPreviewStatus(_ previewStatus: HelperStatus) {
        configured = true
        status = previewStatus
        setOperation("")
    }
#endif

    var canRequestEnrollment: Bool {
        enrollmentRequestAllowed(routerURL: routerURL, configuredRouterURL: configuredRouterURL,
                                 deviceID: configuredDeviceID, status: status, inProgress: enrollmentInProgress || pairing)
    }

    func requestEnrollment() {
        guard canRequestEnrollment else { return }
        let trimmed = routerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            setErrorOperation("Enter the remote router URL.")
            return
        }
        UserDefaults.standard.set(trimmed, forKey: "routerURL")
        UserDefaults.standard.set(deviceName, forKey: "deviceName")
        UserDefaults.standard.set(insecureDevelopment, forKey: "insecureDevelopment")
        var arguments = ["enroll", "--router", trimmed, "--name", deviceName, "--no-wait"]
        if insecureDevelopment { arguments.append("--insecure-dev") }
        enrollmentInProgress = true
        setOperation("Requesting enrollment…")
        runHelper(arguments) { [weak self] result in
            guard let self else { return }
            self.enrollmentInProgress = false
            if result.success {
                self.configured = true
                self.updateHelperHealthURL()
                self.pairing = true
                UserDefaults.standard.set(true, forKey: "pairingPending")
                self.status.state = "connecting"
                self.status.lastError = ""
                self.setOperation("Pending administrator approval in the dashboard.")
            } else {
                if self.insecureDevelopment && result.error.contains("remote router is unreachable") {
                    self.setErrorOperation("Router unreachable. Allow OpenCDX Router in System Settings → Privacy & Security → Local Network, then retry.")
                } else {
                    self.setErrorOperation(result.error)
                }
            }
        }
    }

    func addOpenAIAccount() {
        let previousAccountCount = status.accounts.count
        startOpenAILogin(["login-openai"], progress: "Opening an explicit OpenAI login…", done: "Account connected.") { [weak self] in
            (self?.status.accounts.count ?? 0) > previousAccountCount
        }
    }

    /// Renews an account whose sign-in OpenAI ended. `--replace` makes the
    /// router keep the account's ID and replace only its tokens, so usage
    /// history, the primary flag and the route order stay attached to it.
    func signInAgain(account: AccountAllowanceStatus) {
        let accountID = account.id
        startOpenAILogin(["login-openai", "--replace"], progress: "Sign in as \(account.maskedEmail) in your browser…", done: "Signed in again.") { [weak self] in
            self?.status.accounts.first(where: { $0.id == accountID }).map { !$0.needsSignIn } ?? false
        }
    }

    private func startOpenAILogin(_ arguments: [String], progress: String, done: String, completedRemotely: @escaping () -> Bool) {
        guard !accountLoginInProgress else {
            setErrorOperation("An OpenAI login is already open in your browser.")
            return
        }
        accountLoginInProgress = true
        setOperation(progress)
        runHelper(arguments, timeout: 6 * 60) { [weak self] result in
            guard let self else { return }
            if result.success {
                self.updateAfterAccountLogin(done)
            } else if result.error.localizedCaseInsensitiveContains("login expired before the callback completed") {
                // A second browser/app handoff can complete a login while an
                // older local callback is still waiting. Confirm remote state
                // before surfacing a stale timeout as a failure.
                self.resolveExpiredAccountLogin(done: done, completedRemotely: completedRemotely)
            } else {
                self.accountLoginInProgress = false
                self.setErrorOperation(result.error)
                self.refreshStatus()
            }
        }
    }

    func openDashboard() {
        runHelper(["open-dashboard"]) { [weak self] result in
            if !result.success { self?.setErrorOperation(result.error) }
        }
    }

    func openChatGPTWithoutRouting() {
        runHelper(["open-chatgpt"]) { [weak self] result in
            if result.success {
                self?.setOperation(result.output)
            } else {
                self?.setErrorOperation(result.error)
            }
        }
    }

    func consumeReset(account: AccountAllowanceStatus, ticket: AccountResetTicket) {
        guard status.connected, resetAccountID == nil, !account.id.isEmpty,
              let current = status.accounts.first(where: { $0.id == account.id }),
              current.availableResetTickets(at: Date()).contains(where: { $0.id == ticket.id }),
              ticket.expiresAt.map({ $0 > Date() }) ?? true else { return }
        // Persist uncertain attempts so reopening the HUD or app cannot turn a
        // network retry into a second redemption.
        let attemptKey = "resetAttempt:\(configuredRouterURL):\(account.id):\(ticket.id ?? "next")"
        let key = UserDefaults.standard.string(forKey: attemptKey) ?? UUID().uuidString
        UserDefaults.standard.set(key, forKey: attemptKey)
        resetStatusGeneration &+= 1
        resetAccountID = account.id
        setOperation("Applying one reset to \(account.maskedEmail)…")
        var arguments = ["consume-reset", "--account", account.id, "--idempotency-key", key, "--confirm"]
        if let creditID = ticket.id, !creditID.isEmpty { arguments += ["--credit", creditID] }
        runHelper(arguments, timeout: 90) { [weak self] result in
            guard let self else { return }
            self.resetStatusGeneration &+= 1
            self.resetAccountID = nil
            guard result.success, let data = result.output.data(using: .utf8),
                  let response = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let outcome = response["outcome"] as? String,
                  ["reset", "alreadyRedeemed", "nothingToReset", "noCredit"].contains(outcome) else {
                self.setErrorOperation("Could not confirm the reset. Click the same ticket to retry safely.")
                self.refreshStatus()
                return
            }
            UserDefaults.standard.removeObject(forKey: attemptKey)
            if let status = response["status"], let statusData = try? JSONSerialization.data(withJSONObject: status) {
                _ = self.applyStatusData(statusData)
            }
            let message: String
            switch outcome {
            case "reset": message = "One reset applied to \(account.maskedEmail)."
            case "alreadyRedeemed": message = "This reset was already applied."
            case "nothingToReset": message = "No eligible allowance needs resetting. Your ticket was kept."
            default: message = "No reset remains available for this account."
            }
            self.setConfirmationOperation(message + ((response["quotas_refreshed"] as? Bool == false) ? " Usage refresh is pending." : ""))
            self.refreshStatus()
        }
    }

    func refreshQuotas() {
        setOperation("Refreshing quotas…")
        runHelper(["refresh-quotas"]) { [weak self] result in
            guard let self else { return }
            if result.success {
                self.setConfirmationOperation("Quotas refreshed.")
            } else {
                self.setErrorOperation(result.error)
            }
            self.refreshStatus()
        }
    }

    func refreshCatalog() {
        setOperation("Refreshing catalog…")
        runHelper(["refresh-catalog"]) { [weak self] result in
            guard let self else { return }
            if result.success {
                _ = self.applyStatusOutput(result.output)
                self.setConfirmationOperation(catalogRefreshMessage(
                    changed: self.status.catalogChanged,
                    restartRequired: self.status.restartRequired,
                    appServer: self.status.codexAppServer
                ))
            } else {
                // The reason stays visible from the helper status (catalog_error
                // or last_error); repeating it here would show it twice.
                self.setErrorOperation("Catalog refresh failed.")
            }
            self.refreshStatus()
        }
    }

    /// Codex TUIs attach to a long-running app server that reads the catalog
    /// only when it starts, so restarting the codex command is not enough.
    func restartCodexAppServer() {
        let alert = NSAlert()
        alert.messageText = "Restart the Codex app server?"
        alert.informativeText = "Codex keeps the model list in its app server, which survives quitting and reopening codex. Restarting it loads the updated catalog.\n\nThis interrupts work in progress in every open Codex session. Let running turns finish first."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Restart App Server")
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = ""
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        setOperation("Restarting the Codex app server…")
        runHelper(["restart-codex-app-server"], timeout: 150) { [weak self] result in
            guard let self else { return }
            if result.success {
                _ = self.applyStatusOutput(result.output)
                self.setConfirmationOperation("Codex app server restarted with the current catalog.")
            } else {
                self.setErrorOperation(result.error)
            }
            self.refreshStatus()
        }
    }

    func acknowledgeCodexRestart() {
        setOperation("Confirming the catalog restart…")
        runHelper(["acknowledge-restart"]) { [weak self] result in
            guard let self else { return }
            if result.success {
                _ = self.applyStatusOutput(result.output)
                self.setConfirmationOperation("Catalog restart reminder cleared.")
            } else {
                self.setErrorOperation(result.error)
            }
            self.refreshStatus()
        }
    }
    func retryConnection() {
        setOperation("Checking router connection…")
        runHelper(["reconnect"]) { [weak self] result in
            guard let self else { return }
            if result.success {
                self.setConfirmationOperation("Router connection restored.")
            } else {
                self.setErrorOperation(result.error)
            }
            self.refreshStatus()
        }
    }

    func requestUsageReconciliation() {
        guard status.connected else {
            setErrorOperation("Connect and approve this Mac before reconciling usage history.")
            return
        }
        guard !usageReconciliationInProgress && !telemetryResetInProgress else {
            setErrorOperation("Another telemetry change is already in progress.")
            return
        }
        previewUsageHistory()
    }

    func requestTelemetryReset() {
        guard status.connected else {
            setErrorOperation("Connect and approve this Mac before resetting telemetry.")
            return
        }
        guard !telemetryResetInProgress && !usageReconciliationInProgress else {
            setErrorOperation("Another telemetry change is already in progress.")
            return
        }
        let alert = NSAlert()
        alert.messageText = "Delete history for every machine on this server?"
        alert.informativeText = "Server: \(status.routerURL)\n\nThis permanently deletes request, token, and allowance history for ALL machines on this server, including imported history. It cannot be undone.\n\nLocal Codex and Claude Code files, enrollments, accounts, and providers are preserved. To rebuild history, reconcile each machine separately. Do not delete server history between imports."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Delete All Server History")
        alert.buttons[0].keyEquivalent = "\r"
        alert.buttons[1].keyEquivalent = ""
        guard alert.runModal() == .alertSecondButtonReturn else {
            setConfirmationOperation("Telemetry was not changed.")
            return
        }
        telemetryResetInProgress = true
        setOperation("Deleting all server history…")
        runHelper(["reset-telemetry"], timeout: 60) { [weak self] result in
            guard let self else { return }
            self.telemetryResetInProgress = false
            if result.success {
                self.setConfirmationOperation("History deleted for all machines on the server. Local Codex and Claude Code history was not changed.")
            } else {
                self.setErrorOperation(result.error)
            }
        }
    }

    func copyConfiguration() {
        runHelper(["config"]) { [weak self] result in
            guard result.success else { self?.setErrorOperation(result.error); return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(result.output, forType: .string)
            self?.setConfirmationOperation("Codex configuration copied. Paste it into config.toml manually.")
        }
    }

    func refreshClaudeSetup() {
        guard configured else { return }
        claudeSetupCheckedAt = Date()
        runHelper(["claude-setup", "--preview-json"], timeout: 15) { [weak self] result in
            guard let self, result.success, let data = result.output.data(using: .utf8),
                  let preview = try? JSONDecoder().decode(ClaudeSetupPreview.self, from: data) else { return }
            self.claudeSetup = preview
        }
    }

    func connectClaudeCode() {
        changeClaudeSetup(remove: false)
    }

    func disconnectClaudeCode() {
        changeClaudeSetup(remove: true)
    }

    private func changeClaudeSetup(remove: Bool) {
        guard configured, !claudeOperationInProgress else { return }
        claudeOperationInProgress = true
        setOperation("Checking Claude Code settings…")
        let action = remove ? ["claude-setup", "--remove"] : ["claude-setup"]
        runHelper(action + ["--preview-json"], timeout: 15) { [weak self] result in
            guard let self else { return }
            guard result.success, let data = result.output.data(using: .utf8),
                  let preview = try? JSONDecoder().decode(ClaudeSetupPreview.self, from: data) else {
                self.claudeOperationInProgress = false
                self.setErrorOperation(result.success ? "Helper returned an unreadable Claude Code settings preview." : result.error)
                return
            }
            if !preview.conflicts.isEmpty {
                self.claudeOperationInProgress = false
                let alert = NSAlert()
                alert.messageText = "Claude Code already exports telemetry"
                alert.informativeText = "Settings file: \(preview.settingsPath)\n\n" + preview.conflicts.map { "• \($0)" }.joined(separator: "\n") + "\n\nOpenCDX will not replace telemetry settings you configured yourself. Remove those entries first, then connect again."
                alert.alertStyle = .warning
                alert.runModal()
                self.setOperation("")
                return
            }
            if preview.alreadyApplied {
                self.claudeOperationInProgress = false
                self.claudeSetup = remove ? nil : preview
                self.setConfirmationOperation(remove ? "Claude Code is not connected." : "Claude Code is already connected.")
                self.refreshClaudeSetup()
                return
            }
            let alert = NSAlert()
            alert.messageText = remove ? "Disconnect Claude Code from OpenCDX?" : "Connect Claude Code to OpenCDX?"
            alert.informativeText = claudeSetupConfirmationMessage(preview)
            alert.alertStyle = .informational
            alert.addButton(withTitle: remove ? "Disconnect" : "Connect")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                self.claudeOperationInProgress = false
                self.setConfirmationOperation("Claude Code settings were not changed.")
                return
            }
            self.runHelper(action + ["--apply", "--preview-json"], timeout: 15) { [weak self] result in
                guard let self else { return }
                self.claudeOperationInProgress = false
                guard result.success else {
                    self.setErrorOperation(result.error)
                    return
                }
                self.refreshClaudeSetup()
                if remove {
                    self.setConfirmationOperation("Claude Code disconnected. Its original status line was restored.")
                } else {
                    self.setConfirmationOperation("Claude Code connected. Start a new Claude Code session to begin reporting.")
                    self.offerClaudeHistoryImport()
                }
            }
        }
    }

    private func offerClaudeHistoryImport() {
        let alert = NSAlert()
        alert.messageText = "Import existing Claude Code usage?"
        alert.informativeText = "OpenCDX can add token usage from local Claude Code transcripts. You will see the request count before anything is sent."
        alert.addButton(withTitle: "Review Import")
        alert.addButton(withTitle: "Not Now")
        if alert.runModal() == .alertFirstButtonReturn { importClaudeHistory() }
    }

    func importClaudeHistory() {
        guard status.connected, !claudeOperationInProgress else {
            setErrorOperation("Connect and approve this Mac before importing Claude Code usage.")
            return
        }
        claudeOperationInProgress = true
        setOperation("Scanning Claude Code transcripts…")
        runHelper(["claude-import", "--preview-json"], timeout: 10 * 60) { [weak self] result in
            guard let self else { return }
            guard result.success, let data = result.output.data(using: .utf8),
                  let preview = try? JSONDecoder().decode(ClaudeHistoryPreview.self, from: data) else {
                self.claudeOperationInProgress = false
                self.setErrorOperation(result.success ? "Helper returned an unreadable Claude Code history preview." : result.error)
                return
            }
            let alert = NSAlert()
            alert.messageText = "Import Claude Code usage?"
            alert.informativeText = claudeHistoryPreviewMessage(preview)
            alert.addButton(withTitle: "Import")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                self.claudeOperationInProgress = false
                self.setConfirmationOperation("Claude Code usage was not imported.")
                return
            }
            self.setOperation("Importing Claude Code usage…")
            self.runHelper(["claude-import", "--claude-home", preview.home], timeout: 10 * 60) { [weak self] result in
                guard let self else { return }
                self.claudeOperationInProgress = false
                if result.success {
                    let summary = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.setConfirmationOperation(summary.isEmpty ? "Claude Code usage imported." : summary)
                } else {
                    self.setErrorOperation(result.error)
                }
            }
        }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLogin = enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            setErrorOperation("Login item could not be updated: \(error.localizedDescription)")
        }
    }

    func quit() {
        runHelper(["quit"]) { _ in NSApp.terminate(nil) }
    }

    func handle(url: URL) {
        guard isOpenCDXOAuthURL(url) else { return }
        addOpenAIAccount()
    }

    func refreshStatus() {
        guard resetAccountID == nil else { return }
        let generation = resetStatusGeneration
        configured = helperConfigurationExists
        updateHelperHealthURL()
        guard configured else {
            markSetupRequired()
            return
        }
        runHelper(["status"], timeout: 10) { [weak self] result in
            guard let self, self.resetStatusGeneration == generation else { return }
            guard result.success, let data = result.output.data(using: .utf8) else {
                self.status.connected = false
                self.status.activeRequests = 0
                self.status.state = self.pairing ? "connecting" : "disconnected"
                self.status.lastError = self.pairing ? "" : "Helper daemon is not running."
                return
            }
            guard self.applyStatusData(data) else {
                self.status.connected = false
                self.status.state = "degraded"
                self.status.lastError = "Helper returned an unreadable status response."
                return
            }
        }
    }

    private func updateAfterAccountLogin(_ done: String) {
        accountLoginInProgress = false
        setConfirmationOperation(done)
        refreshStatus()
    }

    private func resolveExpiredAccountLogin(done: String, completedRemotely: @escaping () -> Bool) {
        runHelper(["reconnect"], timeout: 30) { [weak self] result in
            guard let self else { return }
            let remoteChanged = result.success
                && self.applyStatusOutput(result.output)
                && completedRemotely()
            if remoteChanged {
                self.updateAfterAccountLogin(done)
            } else {
                self.accountLoginInProgress = false
                self.setErrorOperation("OpenAI login expired. Try again.")
                self.refreshStatus()
            }
        }
    }

    @discardableResult
    private func applyStatusOutput(_ output: String) -> Bool {
        guard let data = output.data(using: .utf8) else { return false }
        return applyStatusData(data)
    }

    @discardableResult
    private func applyStatusData(_ data: Data) -> Bool {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) { return date }
            let standard = ISO8601DateFormatter()
            standard.formatOptions = [.withInternetDateTime]
            if let date = standard.date(from: value) { return date }
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid RFC 3339 timestamp")
        }
        guard let decoded = try? decoder.decode(HelperStatus.self, from: data) else { return false }
        status = decoded
        let nextOperation = operationAfterApplyingStatus(operation, status: decoded)
        if nextOperation != operation {
            setOperation(nextOperation)
        }
        offerInitialHistoryImportIfNeeded()
        return true
    }

    private func tick() {
        configured = helperConfigurationExists
        if !configured {
            markSetupRequired()
            return
        }
        if pairing {
            runHelper(["pair", "--timeout", "1s"], timeout: 4) { [weak self] result in
                guard let self, result.success else { return }
                self.pairing = false
                UserDefaults.standard.set(false, forKey: "pairingPending")
                self.setOperation("Device approved. Restarting helper…")
                self.restartDaemon()
            }
        } else if !restartingDaemon && daemonProcess?.isRunning != true && !status.connected {
            startDaemon()
        }
        refreshStatus()
        // Claude Code settings can change outside the app; recheck occasionally.
        if !claudeOperationInProgress && Date().timeIntervalSince(claudeSetupCheckedAt) > 60 {
            refreshClaudeSetup()
        }
    }

    private func replaceStaleDaemonIfNeeded(_ health: HelperHealthStatus) {
        guard !staleDaemonReplaced, !restartingDaemon, !pairing, health.activeRequests == 0 else { return }
        if bundledHelperBuild == nil {
            guard !bundledHelperBuildRequested else { return }
            bundledHelperBuildRequested = true
            runHelper(["version"], timeout: 5) { [weak self] result in
                guard let self, result.success else { return }
                let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.bundledHelperBuild = output.hasPrefix("router-helper ") ? String(output.dropFirst("router-helper ".count)) : output
            }
            return
        }
        guard helperDaemonIsStale(runningBuild: health.build, bundledBuild: bundledHelperBuild) else { return }
        // Replace it once per launch; a mismatch that survives a restart
        // belongs to another helper copy and must not cause a restart loop.
        staleDaemonReplaced = true
        restartDaemon(operation: "Helper updated. Reconnecting…")
    }

    private func restartDaemon(operation: String = "Device approved. Connecting…") {
        guard !restartingDaemon else { return }
        restartingDaemon = true
        let previousProcess = daemonProcess

        // Enrollment replaces the device credential in Keychain. A running
        // daemon keeps the old credential in memory, so stop it before starting
        // a new instance that can load the newly approved credential.
        runHelper(["quit"], timeout: 5) { [weak self] _ in
            guard let self else { return }
            DispatchQueue.global(qos: .userInitiated).async {
                if let previousProcess, previousProcess.isRunning {
                    previousProcess.terminate()
                    previousProcess.waitUntilExit()
                } else {
                    // The daemon may have been started by an earlier app
                    // instance, so allow its loopback listener time to close.
                    Thread.sleep(forTimeInterval: 0.25)
                }
                DispatchQueue.main.async {
                    self.daemonProcess = nil
                    self.restartingDaemon = false
                    self.status.connected = false
                    self.status.state = "connecting"
                    self.status.lastError = ""
                    self.setOperation(operation)
                    self.startDaemon()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
                        self.refreshStatus()
                    }
                }
            }
        }
    }

    private func offerInitialHistoryImportIfNeeded() {
        guard status.connected,
              !historyPromptVisible,
              !UserDefaults.standard.bool(forKey: historyImportDecisionKey) else { return }
        historyPromptVisible = true
        let codexHome = defaultCodexHomePath()
        let alert = NSAlert()
        alert.messageText = "Import existing Codex usage history?"
        alert.informativeText = "OpenCDX can review aggregate usage from the default Codex home:\n\n\(codexHome)\n\nYou will see the file and routed/native request counts before anything is replaced. Prompts, responses, paths, credentials, and account identifiers are never imported."
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Review Import")
        alert.addButton(withTitle: "Skip")
        let response = alert.runModal()
        UserDefaults.standard.set(true, forKey: historyImportDecisionKey)
        historyPromptVisible = false
        if response == .alertFirstButtonReturn {
            previewUsageHistory(codexHome: codexHome)
        }
    }

    private func previewUsageHistory(codexHome: String = defaultCodexHomePath()) {
        guard !usageReconciliationInProgress else { return }
        usageReconciliationInProgress = true
        setOperation("Scanning \(codexHome) for a reconciliation preview…")
        runHelper(usageHistoryHelperArguments(codexHome: codexHome, preview: true), timeout: 10 * 60) { [weak self] result in
            guard let self else { return }
            guard result.success, let data = result.output.data(using: .utf8) else {
                self.usageReconciliationInProgress = false
                self.setErrorOperation(result.error)
                return
            }
            guard let preview = try? JSONDecoder().decode(UsageHistoryPreview.self, from: data) else {
                self.usageReconciliationInProgress = false
                self.setErrorOperation("Helper returned an unreadable usage history preview. Existing telemetry was left unchanged.")
                return
            }
            guard self.status.connected else {
                self.usageReconciliationInProgress = false
                self.setErrorOperation("Router disconnected during the history scan. Existing telemetry was left unchanged.")
                return
            }
            let alert = NSAlert()
            alert.messageText = "Replace this Mac’s telemetry with its Codex usage history?"
            alert.informativeText = usageHistoryPreviewMessage(preview, codexHome: codexHome)
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Replace This Mac’s Telemetry")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else {
                self.usageReconciliationInProgress = false
                self.setConfirmationOperation("Codex history was not imported.")
                return
            }
            self.reconcileUsageHistory(codexHome: codexHome)
        }
    }

    private func reconcileUsageHistory(codexHome: String) {
        setOperation("Importing Codex history from \(codexHome)…")
        runHelper(usageHistoryHelperArguments(codexHome: codexHome, preview: false), timeout: 10 * 60) { [weak self] result in
            guard let self else { return }
            self.usageReconciliationInProgress = false
            if result.success {
                let summary = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                self.setConfirmationOperation(summary.isEmpty ? "Codex history imported." : summary)
            } else {
                self.setErrorOperation(result.error)
            }
        }
    }

    private func startDaemon() {
        guard helperConfigurationExists else {
            configured = false
            markSetupRequired()
            return
        }
        guard daemonProcess?.isRunning != true else { return }
        guard let executable = helperExecutable else {
            setErrorOperation("Bundled router-helper was not found.")
            return
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["daemon"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            daemonProcess = process
        } catch {
            setErrorOperation("Helper could not start: \(error.localizedDescription)")
        }
    }

    private func activityTick() {
        let nextPhase = inferenceActive ? !activityPulsePhase : false
        if nextPhase != activityPulsePhase {
            activityPulsePhase = nextPhase
        }
        refreshInferenceActivity()
    }

    private func refreshInferenceActivity() {
        guard configured, !activityRequestInFlight else { return }
        if helperHealthURL == nil { updateHelperHealthURL() }
        guard let helperHealthURL else { return }
        activityRequestInFlight = true
        var request = URLRequest(url: helperHealthURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 0.6)
        request.httpMethod = "GET"
        URLSession.shared.dataTask(with: request) { [weak self] data, _, _ in
            let health = data.flatMap { try? JSONDecoder().decode(HelperHealthStatus.self, from: $0) }
            let activeRequests = health?.activeRequests
            DispatchQueue.main.async {
                guard let self else { return }
                self.activityRequestInFlight = false
                if let health { self.replaceStaleDaemonIfNeeded(health) }
                guard let activeRequests, activeRequests != self.status.activeRequests else { return }
                var updated = self.status
                updated.activeRequests = max(0, activeRequests)
                self.status = updated
            }
        }.resume()
    }

    private func updateHelperHealthURL() {
        guard let configURL = helperConfigurationURL,
              let data = try? Data(contentsOf: configURL),
              let config = try? JSONDecoder().decode(HelperRuntimeConfiguration.self, from: data) else {
            helperHealthURL = nil
            configuredRouterURL = ""
            configuredDeviceID = ""
            return
        }
        configuredRouterURL = config.routerURL ?? ""
        configuredDeviceID = config.deviceID ?? ""
        let port = config.listenPort == 0 ? 17464 : config.listenPort
        helperHealthURL = URL(string: "http://127.0.0.1:\(port)/healthz")
    }

    private var helperConfigurationURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(openCDXApplicationIdentifier, isDirectory: true)
            .appendingPathComponent("helper.json", isDirectory: false)
    }

    private var helperConfigurationExists: Bool {
        guard let helperConfigurationURL else { return false }
        return FileManager.default.isReadableFile(atPath: helperConfigurationURL.path)
    }

    private func markSetupRequired() {
        status = HelperStatus()
        status.state = "setup"
        if operation.isEmpty || operation == "Helper daemon is not running." {
            setOperation("Open Settings to connect and enroll this Mac.")
        }
    }

    func setOperation(_ message: String, clearsAfter delay: TimeInterval? = nil) {
        operationGeneration &+= 1
        let generation = operationGeneration
        operation = message
        guard let delay, delay > 0, !message.isEmpty else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.operationGeneration == generation else { return }
            self.operation = ""
        }
    }

    private func setConfirmationOperation(_ message: String) {
        setOperation(message, clearsAfter: Self.confirmationDuration)
    }

    private func setErrorOperation(_ message: String) {
        setOperation(message, clearsAfter: Self.errorDuration)
    }

    private var helperExecutable: URL? {
        if let resource = Bundle.main.resourceURL?.appendingPathComponent("router-helper"), FileManager.default.isExecutableFile(atPath: resource.path) { return resource }
        let sibling = Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("router-helper")
        if let sibling, FileManager.default.isExecutableFile(atPath: sibling.path) { return sibling }
        return nil
    }

    private func runHelper(_ arguments: [String], timeout: TimeInterval = 30, completion: @escaping (CommandResult) -> Void) {
        guard let executable = helperExecutable else {
            completion(CommandResult(success: false, output: "", error: "Bundled router-helper was not found."))
            return
        }
        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            let stdout = Pipe(), stderr = Pipe()
            process.executableURL = executable
            process.arguments = arguments
            process.standardOutput = stdout
            process.standardError = stderr
            do {
                try process.run()
            } catch {
                DispatchQueue.main.async { completion(CommandResult(success: false, output: "", error: error.localizedDescription)) }
                return
            }
            let deadline = Date().addingTimeInterval(timeout)
            while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            let output = String(data: stdout.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            let error = String(data: stderr.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let prefix = "router-helper: "
            let displayError = error.hasPrefix(prefix) ? String(error.dropFirst(prefix.count)) : error
            let result = CommandResult(success: process.terminationStatus == 0, output: output, error: displayError.isEmpty ? "Helper command failed." : displayError)
            DispatchQueue.main.async { completion(result) }
        }
    }
}

private struct HelperRuntimeConfiguration: Decodable {
    let listenPort: Int
    let routerURL: String?
    let deviceID: String?

    enum CodingKeys: String, CodingKey {
        case listenPort = "listen_port"
        case routerURL = "router_url"
        case deviceID = "device_id"
    }
}

private struct HelperHealthStatus: Decodable {
    let activeRequests: Int
    let build: String?

    enum CodingKeys: String, CodingKey {
        case activeRequests = "active_requests"
        case build
    }
}

/// A daemon started by an earlier app version keeps the loopback port after an
/// update, so the updated helper cannot start. Older daemons report no build.
func helperDaemonIsStale(runningBuild: String?, bundledBuild: String?) -> Bool {
    guard let bundledBuild, !bundledBuild.isEmpty else { return false }
    return runningBuild != bundledBuild
}

struct CommandResult { let success: Bool; let output: String; let error: String }

/// Claude allowance arrives only while Claude Code runs; show its age.
func observationAge(since date: Date, now: Date = Date()) -> String {
    let seconds = max(0, now.timeIntervalSince(date))
    switch seconds {
    case ..<60: return "NOW"
    case ..<3600: return "\(Int(seconds / 60))M AGO"
    case ..<86400: return "\(Int(seconds / 3600))H AGO"
    default: return "\(Int(seconds / 86400))D AGO"
    }
}
