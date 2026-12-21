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

    // Preferences & Diagnostics (aligned with antigravity-android & Claude iOS)
    public var appearanceMode: AGAppearanceMode = .system {
        didSet { UserDefaults.standard.set(appearanceMode.rawValue, forKey: "ag.pref.appearance") }
    }
    public var useSerifResponses: Bool = false {
        didSet { UserDefaults.standard.set(useSerifResponses, forKey: "ag.pref.serifResponses") }
    }
    public var isDesktopMode: Bool = false {
        didSet { UserDefaults.standard.set(isDesktopMode, forKey: "ag.pref.desktopMode") }
    }
    public var notificationsEnabled: Bool = true {
        didSet { UserDefaults.standard.set(notificationsEnabled, forKey: "ag.pref.notifications") }
    }
    public var githubRepo: String = "" {
        didSet { UserDefaults.standard.set(githubRepo, forKey: "ag.pref.githubRepo") }
    }
    public var autoCheckUpdates: Bool = true {
        didSet { UserDefaults.standard.set(autoCheckUpdates, forKey: "ag.pref.autoCheckUpdates") }
    }
    public var latestUpdate: UpdateCheckResult?
    public var isCheckingUpdates = false
    public var updateCheckError: String?

    public var showSplashOverlay: Bool = false
    public var clientLogs: [AGDiagnosticLogEntry] = []
    public var onConversationTurnCompleted: ((AGConversation) -> Void)?

    private let store: ConnectionStore
    private var apiClient: AntigravityAPIClient?
    private var streamTask: Task<Void, Never>?
    private var lastRunStates: [String: String] = [:]

    public init(store: ConnectionStore = ConnectionStore()) {
        self.store = store
        if let rawAppearance = UserDefaults.standard.string(forKey: "ag.pref.appearance"),
           let mode = AGAppearanceMode(rawValue: rawAppearance) {
            self.appearanceMode = mode
        }
        self.useSerifResponses = UserDefaults.standard.bool(forKey: "ag.pref.serifResponses")
        self.isDesktopMode = UserDefaults.standard.bool(forKey: "ag.pref.desktopMode")
        if UserDefaults.standard.object(forKey: "ag.pref.notifications") != nil {
            self.notificationsEnabled = UserDefaults.standard.bool(forKey: "ag.pref.notifications")
        }
        self.githubRepo = UserDefaults.standard.string(forKey: "ag.pref.githubRepo") ?? "Jaquatech/antigravity-iphone"
        if UserDefaults.standard.object(forKey: "ag.pref.autoCheckUpdates") != nil {
            self.autoCheckUpdates = UserDefaults.standard.bool(forKey: "ag.pref.autoCheckUpdates")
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
            self.apiClient = AntigravityAPIClient(baseURL: profile.baseURL, authToken: profile.authToken)
            self.showSplashOverlay = true
        }
        recordClientLog("INFO", "Initialized AntigravityMobile v\(AppVersion.current) (\(loaded.count) saved machine(s))")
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

    public func exportableLogsText(serverDiagnostics: AGDiagnosticsResponse?) -> String {
        var lines: [String] = []
        lines.append("=== Antigravity iOS Flight Recorder Logs ===")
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

    public var currentClient: AntigravityAPIClient? {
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
        return conversations.filter { conv in
            if let selectedProjectId, conv.projectId != selectedProjectId {
                return false
            }
            if !includeArchived && conv.isArchived {
                return false
            }
            if q.isEmpty { return true }
            let projName = projectName(for: conv.projectId)?.lowercased() ?? ""
            return conv.displayTitle.lowercased().contains(q)
                || conv.summaryPreview.lowercased().contains(q)
                || projName.contains(q)
        }
    }

    public var pinnedConversations: [AGConversation] {
        filteredConversations.filter { $0.isPinned }
    }

    public var recentConversations: [AGConversation] {
        filteredConversations.filter { !$0.isPinned }
    }

    public func addOrUpdateProfile(_ profile: MachineProfile, activate: Bool = true) {
        if let idx = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[idx] = profile
        } else {
            profiles.append(profile)
        }
        store.saveProfiles(profiles)
        if activate {
            activateProfile(profile)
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
                apiClient = AntigravityAPIClient(baseURL: activeProfile.baseURL, authToken: activeProfile.authToken)
            } else {
                apiClient = nil
                serverStatus = nil
                projects = []
                conversations = []
                stopStream()
            }
        }
    }

    public func activateProfile(_ profile: MachineProfile) {
        stopStream()
        activeProfile = profile
        store.saveActiveProfileID(profile.id)
        apiClient = AntigravityAPIClient(baseURL: profile.baseURL, authToken: profile.authToken)
        selectedConversationId = nil
        activeSnapshot = nil
        Task {
            await connectAndRefresh()
        }
    }

    public func testConnection(baseURL: String, authToken: String) async throws -> ServerStatus {
        let client = AntigravityAPIClient(baseURL: baseURL, authToken: authToken)
        return try await client.getStatus()
    }

    public func connectAndRefresh() async {
        guard let client = apiClient else {
            connectionError = "No machine configured yet."
            return
        }
        isConnecting = true
        connectionError = nil
        defer { isConnecting = false }

        do {
            let status = try await client.getStatus()
            serverStatus = status
            if var profile = activeProfile {
                profile.lastConnectedAt = Date()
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
            for c in conversations {
                if let rs = c.state?.runState {
                    lastRunStates[c.id] = rs
                }
            }
            if let snapshot = try? await client.getHostSettings() {
                cachedHostSettings = snapshot
                instances = snapshot.instances
                store.saveHostSettingsSnapshot(snapshot)
                if githubRepo.isEmpty, let repo = snapshot.githubRepo, !repo.isEmpty {
                    githubRepo = repo
                }
            }
            if autoCheckUpdates && !githubRepo.isEmpty && latestUpdate == nil {
                Task { await checkForGitHubUpdates() }
            }
            recordClientLog("INFO", "Connected to \(status.machineName) (LS v\(status.lsVersion ?? "?"), \(projects.count) projects, \(conversations.count) chats)")
            showSplashOverlay = false
        } catch {
            serverStatus = nil
            connectionError = error.localizedDescription
            recordClientLog("ERROR", "Connection failed: \(error.localizedDescription)")
        }
    }

    public func refreshList() async {
        guard let client = apiClient else { return }
        isLoadingList = true
        defer { isLoadingList = false }
        do {
            async let loadedProjects = client.listProjects()
            async let loadedConvs = client.listConversations(includeArchived: includeArchived)
            projects = try await loadedProjects
            conversations = try await loadedConvs.0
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
        pendingAttachments = []
        guard let id, let client = apiClient else { return }

        isLoadingDetail = true
        Task {
            defer { isLoadingDetail = false }
            do {
                let snapshot = try await client.getConversationDetail(id: id)
                if selectedConversationId == id {
                    activeSnapshot = snapshot
                }
            } catch {
                actionError = error.localizedDescription
            }
        }

        streamTask = Task {
            for await snapshot in streamSafely(client: client, conversationId: id) {
                if Task.isCancelled || selectedConversationId != id { break }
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
                if let idx = conversations.firstIndex(where: { $0.id == snapshot.conversation.id }) {
                    conversations[idx] = snapshot.conversation
                }
            }
        }
    }

    private func streamSafely(
        client: AntigravityAPIClient,
        conversationId: String
    ) -> AsyncStream<ConversationSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                do {
                    for try await snap in client.streamConversation(id: conversationId) {
                        continuation.yield(snap)
                    }
                } catch {
                    // Handled gracefully; user can pull to refresh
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
        title: String?,
        model: AGModelOption,
        prompt: String,
        attachments: [PendingAttachment]
    ) async throws -> AGConversation {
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
            title: title?.trimmingCharacters(in: .whitespacesAndNewlines),
            model: model.rawValue,
            prompt: prompt.trimmingCharacters(in: .whitespacesAndNewlines),
            attachmentIds: uploadedIds
        )
        conversations.insert(conv, at: 0)
        return conv
    }

    public func sendCurrentMessage() async {
        guard let client = apiClient, let convId = selectedConversationId else { return }
        let trimmed = draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let toUpload = pendingAttachments
        guard !trimmed.isEmpty || !toUpload.isEmpty else { return }

        isSendingMessage = true
        actionError = nil
        defer { isSendingMessage = false }

        do {
            var uploadedIds: [String] = []
            for item in toUpload {
                let meta = try await client.uploadAttachment(
                    filename: item.filename,
                    mimeType: item.mimeType,
                    data: item.data,
                    conversationId: convId
                )
                uploadedIds.append(meta.id)
            }
            try await client.sendMessage(
                conversationId: convId,
                prompt: trimmed,
                model: selectedModel.rawValue,
                attachmentIds: uploadedIds
            )
            draftPrompt = ""
            pendingAttachments = []
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func togglePin(_ conv: AGConversation) async {
        guard let client = apiClient else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, pinned: !conv.isPinned)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func toggleArchive(_ conv: AGConversation) async {
        guard let client = apiClient else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, archived: !conv.isArchived)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func renameConversation(_ conv: AGConversation, newTitle: String) async {
        guard let client = apiClient else { return }
        let clean = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        do {
            let updated = try await client.updateConversation(id: conv.id, title: clean)
            applyConversationUpdate(updated)
        } catch {
            actionError = error.localizedDescription
        }
    }

    public func deleteConversation(_ conv: AGConversation) async {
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
            if githubRepo.isEmpty, let repo = snapshot.githubRepo, !repo.isEmpty {
                githubRepo = repo
            }
            recordClientLog("INFO", "Synced host settings locally (\(snapshot.projects.count) projects)")
        } catch {
            actionError = error.localizedDescription
            recordClientLog("ERROR", "Host settings sync failed: \(error.localizedDescription)")
        }
    }

    public func checkForGitHubUpdates() async {
        let slug = githubRepo.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !slug.isEmpty else {
            updateCheckError = "Set a GitHub repository (owner/repo) to check for updates."
            return
        }
        isCheckingUpdates = true
        updateCheckError = nil
        defer { isCheckingUpdates = false }
        do {
            let result = try await GitHubUpdateChecker.checkForUpdates(repoSlug: slug)
            latestUpdate = result
            recordClientLog("INFO", "GitHub update check: current=\(result.currentVersion), latest=\(result.latestVersion), available=\(result.isUpdateAvailable)")
        } catch {
            updateCheckError = error.localizedDescription
            recordClientLog("WARN", "GitHub update check failed: \(error.localizedDescription)")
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
            selectedModel: selectedModel.rawValue,
            selectedEffort: selectedEffort,
            githubRepo: githubRepo,
            autoCheckUpdates: autoCheckUpdates,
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
        selectedModel = AGModelOption(rawValue: backup.selectedModel) ?? .defaultModel
        selectedEffort = backup.selectedEffort
        githubRepo = backup.githubRepo
        autoCheckUpdates = backup.autoCheckUpdates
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

    /// Removes ALL local Antigravity settings, tokens, cached host snapshots, logs, and temp files from this device.
    public func wipeAllLocalSettingsFromPhone() {
        stopStream()
        let ids = profiles.map(\.id)
        store.wipeAllLocalAntigravityData(knownProfileIDs: ids)

        profiles = []
        activeProfile = nil
        apiClient = nil
        serverStatus = nil
        connectionError = nil
        isConnecting = false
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
        selectedModel = .defaultModel
        selectedEffort = .auto
        githubRepo = ""
        autoCheckUpdates = true
        latestUpdate = nil
        updateCheckError = nil
        showSplashOverlay = false
        clientLogs = []
        lastRunStates = [:]
    }

    private func applyConversationUpdate(_ updated: AGConversation) {
        if let idx = conversations.firstIndex(where: { $0.id == updated.id }) {
            conversations[idx] = updated
        }
        if let snap = activeSnapshot, snap.conversation.id == updated.id {
            activeSnapshot = ConversationSnapshot(
                conversation: updated,
                messages: snap.messages,
                artifacts: snap.artifacts
            )
        }
    }
}
