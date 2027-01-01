import Foundation
import Observation

@Observable
@MainActor
public final class AppViewModel {
    // Machine connection state
    public var profiles: [MachineProfile] = []
    public var activeProfile: MachineProfile?
    public var serverStatus: ServerStatus?
    public var connectionError: String?
    public var isConnecting = false
    public var isDemoMode = false

    // Multi-agent (ACP + Antigravity Desktop) state
    public var agents: [AGAgentInfo] = []
    /// Green when the bridge answers and the selected agent can run. The Antigravity language
    /// server only matters when Antigravity is the selected agent.
    public var statusIsHealthy: Bool {
        guard serverStatus != nil, connectionError == nil else { return false }
        return selectedAgentId != "antigravity-desktop" || serverStatus?.lsConnected == true
    }

    public var selectedAgentId: String = "antigravity-desktop" {
        didSet { UserDefaults.standard.set(selectedAgentId, forKey: "sauma.pref.selectedAgentId") }
    }

    // Projects & conversations state
    public var projects: [AGProject] = []
    public var selectedProjectId: String?
    public var conversations: [AGConversation] = []
    public var searchQuery = ""
    public var includeArchived = false
    public var isLoadingList = false

    // Active conversation state
    public var selectedConversationId: String?
    public var activeSnapshot: ConversationSnapshot?
    public var isLoadingDetail = false
    public var isSendingMessage = false
    public var draftPrompt = ""
    public var pendingAttachments: [PendingAttachment] = []
    public var selectedModel: AGModelOption = .defaultModel
    public var selectedEffort: AGReasoningEffort = .auto
    public var actionError: String?

    // Remote Control instances & locally copied host settings
    public var instances: [AGLSInstance] = []
    public var cachedHostSettings: AGHostSettingsSnapshot?

    // Preferences & Diagnostics
    public var appearanceMode: AGAppearanceMode = .system {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: "sauma.pref.appearance") }
    }
    public var useSerifResponses: Bool = false {
        didSet { UserDefaults.standard.set(useSerifResponses, forKey: "sauma.pref.serifResponses") }
    }
    public var isDesktopMode: Bool = false {
        didSet { UserDefaults.standard.set(isDesktopMode, forKey: "sauma.pref.desktopMode") }
    }
    public var notificationsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "sauma.pref.notifications") }
    }
    public var stuckAlertsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(stuckAlertsEnabled, forKey: "sauma.pref.stuckAlertsEnabled") }
    }
    public var stuckThreshold: AGStuckThreshold = .sec90 {
        didSet {
            UserDefaults.standard.set(stuckThreshold.rawValue, forKey: "sauma.pref.stuckThresholdSeconds")
            if activeSnapshot?.conversation.isRunning == true {
                isCurrentTurnStuck = activeTurnIdleSeconds >= stuckThreshold.rawValue
            }
        }
    }

    // Active turn watchdog state
    public var activeTurnElapsedSeconds: Int = 0
    public var activeTurnIdleSeconds: Int = 0
    public var isCurrentTurnStuck: Bool = false
    public var isStoppingTurn: Bool = false

    public var showSplashOverlay: Bool = false
    public var clientLogs: [AGDiagnosticLogEntry] = []
    public var latestSeqByConversation: [String: Int] = [:]
    public var onConversationTurnCompleted: ((AGConversation) -> Void)?
    public var onConversationStuck: ((AGConversation, Int) -> Void)?

    private let store: ConnectionStore
    private var apiClient: SaumaAPIClient?
    private var networkWatcher: NetworkWatcher?
    private var streamTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var watchdogConversationId: String?
    private var turnStartedAt: Date?
    private var lastOutputAt: Date?
    private var lastActivityFingerprint: String?
    private var hasVerifiedAtThreshold = false
    private var hasNotifiedStuck = false
    private var lastRunStates: [String: String] = [:]
    private var demoSnapshots: [String: ConversationSnapshot] = [:]

    public init(store: ConnectionStore = ConnectionStore()) {
        self.store = store
        if let rawAppearance = UserDefaults.standard.string(forKey: "sauma.pref.appearance"),
           let mode = AGAppearanceMode(rawValue: rawAppearance) {
            self.appearanceMode = mode
        }
        self.useSerifResponses = UserDefaults.standard.bool(forKey: "sauma.pref.serifResponses")
        self.isDesktopMode = UserDefaults.standard.bool(forKey: "sauma.pref.desktopMode")
        if UserDefaults.standard.object(forKey: "sauma.pref.notifications") != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "sauma.pref.notifications")
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.stuckAlertsEnabled") != nil {
            self.stuckAlertsEnabled = UserDefaults.standard.bool(forKey: "sauma.pref.stuckAlertsEnabled")
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.stuckThresholdSeconds") != nil {
            let savedSec = UserDefaults.standard.integer(forKey: "sauma.pref.stuckThresholdSeconds")
            self.stuckThreshold = AGStuckThreshold.nearest(to: savedSec)
        }
        if let savedAgent = UserDefaults.standard.string(forKey: "sauma.pref.selectedAgentId"), !savedAgent.isEmpty {
            self.selectedAgentId = savedAgent
        }

        let loaded = store.loadProfiles()
        self.profiles = loaded
        if let activeID = store.loadActiveProfileID(),
           let match = loaded.first(where: { $0.id == activeID }) {
            self.activeProfile = match
        } else {
            self.activeProfile = loaded.first
        }
        if let cached = store.loadHostSettingsSnapshot() {
            self.cachedHostSettings = cached
            self.projects = cached.projects
            self.instances = cached.instances
        }
        if let profile = activeProfile {
            self.apiClient = SaumaAPIClient(baseURL: profile.baseURL, authToken: profile.authToken)
            self.showSplashOverlay = true
        }
        recordClientLog("INFO", "Initialized Sauma v\(AppVersion.current) (\(loaded.count) saved machine(s))")
        networkWatcher = NetworkWatcher { [weak self] in
            Task { @MainActor [weak self] in
                self?.handleNetworkChange()
            }
        }
    }

    public func recordClientLog(_ level: String, _ message: String) {
        clientLogs.append(AGDiagnosticLogEntry(level: level, message: message))
        if clientLogs.count > 200 {
            clientLogs.removeFirst(clientLogs.count - 200)
        }
    }

    public func dismissSplash() {
        showSplashOverlay = false
    }

    /// Re-reads preferences from `UserDefaults.standard` when returning from iOS System Settings (`Settings.bundle`).
    public func reloadPreferencesFromDefaults() {
        UserDefaults.standard.synchronize()
        if let rawAppearance = UserDefaults.standard.string(forKey: "sauma.pref.appearance"),
           let mode = AGAppearanceMode(rawValue: rawAppearance),
           appearanceMode != mode {
            appearanceMode = mode
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.serifResponses") != nil {
            let v = UserDefaults.standard.bool(forKey: "sauma.pref.serifResponses")
            if useSerifResponses != v { useSerifResponses = v }
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.desktopMode") != nil {
            let v = UserDefaults.standard.bool(forKey: "sauma.pref.desktopMode")
            if isDesktopMode != v { isDesktopMode = v }
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.notifications") != nil {
            let v = UserDefaults.standard.bool(forKey: "sauma.pref.notifications")
            if notificationsEnabled != v { notificationsEnabled = v }
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.stuckAlertsEnabled") != nil {
            let v = UserDefaults.standard.bool(forKey: "sauma.pref.stuckAlertsEnabled")
            if stuckAlertsEnabled != v { stuckAlertsEnabled = v }
        }
        if UserDefaults.standard.object(forKey: "sauma.pref.stuckThresholdSeconds") != nil {
            let target = AGStuckThreshold.nearest(to: UserDefaults.standard.integer(forKey: "sauma.pref.stuckThresholdSeconds"))
            if stuckThreshold != target { stuckThreshold = target }
        }
    }

    /// Only agents actually installed/running on the connected machine (falls back to all reported agents if none report `installed`).
    public var supportedAgentsOnMachine: [AGAgentInfo] {
        let installed = agents.filter { $0.installed }
        return installed.isEmpty ? agents : installed
    }

    /// Says where an agent runs, so it is not confused with a cloud chat, e.g.
    /// "Claude Code · runs locally on WHITEBOX via ACP".
    public func agentLocationLabel(for agentId: String?) -> String {
        let name = agentDisplayName(for: agentId)
        if isDemoMode { return "\(name) · demo" }
        let host = activeProfile?.name ?? "this computer"
        let transport = agentId == "claude-code" ? " via ACP" : ""
        return "\(name) · runs locally on \(host)\(transport)"
    }

    /// Short tag for a chat list row or chat header, e.g. "Claude Code · local on WHITEBOX".
    public func chatLocationTag(for agentId: String?) -> String {
        let name = agentDisplayName(for: agentId)
        if isDemoMode { return "\(name) · demo" }
        return "\(name) · local on \(activeProfile?.name ?? "this computer")"
    }

    public func agentDisplayName(for agentId: String?) -> String {
        guard let agentId, !agentId.isEmpty else { return "Agent" }
        if let match = agents.first(where: { $0.id == agentId }) {
            return match.name
        }
        switch agentId {
        case "antigravity-desktop": return "Antigravity Desktop"
        case "antigravity-cli": return "Antigravity CLI"
        case "claude-code": return "Claude Code"
        case "grok-bot": return "Grok Bot"
        case "github-copilot": return "GitHub Copilot"
        case "codex": return "Codex"
        case "gemini-cli": return "Gemini CLI"
        case "opencode": return "OpenCode"
        default: return agentId
        }
    }

    public func enterDemoMode() {
        stopStream()
        isDemoMode = true
        activeProfile = DemoModeData.demoProfile
        serverStatus = DemoModeData.demoStatus
        agents = DemoModeData.agents
        selectedAgentId = "claude-code"
        projects = DemoModeData.projects
        selectedProjectId = nil
        conversations = DemoModeData.initialConversations()
        demoSnapshots = DemoModeData.initialSnapshots()
        apiClient = nil
        connectionError = nil
        showSplashOverlay = false
        selectedConversationId = conversations.first?.id
        activeSnapshot = selectedConversationId.flatMap { demoSnapshots[$0] }
        recordClientLog("INFO", "Entered offline Demo Mode")
    }

    public func demoSnapshot(for id: String) -> ConversationSnapshot? {
        demoSnapshots[id]
    }

    public func sendDemoWatchMessage(
        conversationId: String?,
        projectId: String?,
        agentId: String?,
        prompt: String
    ) async throws -> String {
        if let id = conversationId, !id.isEmpty, let snap = demoSnapshots[id] {
            let now = ISO8601DateFormatter().string(from: Date())
            let nextIdx = snap.messages.count
            let userMsg = AGMessage(id: "\(id)_u_\(nextIdx)", stepIndex: nextIdx, role: "user", text: prompt, createdAt: now)
            let replyMsg = AGMessage(
                id: "\(id)_a_\(nextIdx + 1)",
                stepIndex: nextIdx + 1,
                role: "assistant",
                text: "Demo reply from \(agentDisplayName(for: snap.conversation.agentId)): received '\(prompt)'.",
                model: snap.conversation.agentId,
                createdAt: now
            )
            let updated = ConversationSnapshot(
                conversation: snap.conversation,
                messages: snap.messages + [userMsg, replyMsg],
                artifacts: snap.artifacts,
                seq: (snap.seq ?? 0) + 2
            )
            demoSnapshots[id] = updated
            if selectedConversationId == id {
                activeSnapshot = updated
            }
            return id
        }
        let created = try await createNewChat(
            projectId: projectId,
            agentId: agentId,
            title: nil,
            model: .defaultModel,
            prompt: prompt,
            attachments: []
        )
        return created.id
    }

    public func exitDemoMode() {
        stopStream()
        isDemoMode = false
        demoSnapshots = [:]
        activeProfile = profiles.first
        serverStatus = nil
        agents = []
        projects = cachedHostSettings?.projects ?? []
        conversations = []
        selectedConversationId = nil
        activeSnapshot = nil
        if let profile = activeProfile {
            apiClient = SaumaAPIClient(baseURL: profile.baseURL, authToken: profile.authToken)
            Task { await connectAndRefresh() }
        } else {
            apiClient = nil
        }
        recordClientLog("INFO", "Exited Demo Mode")
    }

    public func exportableLogsText(serverDiagnostics: AGDiagnosticsResponse?) -> String {
        var lines: [String] = []
        lines.append("=== Sauma iOS Diagnostics ===")
        lines.append("Version: v\(AppVersion.current) | DemoMode: \(isDemoMode)")
        if let profile = activeProfile {
            lines.append("Machine: \(profile.name) (\(profile.baseURL))")
        }
        lines.append("Appearance: \(appearanceMode.rawValue) | DesktopMode: \(isDesktopMode)")
        lines.append("")
        lines.append("--- Client Logs ---")
        for entry in clientLogs {
            lines.append("[\(entry.timestamp)] [\(entry.level)] \(entry.message)")
        }
        if let diag = serverDiagnostics {
            lines.append("")
            lines.append("--- Host Telemetry ---")
            lines.append("OS: \(diag.system.platform) \(diag.system.osRelease) (\(diag.system.arch))")
            lines.append("CPU: \(diag.system.cpuModel) (\(diag.system.cpuCores) cores)")
            lines.append("RAM: \(diag.system.formattedMemorySummary)")
            lines.append("LS: connected=\(diag.system.lsConnected) v\(diag.system.lsVersion ?? "?")")
            lines.append("")
            lines.append("--- Bridge Logs ---")
            for entry in diag.logs {
                lines.append("[\(entry.timestamp)] [\(entry.level)] \(entry.message)")
            }
        }
        return lines.joined(separator: "\n")
    }

    public var currentClient: SaumaAPIClient? {
        apiClient
    }

    public var projectMap: [String: AGProject] {
        Dictionary(uniqueKeysWithValues: projects.map { ($0.id, $0) })
    }

    public func projectName(for projectId: String?) -> String? {
        guard let projectId else { return nil }
        return projectMap[projectId]?.name
    }

    public var filteredConversations: [AGConversation] {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let baseList: [AGConversation]
        if let selectedProjectId, let project = projectMap[selectedProjectId] {
            baseList = conversations(forProject: project, agentId: selectedAgentId)
        } else {
            baseList = conversations.filter {
                (includeArchived || !$0.isArchived) && $0.agentId == selectedAgentId
            }
        }
        guard !q.isEmpty else { return baseList }
        return baseList.filter { conv in
            let projName = projectName(for: conv.projectId)?.lowercased() ?? ""
            let agentName = agentDisplayName(for: conv.agentId).lowercased()
            return conv.displayTitle.lowercased().contains(q)
                || conv.summaryPreview.lowercased().contains(q)
                || projName.contains(q)
                || agentName.contains(q)
        }
    }

    public var pinnedConversations: [AGConversation] {
        filteredConversations.filter { $0.isPinned }
    }

    public var recentConversations: [AGConversation] {
        filteredConversations.filter { !$0.isPinned }
    }

    /// Returns non-archived conversations belonging to `project` (matching `projectId` or an exact
    /// project-name title match within the same agent when a conversation was started in another workspace window),
    /// optionally scoped to `agentId`.
    public func conversations(forProject project: AGProject, agentId: String? = nil) -> [AGConversation] {
        let effectiveAgent = agentId ?? project.agentId
        if project.id.hasPrefix("claude_proj_") || project.id.hasPrefix("grokbot_proj_") {
            return conversations.filter { conv in
                if !includeArchived && conv.isArchived { return false }
                if let effectiveAgent, !effectiveAgent.isEmpty, conv.agentId != effectiveAgent { return false }
                return conv.projectId == project.id
            }
        }

        let targetName = project.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let siblingProjectNames: Set<String> = Set(
            projects
                .filter { $0.id != project.id && $0.agentId == project.agentId }
                .map { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        )

        return conversations.filter { conv in
            if !includeArchived && conv.isArchived { return false }
            if let effectiveAgent, !effectiveAgent.isEmpty, conv.agentId != effectiveAgent { return false }

            let titleNorm = conv.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if titleNorm == targetName {
                return true
            }
            if conv.projectId == project.id {
                if siblingProjectNames.contains(titleNorm) {
                    return false
                }
                return true
            }
            return false
        }
    }

    /// Projects relevant to `selectedAgentId` (shows Claude's `~/.claude/projects` when Claude Code is selected,
    /// Antigravity's projects when Antigravity Desktop is selected, and deduplicated workspace folders for other CLI agents).
    public var projectsForSelectedAgent: [AGProject] {
        let matching = projects.filter { $0.agentId == nil || $0.agentId == selectedAgentId }
        if !matching.isEmpty {
            return matching
        }
        var seenFolders = Set<String>()
        var deduped: [AGProject] = []
        for proj in projects {
            guard !proj.folders.isEmpty else { continue }
            let key = (proj.folders.first ?? proj.name).lowercased()
            if seenFolders.insert(key).inserted {
                deduped.append(proj)
            }
        }
        return deduped
    }

    /// Projects for the currently selected agent ordered by most recent conversation activity (newest up).
    public var sortedProjectsByRecentActivity: [AGProject] {
        projectsForSelectedAgent.sorted { lhs, rhs in
            let lhsLatest = conversations(forProject: lhs, agentId: selectedAgentId).first?.state?.updateTime
                ?? conversations(forProject: lhs, agentId: nil).first?.state?.updateTime
                ?? ""
            let rhsLatest = conversations(forProject: rhs, agentId: selectedAgentId).first?.state?.updateTime
                ?? conversations(forProject: rhs, agentId: nil).first?.state?.updateTime
                ?? ""
            if lhsLatest != rhsLatest {
                return lhsLatest > rhsLatest
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
    }

    /// Selects the most recently active project for the current `selectedAgentId`.
    public func selectNewestProjectForAgent() {
        if let newest = sortedProjectsByRecentActivity.first {
            selectedProjectId = newest.id
        }
    }

    /// Returns the latest non-archived conversation for the currently selected Agent + Project (or across all projects if `selectedProjectId == nil`).
    public func latestConversationForCurrentSelection() -> AGConversation? {
        if let pid = selectedProjectId, let project = projectMap[pid] {
            return conversations(forProject: project, agentId: selectedAgentId).first
        }
        return conversations.first { conv in
            (!includeArchived ? !conv.isArchived : true) && conv.agentId == selectedAgentId
        }
    }
    public func unassignedConversations(agentId: String? = nil) -> [AGConversation] {
        let claimedIds = Set(
            projects.flatMap { proj in
                conversations(forProject: proj, agentId: agentId).map(\.id)
            }
        )
        return conversations.filter { conv in
            if !includeArchived && conv.isArchived { return false }
            if let agentId, !agentId.isEmpty, conv.agentId != agentId { return false }
            return !claimedIds.contains(conv.id)
        }
    }

    public func addOrUpdateProfile(_ profile: MachineProfile, activate: Bool = true) {
        if isDemoMode {
            isDemoMode = false
            demoSnapshots = [:]
        }
        // Re-pairing the same computer updates its entry instead of adding a duplicate.
        var matchIndex = profiles.firstIndex(where: { $0.id == profile.id })
        if matchIndex == nil {
            matchIndex = profiles.firstIndex(where: { existing in
                if let fp = profile.serverFingerprint, !fp.isEmpty, existing.serverFingerprint == fp {
                    return true
                }
                if existing.baseURL == profile.baseURL {
                    return true
                }
                // Same computer name re-saved with a different address (LAN vs Tailscale, typo fix).
                return existing.name.caseInsensitiveCompare(profile.name) == .orderedSame
            })
        }
        var saved = profile
        if let idx = matchIndex {
            saved.id = profiles[idx].id
            saved.routePreference = profile.routePreference ?? profiles[idx].routePreference
            saved.tailscaleURL = profile.tailscaleURL ?? profiles[idx].tailscaleURL
            profiles[idx] = saved
        } else {
            profiles.append(saved)
        }
        store.saveProfiles(profiles)
        if activate {
            activateProfile(saved)
        }
    }

    public func setRoutePreference(_ preference: RoutePreference, for profile: MachineProfile) {
        guard let idx = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[idx].routePreference = preference
        store.saveProfiles(profiles)
        if activeProfile?.id == profile.id {
            activeProfile = profiles[idx]
            Task { await connectAndRefresh() }
        }
    }

    public func removeProfile(_ profile: MachineProfile) {
        profiles.removeAll { $0.id == profile.id }
        store.deleteToken(for: profile.id)
        store.saveProfiles(profiles)
        if activeProfile?.id == profile.id {
            activeProfile = profiles.first
            store.saveActiveProfileID(activeProfile?.id)
            if let activeProfile {
                apiClient = SaumaAPIClient(baseURL: activeProfile.baseURL, authToken: activeProfile.authToken)
            } else {
                apiClient = nil
                serverStatus = nil
                agents = []
                projects = []
                conversations = []
                stopStream()
            }
        }
    }

    public func activateProfile(_ profile: MachineProfile) {
        stopStream()
        isDemoMode = false
        demoSnapshots = [:]
        activeProfile = profile
        store.saveActiveProfileID(profile.id)
        apiClient = SaumaAPIClient(baseURL: profile.baseURL, authToken: profile.authToken)
        selectedConversationId = nil
        activeSnapshot = nil
        pendingAttachments = []
        Task {
            await connectAndRefresh()
        }
    }

    public func pairWithQRTicket(_ ticket: QRPairingTicket) async throws -> MachineProfile {
        let profile = try await SaumaAPIClient.exchangePairingCode(ticket: ticket)
        addOrUpdateProfile(profile, activate: true)
        recordClientLog("INFO", "Paired '\(profile.name)' via QR code")
        return profile
    }

    public func testConnection(baseURL: String, authToken: String) async throws -> ServerStatus {
        let client = SaumaAPIClient(baseURL: baseURL, authToken: authToken)
        return try await client.getStatus()
    }

    /// Re-routes the active computer when the phone moves between Wi-Fi and mobile data.
    private func handleNetworkChange() {
        guard !isDemoMode, activeProfile != nil else { return }
        recordClientLog("INFO", "Network changed; re-checking route")
        Task { await connectAndRefresh() }
    }

    public func connectAndRefresh() async {
        if isDemoMode { return }
        guard let profile = activeProfile else {
            connectionError = "No computer configured yet."
            return
        }
        isConnecting = true
        connectionError = nil
        defer { isConnecting = false }

        // Pick a route first. Probes are short, and if nothing answers we report at once
        // instead of retrying for a long time.
        let onCellular = await ConnectionRouter.isOnCellular()
        let urls = ConnectionRouter.candidates(for: profile, onCellular: onCellular)
        guard !urls.isEmpty else {
            connectionError = onCellular
                ? "You are on mobile data and no Tailscale address is saved for \(profile.name). Add one in Machines, or join Wi-Fi."
                : "No address is saved for \(profile.name)."
            return
        }
        var reachable: String?
        for url in urls {
            if await SaumaAPIClient.isReachable(baseURL: url) {
                reachable = url
                break
            }
        }
        guard let base = reachable else {
            connectionError = "Could not reach \(profile.name) at \(urls.joined(separator: " or ")). Make sure the computer is on and Tailscale is running on both devices."
            return
        }
        let client = SaumaAPIClient(baseURL: base, authToken: profile.authToken)
        apiClient = client

        do {
            let status = try await client.getStatus()
            serverStatus = status
            if var profile = activeProfile {
                profile.lastConnectedAt = Date()
                profile.serverFingerprint = status.serverFingerprint ?? profile.serverFingerprint
                if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
                    profiles[idx] = profile
                    store.saveProfiles(profiles)
                }
                activeProfile = profile
            }
            async let loadedProjects = client.listProjects()
            async let loadedConvs = client.listConversations(includeArchived: includeArchived)
            projects = try await loadedProjects
            conversations = try await loadedConvs.0
            if let (loadedAgents, defaultAgentId) = try? await client.listAgents() {
                agents = loadedAgents
                let installed = loadedAgents.filter { $0.installed }
                let allowed = installed.isEmpty ? loadedAgents : installed
                if !allowed.contains(where: { $0.id == selectedAgentId }) {
                    if let def = defaultAgentId, allowed.contains(where: { $0.id == def }) {
                        selectedAgentId = def
                    } else if let firstAllowed = allowed.first {
                        selectedAgentId = firstAllowed.id
                    }
                }
            }
            for c in conversations {
                if let rs = c.state?.runState {
                    lastRunStates[c.id] = rs
                }
            }
            if let snapshot = try? await client.getHostSettings() {
                cachedHostSettings = snapshot
                instances = snapshot.instances
                store.saveHostSettingsSnapshot(snapshot)
            }
            recordClientLog("INFO", "Connected to \(status.machineName) (\(projects.count) projects, \(conversations.count) chats, \(agents.count) agents)")
            if selectedProjectId == nil || projectMap[selectedProjectId ?? ""] == nil {
                selectNewestProjectForAgent()
            }
            showSplashOverlay = false
        } catch {
            serverStatus = nil
            connectionError = error.localizedDescription
            recordClientLog("ERROR", "Connection failed: \(error.localizedDescription)")
        }
    }

    public func refreshList() async {
        if isDemoMode { return }
        guard let client = apiClient else { return }
        isLoadingList = true
        defer { isLoadingList = false }
        do {
            async let loadedProjects = client.listProjects()
            async let loadedConvs = client.listConversations(includeArchived: includeArchived)
            projects = try await loadedProjects
            conversations = try await loadedConvs.0
            if let (loadedAgents, _) = try? await client.listAgents() {
                agents = loadedAgents
            }
            connectionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func selectProject(_ projectId: String?) {
        selectedProjectId = projectId
    }

    public func openConversation(_ id: String?) {
        stopStream()
        selectedConversationId = id
        activeSnapshot = nil
        guard let id else { return }

        if isDemoMode {
            activeSnapshot = demoSnapshots[id]
            return
        }

        guard let client = apiClient else { return }
        isLoadingDetail = true
        Task {
            defer { isLoadingDetail = false }
            do {
                let snapshot = try await client.getConversationDetail(id: id)
                if selectedConversationId == id {
                    if let s = snapshot.seq {
                        latestSeqByConversation[id] = s
                    }
                    activeSnapshot = snapshot
                    updateWatchdog(for: snapshot)
                }
            } catch {
                actionError = error.localizedDescription
            }
        }

        let initialSeq = latestSeqByConversation[id] ?? 0
        streamTask = Task {
            for await snapshot in streamSafely(client: client, conversationId: id, initialSeq: initialSeq) {
                if Task.isCancelled || selectedConversationId != id { break }
                if let s = snapshot.seq {
                    latestSeqByConversation[id] = s
                }
                let newRunState = snapshot.conversation.state?.runState
                let prevRunState = lastRunStates[id]
                if prevRunState == "RUN_STATE_RUNNING",
                   let newRunState, newRunState != "RUN_STATE_RUNNING",
                   notificationsEnabled {
                    recordClientLog("INFO", "Agent finished turn in '\(snapshot.conversation.displayTitle)'")
                    onConversationTurnCompleted?(snapshot.conversation)
                }
                if let newRunState {
                    lastRunStates[id] = newRunState
                }
                activeSnapshot = snapshot
                updateWatchdog(for: snapshot)
                if let idx = conversations.firstIndex(where: { $0.id == snapshot.conversation.id }) {
                    conversations[idx] = snapshot.conversation
                }
            }
        }
    }

    private func streamSafely(
        client: SaumaAPIClient,
        conversationId: String,
        initialSeq: Int
    ) -> AsyncStream<ConversationSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    for try await snap in client.streamConversation(id: conversationId, initialSeq: initialSeq) {
                        continuation.yield(snap)
                    }
                } catch {
                    // Handled gracefully
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public func stopStream() {
        streamTask?.cancel()
        streamTask = nil
        resetWatchdog()
    }

    public static func activityFingerprint(for snapshot: ConversationSnapshot) -> String {
        let last = snapshot.messages.last
        let toolSummary = last?.toolCalls.last?.summary ?? ""
        return [
            String(snapshot.seq ?? 0),
            String(snapshot.messages.count),
            last?.id ?? "",
            String(last?.text.count ?? 0),
            String(last?.thinking?.count ?? 0),
            String(last?.toolCalls.count ?? 0),
            toolSummary,
            (last?.isComplete ?? true) ? "1" : "0",
            String(snapshot.artifacts.count),
        ].joined(separator: "|")
    }

    public func canStopRemotely(_ conversation: AGConversation?) -> Bool {
        if isDemoMode { return true }
        guard let conversation else { return false }
        return conversation.id.hasPrefix("acp_")
            || conversation.id.hasPrefix("claude_")
            || conversation.agentId == "claude-code"
    }

    private func resetWatchdog() {
        watchdogTask?.cancel()
        watchdogTask = nil
        watchdogConversationId = nil
        turnStartedAt = nil
        lastOutputAt = nil
        lastActivityFingerprint = nil
        hasVerifiedAtThreshold = false
        hasNotifiedStuck = false
        activeTurnElapsedSeconds = 0
        activeTurnIdleSeconds = 0
        isCurrentTurnStuck = false
    }

    private func updateWatchdog(for snapshot: ConversationSnapshot) {
        guard snapshot.conversation.isRunning else {
            resetWatchdog()
            return
        }
        let convId = snapshot.conversation.id
        let fp = Self.activityFingerprint(for: snapshot)
        let now = Date()

        if watchdogConversationId != convId || turnStartedAt == nil {
            watchdogConversationId = convId
            turnStartedAt = now
            lastOutputAt = now
            lastActivityFingerprint = fp
            hasVerifiedAtThreshold = false
            hasNotifiedStuck = false
            activeTurnElapsedSeconds = 0
            activeTurnIdleSeconds = 0
            isCurrentTurnStuck = false
        } else if lastActivityFingerprint != fp {
            lastActivityFingerprint = fp
            lastOutputAt = now
            hasVerifiedAtThreshold = false
            hasNotifiedStuck = false
            activeTurnIdleSeconds = 0
            isCurrentTurnStuck = false
        }

        if watchdogTask == nil {
            watchdogTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    guard let self, !Task.isCancelled else { break }
                    await self.tickWatchdog()
                }
            }
        }
    }

    private func tickWatchdog() async {
        guard let convId = watchdogConversationId,
              selectedConversationId == convId,
              let snapshot = activeSnapshot,
              snapshot.conversation.isRunning,
              let started = turnStartedAt,
              let lastOut = lastOutputAt else {
            resetWatchdog()
            return
        }

        let now = Date()
        activeTurnElapsedSeconds = max(0, Int(now.timeIntervalSince(started)))
        let idle = max(0, Int(now.timeIntervalSince(lastOut)))
        activeTurnIdleSeconds = idle

        guard idle >= stuckThreshold.rawValue else {
            isCurrentTurnStuck = false
            return
        }

        // Before alarming, verify once against the bridge in case SSE silently dropped.
        if !isDemoMode && !hasVerifiedAtThreshold, let client = apiClient {
            hasVerifiedAtThreshold = true
            if let fresh = try? await client.getConversationDetail(id: convId),
               selectedConversationId == convId {
                let prevRunState = lastRunStates[convId]
                let newRunState = fresh.conversation.state?.runState
                let freshFp = Self.activityFingerprint(for: fresh)
                if let s = fresh.seq {
                    latestSeqByConversation[convId] = s
                }
                if let newRunState {
                    lastRunStates[convId] = newRunState
                }
                activeSnapshot = fresh
                if let idx = conversations.firstIndex(where: { $0.id == fresh.conversation.id }) {
                    conversations[idx] = fresh.conversation
                }
                if !fresh.conversation.isRunning {
                    if prevRunState == "RUN_STATE_RUNNING", notificationsEnabled {
                        recordClientLog("INFO", "Agent finished turn in '\(fresh.conversation.displayTitle)'")
                        onConversationTurnCompleted?(fresh.conversation)
                    }
                    resetWatchdog()
                    return
                }
                if freshFp != lastActivityFingerprint {
                    updateWatchdog(for: fresh)
                    return
                }
            }
        }

        isCurrentTurnStuck = true
        if stuckAlertsEnabled && !hasNotifiedStuck {
            hasNotifiedStuck = true
            recordClientLog("WARN", "Agent may be stuck in '\(snapshot.conversation.displayTitle)' (no output for \(idle)s)")
            onConversationStuck?(snapshot.conversation, idle)
        }
    }

    public func refreshActiveConversationNow() async {
        guard let convId = selectedConversationId else { return }
        if isDemoMode { return }
        guard let client = apiClient else { return }
        do {
            let fresh = try await client.getConversationDetail(id: convId)
            guard selectedConversationId == convId else { return }
            if let s = fresh.seq {
                latestSeqByConversation[convId] = s
            }
            if let rs = fresh.conversation.state?.runState {
                lastRunStates[convId] = rs
            }
            activeSnapshot = fresh
            if let idx = conversations.firstIndex(where: { $0.id == fresh.conversation.id }) {
                conversations[idx] = fresh.conversation
            }
            updateWatchdog(for: fresh)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func stopActiveTurn() async {
        guard let convId = selectedConversationId else { return }
        if isDemoMode {
            resetWatchdog()
            return
        }
        guard let client = apiClient else { return }
        isStoppingTurn = true
        actionError = nil
        defer { isStoppingTurn = false }
        do {
            let res = try await client.cancelConversation(id: convId)
            if res.desktopManaged == true, let msg = res.message {
                actionError = msg
            } else {
                recordClientLog("INFO", "Requested stop for '\(activeSnapshot?.conversation.displayTitle ?? convId)'")
                resetWatchdog()
                await refreshActiveConversationNow()
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func addPendingAttachment(filename: String, mimeType: String, data: Data) {
        pendingAttachments.append(
            PendingAttachment(filename: filename, mimeType: mimeType, data: data)
        )
    }

    public func removePendingAttachment(_ id: UUID) {
        pendingAttachments.removeAll { $0.id == id }
    }

    public func createNewChat(
        projectId: String?,
        agentId: String? = nil,
        title: String?,
        model: AGModelOption,
        prompt: String,
        attachments: [PendingAttachment]
    ) async throws -> AGConversation {
        let resolvedAgent = agentId ?? selectedAgentId
        if isDemoMode {
            let id = "demo_\(UUID().uuidString.prefix(8))"
            let now = ISO8601DateFormatter().string(from: Date())
            let cleanTitle = (title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
                : String(prompt.prefix(48))
            let conv = AGConversation(
                id: id,
                metadata: AGConversationMetadata(createTime: now, projectId: projectId, agentId: resolvedAgent),
                annotations: AGConversationAnnotations(title: cleanTitle),
                state: AGConversationState(summary: prompt, runState: "RUN_STATE_IDLE", updateTime: now)
            )
            let userMsg = AGMessage(id: "\(id)_u_0", stepIndex: 0, role: "user", text: prompt, createdAt: now)
            let replyMsg = AGMessage(
                id: "\(id)_a_1",
                stepIndex: 1,
                role: "assistant",
                text: "Demo response from **\(agentDisplayName(for: resolvedAgent))**:\n\nThis offline preview mirrors how Sauma displays streamed responses, collapsed tool cards, and workspace context once paired with `npx -y sauma-bridge`.",
                thinking: "Generating offline demo reply.",
                toolCalls: [AGToolCall(id: "demo_tc", name: "demo_preview", summary: "offline")],
                model: resolvedAgent,
                createdAt: now
            )
            demoSnapshots[id] = ConversationSnapshot(conversation: conv, messages: [userMsg, replyMsg], seq: 2)
            conversations.insert(conv, at: 0)
            return conv
        }

        guard let client = apiClient else {
            throw BridgeAPIError.invalidURL("No active connection")
        }
        var uploadedIds: [String] = []
        for item in attachments {
            let meta = try await client.uploadAttachment(
                filename: item.filename,
                mimeType: item.mimeType,
                data: item.data
            )
            uploadedIds.append(meta.id)
        }
        let conv = try await client.createConversation(
            projectId: projectId,
            agentId: resolvedAgent,
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.rawValue,
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            attachmentIds: uploadedIds
        )
        conversations.insert(conv, at: 0)
        return conv
    }

    public func sendCurrentMessage() async {
        guard let convId = selectedConversationId else { return }
        let trimmed = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let toUpload = pendingAttachments
        guard !trimmed.isEmpty || !toUpload.isEmpty else { return }

        if isDemoMode {
            let now = ISO8601DateFormatter().string(from: Date())
            var current = demoSnapshots[convId] ?? activeSnapshot
            guard let snap = current else { return }
            let nextIdx = snap.messages.count
            let userMsg = AGMessage(id: "\(convId)_u_\(nextIdx)", stepIndex: nextIdx, role: "user", text: trimmed, createdAt: now)
            let replyMsg = AGMessage(
                id: "\(convId)_a_\(nextIdx + 1)",
                stepIndex: nextIdx + 1,
                role: "assistant",
                text: "Demo reply from **\(agentDisplayName(for: snap.conversation.agentId))**: received `\(trimmed)`.\n\nPair a real Mac, Windows, or Linux computer via `npx -y sauma-bridge` to run live coding sessions.",
                toolCalls: [AGToolCall(id: "tc_\(nextIdx)", name: "local_bridge", summary: "demo")],
                model: snap.conversation.agentId,
                createdAt: now
            )
            let updatedSnap = ConversationSnapshot(
                conversation: snap.conversation,
                messages: snap.messages + [userMsg, replyMsg],
                artifacts: snap.artifacts,
                seq: (snap.seq ?? 0) + 2
            )
            demoSnapshots[convId] = updatedSnap
            activeSnapshot = updatedSnap
            draftPrompt = ""
            pendingAttachments = []
            current = updatedSnap
            return
        }

        guard let client = apiClient else { return }
        isSendingMessage = true
        actionError = nil
        defer { isSendingMessage = false }

        do {
            var uploadedIds: [String] = []
            var uploadedMetas: [AGAttachment] = []
            for item in toUpload {
                let meta = try await client.uploadAttachment(
                    filename: item.filename,
                    mimeType: item.mimeType,
                    data: item.data,
                    conversationId: convId
                )
                uploadedIds.append(meta.id)
                uploadedMetas.append(meta)
            }
            try await client.sendMessage(
                conversationId: convId,
                prompt: trimmed,
                model: selectedModel.rawValue,
                attachmentIds: uploadedIds
            )
            // Optimistically show the reply in the timeline while SSE catches up
            if let snap = activeSnapshot, snap.conversation.id == convId {
                let nextStep = (snap.messages.last?.stepIndex ?? 0) + 1
                let optimisticMsg = AGMessage(
                    id: "optimistic-\(UUID().uuidString)",
                    stepIndex: nextStep,
                    role: "user",
                    text: trimmed,
                    attachments: uploadedMetas,
                    createdAt: ISO8601DateFormatter().string(from: Date()),
                    isComplete: true
                )
                let updatedConv = AGConversation(
                    id: snap.conversation.id,
                    metadata: snap.conversation.metadata,
                    annotations: snap.conversation.annotations,
                    state: AGConversationState(
                        summary: snap.conversation.state?.summary,
                        runState: "RUN_STATE_RUNNING",
                        updateTime: ISO8601DateFormatter().string(from: Date())
                    )
                )
                let optimisticSnap = ConversationSnapshot(
                    conversation: updatedConv,
                    messages: snap.messages + [optimisticMsg],
                    artifacts: snap.artifacts,
                    seq: snap.seq
                )
                activeSnapshot = optimisticSnap
                updateWatchdog(for: optimisticSnap)
            }
            draftPrompt = ""
            pendingAttachments = []
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func togglePin(_ conv: AGConversation) async {
        if isDemoMode {
            let updated = AGConversation(
                id: conv.id,
                metadata: conv.metadata,
                annotations: AGConversationAnnotations(
                    title: conv.annotations?.title,
                    tags: conv.annotations?.tags,
                    archived: conv.annotations?.archived,
                    pinned: !conv.isPinned,
                    starred: conv.annotations?.starred,
                    conversationGroupId: conv.annotations?.conversationGroupId
                ),
                state: conv.state
            )
            applyConversationUpdate(updated)
            return
        }
        guard let client = apiClient else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, pinned: !conv.isPinned)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func toggleArchive(_ conv: AGConversation) async {
        if isDemoMode {
            let updated = AGConversation(
                id: conv.id,
                metadata: conv.metadata,
                annotations: AGConversationAnnotations(
                    title: conv.annotations?.title,
                    tags: conv.annotations?.tags,
                    archived: !conv.isArchived,
                    pinned: conv.annotations?.pinned,
                    starred: conv.annotations?.starred,
                    conversationGroupId: conv.annotations?.conversationGroupId
                ),
                state: conv.state
            )
            applyConversationUpdate(updated)
            return
        }
        guard let client = apiClient else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, archived: !conv.isArchived)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func renameConversation(_ conv: AGConversation, newTitle: String) async {
        let clean = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        if isDemoMode {
            let updated = AGConversation(
                id: conv.id,
                metadata: conv.metadata,
                annotations: AGConversationAnnotations(
                    title: clean,
                    tags: conv.annotations?.tags,
                    archived: conv.annotations?.archived,
                    pinned: conv.annotations?.pinned,
                    starred: conv.annotations?.starred,
                    conversationGroupId: conv.annotations?.conversationGroupId
                ),
                state: conv.state
            )
            applyConversationUpdate(updated)
            return
        }
        guard let client = apiClient else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, title: clean)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func deleteConversation(_ conv: AGConversation) async {
        if isDemoMode {
            demoSnapshots.removeValue(forKey: conv.id)
            conversations.removeAll { $0.id == conv.id }
            if selectedConversationId == conv.id { openConversation(nil) }
            return
        }
        guard let client = apiClient else { return }
        do {
            try await client.deleteConversation(id: conv.id)
            conversations.removeAll { $0.id == conv.id }
            if selectedConversationId == conv.id {
                openConversation(nil)
            }
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func switchLSInstance(_ instance: AGLSInstance) async {
        guard let client = apiClient else { return }
        do {
            _ = try await client.selectInstance(httpPort: instance.httpPort, address: instance.address)
            recordClientLog("INFO", "Switched LS instance to \(instance.address)")
            await connectAndRefresh()
        } catch {
            actionError = error.localizedDescription
            recordClientLog("ERROR", "Instance switch failed: \(error.localizedDescription)")
        }
    }

    public func syncSettingsFromHostNow() async {
        guard let client = apiClient else { return }
        do {
            let snapshot = try await client.getHostSettings()
            cachedHostSettings = snapshot
            instances = snapshot.instances
            projects = snapshot.projects
            store.saveHostSettingsSnapshot(snapshot)
            recordClientLog("INFO", "Synced host settings locally (\(snapshot.projects.count) projects)")
        } catch {
            actionError = error.localizedDescription
            recordClientLog("ERROR", "Host settings sync failed: \(error.localizedDescription)")
        }
    }

    @discardableResult
    public func handleHandoffText(_ text: String) -> Bool {
        guard let action = HandoffLinkParser.parse(text) else { return false }
        switch action {
        case .pair(let profile):
            addOrUpdateProfile(profile, activate: true)
            recordClientLog("INFO", "Paired machine \(profile.name) via link")
            return true
        case .pairWithCode(let ticket):
            Task {
                do {
                    _ = try await pairWithQRTicket(ticket)
                } catch {
                    actionError = error.localizedDescription
                    recordClientLog("ERROR", "QR pairing failed: \(error.localizedDescription)")
                }
            }
            return true
        case .openConversation(let convId):
            openConversation(convId)
            recordClientLog("INFO", "Opened conversation \(convId) via handoff link")
            return true
        }
    }

    public func handleIncomingURL(_ url: URL) {
        _ = handleHandoffText(url.absoluteString)
    }

    public var localStorageSummary: LocalStorageSummary {
        store.storageSummary(
            profilesCount: profiles.count,
            cachedProjectsCount: cachedHostSettings?.projects.count ?? 0,
            lastSyncedAt: cachedHostSettings?.syncedAt
        )
    }

    public func exportLocalSettingsJSON() throws -> String {
        let backup = LocalSettingsBackup(
            exportedAt: ISO8601DateFormatter().string(from: Date()),
            appVersion: AppVersion.current,
            appearanceMode: appearanceMode,
            useSerifResponses: useSerifResponses,
            isDesktopMode: isDesktopMode,
            notificationsEnabled: notificationsEnabled,
            stuckAlertsEnabled: stuckAlertsEnabled,
            stuckThresholdSeconds: stuckThreshold.rawValue,
            selectedModel: selectedModel.rawValue,
            selectedEffort: selectedEffort,
            selectedAgentId: selectedAgentId,
            profiles: profiles,
            activeProfileId: activeProfile?.id,
            cachedHostSettings: cachedHostSettings
        )
        return try store.exportBackupJSON(backup)
    }

    public func importLocalSettingsJSON(_ json: String) throws {
        let backup = try store.importBackupJSON(json)
        appearanceMode = backup.appearanceMode
        useSerifResponses = backup.useSerifResponses
        isDesktopMode = backup.isDesktopMode
        notificationsEnabled = backup.notificationsEnabled
        if let enabled = backup.stuckAlertsEnabled {
            stuckAlertsEnabled = enabled
        }
        if let sec = backup.stuckThresholdSeconds {
            stuckThreshold = AGStuckThreshold.nearest(to: sec)
        }
        selectedModel = AGModelOption(rawValue: backup.selectedModel) ?? .defaultModel
        selectedEffort = backup.selectedEffort
        if let agent = backup.selectedAgentId, !agent.isEmpty {
            selectedAgentId = agent
        }
        profiles = backup.profiles
        store.saveProfiles(profiles)
        if let snap = backup.cachedHostSettings {
            cachedHostSettings = snap
            projects = snap.projects
            store.saveHostSettingsSnapshot(snap)
        }
        if let activeId = backup.activeProfileId,
           let match = profiles.first(where: { $0.id == activeId }) {
            activateProfile(match)
        } else if let first = profiles.first {
            activateProfile(first)
        }
        recordClientLog("INFO", "Imported local settings backup (\(profiles.count) machine(s))")
    }

    /// Removes ALL local Sauma settings, Keychain tokens, SaumaVault files, logs, and temp files.
    public func wipeAllLocalSettingsFromPhone() {
        stopStream()
        let ids = profiles.map(\.id)
        store.wipeAllLocalSaumaData(knownProfileIDs: ids)

        isDemoMode = false
        demoSnapshots = [:]
        profiles = []
        activeProfile = nil
        apiClient = nil
        serverStatus = nil
        connectionError = nil
        isConnecting = false
        agents = []
        selectedAgentId = "antigravity-desktop"
        projects = []
        selectedProjectId = nil
        instances = []
        cachedHostSettings = nil
        conversations = []
        searchQuery = ""
        includeArchived = false
        selectedConversationId = nil
        activeSnapshot = nil
        draftPrompt = ""
        pendingAttachments = []
        actionError = nil
        appearanceMode = .system
        useSerifResponses = false
        isDesktopMode = false
        notificationsEnabled = true
        stuckAlertsEnabled = true
        stuckThreshold = .sec90
        selectedModel = .defaultModel
        selectedEffort = .auto
        showSplashOverlay = false
        clientLogs = []
        lastRunStates = [:]
        latestSeqByConversation = [:]
    }

    private func applyConversationUpdate(_ updated: AGConversation) {
        if let idx = conversations.firstIndex(where: { $0.id == updated.id }) {
            conversations[idx] = updated
        }
        if let snap = activeSnapshot, snap.conversation.id == updated.id {
            let nextSnap = ConversationSnapshot(
                conversation: updated,
                messages: snap.messages,
                artifacts: snap.artifacts,
                seq: snap.seq
            )
            activeSnapshot = nextSnap
            if isDemoMode {
                demoSnapshots[updated.id] = nextSnap
            }
        }
    }
}
