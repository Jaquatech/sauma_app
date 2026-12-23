import SwiftUI
import AVFoundation
import WatchConnectivity

@main
struct SaumaWatchApp: App {
    @State private var model = WatchModel()

    init() {
        PhoneLink.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                SetupView()
            }
            .environment(model)
            .task { await model.loadCatalog() }
        }
    }
}

// MARK: - Phone link

/// Talks to the iPhone app over WatchConnectivity. The iPhone forwards to the bridge.
final class PhoneLink: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = PhoneLink()

    enum LinkError: LocalizedError {
        case unreachable
        case server(String)

        var errorDescription: String? {
            switch self {
            case .unreachable:
                return "Open Sauma on your iPhone and keep it nearby."
            case .server(let message):
                return message
            }
        }
    }

    func activate() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func request(_ req: WatchRelayRequest) async throws -> WatchRelayReply {
        guard WCSession.default.isReachable else { throw LinkError.unreachable }
        let body = try JSONEncoder().encode(req)
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            WCSession.default.sendMessage(
                [WatchWire.key: body],
                replyHandler: { reply in
                    continuation.resume(returning: (reply[WatchWire.key] as? Data) ?? Data())
                },
                errorHandler: { error in
                    continuation.resume(throwing: error)
                }
            )
        }
        return try JSONDecoder().decode(WatchRelayReply.self, from: data)
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {}
}

// MARK: - Model

@MainActor
@Observable
final class WatchModel {
    private let defaults = UserDefaults.standard
    private let link = PhoneLink.shared

    var agents: [WatchAgent] = []
    var projects: [WatchProject] = []

    var selectedAgentId: String? {
        didSet { defaults.set(selectedAgentId, forKey: "agentId") }
    }

    var selectedProjectId: String? {
        didSet {
            defaults.set(selectedProjectId, forKey: "projectId")
            conversationId = nil
            messages = []
        }
    }

    var conversationId: String?
    var messages: [WatchMessage] = []
    var isRunning = false
    var isSending = false
    var draft = ""
    var status: String?
    var speakReplies = true

    init() {
        selectedAgentId = defaults.string(forKey: "agentId")
        selectedProjectId = defaults.string(forKey: "projectId")
    }

    var visibleProjects: [WatchProject] {
        projects.filter { $0.agentId == nil || $0.agentId == selectedAgentId }
    }

    var selectedProjectName: String {
        projects.first { $0.id == selectedProjectId }?.name ?? "Chat"
    }

    func ensureProject() {
        if !visibleProjects.contains(where: { $0.id == selectedProjectId }) {
            selectedProjectId = visibleProjects.first?.id
        }
    }

    func loadCatalog() async {
        do {
            let reply = try await link.request(WatchRelayRequest(action: .catalog))
            try check(reply)
            agents = reply.agents ?? []
            projects = reply.projects ?? []
            if selectedAgentId == nil || !agents.contains(where: { $0.id == selectedAgentId }) {
                selectedAgentId = agents.first?.id
            }
            ensureProject()
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    func loadChat() async {
        guard let projectId = selectedProjectId else { return }
        do {
            if conversationId == nil {
                let reply = try await link.request(WatchRelayRequest(action: .recent, projectId: projectId))
                try check(reply)
                conversationId = reply.conversations?.first?.id
            }
            await refreshMessages()
        } catch {
            status = error.localizedDescription
        }
    }

    func refreshMessages() async {
        guard let id = conversationId else {
            messages = []
            return
        }
        do {
            let reply = try await link.request(WatchRelayRequest(action: .messages, conversationId: id))
            try check(reply)
            messages = reply.messages ?? []
            isRunning = reply.isRunning ?? false
        } catch {
            status = error.localizedDescription
        }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }
        isSending = true
        draft = ""
        status = "Sending…"
        defer { isSending = false }
        do {
            let reply = try await link.request(WatchRelayRequest(
                action: .send,
                agentId: selectedAgentId,
                projectId: selectedProjectId,
                conversationId: conversationId,
                prompt: text
            ))
            try check(reply)
            conversationId = reply.conversationId ?? conversationId
            status = "Waiting for reply…"
            await waitForReply()
        } catch {
            draft = text
            status = error.localizedDescription
        }
    }

    /// Polls the conversation until the agent finishes, then reads the reply aloud.
    private func waitForReply() async {
        let previousLastId = messages.last?.id
        for _ in 0..<45 {
            try? await Task.sleep(for: .seconds(2))
            await refreshMessages()
            if !isRunning,
               let last = messages.last,
               !last.isUser,
               last.isComplete,
               last.id != previousLastId {
                status = nil
                if speakReplies { Speaker.say(last.text) }
                return
            }
        }
        status = "Still working. Open the chat again in a moment."
    }

    func toggleSpeech() {
        speakReplies.toggle()
        if !speakReplies { Speaker.stop() }
    }

    private func check(_ reply: WatchRelayReply) throws {
        if !reply.ok {
            throw PhoneLink.LinkError.server(reply.error ?? "Unknown error on iPhone.")
        }
    }
}

// MARK: - Speech

@MainActor
enum Speaker {
    private static let synthesizer = AVSpeechSynthesizer()

    static func say(_ raw: String) {
        let cleaned = raw.replacingOccurrences(of: "[*_`#>]", with: "", options: .regularExpression)
        let utterance = AVSpeechUtterance(string: String(cleaned.prefix(1500)))
        utterance.voice = AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        synthesizer.speak(utterance)
    }

    static func stop() {
        synthesizer.stopSpeaking(at: .immediate)
    }
}

// MARK: - Views

struct SetupView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var m = model
        List {
            Section("Agent") {
                Picker("Agent", selection: $m.selectedAgentId) {
                    ForEach(m.agents) { agent in
                        Text(agent.name).tag(Optional(agent.id))
                    }
                }
            }
            Section("Project") {
                Picker("Project", selection: $m.selectedProjectId) {
                    ForEach(m.visibleProjects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
            }
            Section {
                NavigationLink {
                    ChatView()
                } label: {
                    Label("Open chat", systemImage: "arrow.right.circle.fill")
                }
                .disabled(m.selectedProjectId == nil)
            }
            if let status = m.status {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sauma")
        .onChange(of: m.selectedAgentId) { _, _ in
            m.ensureProject()
        }
        .toolbar {
            Button {
                Task { await m.loadCatalog() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
        }
    }
}

struct ChatView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var m = model
        VStack(spacing: 4) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(m.messages) { message in
                            Text(message.text)
                                .font(.footnote)
                                .padding(6)
                                .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
                                .background(
                                    message.isUser ? Color.blue.opacity(0.35) : Color.gray.opacity(0.25),
                                    in: RoundedRectangle(cornerRadius: 8)
                                )
                                .id(message.id)
                        }
                        if m.isRunning || m.isSending {
                            ProgressView()
                        }
                    }
                }
                .onChange(of: m.messages) { _, new in
                    if let last = new.last {
                        proxy.scrollTo(last.id, anchor: .bottom)
                    }
                }
            }

            // Tap the field to dictate (watch keyboard, Scribble or dictation). Review the text, then send.
            HStack(spacing: 4) {
                Image(systemName: "mic.fill")
                    .foregroundStyle(.secondary)
                TextField("Talk or type", text: $m.draft)
                    .onSubmit {
                        Task { await m.send() }
                    }
            }

            HStack {
                Button {
                    m.toggleSpeech()
                } label: {
                    Image(systemName: m.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                }
                Button {
                    Task { await m.send() }
                } label: {
                    Image(systemName: "paperplane.fill")
                }
                .disabled(m.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || m.isSending)
            }

            if let status = m.status {
                Text(status)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(m.selectedProjectName)
        .task { await m.loadChat() }
    }
}
