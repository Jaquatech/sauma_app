import Foundation

/// Wire format between the Sauma watch app and the iPhone app.
/// The watch has no Tailscale client, so it sends requests to the iPhone,
/// and the iPhone forwards them to the bridge with its existing connection.
/// Pure Codable types, no platform APIs, so both targets can compile this file.
public enum WatchWire {
    /// Key in the WatchConnectivity message dictionary that holds the JSON body.
    public static let key = "body"
}

public struct WatchRelayRequest: Codable, Sendable {
    public enum Action: String, Codable, Sendable {
        /// Agents and projects on the connected computer.
        case catalog
        /// Recent conversations in one project.
        case recent
        /// Last messages of one conversation.
        case messages
        /// Send a prompt, creating a conversation when none is given.
        case send
        /// Stop/cancel an active ACP or Claude CLI turn.
        case cancel
        /// Update stuck-agent alert settings on the iPhone.
        case setStuckPrefs
    }

    public var action: Action
    public var agentId: String?
    public var projectId: String?
    public var conversationId: String?
    public var prompt: String?
    public var stuckAlertsEnabled: Bool?
    public var stuckThresholdSeconds: Int?

    public init(
        action: Action,
        agentId: String? = nil,
        projectId: String? = nil,
        conversationId: String? = nil,
        prompt: String? = nil,
        stuckAlertsEnabled: Bool? = nil,
        stuckThresholdSeconds: Int? = nil
    ) {
        self.action = action
        self.agentId = agentId
        self.projectId = projectId
        self.conversationId = conversationId
        self.prompt = prompt
        self.stuckAlertsEnabled = stuckAlertsEnabled
        self.stuckThresholdSeconds = stuckThresholdSeconds
    }
}

public struct WatchAgent: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String

    public init(id: String, name: String) {
        self.id = id
        self.name = name
    }
}

public struct WatchProject: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let name: String
    public let agentId: String?

    public init(id: String, name: String, agentId: String?) {
        self.id = id
        self.name = name
        self.agentId = agentId
    }
}

public struct WatchConversation: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let title: String
    public let isRunning: Bool

    public init(id: String, title: String, isRunning: Bool) {
        self.id = id
        self.title = title
        self.isRunning = isRunning
    }
}

public struct WatchMessage: Codable, Sendable, Identifiable, Hashable {
    public let id: String
    public let role: String
    public let text: String
    public let isComplete: Bool

    public init(id: String, role: String, text: String, isComplete: Bool) {
        self.id = id
        self.role = role
        self.text = text
        self.isComplete = isComplete
    }

    public var isUser: Bool { role == "user" }
}

/// Single reply shape for every action. `ok == false` carries `error`.
public struct WatchRelayReply: Codable, Sendable {
    public var ok: Bool
    public var error: String?
    public var agents: [WatchAgent]?
    public var projects: [WatchProject]?
    public var conversations: [WatchConversation]?
    public var conversationId: String?
    public var isRunning: Bool?
    public var messages: [WatchMessage]?
    public var cancelled: Bool?
    public var stuckAlertsEnabled: Bool?
    public var stuckThresholdSeconds: Int?
    public var activityKey: String?

    public init(
        ok: Bool,
        error: String? = nil,
        agents: [WatchAgent]? = nil,
        projects: [WatchProject]? = nil,
        conversations: [WatchConversation]? = nil,
        conversationId: String? = nil,
        isRunning: Bool? = nil,
        messages: [WatchMessage]? = nil,
        cancelled: Bool? = nil,
        stuckAlertsEnabled: Bool? = nil,
        stuckThresholdSeconds: Int? = nil,
        activityKey: String? = nil
    ) {
        self.ok = ok
        self.error = error
        self.agents = agents
        self.projects = projects
        self.conversations = conversations
        self.conversationId = conversationId
        self.isRunning = isRunning
        self.messages = messages
        self.cancelled = cancelled
        self.stuckAlertsEnabled = stuckAlertsEnabled
        self.stuckThresholdSeconds = stuckThresholdSeconds
        self.activityKey = activityKey
    }

    public static func failure(_ message: String) -> WatchRelayReply {
        WatchRelayReply(ok: false, error: message)
    }
}
