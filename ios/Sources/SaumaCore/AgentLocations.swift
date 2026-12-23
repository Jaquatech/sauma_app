import Foundation

/// Where each product's chats run, matching what the bridge does. Shown in the app so local
/// agents are not confused with cloud chats.
public enum AgentLocations {
    public struct Entry: Sendable, Identifiable {
        public var id: String { agentId }
        public let agentId: String
        public let name: String
        public let summary: String
    }

    public static let all: [Entry] = [
        Entry(agentId: "claude-code", name: "Claude Code",
              summary: "Runs on your computer through ACP (claude-agent-acp). It uses that computer's Claude Code login, files and project history. Not the same as Claude cloud chats on claude.ai."),
        Entry(agentId: "antigravity-desktop", name: "Antigravity Desktop",
              summary: "Syncs chats with the Antigravity app running on your computer. Needs that app open."),
        Entry(agentId: "antigravity-cli", name: "Antigravity CLI",
              summary: "Runs on your computer through ACP (agy acp)."),
        Entry(agentId: "grok-bot", name: "Grok Bot",
              summary: "Runs on your computer through the local Grok Bot bridge."),
        Entry(agentId: "github-copilot", name: "GitHub Copilot",
              summary: "Runs on your computer as the Copilot CLI (copilot --acp). It appears only when the copilot command is installed and found on that computer."),
        Entry(agentId: "codex", name: "Codex",
              summary: "Runs on your computer through ACP (codex-acp)."),
        Entry(agentId: "gemini-cli", name: "Gemini CLI",
              summary: "Runs on your computer through ACP (gemini --acp)."),
        Entry(agentId: "opencode", name: "OpenCode",
              summary: "Runs on your computer through ACP (opencode acp)."),
    ]

    /// The iPhone app runs no agent itself. Every entry above runs on the paired computer.
    public static let note = "The iPhone app runs nothing itself. Each agent here runs on the paired computer, and the app talks to it over your Wi-Fi or Tailscale. Claude cloud chats on claude.ai are separate and do not appear here."
}
