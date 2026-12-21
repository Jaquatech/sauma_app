import SwiftUI
import AntigravityCore

struct ConnectionSettingsSheet: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var authToken = ""
    @State private var testStatusText: String?
    @State private var testErrorText: String?
    @State private var isTesting = false

    var body: some View {
        NavigationStack {
            Form {
                if !viewModel.profiles.isEmpty {
                    Section("Saved Machines") {
                        ForEach(viewModel.profiles) { profile in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.headline)
                                    Text(profile.baseURL)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if viewModel.activeProfile?.id == profile.id {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                viewModel.activateProfile(profile)
                                dismiss()
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                viewModel.removeProfile(viewModel.profiles[index])
                            }
                        }
                    }
                }

                Section {
                    Button {
                        if let pasted = platformPasteboardString(),
                           let parsed = PairingParser.parse(pasted) {
                            name = parsed.name
                            baseURL = parsed.baseURL
                            authToken = parsed.authToken
                            testStatusText = "Loaded pairing config for \(parsed.name)."
                            testErrorText = nil
                        } else {
                            testErrorText = "Clipboard does not contain a valid antigravity://pair link or pairing JSON."
                            testStatusText = nil
                        }
                    } label: {
                        Label("Paste Pairing Config from Clipboard", systemImage: "doc.on.clipboard")
                    }

                    TextField("Machine Name (e.g. WHITEBOX)", text: $name)
                    TextField("Host URL (Tailscale / HTTPS / LAN)", text: $baseURL)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                    SecureField("Bridge Auth Token", text: $authToken)
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                } header: {
                    Text("Connect Antigravity Machine")
                } footer: {
                    Text("When away from home/office, use your Tailscale IP (http://100.x.y.z:8787) or Cloudflare Tunnel HTTPS URL.")
                }

                if let testStatusText {
                    Section {
                        Label(testStatusText, systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                            .font(.subheadline)
                    }
                }

                if let testErrorText {
                    Section {
                        Label(testErrorText, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.subheadline)
                    }
                }

                Section {
                    Button {
                        Task { await verifyAndSave() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView()
                                    .padding(.trailing, 6)
                            }
                            Text(isTesting ? "Testing Connection…" : "Test & Save Machine")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespaces).isEmpty || authToken.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("Machines")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .onAppear {
                if let active = viewModel.activeProfile, baseURL.isEmpty {
                    name = active.name
                    baseURL = active.baseURL
                    authToken = active.authToken
                }
            }
        }
    }

    private func verifyAndSave() async {
        isTesting = true
        testErrorText = nil
        testStatusText = nil
        defer { isTesting = false }

        let normalized = MachineProfile.normalizeBaseURL(baseURL)
        do {
            let status = try await viewModel.testConnection(baseURL: normalized, authToken: authToken)
            let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? status.machineName
                : name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = MachineProfile(
                name: resolvedName,
                baseURL: normalized,
                authToken: authToken,
                lastConnectedAt: Date()
            )
            viewModel.addOrUpdateProfile(profile, activate: true)
            let lsText = status.lsConnected
                ? "LS v\(status.lsVersion ?? "?")"
                : "LS offline"
            testStatusText = "Connected to \(status.machineName) (\(lsText), \(status.projectCount) projects)."
            try? await Task.sleep(nanoseconds: 500_000_000)
            dismiss()
        } catch {
            testErrorText = error.localizedDescription
        }
    }
}
