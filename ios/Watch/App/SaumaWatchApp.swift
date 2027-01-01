import SwiftUI
import AVFoundation
import WatchConnectivity
#if canImport(WatchKit)
import WatchKit
#endif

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
    var isStuck = false
    var lastActivityKey: String?
    var draft = ""
    var status: String?
    var speakReplies = true
    var stuckAlertsEnabled = true {
        didSet {
            defaults.set(stuckAlertsEnabled, forKey: "stuckAlertsEnabled")
            if !isSyncingPrefs {
                Task { await pushStuckPrefsToPhone() }
            }
        }
    }
    var stuckThresholdSeconds = 90 {
        didSet {
            defaults.set(stuckThresholdSeconds, forKey: "stuckThresholdSeconds")
            if !isSyncingPrefs {
                Task { await pushStuckPrefsToPhone() }
            }
        }
    }
    private var isSyncingPrefs = false
    static let stuckThresholdSteps: [Int] = [30, 60, 90, 120, 180, 300]
    /// Speech loudness, 10% to 100%. This only scales speech under the watch's own volume (Digital Crown).
    var speechVolume: Float = 1.0 {
        didSet { defaults.set(Double(speechVolume), forKey: "speechVolume") }
    }
    /// Voice identifier from the watch's own installed voices; nil uses the system default.
    var voiceId: String? {
        didSet { defaults.set(voiceId, forKey: "voiceId") }
    }
    var pitch: Float = 1.3 {
        didSet { defaults.set(Double(pitch), forKey: "pitch") }
    }
    var rate: Float = AVSpeechUtteranceDefaultSpeechRate {
        didSet { defaults.set(Double(rate), forKey: "rate") }
    }
    /// Voice gender and language. Changing either picks a matching voice.
    var voiceGender: VoiceGender = .female {
        didSet {
            defaults.set(voiceGender.rawValue, forKey: "voiceGender")
            ensureVoice()
        }
    }
    var voiceLanguage: String? {
        didSet {
            defaults.set(voiceLanguage, forKey: "voiceLanguage")
            ensureVoice()
        }
    }

    init() {
        selectedAgentId = defaults.string(forKey: "agentId")
        selectedProjectId = defaults.string(forKey: "projectId")
        voiceId = defaults.string(forKey: "voiceId")
        voiceGender = VoiceGender(rawValue: defaults.string(forKey: "voiceGender") ?? "") ?? .female
        voiceLanguage = defaults.string(forKey: "voiceLanguage")
        if defaults.object(forKey: "speechVolume") != nil {
            speechVolume = Float(defaults.double(forKey: "speechVolume"))
        }
        if defaults.object(forKey: "pitch") != nil {
            pitch = Float(defaults.double(forKey: "pitch"))
        }
        if defaults.object(forKey: "rate") != nil {
            rate = Float(defaults.double(forKey: "rate"))
        }
        if defaults.object(forKey: "stuckAlertsEnabled") != nil {
            stuckAlertsEnabled = defaults.bool(forKey: "stuckAlertsEnabled")
        }
        if defaults.object(forKey: "stuckThresholdSeconds") != nil {
            let saved = defaults.integer(forKey: "stuckThresholdSeconds")
            if Self.stuckThresholdSteps.contains(saved) {
                stuckThresholdSeconds = saved
            }
        }
        if defaults.integer(forKey: "settingsVersion") < 2 {
            // One-time update: Tessa, pitch 1.3 and speed 100%, applied to stored settings too.
            voiceId = Speaker.tessaIdentifier() ?? voiceId
            voiceGender = .female
            voiceLanguage = Speaker.language(ofVoice: voiceId) ?? voiceLanguage
            defaults.set(voiceGender.rawValue, forKey: "voiceGender")
            defaults.set(voiceLanguage, forKey: "voiceLanguage")
            pitch = 1.3
            rate = AVSpeechUtteranceDefaultSpeechRate
            defaults.set(voiceId, forKey: "voiceId")
            defaults.set(Double(pitch), forKey: "pitch")
            defaults.set(Double(rate), forKey: "rate")
            defaults.set(2, forKey: "settingsVersion")
        }
    }

    /// Returns the text without a trailing "send" or "lähetä" command word, or nil when there is none.
    static func stripSendCommand(_ text: String) -> String? {
        let commandWords = ["send", "lähetä"]
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let withoutEnd = trimmed.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        let lower = withoutEnd.lowercased()
        for word in commandWords where lower.hasSuffix(word) {
            let body = withoutEnd.dropLast(word.count)
            // Only a whole word counts, so "resend" does not trigger.
            guard body.isEmpty || body.last?.isWhitespace == true || body.last?.isPunctuation == true else { continue }
            return body.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines))
        }
        return nil
    }

    /// Speech loudness in steps of 10%, kept between 10% and 100%. `delta` is +0.1 or -0.1.
    func changeVolume(by delta: Float) {
        speechVolume = min(1.0, max(0.1, ((speechVolume + delta) * 10).rounded() / 10))
    }

    /// Pitch in steps of 0.1, kept between 0.5 and 2.0. `delta` is +0.1 or -0.1.
    func changePitch(by delta: Float) {
        pitch = min(2.0, max(0.5, ((pitch + delta) * 10).rounded() / 10))
    }

    /// Speed as a percentage of the system default rate, in steps of 5%, kept between 60% and 120%.
    var speedPercent: Int {
        Int((rate / AVSpeechUtteranceDefaultSpeechRate * 100).rounded())
    }

    func changeRate(by deltaPercent: Int) {
        let percent = min(120, max(60, speedPercent + deltaPercent))
        rate = AVSpeechUtteranceDefaultSpeechRate * Float(percent) / 100
    }

    /// Picks a voice that matches the chosen gender and language, unless the current one already matches.
    func ensureVoice() {
        let matches = Speaker.voices(language: voiceLanguage, gender: voiceGender)
        if let current = voiceId, matches.contains(where: { $0.identifier == current }) {
            return
        }
        voiceId = matches.first?.identifier
    }

    /// Reads text with the watch's voice settings.
    func speak(_ text: String) {
        Speaker.say(text, volume: speechVolume, voiceId: voiceId, pitch: pitch, rate: rate)
    }

    func playLastReply() {
        guard let last = messages.last(where: { !$0.isUser }) else { return }
        speak(last.text)
    }

    func playSample() {
        speak("Hi, this is Sauma. This is how I sound.")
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
            applyStuckPrefs(from: reply)
            if selectedAgentId == nil || !agents.contains(where: { $0.id == selectedAgentId }) {
                selectedAgentId = agents.first?.id
            }
            ensureProject()
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }

    func applyStuckPrefs(from reply: WatchRelayReply) {
        isSyncingPrefs = true
        defer { isSyncingPrefs = false }
        if let enabled = reply.stuckAlertsEnabled {
            stuckAlertsEnabled = enabled
        }
        if let seconds = reply.stuckThresholdSeconds, Self.stuckThresholdSteps.contains(seconds) {
            stuckThresholdSeconds = seconds
        }
    }

    func pushStuckPrefsToPhone() async {
        _ = try? await link.request(WatchRelayRequest(
            action: .setStuckPrefs,
            stuckAlertsEnabled: stuckAlertsEnabled,
            stuckThresholdSeconds: stuckThresholdSeconds
        ))
    }

    func stepStuckThreshold(by stepDelta: Int) {
        let idx = Self.stuckThresholdSteps.firstIndex(of: stuckThresholdSeconds) ?? 2
        let next = min(Self.stuckThresholdSteps.count - 1, max(0, idx + stepDelta))
        stuckThresholdSeconds = Self.stuckThresholdSteps[next]
    }

    static func formatDuration(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        let mins = seconds / 60
        let secs = seconds % 60
        return secs == 0 ? "\(mins)m" : "\(mins)m \(secs)s"
    }

    private func playHaptic(_ kind: String) {
        #if canImport(WatchKit)
        switch kind {
        case "success": WKInterfaceDevice.current().play(.success)
        case "failure": WKInterfaceDevice.current().play(.failure)
        default: break
        }
        #endif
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
            lastActivityKey = reply.activityKey
            applyStuckPrefs(from: reply)
            if !isRunning {
                isStuck = false
            }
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

    /// Polls the conversation until the agent finishes, warning if output stalls past the threshold.
    private func waitForReply() async {
        let previousLastId = messages.last?.id
        var previousKey = lastActivityKey
        var lastProgressAt = Date()
        var alertedStuck = false
        isStuck = false

        while true {
            try? await Task.sleep(for: .seconds(2))
            await refreshMessages()

            if lastActivityKey != previousKey {
                previousKey = lastActivityKey
                lastProgressAt = Date()
                isStuck = false
                alertedStuck = false
            }

            if !isRunning,
               let last = messages.last,
               !last.isUser,
               last.isComplete,
               last.id != previousLastId {
                isStuck = false
                status = nil
                playHaptic("success")
                if speakReplies { speak(last.text) }
                return
            }

            if !isRunning && !isSending {
                isStuck = false
                status = nil
                return
            }

            let idle = Int(Date().timeIntervalSince(lastProgressAt))
            if idle >= stuckThresholdSeconds {
                isStuck = true
                status = "No output for \(Self.formatDuration(idle)) — agent may be stuck."
                if stuckAlertsEnabled && !alertedStuck {
                    alertedStuck = true
                    playHaptic("failure")
                    if speakReplies { speak("Agent may be stuck.") }
                }
            }

            // Hard safety stop at 15 minutes so polling never runs forever if watch stays open.
            if idle >= 900 {
                return
            }
        }
    }

    func stopTurn() async {
        guard let id = conversationId else { return }
        status = "Stopping…"
        do {
            let reply = try await link.request(WatchRelayRequest(action: .cancel, conversationId: id))
            try check(reply)
            isStuck = false
            isRunning = false
            status = "Stop requested."
            await refreshMessages()
        } catch {
            status = error.localizedDescription
        }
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

/// Gender used to filter voices. Each voice's gender comes from the system, or from a list of known names.
enum VoiceGender: String, CaseIterable, Identifiable {
    case female, male

    var id: String { rawValue }
    var label: String { self == .female ? "Female" : "Male" }
}

@MainActor
enum Speaker {
    private static let synthesizer = AVSpeechSynthesizer()

    /// Identifier of the Tessa voice if this watch has it installed.
    static func tessaIdentifier() -> String? {
        AVSpeechSynthesisVoice.speechVoices().first { $0.name == "Tessa" }?.identifier
    }

    static let femaleNames: Set<String> = [
        "Karen", "Samantha", "Tessa", "Moira", "Kate", "Serena", "Ava", "Allison", "Susan",
        "Victoria", "Fiona", "Nicky", "Zoe", "Satu", "Sara", "Ioana", "Lekha", "Joana", "Ellen",
        "Paulina", "Milena", "Yuna", "Kyoko", "Sinji", "Monica", "Alice", "Amelie", "Anna", "Laura", "Helena",
    ]

    static let maleNames: Set<String> = [
        "Daniel", "Aaron", "Fred", "Gordon", "Oliver", "Rishi", "Tom", "Arthur", "Reed", "Eddy",
        "Jorge", "Juan", "Luca", "Thomas", "Xander", "Yuri",
    ]

    /// Natural voices installed on this watch. Novelty voices (Bells, Boing and similar) are left out.
    static func naturalVoices() -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices().filter { !$0.voiceTraits.contains(.isNoveltyVoice) }
    }

    /// Language codes such as "en-US" that have natural voices. The current language and Finnish come first.
    static func languageCodes() -> [String] {
        let available = Set(naturalVoices().map { $0.language })
        let preferred = [AVSpeechSynthesisVoice.currentLanguageCode(), "fi-FI"]
        var seen = Set<String>()
        let ordered = (preferred + available.sorted()).filter { available.contains($0) && seen.insert($0).inserted }
        return ordered
    }

    /// The voice's own gender from the system. Falls back to the name list when the system reports none.
    static func voiceGender(of voice: AVSpeechSynthesisVoice) -> VoiceGender? {
        switch voice.gender {
        case .female:
            return .female
        case .male:
            return .male
        default:
            if femaleNames.contains(voice.name) { return .female }
            if maleNames.contains(voice.name) { return .male }
            return nil
        }
    }

    /// Natural voices for one language and gender, best quality first.
    static func voices(language: String?, gender: VoiceGender) -> [AVSpeechSynthesisVoice] {
        naturalVoices()
            .filter { language == nil || $0.language == language }
            .filter { voiceGender(of: $0) == gender }
            .sorted { a, b in
                if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue > b.quality.rawValue }
                return a.name < b.name
            }
    }

    static func language(ofVoice identifier: String?) -> String? {
        guard let identifier = identifier else { return nil }
        return AVSpeechSynthesisVoice(identifier: identifier)?.language
    }

    static func languageLabel(_ code: String) -> String {
        Locale.current.localizedString(forIdentifier: code) ?? code
    }

    /// For example "Samantha · English (US) · Enhanced", so duplicate names are distinguishable.
    static func voiceLabel(_ voice: AVSpeechSynthesisVoice) -> String {
        let language = Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language
        let quality: String
        switch voice.quality {
        case .premium: quality = "Premium"
        case .enhanced: quality = "Enhanced"
        default: quality = "Standard"
        }
        return "\(voice.name) · \(language) · \(quality)"
    }

    /// Speech should play at the watch's media volume, the same level the Digital Crown sets for audio,
    /// rather than the quieter system-sound level the click sounds use.
    private static func activateSpeechAudio() {
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
            try AVAudioSession.sharedInstance().setActive(true)
        } catch {
            // Speech still works without this, just possibly at a lower level.
        }
    }

    static func say(_ raw: String, volume: Float, voiceId: String?, pitch: Float, rate: Float) {
        let cleaned = raw.replacingOccurrences(of: "[*_`#>]", with: "", options: .regularExpression)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        activateSpeechAudio()
        let utterance = AVSpeechUtterance(string: String(cleaned.prefix(1500)))
        utterance.voice = voiceId.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        utterance.volume = volume
        utterance.pitchMultiplier = pitch
        utterance.rate = rate
        synthesizer.speak(utterance)
    }

    static func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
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
                .labelsHidden()
            }
            Section("Project") {
                Picker("Project", selection: $m.selectedProjectId) {
                    ForEach(m.visibleProjects) { project in
                        Text(project.name).tag(Optional(project.id))
                    }
                }
                .labelsHidden()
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
        let hasChat = !m.messages.isEmpty
        Group {
            if hasChat {
                messageList(m)
            } else {
                VStack {
                    Spacer()
                    TalkSendButton(text: $m.draft, size: 84) {
                        Task { await m.send() }
                    }
                    Spacer()
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 10) {
                muteButton(m)
                if hasChat {
                    TalkSendButton(text: $m.draft, size: 48) {
                        Task { await m.send() }
                    }
                }
            }
            .padding(.bottom, 2)
        }
        .navigationTitle(m.selectedProjectName)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    SettingsView()
                } label: {
                    Image(systemName: "gearshape")
                }
            }
        }
        .onChange(of: m.draft) { _, new in
            // Dictating "... send" or "... lähetä" sends the text without the spoken command word.
            if let body = WatchModel.stripSendCommand(new) {
                m.draft = body
                Task { await m.send() }
            }
        }
        .task { await m.loadChat() }
    }

    private func messageList(_ m: WatchModel) -> some View {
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
                    if m.isStuck {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("May be stuck", systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.bold())
                                .foregroundStyle(.orange)
                            if let status = m.status {
                                Text(status)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Button(role: .destructive) {
                                Task { await m.stopTurn() }
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .font(.caption2.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                        .padding(6)
                        .background(Color.orange.opacity(0.16), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        if m.isRunning || m.isSending {
                            ProgressView()
                        }
                        if let status = m.status {
                            Text(status)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(.horizontal, 4)
            }
            .onChange(of: m.messages) { _, new in
                if let last = new.last {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
        }
    }

    /// Icon-only round button. Blue when replies are read aloud, grey with a slash when muted.
    private func muteButton(_ m: WatchModel) -> some View {
        Button {
            m.toggleSpeech()
        } label: {
            Image(systemName: m.speakReplies ? "speaker.wave.2.fill" : "speaker.slash.fill")
                .font(.body)
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(Circle().fill(m.speakReplies ? Color.blue.opacity(0.6) : Color.gray.opacity(0.4)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(m.speakReplies ? "Replies read aloud. Tap to mute." : "Replies muted. Tap to read aloud.")
    }
}

/// One big round plane button. Tapping it opens the watch's own text input and dictation
/// (TextFieldLink). Confirming there sends the message.
struct TalkSendButton: View {
    @Binding var text: String
    let size: CGFloat
    let onSend: () -> Void

    var body: some View {
        TextFieldLink(prompt: Text("Message"), label: {
            ZStack {
                Circle()
                    .fill(Color.blue)
                Image(systemName: "paperplane.fill")
                    .font(.system(size: size * 0.36))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
        }, onSubmit: { value in
            text = value
            onSend()
        })
        .buttonStyle(.plain)
        .animation(.easeInOut(duration: 0.25), value: size)
    }
}

struct SettingsView: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        @Bindable var m = model
        let languages = Speaker.languageCodes()
        let voices = Speaker.voices(language: m.voiceLanguage, gender: m.voiceGender)
        List {
            Section("Replies") {
                Toggle("Read replies aloud", isOn: $m.speakReplies)
                Button("Play last reply") {
                    m.playLastReply()
                }
                Button("Play sample") {
                    m.playSample()
                }
            }
            Section("Voice") {
                Picker("Gender", selection: $m.voiceGender) {
                    ForEach(VoiceGender.allCases) { gender in
                        Text(gender.label).tag(gender)
                    }
                }
                Picker("Language", selection: $m.voiceLanguage) {
                    ForEach(languages, id: \.self) { code in
                        Text(Speaker.languageLabel(code)).tag(code as String?)
                    }
                }
                Picker("Voice", selection: $m.voiceId) {
                    Text("Automatic").tag(nil as String?)
                    ForEach(voices, id: \.identifier) { voice in
                        Text(voice.name).tag(voice.identifier as String?)
                    }
                }
            }
            Section("Sound") {
                stepRow("Speech loudness", "\(Int(m.speechVolume * 100))%",
                        minus: { m.changeVolume(by: -0.1) }, plus: { m.changeVolume(by: 0.1) })
                stepRow("Pitch", String(format: "%.1f", m.pitch),
                        minus: { m.changePitch(by: -0.1) }, plus: { m.changePitch(by: 0.1) })
                stepRow("Speed", "\(m.speedPercent)%",
                        minus: { m.changeRate(by: -5) }, plus: { m.changeRate(by: 5) })
                Text("Speech loudness scales the watch volume, so the Digital Crown still sets the overall level.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Section("Alerts") {
                Toggle("Stuck alerts", isOn: $m.stuckAlertsEnabled)
                stepRow("Stuck after", WatchModel.formatDuration(m.stuckThresholdSeconds),
                        minus: { m.stepStuckThreshold(by: -1) }, plus: { m.stepStuckThreshold(by: 1) })
                Text("Warns with a wrist tap if a running agent stops sending output.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Section("About") {
                HStack {
                    Text("Version")
                    Spacer()
                    Text(appVersion)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Settings")
    }

    /// Marketing version and build number, for example "1.2.1 (60)".
    private var appVersion: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    /// Minus and plus buttons instead of a slider, which is hard to use on the watch.
    private func stepRow(_ title: String, _ value: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(title) \(value)")
                .font(.footnote)
            HStack {
                Button(action: minus) {
                    Image(systemName: "minus")
                        .frame(width: 56, height: 36)
                        .background(Capsule().fill(Color.gray.opacity(0.3)))
                }
                .buttonStyle(.plain)
                Spacer()
                Button(action: plus) {
                    Image(systemName: "plus")
                        .frame(width: 56, height: 36)
                        .background(Capsule().fill(Color.blue))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
    }
}
