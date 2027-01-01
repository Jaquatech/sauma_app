import SwiftUI
import SaumaCore

/// Settings, About Sauma & Privacy, Remote Control Vault, Diagnostics, and Complete Local Wipe.
struct SettingsAndDiagnosticsSheet: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var diagnostics: AGDiagnosticsResponse?
    @State private var isLoading = false
    @State private var errorText: String?
    @State private var copiedBanner = false
    @State private var syncBanner: String?
    @State private var showWipeConfirm = false

    var body: some View {
        NavigationStack {
            Form {
                // 1. Appearance & Reading
                Section("Appearance & Reading") {
                    Picker("Theme", selection: $viewModel.appearanceMode) {
                        ForEach(AGAppearanceMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle(isOn: $viewModel.useSerifResponses) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Editorial Serif Responses")
                            Text("Claude-style serif typography for long-form replies")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $viewModel.isDesktopMode) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Desktop Mode")
                            Text("Persistent sidebar & side-by-side workspace inspector")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // 2. Notifications & Stuck Detection
                Section {
                    Toggle(isOn: $viewModel.notificationsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Task Completion Alerts")
                            Text("Haptic feedback & local alert when an agent finishes")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Toggle(isOn: $viewModel.stuckAlertsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Stuck Agent Alerts")
                            Text("Warn on iPhone & Apple Watch when an active agent stops producing output")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Picker("Stuck Threshold", selection: $viewModel.stuckThreshold) {
                        ForEach(AGStuckThreshold.allCases) { threshold in
                            Text(threshold.displayName).tag(threshold)
                        }
                    }
                    .disabled(!viewModel.stuckAlertsEnabled)
                } header: {
                    Text("Notifications & Stuck Detection")
                } footer: {
                    Text("Use a shorter threshold (30s–1m) on fast computers, or a longer one (3m–5m) if your agent runs heavy builds or deep reasoning.")
                }

                // 2. About Sauma & Privacy (App Store compliant)
                Section {
                    LabeledContent("Version", value: "v\(AppVersion.fullVersion)")
                    LabeledContent("Publisher", value: AppVersion.publisher)

                    Button {
                        platformCopyToPasteboard(AppVersion.bridgeCommand)
                        syncBanner = "Copied '\(AppVersion.bridgeCommand)'"
                    } label: {
                        LabeledContent("Bridge CLI") {
                            Text(AppVersion.bridgeCommand)
                                .font(.caption.monospaced())
                                .foregroundStyle(ClaudeTheme.accent)
                        }
                    }

                    Link(destination: AppVersion.websiteURL) {
                        Label("Sauma Website (sauma.si)", systemImage: "globe")
                    }
                    Link(destination: AppVersion.privacyPolicyURL) {
                        Label("Privacy Policy (sauma.si/privacy)", systemImage: "hand.raised")
                    }
                } header: {
                    Text("About Sauma")
                } footer: {
                    Text("Sauma connects directly from your iPhone to your own computer running sauma-bridge. No prompts or tokens are stored on personal servers.")
                }

                // 3. Remote Control & Local Settings Vault
                Section {
                    if !viewModel.instances.isEmpty {
                        ForEach(viewModel.instances) { inst in
                            Button {
                                Task { await viewModel.switchLSInstance(inst) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(inst.address)
                                            .font(.subheadline)
                                            .foregroundStyle(.primary)
                                        Text("LS v\(inst.lsVersion ?? "?") • \(inst.source ?? "hub")")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if inst.isActive {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                    }
                                }
                            }
                        }
                    }

                    Button {
                        Task {
                            await viewModel.syncSettingsFromHostNow()
                            syncBanner = "Host settings copied locally to this iPhone"
                        }
                    } label: {
                        Label("Sync Settings from Machine to Phone", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(viewModel.activeProfile == nil)

                    Button {
                        if let pasted = platformPasteboardString(),
                           viewModel.handleHandoffText(pasted) {
                            syncBanner = "Opened handoff / pairing link"
                            dismiss()
                        } else {
                            syncBanner = "No valid handoff or pairing link in clipboard"
                        }
                    } label: {
                        Label("Paste Remote Control Handoff Link", systemImage: "link")
                    }

                    let summary = viewModel.localStorageSummary
                    LabeledContent("Saved Machines", value: "\(summary.savedMachinesCount)")
                    LabeledContent("Cached Projects", value: "\(summary.cachedProjectsCount)")
                    LabeledContent("Local Vault Size", value: summary.formattedVaultSize)
                    if let synced = summary.lastSyncedAt {
                        LabeledContent("Last Synced", value: String(synced.prefix(19)).replacingOccurrences(of: "T", with: " "))
                    }

                    if let backupJSON = try? viewModel.exportLocalSettingsJSON() {
                        ShareLink(
                            item: backupJSON,
                            subject: Text("Antigravity iOS Settings Backup")
                        ) {
                            Label("Export Settings Backup JSON", systemImage: "square.and.arrow.up")
                        }
                    }

                    Button {
                        if let pasted = platformPasteboardString() {
                            do {
                                try viewModel.importLocalSettingsJSON(pasted)
                                syncBanner = "Imported settings backup from clipboard"
                            } catch {
                                syncBanner = "Import failed: \(error.localizedDescription)"
                            }
                        }
                    } label: {
                        Label("Import Settings Backup from Clipboard", systemImage: "doc.on.clipboard")
                    }

                    if let syncBanner {
                        Text(syncBanner)
                            .font(.caption)
                            .foregroundStyle(ClaudeTheme.accent)
                    }
                } header: {
                    Text("Remote Control & Local Settings")
                }

                // 4. Host Telemetry & Flight Recorder Logs
                Section("Host Telemetry & Logs") {
                    if let sys = diagnostics?.system {
                        LabeledContent("Machine", value: "\(sys.machineName) (\(sys.platform)/\(sys.arch))")
                        LabeledContent("CPU", value: "\(sys.cpuCores) cores")
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Memory")
                                Spacer()
                                Text(sys.formattedMemorySummary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: sys.usedMemoryFraction)
                        }
                        LabeledContent("Antigravity LS", value: sys.lsConnected ? "v\(sys.lsVersion ?? "?")" : "Offline")
                    } else if isLoading {
                        ProgressView("Querying host telemetry…")
                    } else if let errorText {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    HStack(spacing: 10) {
                        Button {
                            let text = viewModel.exportableLogsText(serverDiagnostics: diagnostics)
                            platformCopyToPasteboard(text)
                            copiedBanner = true
                        } label: {
                            Label(copiedBanner ? "Copied!" : "Copy Logs", systemImage: "doc.on.doc")
                        }
                        .buttonStyle(.bordered)

                        ShareLink(
                            item: viewModel.exportableLogsText(serverDiagnostics: diagnostics),
                            subject: Text("Antigravity iOS Diagnostics")
                        ) {
                            Label("Save / Share Logs", systemImage: "square.and.arrow.up")
                        }
                        .buttonStyle(.bordered)
                    }
                }

                // 5. Danger Zone: Wipe all local Sauma settings from this phone
                Section {
                    Button(role: .destructive) {
                        showWipeConfirm = true
                    } label: {
                        Label("Remove All Settings", systemImage: "trash.fill")
                    }
                } header: {
                    Text("Privacy & Reset")
                } footer: {
                    Text("Deletes all saved computers, Keychain pairing tokens, SaumaVault data, cached projects, preferences, temp voice files, and logs from this iPhone. Your computers are not affected.")
                }
            }
            .navigationTitle("Settings")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        Task { await loadDiagnostics() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Remove all Sauma settings from this iPhone?",
                isPresented: $showWipeConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove All Settings", role: .destructive) {
                    viewModel.wipeAllLocalSettingsFromPhone()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently clears all saved computers, pairing tokens in Keychain, SaumaVault settings, preferences, caches, and logs on this device.")
            }
            .task {
                await loadDiagnostics()
            }
        }
    }

    private func loadDiagnostics() async {
        guard let client = viewModel.currentClient else { return }
        isLoading = true
        errorText = nil
        defer { isLoading = false }
        do {
            diagnostics = try await client.getDiagnostics()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
