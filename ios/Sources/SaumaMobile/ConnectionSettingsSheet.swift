import SwiftUI
import SaumaCore

struct ConnectionSettingsSheet: View {
    @Bindable var viewModel: AppViewModel
    var startInAddMode: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var baseURL = ""
    @State private var authToken = ""
    @State private var testStatusText: String?
    @State private var testErrorText: String?
    @State private var isTesting = false
    /// Which saved computer to test. nil means the typed address in Manual Connection.
    @State private var testTargetID: UUID?
    @State private var testRoute: RoutePreference = .auto
    @State private var showQRScanner = false

    var body: some View {
        NavigationStack {
            Form {
                if !viewModel.profiles.isEmpty {
                    Section("Saved Computers") {
                        ForEach(viewModel.profiles) { profile in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(profile.name)
                                        .font(.headline)
                                    Text(profile.baseURL)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if let ts = profile.tailscaleURL {
                                        Text("Tailscale: \(ts)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    viewModel.activateProfile(profile)
                                    dismiss()
                                }
                                Spacer()
                                if viewModel.activeProfile?.id == profile.id && !viewModel.isDemoMode {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                                Menu {
                                    Picker("Route", selection: Binding(
                                        get: { profile.routePreference ?? .auto },
                                        set: { viewModel.setRoutePreference($0, for: profile) }
                                    )) {
                                        Text("Automatic").tag(RoutePreference.auto)
                                        Text("Local IP").tag(RoutePreference.local)
                                        Text(profile.tailscaleURL == nil ? "Tailscale (not set)" : "Tailscale")
                                            .tag(RoutePreference.tailscale)
                                    }
                                } label: {
                                    Image(systemName: "network")
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets {
                                viewModel.removeProfile(viewModel.profiles[index])
                            }
                            if viewModel.profiles.isEmpty {
                                name = ""
                                baseURL = ""
                                authToken = ""
                            }
                        }
                    }
                }

                Section {
                    Button {
                        showQRScanner = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "qrcode.viewfinder")
                                .font(.title3.weight(.semibold))
                            Text("Scan QR Code to Add Connection")
                                .font(.body.weight(.semibold))
                            Spacer()
                        }
                        .padding(.vertical, 6)
                    }

                    Button {
                        pastePairingFromClipboard()
                    } label: {
                        Label("Paste Pairing Link from Clipboard", systemImage: "doc.on.clipboard")
                            .padding(.vertical, 4)
                    }

                    if !startInAddMode {
                        Button {
                            viewModel.enterDemoMode()
                            dismiss()
                        } label: {
                            Label("Try Interactive Demo Mode", systemImage: "play.circle")
                                .padding(.vertical, 4)
                        }
                    }
                } header: {
                    Text("Add New Connection")
                } footer: {
                    Text("Open http://127.0.0.1:8787 on your computer (or run 'npx -y sauma-bridge') and scan the QR code.")
                }

                Section {
                    TextField("Computer Name (e.g. Studio Mac)", text: $name)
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
                    Text("Manual Connection")
                } footer: {
                    Text("Away from home, use your Tailscale name from the bridge output (http://your-pc.tailnet-name.ts.net:8787). iOS blocks raw 100.x.y.z addresses. A Cloudflare Tunnel HTTPS URL also works.")
                }

                Section {
                    Picker("Computer", selection: $testTargetID) {
                        ForEach(viewModel.profiles) { profile in
                            Text(profile.name).tag(Optional(profile.id))
                        }
                        Text("Typed address above").tag(Optional<UUID>.none)
                    }
                    Picker("Route", selection: $testRoute) {
                        Text("Automatic").tag(RoutePreference.auto)
                        Text("Local IP").tag(RoutePreference.local)
                        Text("Tailscale").tag(RoutePreference.tailscale)
                    }
                    Button {
                        Task { await testSelectedRoute() }
                    } label: {
                        HStack {
                            if isTesting {
                                ProgressView().padding(.trailing, 6)
                            }
                            Text(isTesting ? "Testing…" : "Test Selected Route")
                        }
                    }
                    .disabled(isTesting || (testTargetID == nil && baseURL.trimmingCharacters(in: .whitespaces).isEmpty))
                } header: {
                    Text("Test a Connection")
                } footer: {
                    Text("Pick a saved computer and a route, then test it. Nothing is saved by this test.")
                }

                Section {
                    ForEach(AgentLocations.all) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.name).font(.subheadline.weight(.semibold))
                            Text(entry.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 2)
                    }
                } header: {
                    Text("What Runs Where")
                } footer: {
                    Text(AgentLocations.note)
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
                            Text(isTesting ? "Saving…" : "Save Computer")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isTesting || baseURL.trimmingCharacters(in: .whitespaces).isEmpty || authToken.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle(startInAddMode ? "Add Connection" : "Connections")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
            .sheet(isPresented: $showQRScanner) {
                QRScannerSheet { scanned in
                    Task { await handleScannedURI(scanned) }
                }
            }
            .onAppear {
                if !startInAddMode, let active = viewModel.activeProfile, !viewModel.isDemoMode, baseURL.isEmpty {
                    name = active.name
                    baseURL = active.baseURL
                    authToken = active.authToken
                }
            }
        }
    }

    private func pastePairingFromClipboard() {
        guard let pasted = platformPasteboardString() else {
            testErrorText = "Clipboard is empty."
            testStatusText = nil
            return
        }
        if let ticket = PairingParser.parseTicket(pasted) {
            Task { await exchangeTicket(ticket) }
            return
        }
        if let parsed = PairingParser.parse(pasted) {
            name = parsed.name
            baseURL = parsed.baseURL
            authToken = parsed.authToken
            testStatusText = "Loaded pairing config for \(parsed.name)."
            testErrorText = nil
            return
        }
        testErrorText = "Clipboard does not contain a valid sauma://pair link or pairing JSON."
        testStatusText = nil
    }

    private func handleScannedURI(_ uri: String) async {
        if let ticket = PairingParser.parseTicket(uri) {
            await exchangeTicket(ticket)
        } else if let profile = PairingParser.parse(uri) {
            viewModel.addOrUpdateProfile(profile, activate: true)
            dismiss()
        } else {
            testErrorText = "Unrecognized QR pairing code."
        }
    }

    private func exchangeTicket(_ ticket: QRPairingTicket) async {
        isTesting = true
        testErrorText = nil
        testStatusText = "Exchanging pairing code with \(ticket.name)…"
        defer { isTesting = false }
        do {
            let profile = try await viewModel.pairWithQRTicket(ticket)
            testStatusText = "Paired with \(profile.name). Connecting…"
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            dismiss()
        } catch {
            testStatusText = nil
            testErrorText = ConnectionErrorText.friendly(error)
        }
    }

    /// Tests exactly the chosen computer and route. Saves nothing.
    private func testSelectedRoute() async {
        isTesting = true
        testErrorText = nil
        testStatusText = nil
        defer { isTesting = false }

        let urls: [String]
        let label: String
        if let id = testTargetID, let profile = viewModel.profiles.first(where: { $0.id == id }) {
            var choice = profile
            choice.routePreference = testRoute
            let onCellular = await ConnectionRouter.isOnCellular()
            urls = ConnectionRouter.candidates(for: choice, onCellular: onCellular)
            label = profile.name
        } else {
            urls = [MachineProfile.normalizeBaseURL(baseURL)]
            label = "typed address"
        }
        guard !urls.isEmpty else {
            testErrorText = "No \(testRoute == .tailscale ? "Tailscale" : "matching") address is saved for \(label)."
            return
        }
        guard let reachable = await ConnectionRouter.firstReachable(urls) else {
            testErrorText = "\(label) did not answer at \(urls.joined(separator: " or ")). Check that it is on and, for Tailscale, that Tailscale is running on both devices."
            return
        }
        do {
            let status = try await viewModel.testConnection(baseURL: reachable, authToken: authToken.isEmpty ? (viewModel.profiles.first(where: { $0.id == testTargetID })?.authToken ?? "") : authToken)
            testStatusText = "Reached \(status.machineName) via \(reachable) (\(status.projectCount) projects)."
        } catch {
            testErrorText = ConnectionErrorText.friendly(error)
        }
    }

    private func verifyAndSave() async {
        isTesting = true
        testErrorText = nil
        testStatusText = nil
        defer { isTesting = false }

        let normalized = MachineProfile.normalizeBaseURL(baseURL)
        // If this address belongs to a saved computer, test the same routes the app uses,
        // so Test & Save works on mobile data through Tailscale too.
        let saved = viewModel.profiles.first(where: { $0.baseURL == normalized })
        let onCellular = await ConnectionRouter.isOnCellular()
        let urls = saved.map { ConnectionRouter.candidates(for: $0, onCellular: onCellular) } ?? [normalized]
        guard !urls.isEmpty else {
            testErrorText = "You are on mobile data and no Tailscale address is saved for this computer. Join Wi-Fi, or add a Tailscale address."
            return
        }
        guard let reachable = await ConnectionRouter.firstReachable(urls) else {
            testErrorText = "Could not reach the computer at \(urls.joined(separator: " or ")). Make sure it is on and Tailscale is running on both devices."
            return
        }
        do {
            let status = try await viewModel.testConnection(baseURL: reachable, authToken: authToken)
            let resolvedName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? status.machineName
                : name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = MachineProfile(
                name: resolvedName,
                baseURL: normalized,
                authToken: authToken,
                serverFingerprint: status.serverFingerprint,
                lastConnectedAt: Date(),
                tailscaleURL: saved?.tailscaleURL,
                routePreference: saved?.routePreference
            )
            viewModel.addOrUpdateProfile(profile, activate: true)
            let lsText = status.lsConnected ? "LS v\(status.lsVersion ?? "?")" : "ACP ready"
            testStatusText = "Connected to \(status.machineName) (\(lsText), \(status.projectCount) projects)."
            try? await Task.sleep(nanoseconds: 450_000_000)
            dismiss()
        } catch {
            testErrorText = ConnectionErrorText.friendly(error)
        }
    }
}
