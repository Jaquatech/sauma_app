import SwiftUI
import AntigravityCore

/// Settings, GitHub OTA Updates, Remote Control Sync, Diagnostics, and Complete Local Wipe.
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

                    Toggle(isOn: $viewModel.notificationsEnabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Task Completion Alerts")
                            Text("Haptic feedback & local alert when an agent finishes")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                // 2. GitHub Releases & OTA Updates (SideStore / AltStore)
                Section {
                    LabeledContent("Installed Version", value: "v\(AppVersion.current)")

                    TextField("GitHub Repo (owner/repo)", text: $viewModel.githubRepo)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif

                    Toggle("Auto-check updates on launch", isOn: $viewModel.autoCheckUpdates)

                    Button {
                        Task { await viewModel.checkForGitHubUpdates() }
                    } label: {
                        HStack {
                            if viewModel.isCheckingUpdates {
                                ProgressView()
                                    .padding(.trailing, 4)
                            }
                            Text(viewModel.isCheckingUpdates ? "Checking GitHub…" : "Check GitHub Releases Now")
                        }
                    }
                    .disabled(viewModel.isCheckingUpdates || viewModel.githubRepo.trimmingCharacters(in: .whitespaces).isEmpty)

                    if let update = viewModel.latestUpdate {
                        VStack(alignment: .leading, spacing: 8) {
                            Label(
                                update.isUpdateAvailable
                                    ? "Update available: v\(update.latestVersion)"
                                    : "You're up to date (v\(update.latestVersion))",
                                systemImage: update.isUpdateAvailable ? "arrow.down.circle.fill" : "checkmark.seal.fill"
                            )
                            .foregroundStyle(update.isUpdateAvailable ? ClaudeTheme.accent : .green)
                            .font(.subheadline.weight(.semibold))

                            if let notes = update.release.body, !notes.isEmpty {
                                Text(notes)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(5)
                            }

                            if update.isUpdateAvailable {
                                HStack(spacing: 8) {
                                    if let sideStoreURL = update.release.sideStoreInstallURL {
                                        Link(destination: sideStoreURL) {
                                            Text("SideStore")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .tint(ClaudeTheme.accent)
                                    }
                                    if let altStoreURL = update.release.altStoreInstallURL {
                                        Link(destination: altStoreURL) {
                                            Text("AltStore")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                    if let pageURL = update.release.releasePageURL {
                                        Link(destination: pageURL) {
                                            Text("GitHub Release")
                                                .font(.caption)
                                        }
                                        .buttonStyle(.bordered)
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    if let sourceURL = GitHubUpdateChecker.altStoreSourceURL(for: viewModel.githubRepo) {
                        Button {
                            platformCopyToPasteboard(sourceURL.absoluteString)
                            syncBanner = "Copied AltStore/SideStore source URL"
                        } label: {
                            Label("Copy AltStore / SideStore Source URL", systemImage: "doc.on.doc")
                                .font(.caption)
                        }
                    }

                    if let err = viewModel.updateCheckError {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                } header: {
                    Text("GitHub Updates")
                } footer: {
                    Text("Because this app is not on the App Store, install updates wirelessly by adding the AltStore/SideStore source URL or tapping SideStore/AltStore when a new GitHub Release tag is published.")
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

                // 5. Danger Zone: Wipe all local Antigravity settings from this phone
                Section {
                    Button(role: .destructive) {
                        showWipeConfirm = true
                    } label: {
                        Label("Remove All Antigravity Settings from This iPhone", systemImage: "trash.fill")
                    }
                } header: {
                    Text("Privacy & Reset")
                } footer: {
                    Text("Deletes all saved machines, Keychain auth tokens, locally copied host settings, cached projects, preferences, temp voice files, and logs from this iPhone. Your PC is not affected.")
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
                "Remove all Antigravity settings from this iPhone?",
                isPresented: $showWipeConfirm,
                titleVisibility: .visible
            ) {
                Button("Remove Everything from Phone", role: .destructive) {
                    viewModel.wipeAllLocalSettingsFromPhone()
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This permanently clears all saved machines, auth tokens in Keychain, synced host settings, preferences, caches, and logs on this phone. Your PC and Antigravity chats remain safe.")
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
