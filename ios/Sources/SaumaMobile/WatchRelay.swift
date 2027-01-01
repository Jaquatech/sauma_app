import Foundation
import SaumaCore

#if os(iOS)
import WatchConnectivity

/// Receives requests from the Sauma watch app and answers them through the
/// iPhone's existing bridge connection (Wi-Fi, LAN or Tailscale, whatever the phone uses).
final class WatchRelay: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchRelay()

    private enum RelayError: LocalizedError {
        case notReady
        case notConnected
        case missing(String)

        var errorDescription: String? {
            switch self {
            case .notReady: return "Sauma on the iPhone is not ready yet."
            case .notConnected: return "The iPhone is not connected to your computer."
            case .missing(let field): return "Missing \(field)."
            }
        }
    }

    /// Strong reference is fine: the app's view model lives for the whole app run.
    @MainActor private var viewModel: AppViewModel?

    @MainActor
    func start(viewModel: AppViewModel) {
        self.viewModel = viewModel
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // MARK: - WCSessionDelegate

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}

    func sessionDidBecomeInactive(_ session: WCSession) {}

    func sessionDidDeactivate(_ session: WCSession) {
        WCSession.default.activate()
    }

    func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        let body = message[WatchWire.key] as? Data
        let reply = ReplyBox(send: replyHandler)
        Task { @MainActor in
            let data = await self.handle(body)
            reply.send([WatchWire.key: data])
        }
    }

    // MARK: - Handling

    @MainActor
    private func handle(_ body: Data?) async -> Data {
        let encoder = JSONEncoder()
        guard let body, let request = try? JSONDecoder().decode(WatchRelayRequest.self, from: body) else {
            return (try? encoder.encode(WatchRelayReply.failure("Bad request from watch."))) ?? Data()
        }
        let reply: WatchRelayReply
        do {
            reply = try await perform(request)
        } catch {
            reply = .failure(error.localizedDescription)
        }
        return (try? encoder.encode(reply)) ?? Data()
    }

    @MainActor
    private func perform(_ request: WatchRelayRequest) async throws -> WatchRelayReply {
        guard let vm = viewModel else { throw RelayError.notReady }

        if request.action == .setStuckPrefs {
            if let enabled = request.stuckAlertsEnabled {
                vm.stuckAlertsEnabled = enabled
            }
            if let seconds = request.stuckThresholdSeconds {
                vm.stuckThreshold = AGStuckThreshold.nearest(to: seconds)
            }
            return WatchRelayReply(
                ok: true,
                stuckAlertsEnabled: vm.stuckAlertsEnabled,
                stuckThresholdSeconds: vm.stuckThreshold.rawValue
            )
        }

        if vm.isDemoMode {
            switch request.action {
            case .catalog:
                return WatchRelayReply(
                    ok: true,
                    agents: vm.agents.filter { $0.isUsable }.map { WatchAgent(id: $0.id, name: $0.name) },
                    projects: vm.projects.map { WatchProject(id: $0.id, name: $0.name, agentId: $0.agentId) },
                    stuckAlertsEnabled: vm.stuckAlertsEnabled,
                    stuckThresholdSeconds: vm.stuckThreshold.rawValue
                )
            case .recent:
                let filtered = vm.conversations.filter {
                    request.projectId == nil || request.projectId?.isEmpty == true || $0.projectId == request.projectId
                }
                return WatchRelayReply(
                    ok: true,
                    conversations: filtered.prefix(8).map {
                        WatchConversation(id: $0.id, title: $0.displayTitle, isRunning: $0.isRunning)
                    }
                )
            case .messages:
                guard let id = request.conversationId, !id.isEmpty else { throw RelayError.missing("conversation") }
                guard let snapshot = vm.demoSnapshot(for: id) else {
                    return WatchRelayReply(ok: true, conversationId: id, isRunning: false, messages: [])
                }
                let messages = snapshot.messages.suffix(12).map {
                    WatchMessage(id: $0.id, role: $0.role, text: $0.text, isComplete: $0.isComplete ?? true)
                }
                return WatchRelayReply(
                    ok: true,
                    conversationId: id,
                    isRunning: snapshot.conversation.isRunning,
                    messages: Array(messages),
                    stuckAlertsEnabled: vm.stuckAlertsEnabled,
                    stuckThresholdSeconds: vm.stuckThreshold.rawValue,
                    activityKey: AppViewModel.activityFingerprint(for: snapshot)
                )
            case .send:
                let prompt = request.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !prompt.isEmpty else { throw RelayError.missing("prompt") }
                let id = try await vm.sendDemoWatchMessage(
                    conversationId: request.conversationId,
                    projectId: request.projectId,
                    agentId: request.agentId,
                    prompt: prompt
                )
                return WatchRelayReply(ok: true, conversationId: id)
            case .cancel:
                return WatchRelayReply(ok: true, conversationId: request.conversationId, isRunning: false, cancelled: true)
            case .setStuckPrefs:
                break
            }
        }

        if vm.currentClient == nil {
            await vm.connectAndRefresh()
        }
        guard let client = vm.currentClient else { throw RelayError.notConnected }

        switch request.action {
        case .catalog:
            let (agents, _) = try await client.listAgents()
            let projects = try await client.listProjects()
            return WatchRelayReply(
                ok: true,
                agents: agents.filter { $0.isUsable }.map { WatchAgent(id: $0.id, name: $0.name) },
                projects: projects.map { WatchProject(id: $0.id, name: $0.name, agentId: $0.agentId) },
                stuckAlertsEnabled: vm.stuckAlertsEnabled,
                stuckThresholdSeconds: vm.stuckThreshold.rawValue
            )

        case .recent:
            let (conversations, _) = try await client.listConversations(
                projectId: request.projectId,
                includeArchived: false,
                pageSize: 8
            )
            return WatchRelayReply(
                ok: true,
                conversations: conversations.map {
                    WatchConversation(id: $0.id, title: $0.displayTitle, isRunning: $0.isRunning)
                }
            )

        case .messages:
            guard let id = request.conversationId, !id.isEmpty else { throw RelayError.missing("conversation") }
            let snapshot = try await client.getConversationDetail(id: id)
            let messages = snapshot.messages.suffix(12).map {
                WatchMessage(id: $0.id, role: $0.role, text: $0.text, isComplete: $0.isComplete ?? true)
            }
            return WatchRelayReply(
                ok: true,
                conversationId: id,
                isRunning: snapshot.conversation.isRunning,
                messages: Array(messages),
                stuckAlertsEnabled: vm.stuckAlertsEnabled,
                stuckThresholdSeconds: vm.stuckThreshold.rawValue,
                activityKey: AppViewModel.activityFingerprint(for: snapshot)
            )

        case .send:
            let prompt = request.prompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !prompt.isEmpty else { throw RelayError.missing("prompt") }
            if let id = request.conversationId, !id.isEmpty {
                try await client.sendMessage(conversationId: id, prompt: prompt)
                return WatchRelayReply(ok: true, conversationId: id)
            }
            let conversation = try await client.createConversation(
                projectId: request.projectId,
                agentId: request.agentId,
                title: nil,
                model: nil,
                prompt: prompt
            )
            return WatchRelayReply(ok: true, conversationId: conversation.id)

        case .cancel:
            guard let id = request.conversationId, !id.isEmpty else { throw RelayError.missing("conversation") }
            let res = try await client.cancelConversation(id: id)
            return WatchRelayReply(
                ok: true,
                conversationId: id,
                isRunning: false,
                cancelled: res.cancelled
            )

        case .setStuckPrefs:
            if let enabled = request.stuckAlertsEnabled {
                vm.stuckAlertsEnabled = enabled
            }
            if let seconds = request.stuckThresholdSeconds {
                vm.stuckThreshold = AGStuckThreshold.nearest(to: seconds)
            }
            return WatchRelayReply(
                ok: true,
                stuckAlertsEnabled: vm.stuckAlertsEnabled,
                stuckThresholdSeconds: vm.stuckThreshold.rawValue
            )
        }
    }
}

/// Carries the non-Sendable WatchConnectivity reply closure across to the main actor once.
private final class ReplyBox: @unchecked Sendable {
    private let sendReply: ([String: Any]) -> Void

    init(send: @escaping ([String: Any]) -> Void) {
        self.sendReply = send
    }

    func send(_ value: [String: Any]) {
        sendReply(value)
    }
}
#endif
