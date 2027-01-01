import Foundation

public struct MachineProfile: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID
    public var name: String
    public var baseURL: String
    public var authToken: String
    public var serverFingerprint: String?
    public var lastConnectedAt: Date?
    /// Tailscale address (MagicDNS name or 100.x IP), used when away from the home network.
    public var tailscaleURL: String?
    /// Which address to use. Optional so profiles saved by older versions still decode.
    public var routePreference: RoutePreference?

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        authToken: String,
        serverFingerprint: String? = nil,
        lastConnectedAt: Date? = nil,
        tailscaleURL: String? = nil,
        routePreference: RoutePreference? = nil
    ) {
        self.id = id
        self.name = name
        self.baseURL = Self.normalizeBaseURL(baseURL)
        self.authToken = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        self.serverFingerprint = serverFingerprint
        self.lastConnectedAt = lastConnectedAt
        self.tailscaleURL = tailscaleURL.map { Self.normalizeBaseURL($0) }
        self.routePreference = routePreference
    }

    public static func normalizeBaseURL(_ raw: String) -> String {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        if !trimmed.isEmpty && !trimmed.contains("://") {
            trimmed = "http://" + trimmed
        }
        return trimmed
    }

    public var displayHost: String {
        URL(string: baseURL)?.host ?? baseURL
    }
}

public struct QRPairingTicket: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let code: String
    public let fingerprint: String?
    public let name: String
    public let useTLS: Bool
    /// Fallback hosts tried in order if `host` is unreachable (e.g. Tailscale MagicDNS name, Tailscale IP).
    public let alternateHosts: [String]

    public init(
        host: String,
        port: Int = 8787,
        code: String,
        fingerprint: String? = nil,
        name: String = "Sauma Host",
        useTLS: Bool = false,
        alternateHosts: [String] = []
    ) {
        self.host = host
        self.port = port
        self.code = code
        self.fingerprint = fingerprint
        self.name = name
        self.useTLS = useTLS
        self.alternateHosts = alternateHosts
    }

    public var baseURL: String {
        let scheme = useTLS ? "https" : "http"
        if (useTLS && port == 443) || (!useTLS && port == 80) {
            return "\(scheme)://\(host)"
        }
        return "\(scheme)://\(host):\(port)"
    }
}

public struct AGAgentInfo: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let protocolType: String
    public let installed: Bool
    public let availableViaNpx: Bool
    public let description: String

    public init(
        id: String,
        name: String,
        protocolType: String,
        installed: Bool,
        availableViaNpx: Bool = false,
        description: String = ""
    ) {
        self.id = id
        self.name = name
        self.protocolType = protocolType
        self.installed = installed
        self.availableViaNpx = availableViaNpx
        self.description = description
    }

    public var isUsable: Bool { installed || availableViaNpx }
}

public struct ServerPing: Codable, Sendable, Equatable {
    public let ok: Bool
    public let service: String
    public let version: String?
    public let machineName: String
    public let serverFingerprint: String?
    public let requiresAuth: Bool
}

public struct ServerStatus: Codable, Sendable, Equatable {
    public let ok: Bool
    public let machineName: String
    public let platform: String
    public let lsConnected: Bool
    public let lsAddress: String?
    public let lsVersion: String?
    public let lsError: String?
    public let projectCount: Int
    public let syncEngine: String?
    public let serverFingerprint: String?
    public let serverTime: String?
}

public struct AGProject: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let name: String
    public let folders: [String]
    public let agentId: String?
    public let isSidecar: Bool?
    public let sidecarId: String?

    public init(
        id: String,
        name: String,
        folders: [String] = [],
        agentId: String? = nil,
        isSidecar: Bool? = false,
        sidecarId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.folders = folders
        self.agentId = agentId
        self.isSidecar = isSidecar
        self.sidecarId = sidecarId
    }
}

public struct AGConversationMetadata: Codable, Sendable, Equatable {
    public let createTime: String?
    public let projectId: String?
    public let environmentId: String?
    public let parentConversationId: String?
    public let rootConversationId: String?
    public let agentId: String?
    public let tags: [String]?

    public init(
        createTime: String? = nil,
        projectId: String? = nil,
        environmentId: String? = nil,
        parentConversationId: String? = nil,
        rootConversationId: String? = nil,
        agentId: String? = nil,
        tags: [String]? = nil
    ) {
        self.createTime = createTime
        self.projectId = projectId
        self.environmentId = environmentId
        self.parentConversationId = parentConversationId
        self.rootConversationId = rootConversationId
        self.agentId = agentId
        self.tags = tags
    }
}

public struct AGConversationAnnotations: Codable, Sendable, Equatable {
    public let title: String?
    public let tags: [String]?
    public let archived: Bool?
    public let pinned: Bool?
    public let starred: Bool?
    public let conversationGroupId: String?

    public init(
        title: String? = nil,
        tags: [String]? = nil,
        archived: Bool? = nil,
        pinned: Bool? = nil,
        starred: Bool? = nil,
        conversationGroupId: String? = nil
    ) {
        self.title = title
        self.tags = tags
        self.archived = archived
        self.pinned = pinned
        self.starred = starred
        self.conversationGroupId = conversationGroupId
    }
}

public struct AGConversationState: Codable, Sendable, Equatable {
    public let summary: String?
    public let runState: String?
    public let updateTime: String?

    public init(summary: String? = nil, runState: String? = nil, updateTime: String? = nil) {
        self.summary = summary
        self.runState = runState
        self.updateTime = updateTime
    }
}

public struct AGConversation: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let metadata: AGConversationMetadata?
    public let annotations: AGConversationAnnotations?
    public let state: AGConversationState?

    public init(
        id: String,
        metadata: AGConversationMetadata? = nil,
        annotations: AGConversationAnnotations? = nil,
        state: AGConversationState? = nil
    ) {
        self.id = id
        self.metadata = metadata
        self.annotations = annotations
        self.state = state
    }

    public var displayTitle: String {
        if let title = annotations?.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        if let summary = state?.summary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !summary.isEmpty {
            return summary.count > 64 ? String(summary.prefix(61)) + "…" : summary
        }
        return "Untitled Chat"
    }

    public var summaryPreview: String {
        state?.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    public var projectId: String? {
        guard let pid = metadata?.projectId, !pid.isEmpty else { return nil }
        return pid
    }

    public var agentId: String {
        metadata?.agentId ?? "antigravity-desktop"
    }

    public var isRunning: Bool {
        state?.runState == "RUN_STATE_RUNNING"
    }

    public var isPinned: Bool { annotations?.pinned == true }
    public var isStarred: Bool { annotations?.starred == true }
    public var isArchived: Bool { annotations?.archived == true }

    public var updatedDate: Date? {
        Self.parseISO8601(state?.updateTime) ?? Self.parseISO8601(metadata?.createTime)
    }

    public var relativeTimeText: String {
        guard let date = updatedDate else { return "" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static func parseISO8601(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = frac.date(from: value) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: value)
    }
}

public struct AGAttachment: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let filename: String
    public let mimeType: String
    public let sizeBytes: Int
    public let createdAt: String?
    public let conversationId: String?

    public init(
        id: String,
        filename: String,
        mimeType: String,
        sizeBytes: Int,
        createdAt: String? = nil,
        conversationId: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.createdAt = createdAt
        self.conversationId = conversationId
    }

    public var isImage: Bool { mimeType.lowercased().hasPrefix("image/") }
    public var isAudio: Bool { mimeType.lowercased().hasPrefix("audio/") }
    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
    }
}

public struct AGToolCall: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let name: String
    public let summary: String

    public init(id: String, name: String, summary: String) {
        self.id = id
        self.name = name
        self.summary = summary
    }
}

public struct AGMessage: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let stepIndex: Int
    public let role: String
    public let text: String
    public let attachments: [AGAttachment]
    public let thinking: String?
    public let toolCalls: [AGToolCall]
    public let model: String?
    public let createdAt: String?
    public let isComplete: Bool?

    public init(
        id: String,
        stepIndex: Int,
        role: String,
        text: String,
        attachments: [AGAttachment] = [],
        thinking: String? = nil,
        toolCalls: [AGToolCall] = [],
        model: String? = nil,
        createdAt: String? = nil,
        isComplete: Bool? = true
    ) {
        self.id = id
        self.stepIndex = stepIndex
        self.role = role
        self.text = text
        self.attachments = attachments
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.model = model
        self.createdAt = createdAt
        self.isComplete = isComplete
    }

    public var isUser: Bool { role == "user" }
}

public struct AGArtifact: Codable, Sendable, Identifiable, Equatable {
    public var id: String { name }
    public let name: String
    public let sizeBytes: Int
    public let updatedAt: String
    public let mimeType: String

    public var isImage: Bool { mimeType.lowercased().hasPrefix("image/") }
    public var isMarkdown: Bool {
        let lower = name.lowercased()
        return lower.hasSuffix(".md") || mimeType.lowercased().contains("markdown")
    }
}

public struct ConversationSnapshot: Codable, Sendable, Equatable {
    public let conversation: AGConversation
    public let messages: [AGMessage]
    public let artifacts: [AGArtifact]
    public let seq: Int?
    public let lastActivityAt: String?

    public init(
        conversation: AGConversation,
        messages: [AGMessage],
        artifacts: [AGArtifact] = [],
        seq: Int? = nil,
        lastActivityAt: String? = nil
    ) {
        self.conversation = conversation
        self.messages = messages
        self.artifacts = artifacts
        self.seq = seq
        self.lastActivityAt = lastActivityAt
    }
}

public struct CancelConversationResponse: Codable, Sendable, Equatable {
    public let ok: Bool
    public let cancelled: Bool?
    public let desktopManaged: Bool?
    public let message: String?

    public init(ok: Bool, cancelled: Bool? = nil, desktopManaged: Bool? = nil, message: String? = nil) {
        self.ok = ok
        self.cancelled = cancelled
        self.desktopManaged = desktopManaged
        self.message = message
    }
}

public enum AGStuckThreshold: Int, CaseIterable, Identifiable, Sendable, Codable {
    case sec30 = 30
    case sec60 = 60
    case sec90 = 90
    case sec120 = 120
    case sec180 = 180
    case sec300 = 300

    public var id: Int { rawValue }

    public var displayName: String {
        switch self {
        case .sec30: return "30 sec (Fast machine)"
        case .sec60: return "1 min"
        case .sec90: return "90 sec (Default)"
        case .sec120: return "2 min"
        case .sec180: return "3 min"
        case .sec300: return "5 min (Heavy builds)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .sec30: return "30s"
        case .sec60: return "1m"
        case .sec90: return "90s"
        case .sec120: return "2m"
        case .sec180: return "3m"
        case .sec300: return "5m"
        }
    }

    public static func nearest(to seconds: Int) -> AGStuckThreshold {
        guard seconds > 0 else { return .sec90 }
        return allCases.min(by: { abs($0.rawValue - seconds) < abs($1.rawValue - seconds) }) ?? .sec90
    }

    public static func formatDuration(_ seconds: Int) -> String {
        let clamped = max(0, seconds)
        if clamped < 60 { return "\(clamped)s" }
        let mins = clamped / 60
        let secs = clamped % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }
}

public struct SyncDeltaEvent: Codable, Sendable, Equatable, Identifiable {
    public var id: Int { seq }
    public let seq: Int
    public let sessionId: String
    public let type: String
    public let createdAt: String
}

public struct SyncEventsResponse: Codable, Sendable, Equatable {
    public let sessionId: String
    public let latestSeq: Int
    public let events: [SyncDeltaEvent]
}

public struct PendingAttachment: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let filename: String
    public let mimeType: String
    public let data: Data

    public init(id: UUID = UUID(), filename: String, mimeType: String, data: Data) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
    }

    public var isImage: Bool { mimeType.lowercased().hasPrefix("image/") }
    public var isAudio: Bool { mimeType.lowercased().hasPrefix("audio/") }
    public var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
}

public enum AGModelOption: String, CaseIterable, Identifiable, Sendable {
    case defaultModel = "default"
    case carbon = "gemini-4-carbon"
    case neon = "gemini-4-neon"
    case hydrogen = "gemini-4-hydrogen"
    case orchestrator = "orchestrator"
    case pro = "pro"
    case flash = "flash"
    case flashLite = "flash_lite"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .defaultModel: return "Default"
        case .carbon: return "Gemini 4 Carbon"
        case .neon: return "Gemini 4 Neon"
        case .hydrogen: return "Gemini 4 Hydrogen"
        case .orchestrator: return "Orchestrator"
        case .pro: return "Pro"
        case .flash: return "Flash"
        case .flashLite: return "Flash Lite"
        }
    }

    public var shortName: String {
        switch self {
        case .defaultModel: return "Default"
        case .carbon: return "Carbon"
        case .neon: return "Neon"
        case .hydrogen: return "Hydrogen"
        case .orchestrator: return "Orchestrator"
        case .pro: return "Pro"
        case .flash: return "Flash"
        case .flashLite: return "Lite"
        }
    }

    public var subtitle: String {
        switch self {
        case .defaultModel: return "Use host agent default"
        case .carbon: return "Frontier Gemini reasoning"
        case .neon: return "Flagship reasoning model"
        case .hydrogen: return "Fast general-purpose Gemini"
        case .orchestrator: return "Planner + fast executor pair"
        case .pro: return "Pro tier alias"
        case .flash: return "Flash tier alias (fast)"
        case .flashLite: return "Ultra-fast lightweight tier"
        }
    }
}

public enum AGReasoningEffort: String, CaseIterable, Identifiable, Sendable, Codable {
    case auto = "auto"
    case low = "low"
    case medium = "medium"
    case high = "high"
    case xhigh = "xhigh"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .low: return "Low"
        case .medium: return "Medium"
        case .high: return "High"
        case .xhigh: return "Extra"
        }
    }
}

public enum AGAppearanceMode: String, CaseIterable, Identifiable, Sendable, Codable {
    case system = "system"
    case light = "light"
    case dark = "dark"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

public struct AGWorkspaceEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: String { relativePath }
    public let name: String
    public let relativePath: String
    public let isDirectory: Bool
    public let sizeBytes: Int
    public let updatedAt: String
    public let ext: String

    public var formattedSize: String {
        isDirectory ? "Folder" : ByteCountFormatter.string(fromByteCount: Int64(sizeBytes), countStyle: .file)
    }
}

public struct AGWorkspaceDirectoryResponse: Codable, Sendable, Equatable {
    public let rootPath: String
    public let currentPath: String
    public let entries: [AGWorkspaceEntry]
}

public struct AGWorkspaceFilePreview: Codable, Sendable, Equatable {
    public let name: String
    public let relativePath: String
    public let sizeBytes: Int
    public let isBinary: Bool
    public let truncated: Bool
    public let content: String
}

public struct AGGitDiffFileStat: Codable, Sendable, Identifiable, Equatable {
    public var id: String { path }
    public let status: String
    public let path: String
    public let added: Int
    public let removed: Int
}

public struct AGGitDiffResponse: Codable, Sendable, Equatable {
    public let isGitRepo: Bool
    public let branch: String?
    public let files: [AGGitDiffFileStat]
    public let rawDiff: String
    public let totalAdded: Int
    public let totalRemoved: Int
}

public struct AGCommandExecutionResult: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let projectId: String
    public let cwd: String
    public let command: String
    public let exitCode: Int
    public let stdout: String
    public let stderr: String
    public let durationMs: Int
    public let createdAt: String
}

public struct AGDiagnosticLogEntry: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let timestamp: String
    public let level: String
    public let message: String

    public init(id: String = UUID().uuidString, timestamp: String = ISO8601DateFormatter().string(from: Date()), level: String, message: String) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
    }
}

public struct AGSystemTelemetry: Codable, Sendable, Equatable {
    public let machineName: String
    public let hostname: String
    public let platform: String
    public let arch: String
    public let osRelease: String
    public let cpuModel: String
    public let cpuCores: Int
    public let totalMemBytes: Int64
    public let freeMemBytes: Int64
    public let systemUptimeSeconds: Int
    public let bridgeUptimeSeconds: Int
    public let nodeVersion: String
    public let lsConnected: Bool
    public let lsAddress: String?
    public let lsVersion: String?
    public let lsPid: Int?
    public let projectCount: Int

    public var usedMemoryFraction: Double {
        guard totalMemBytes > 0 else { return 0 }
        return Double(totalMemBytes - freeMemBytes) / Double(totalMemBytes)
    }

    public var formattedMemorySummary: String {
        let used = ByteCountFormatter.string(fromByteCount: totalMemBytes - freeMemBytes, countStyle: .memory)
        let total = ByteCountFormatter.string(fromByteCount: totalMemBytes, countStyle: .memory)
        return "\(used) / \(total)"
    }
}

public enum AppVersion {
    /// Marketing version from the app's own build settings, so it always matches the installed build.
    public static var current: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.2.1"
    }
    /// Build number, for example "102".
    public static var build: String {
        (Bundle.main.infoDictionary?["CFBundleVersion"] as? String) ?? "?"
    }
    /// For example "1.2.1 (102)".
    public static var fullVersion: String {
        "\(current) (\(build))"
    }
    public static let publisher = "Jan Romppanen"
    public static let websiteURL = URL(string: "https://sauma.si")!
    public static let privacyPolicyURL = URL(string: "https://sauma.si/privacy")!
    public static let bridgeCommand = "npx -y github:Jaquatech/sauma_app"
}

public struct AGLSInstance: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let address: String
    public let httpPort: Int?
    public let lsVersion: String?
    public let pid: Int?
    public let source: String?
    public let isActive: Bool
}

public struct AGHostSettingsSnapshot: Codable, Sendable, Equatable {
    public let machineName: String
    public let platform: String
    public let bridgeVersion: String
    public let serverFingerprint: String?
    public let activeInstance: AGLSInstance?
    public let instances: [AGLSInstance]
    public let projects: [AGProject]
    public let supportedModels: [String]
    public let syncedAt: String

    public init(
        machineName: String,
        platform: String,
        bridgeVersion: String,
        serverFingerprint: String? = nil,
        activeInstance: AGLSInstance?,
        instances: [AGLSInstance],
        projects: [AGProject],
        supportedModels: [String],
        syncedAt: String
    ) {
        self.machineName = machineName
        self.platform = platform
        self.bridgeVersion = bridgeVersion
        self.serverFingerprint = serverFingerprint
        self.activeInstance = activeInstance
        self.instances = instances
        self.projects = projects
        self.supportedModels = supportedModels
        self.syncedAt = syncedAt
    }
}

public struct LocalSettingsBackup: Codable, Sendable, Equatable {
    public let exportedAt: String
    public let appVersion: String
    public let appearanceMode: AGAppearanceMode
    public let useSerifResponses: Bool
    public let isDesktopMode: Bool
    public let notificationsEnabled: Bool
    public let stuckAlertsEnabled: Bool?
    public let stuckThresholdSeconds: Int?
    public let selectedModel: String
    public let selectedEffort: AGReasoningEffort
    public let selectedAgentId: String?
    public let profiles: [MachineProfile]
    public let activeProfileId: UUID?
    public let cachedHostSettings: AGHostSettingsSnapshot?

    public init(
        exportedAt: String,
        appVersion: String,
        appearanceMode: AGAppearanceMode,
        useSerifResponses: Bool,
        isDesktopMode: Bool,
        notificationsEnabled: Bool,
        stuckAlertsEnabled: Bool? = nil,
        stuckThresholdSeconds: Int? = nil,
        selectedModel: String,
        selectedEffort: AGReasoningEffort,
        selectedAgentId: String? = nil,
        profiles: [MachineProfile],
        activeProfileId: UUID?,
        cachedHostSettings: AGHostSettingsSnapshot?
    ) {
        self.exportedAt = exportedAt
        self.appVersion = appVersion
        self.appearanceMode = appearanceMode
        self.useSerifResponses = useSerifResponses
        self.isDesktopMode = isDesktopMode
        self.notificationsEnabled = notificationsEnabled
        self.stuckAlertsEnabled = stuckAlertsEnabled
        self.stuckThresholdSeconds = stuckThresholdSeconds
        self.selectedModel = selectedModel
        self.selectedEffort = selectedEffort
        self.selectedAgentId = selectedAgentId
        self.profiles = profiles
        self.activeProfileId = activeProfileId
        self.cachedHostSettings = cachedHostSettings
    }
}

public struct LocalStorageSummary: Sendable, Equatable {
    public let savedMachinesCount: Int
    public let cachedProjectsCount: Int
    public let vaultSizeBytes: Int64
    public let lastSyncedAt: String?

    public var formattedVaultSize: String {
        ByteCountFormatter.string(fromByteCount: vaultSizeBytes, countStyle: .file)
    }
}

public struct AGDiagnosticsResponse: Codable, Sendable, Equatable {
    public let system: AGSystemTelemetry
    public let logs: [AGDiagnosticLogEntry]
    public let commands: [AGCommandExecutionResult]
}
