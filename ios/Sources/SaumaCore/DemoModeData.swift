import Foundation

/// Offline interactive demo dataset for first-time exploration and Apple App Store Review.
public enum DemoModeData {
    public static let demoProfile = MachineProfile(
        id: UUID(uuidString: "00000000-0000-0000-0000-00000000D330")!,
        name: "Sauma Demo Mac",
        baseURL: "https://demo.sauma.si",
        authToken: "demo-offline",
        serverFingerprint: "demo0000sauma001",
        lastConnectedAt: Date()
    )

    public static let demoStatus = ServerStatus(
        ok: true,
        machineName: "Sauma Demo Mac",
        platform: "darwin",
        lsConnected: true,
        lsAddress: "localhost:49438",
        lsVersion: "2.42.0-demo",
        lsError: nil,
        projectCount: 2,
        syncEngine: "node:sqlite",
        serverFingerprint: "demo0000sauma001",
        serverTime: ISO8601DateFormatter().string(from: Date())
    )

    public static let agents: [AGAgentInfo] = [
        AGAgentInfo(
            id: "antigravity-desktop",
            name: "Antigravity",
            protocolType: "antigravity-ls",
            installed: true,
            description: "Sync live threads with Antigravity Desktop."
        ),
        AGAgentInfo(
            id: "claude-code",
            name: "Claude Code",
            protocolType: "acp",
            installed: true,
            availableViaNpx: true,
            description: "Anthropic Claude Code over Agent Client Protocol."
        ),
        AGAgentInfo(
            id: "codex",
            name: "Codex",
            protocolType: "acp",
            installed: true,
            availableViaNpx: true,
            description: "OpenAI Codex over Agent Client Protocol."
        ),
        AGAgentInfo(
            id: "gemini-cli",
            name: "Gemini CLI",
            protocolType: "acp",
            installed: false,
            availableViaNpx: true,
            description: "Google Gemini CLI over Agent Client Protocol."
        ),
        AGAgentInfo(
            id: "opencode",
            name: "OpenCode",
            protocolType: "acp",
            installed: false,
            availableViaNpx: true,
            description: "OpenCode agent via opencode-ai acp."
        ),
    ]

    public static let projects: [AGProject] = [
        AGProject(id: "demo-proj-ios", name: "sauma-ios", folders: ["/Users/demo/code/sauma-ios"]),
        AGProject(id: "demo-proj-api", name: "edge-api-worker", folders: ["/Users/demo/code/edge-api-worker"]),
    ]

    public static func initialConversations() -> [AGConversation] {
        let now = Date()
        let fmt = ISO8601DateFormatter()
        return [
            AGConversation(
                id: "demo_conv_1",
                metadata: AGConversationMetadata(
                    createTime: fmt.string(from: now.addingTimeInterval(-3600)),
                    projectId: "demo-proj-ios",
                    agentId: "claude-code"
                ),
                annotations: AGConversationAnnotations(title: "Bottom-anchored SQLite delta sync", pinned: true),
                state: AGConversationState(
                    summary: "Kept message scroll steady during streaming with .defaultScrollAnchor(.bottom).",
                    runState: "RUN_STATE_IDLE",
                    updateTime: fmt.string(from: now.addingTimeInterval(-120))
                )
            ),
            AGConversation(
                id: "demo_conv_2",
                metadata: AGConversationMetadata(
                    createTime: fmt.string(from: now.addingTimeInterval(-7200)),
                    projectId: "demo-proj-api",
                    agentId: "antigravity-desktop"
                ),
                annotations: AGConversationAnnotations(title: "Add strict CSP headers to Worker", pinned: false),
                state: AGConversationState(
                    summary: "Configured public/_headers with zero inline scripts and immutable font cache.",
                    runState: "RUN_STATE_IDLE",
                    updateTime: fmt.string(from: now.addingTimeInterval(-1800))
                )
            ),
            AGConversation(
                id: "demo_conv_3",
                metadata: AGConversationMetadata(
                    createTime: fmt.string(from: now.addingTimeInterval(-86400)),
                    projectId: "demo-proj-ios",
                    agentId: "codex"
                ),
                annotations: AGConversationAnnotations(title: "QR pairing code rotation", pinned: false),
                state: AGConversationState(
                    summary: "Added timing-safe verification and 5-attempt automatic rotation.",
                    runState: "RUN_STATE_IDLE",
                    updateTime: fmt.string(from: now.addingTimeInterval(-36000))
                )
            ),
        ]
    }

    public static func initialSnapshots() -> [String: ConversationSnapshot] {
        let convs = initialConversations()
        let fmt = ISO8601DateFormatter()
        let now = fmt.string(from: Date())
        return [
            "demo_conv_1": ConversationSnapshot(
                conversation: convs[0],
                messages: [
                    AGMessage(
                        id: "demo_1_u_0",
                        stepIndex: 0,
                        role: "user",
                        text: "Stop the chat list from jumping when tokens stream in on iOS.",
                        createdAt: now
                    ),
                    AGMessage(
                        id: "demo_1_a_1",
                        stepIndex: 1,
                        role: "assistant",
                        text: "Updated the timeline to use SwiftUI's native bottom anchor and monotonic `seq` delta events from `sauma-sync.sqlite`:\n\n```swift\nScrollView {\n    LazyVStack(alignment: .leading, spacing: 14) {\n        ForEach(messages) { message in\n            MessageRowView(message: message)\n                .id(message.id)\n        }\n    }\n}\n.defaultScrollAnchor(.bottom)\n```\n\nCollapsed tool cards keep their height compact until tapped, so long streaming turns stay calm and readable.",
                        thinking: "Inspecting ChatDetailView ScrollView behavior during live SSE updates. Switching to .defaultScrollAnchor(.bottom) avoids imperative scrollTo jumps.",
                        toolCalls: [
                            AGToolCall(id: "tc_1", name: "read_file", summary: "ChatDetailView.swift"),
                            AGToolCall(id: "tc_2", name: "edit_file", summary: "ChatDetailView.swift (+6 / -4)"),
                            AGToolCall(id: "tc_3", name: "run_tests", summary: "SaumaCoreSelfTest — 9 passed"),
                        ],
                        model: "claude-code",
                        createdAt: now
                    ),
                ],
                artifacts: [],
                seq: 3
            ),
            "demo_conv_2": ConversationSnapshot(
                conversation: convs[1],
                messages: [
                    AGMessage(
                        id: "demo_2_u_0",
                        stepIndex: 0,
                        role: "user",
                        text: "Verify our Cloudflare Worker CSP headers allow zero inline scripts.",
                        createdAt: now
                    ),
                    AGMessage(
                        id: "demo_2_a_1",
                        stepIndex: 1,
                        role: "assistant",
                        text: "Confirmed `public/_headers` enforces strict same-origin policies:\n\n```text\nContent-Security-Policy: default-src 'self'; img-src 'self' data:; style-src 'self'; script-src 'self'; font-src 'self'; frame-ancestors 'none'\n```\n\nAll styles live in `/styles.css` and interactive copy actions live in `/app.js`.",
                        thinking: "Checking public/_headers and scanning index.html + privacy/index.html for inline style or script attributes.",
                        toolCalls: [
                            AGToolCall(id: "tc_4", name: "read_file", summary: "public/_headers"),
                        ],
                        model: "antigravity-desktop",
                        createdAt: now
                    ),
                ],
                artifacts: [],
                seq: 2
            ),
            "demo_conv_3": ConversationSnapshot(
                conversation: convs[2],
                messages: [
                    AGMessage(
                        id: "demo_3_u_0",
                        stepIndex: 0,
                        role: "user",
                        text: "How does Sauma pair my phone without storing secrets in the cloud?",
                        createdAt: now
                    ),
                    AGMessage(
                        id: "demo_3_a_1",
                        stepIndex: 1,
                        role: "assistant",
                        text: "`sauma-bridge` prints a short-lived 8-character pairing code and SHA-256 server fingerprint inside the terminal QR code (`sauma://pair?v=1&...`).\n\nWhen your iPhone scans it, the app exchanges the code directly with your computer over LAN or Tailscale, verifies the fingerprint, and stores the bearer token solely in the **iOS Keychain**.",
                        thinking: "Summarizing PairingManager.exchange() and iOS Keychain storage.",
                        toolCalls: [
                            AGToolCall(id: "tc_5", name: "read_file", summary: "server/src/pairing.mjs"),
                        ],
                        model: "codex",
                        createdAt: now
                    ),
                ],
                artifacts: [],
                seq: 2
            ),
        ]
    }
}
