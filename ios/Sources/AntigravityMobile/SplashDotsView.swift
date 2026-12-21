import SwiftUI
import AntigravityCore

/// Inspired by antigravity-android's NativeSplashDotsView and monochrome emblem.
struct SplashDotsView: View {
    let machineName: String
    let errorMessage: String?
    let onRetry: () -> Void
    let onOpenMachines: () -> Void
    let onCopyLogs: () -> Void
    let onContinueOffline: () -> Void

    var body: some View {
        ZStack {
            #if os(iOS)
            Color(uiColor: .systemBackground).ignoresSafeArea()
            #else
            Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
            #endif

            VStack(spacing: 22) {
                // Monochrome Antigravity emblem
                ZStack {
                    Circle()
                        .fill(Color.primary.opacity(0.08))
                        .frame(width: 72, height: 72)
                    Image(systemName: "sparkles")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.secondary)
                }

                VStack(spacing: 6) {
                    Text("Antigravity")
                        .font(.title2.bold())
                    Text(errorMessage == nil ? "Connecting to \(machineName)…" : "Could not reach \(machineName)")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if let errorMessage {
                    VStack(spacing: 12) {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)

                        HStack(spacing: 10) {
                            Button("Retry", action: onRetry)
                                .buttonStyle(.borderedProminent)
                            Button("Machines", action: onOpenMachines)
                                .buttonStyle(.bordered)
                        }
                        HStack(spacing: 12) {
                            Button {
                                onCopyLogs()
                            } label: {
                                Label("Copy Logs", systemImage: "doc.on.doc")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)

                            Button("Continue", action: onContinueOffline)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                } else {
                    TimelineView(.animation) { context in
                        let t = context.date.timeIntervalSinceReferenceDate
                        HStack(spacing: 10) {
                            ForEach(0..<3, id: \.self) { index in
                                let phase = (t * 4.2) - Double(index) * 0.65
                                let lift = (sin(phase) + 1.0) * 0.5
                                Circle()
                                    .fill(Color.primary.opacity(0.35 + lift * 0.55))
                                    .frame(width: 10, height: 10)
                                    .offset(y: -lift * 7.0)
                            }
                        }
                    }
                    .frame(height: 24)
                }
            }
            .padding(32)
        }
    }
}
