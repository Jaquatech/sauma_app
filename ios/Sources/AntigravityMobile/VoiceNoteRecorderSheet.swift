import SwiftUI
import AVFoundation
import AntigravityCore

/// 16 kHz AAC voice note recorder inspired by antigravity-android's audio_processor.js.
struct VoiceNoteRecorderSheet: View {
    let onAttach: (PendingAttachment) -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var recorder: AVAudioRecorder?
    @State private var recordingURL: URL?
    @State private var isRecording = false
    @State private var elapsedSeconds = 0
    @State private var timer: Timer?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                ZStack {
                    Circle()
                        .fill(isRecording ? Color.red.opacity(0.18) : Color.accentColor.opacity(0.12))
                        .frame(width: 112, height: 112)
                    Image(systemName: isRecording ? "waveform" : "mic.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(isRecording ? Color.red : Color.accentColor)
                }

                VStack(spacing: 6) {
                    Text(formattedTime)
                        .font(.title.monospacedDigit().bold())
                    Text(isRecording ? "Recording 16 kHz mono AAC…" : "Tap Record to capture a voice prompt")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let errorText {
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }

                HStack(spacing: 16) {
                    if isRecording {
                        Button(role: .destructive) {
                            stopAndAttach()
                        } label: {
                            Label("Stop & Attach", systemImage: "stop.fill")
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            startRecording()
                        } label: {
                            Label("Record", systemImage: "record.circle")
                                .padding(.horizontal, 18)
                                .padding(.vertical, 10)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                Spacer()
            }
            .padding()
            .navigationTitle("Voice Note")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        cancelRecording()
                        dismiss()
                    }
                }
            }
            .onDisappear {
                timer?.invalidate()
                timer = nil
            }
        }
    }

    private var formattedTime: String {
        String(format: "%02d:%02d", elapsedSeconds / 60, elapsedSeconds % 60)
    }

    private func startRecording() {
        errorText = nil
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("voice-\(Int(Date().timeIntervalSince1970)).m4a")

        #if os(iOS)
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
            try session.setActive(true)
        } catch {
            errorText = "Audio session error: \(error.localizedDescription)"
            return
        }
        #endif

        let settings: [String: Any] = [
            AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]

        do {
            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            guard newRecorder.record() else {
                errorText = "Unable to start microphone recording."
                return
            }
            recorder = newRecorder
            recordingURL = url
            isRecording = true
            elapsedSeconds = 0
            timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
                Task { @MainActor in
                    elapsedSeconds += 1
                }
            }
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func stopAndAttach() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false

        guard let url = recordingURL, let data = try? Data(contentsOf: url), !data.isEmpty else {
            errorText = "No audio captured."
            return
        }
        let att = PendingAttachment(
            filename: url.lastPathComponent,
            mimeType: "audio/mp4",
            data: data
        )
        try? FileManager.default.removeItem(at: url)
        onAttach(att)
        dismiss()
    }

    private func cancelRecording() {
        timer?.invalidate()
        timer = nil
        recorder?.stop()
        recorder = nil
        isRecording = false
        if let url = recordingURL {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
