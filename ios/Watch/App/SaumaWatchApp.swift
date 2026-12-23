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
    /// Name of the preset last applied, shown with a checkmark. Cleared when pitch or speed is changed by hand.
    var activePreset: String?

    init() {
        selectedAgentId = defaults.string(forKey: "agentId")
        selectedProjectId = defaults.string(forKey: "projectId")
        voiceId = defaults.string(forKey: "voiceId")
        if defaults.object(forKey: "speechVolume") != nil {
            speechVolume = Float(defaults.double(forKey: "speechVolume"))
        }
        if defaults.object(forKey: "pitch") != nil {
            pitch = Float(defaults.double(forKey: "pitch"))
        }
        if defaults.object(forKey: "rate") != nil {
            rate = Float(defaults.double(forKey: "rate"))
        }
        if defaults.integer(forKey: "settingsVersion") < 2 {
            // One-time update: Tessa, pitch 1.3 and speed 100%, applied to stored settings too.
            voiceId = Speaker.tessaIdentifier() ?? voiceId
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
        activePreset = nil
    }

    /// Speed as a percentage of the system default rate, in steps of 5%, kept between 60% and 120%.
    var speedPercent: Int {
        Int((rate / AVSpeechUtteranceDefaultSpeechRate * 100).rounded())
    }

    func changeRate(by deltaPercent: Int) {
        let percent = min(120, max(60, speedPercent + deltaPercent))
        rate = AVSpeechUtteranceDefaultSpeechRate * Float(percent) / 100
        activePreset = nil
    }

    /// One-tap preset: sets pitch and speed. Speed is a percentage of the system default rate.
    func applyPreset(name: String, pitch newPitch: Float, speedPercent: Float) {
        pitch = newPitch
        rate = AVSpeechUtteranceDefaultSpeechRate * speedPercent / 100
        activePreset = name
        playSample()
    }

    /// Reads text with the watch's voice settings.
    func speak(_ text: String) {
        Speaker.say(text, volume: speechVolume, voiceId: voiceId, pitch: pitch, rate: rate)
    }

    /// The Default preset: Tessa when installed, pitch 1.3, speed 100%.
    func applyDefaultVoice() {
        voiceId = Speaker.tessaIdentifier() ?? voiceId
        applyPreset(name: "Default", pitch: 1.3, speedPercent: 100)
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
                if speakReplies { speak(last.text) }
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
    /// Speech is rendered to buffers and played here, so loudness can be scaled in software
    /// instead of relying on the system speech path, which plays quietly on the watch.
    private static let engine = AVAudioEngine()
    private static let player = AVAudioPlayerNode()
    private static var playerAttached = false

    /// Identifier of the Tessa voice if this watch has it installed.
    static func tessaIdentifier() -> String? {
        AVSpeechSynthesisVoice.speechVoices().first { $0.name == "Tessa" }?.identifier
    }

    /// Natural voices installed on this watch, for the current language and Finnish.
    /// Novelty voices (Bells, Boing and similar) are left out. Better quality comes first.
    static func availableVoices() -> [AVSpeechSynthesisVoice] {
        let current = AVSpeechSynthesisVoice.currentLanguageCode()
            .split(separator: "-").first.map(String.init) ?? "en"
        let languages = [current, "fi"]
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { voice in
                !voice.voiceTraits.contains(.isNoveltyVoice)
                    && languages.contains { voice.language.hasPrefix($0) }
            }
            .sorted { a, b in
                if a.language != b.language { return a.language < b.language }
                if a.quality.rawValue != b.quality.rawValue { return a.quality.rawValue > b.quality.rawValue }
                return a.name < b.name
            }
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
        stop()
        activateSpeechAudio()
        let utterance = AVSpeechUtterance(string: String(cleaned.prefix(1500)))
        utterance.voice = voiceId.flatMap { AVSpeechSynthesisVoice(identifier: $0) }
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        utterance.volume = 1.0
        utterance.pitchMultiplier = pitch
        utterance.rate = rate
        // Boost the rendered speech; the in-app loudness setting scales this boost.
        let gain = max(0.1, volume) * 2.0
        synthesizer.write(utterance) { buffer in
            guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else { return }
            let box = PCMBox(buffer: pcm)
            Task { @MainActor in
                Speaker.play(box.buffer, gain: gain)
            }
        }
    }

    @MainActor
    private static func play(_ pcm: AVAudioPCMBuffer, gain: Float) {
        if !playerAttached {
            engine.attach(player)
            playerAttached = true
        }
        if engine.isRunning {
            engine.stop()
        }
        engine.connect(player, to: engine.mainMixerNode, format: pcm.format)
        // Scale the samples and clip at full scale.
        if pcm.format.commonFormat == .pcmFormatFloat32, let channels = pcm.floatChannelData {
            for channel in 0..<Int(pcm.format.channelCount) {
                let samples = channels[channel]
                for index in 0..<Int(pcm.frameLength) {
                    samples[index] = max(-1, min(1, samples[index] * gain))
                }
            }
        }
        do {
            try engine.start()
        } catch {
            return
        }
        player.scheduleBuffer(pcm, completionHandler: nil)
        if !player.isPlaying {
            player.play()
        }
    }

    static func stop() {
        player.stop()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }
}

/// Hands a rendered buffer from the speech callback to the main actor once.
private final class PCMBox: @unchecked Sendable {
    let buffer: AVAudioPCMBuffer

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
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
                    if m.isRunning || m.isSending {
                        ProgressView()
                    }
                    if let status = m.status {
                        Text(status)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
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
    private let voices = Speaker.availableVoices()

    var body: some View {
        @Bindable var m = model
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
                Picker("Voice", selection: $m.voiceId) {
                    Text("Default").tag(nil as String?)
                    ForEach(voices, id: \.identifier) { voice in
                        Text(Speaker.voiceLabel(voice)).tag(voice.identifier as String?)
                    }
                }
            }
            Section("Presets") {
                Button {
                    m.applyDefaultVoice()
                } label: {
                    HStack {
                        Text("Default")
                        Spacer()
                        if m.activePreset == "Default" {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                }
                presetButton("Warm", m, pitch: 1.1, speed: 90)
                presetButton("Bubbly", m, pitch: 1.3, speed: 105)
                presetButton("Calm", m, pitch: 0.9, speed: 85)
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

    private func presetButton(_ name: String, _ m: WatchModel, pitch: Float, speed: Float) -> some View {
        Button {
            m.applyPreset(name: name, pitch: pitch, speedPercent: speed)
        } label: {
            HStack {
                Text(name)
                Spacer()
                if m.activePreset == name {
                    Image(systemName: "checkmark")
                        .foregroundStyle(.blue)
                }
            }
        }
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
