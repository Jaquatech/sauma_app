import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SaumaCore

public struct RootView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var showSidebarDrawer = false
    @State private var showConnectionSheet = false
    @State private var connectionSheetAddMode = false
    @State private var showWorkspaceSheet = false
    @State private var showSettingsSheet = false
    @State private var showModelMenu = false
    @State private var showFileImporter = false
    @State private var showPhotosPicker = false
    @State private var showCamera = false
    @State private var showVoiceRecorder = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showRenameAlert = false
    @State private var renameText = ""
    @State private var showProjectPickerSheet = false
    @State private var projectPickerQuery = ""
    @FocusState private var isHomeComposerFocused: Bool

    public init(viewModel: AppViewModel) {
        self.viewModel = viewModel
    }

    private var preferredScheme: ColorScheme? {
        switch viewModel.appearanceMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    private func openAddConnection() {
        connectionSheetAddMode = true
        showConnectionSheet = true
    }

    private func openManageConnections() {
        connectionSheetAddMode = false
        showConnectionSheet = true
    }

    public var body: some View {
        ZStack(alignment: .leading) {
            // Main shell
            Group {
                if viewModel.isDesktopMode && viewModel.activeProfile != nil {
                    HStack(spacing: 0) {
                        SidebarDrawerView(
                            viewModel: viewModel,
                            isCompactOverlay: false,
                            onSelectNewChat: { viewModel.openConversation(nil) },
                            onSelectConversation: { id in viewModel.openConversation(id) },
                            onOpenMachines: { openManageConnections() },
                            onAddConnection: { openAddConnection() },
                            onOpenWorkspace: { showWorkspaceSheet = true },
                            onOpenSettings: { showSettingsSheet = true },
                            onClose: {}
                        )
                        .frame(width: 272)

                        Divider()

                        mainCanvas
                            .frame(maxWidth: .infinity)

                        if viewModel.selectedConversationId != nil {
                            Divider()
                            WorkspaceInspectorView(
                                viewModel: viewModel,
                                initialProjectId: viewModel.activeSnapshot?.conversation.projectId ?? viewModel.selectedProjectId
                            )
                            .frame(minWidth: 270, idealWidth: 320, maxWidth: 400)
                        }
                    }
                } else {
                    mainCanvas
                }
            }
            .background(ClaudeTheme.canvas(colorScheme).ignoresSafeArea())
            .gesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .local)
                    .onEnded { value in
                        if !viewModel.isDesktopMode && !showSidebarDrawer {
                            if value.startLocation.x < 36 && value.translation.width > 48 {
                                withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                                    showSidebarDrawer = true
                                }
                            }
                        }
                    }
            )

            // Compact slide-out sidebar overlay
            if !viewModel.isDesktopMode && showSidebarDrawer {
                Color.black.opacity(0.32)
                    .ignoresSafeArea()
                    .onTapGesture {
                        withAnimation(.easeOut(duration: 0.22)) {
                            showSidebarDrawer = false
                        }
                    }
                    .transition(.opacity)

                SidebarDrawerView(
                    viewModel: viewModel,
                    isCompactOverlay: true,
                    onSelectNewChat: { viewModel.openConversation(nil) },
                    onSelectConversation: { id in viewModel.openConversation(id) },
                    onOpenMachines: { openManageConnections() },
                    onAddConnection: { openAddConnection() },
                    onOpenWorkspace: { showWorkspaceSheet = true },
                    onOpenSettings: { showSettingsSheet = true },
                    onClose: {
                        withAnimation(.easeOut(duration: 0.22)) {
                            showSidebarDrawer = false
                        }
                    }
                )
                .frame(width: 296)
                .shadow(color: .black.opacity(0.18), radius: 18, x: 4, y: 0)
                .transition(.move(edge: .leading))
                .zIndex(2)
            }

            // Two-phase native animated dots splash
            if viewModel.showSplashOverlay, let profile = viewModel.activeProfile {
                SplashDotsView(
                    machineName: profile.name,
                    errorMessage: viewModel.isConnecting ? nil : viewModel.connectionError,
                    onRetry: {
                        Task { await viewModel.connectAndRefresh() }
                    },
                    onOpenMachines: {
                        viewModel.dismissSplash()
                        openManageConnections()
                    },
                    onCopyLogs: {
                        platformCopyToPasteboard(viewModel.exportableLogsText(serverDiagnostics: nil))
                    },
                    onContinueOffline: {
                        viewModel.dismissSplash()
                    }
                )
                .transition(.opacity)
                .zIndex(3)
            }
        }
        .preferredColorScheme(preferredScheme)
        .sheet(isPresented: $showConnectionSheet) {
            ConnectionSettingsSheet(viewModel: viewModel, startInAddMode: connectionSheetAddMode)
        }
        .sheet(isPresented: $showSettingsSheet) {
            SettingsAndDiagnosticsSheet(viewModel: viewModel)
        }
        .sheet(isPresented: $showWorkspaceSheet) {
            NavigationStack {
                WorkspaceInspectorView(
                    viewModel: viewModel,
                    initialProjectId: viewModel.selectedProjectId
                )
                .navigationTitle("Workspace")
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showWorkspaceSheet = false }
                    }
                }
            }
        }
        .sheet(isPresented: $showModelMenu) {
            TouchModelMenuSheet(
                selectedModel: $viewModel.selectedModel,
                selectedEffort: $viewModel.selectedEffort
            )
            .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showProjectPickerSheet) {
            projectPickerSheetView
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showVoiceRecorder) {
            VoiceNoteRecorderSheet { recorded in
                viewModel.addPendingAttachment(
                    filename: recorded.filename,
                    mimeType: recorded.mimeType,
                    data: recorded.data
                )
            }
        }
        #if os(iOS)
        .sheet(isPresented: $showCamera) {
            CameraPickerView { captured in
                viewModel.addPendingAttachment(
                    filename: captured.filename,
                    mimeType: captured.mimeType,
                    data: captured.data
                )
            }
        }
        #endif
        .photosPicker(
            isPresented: $showPhotosPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: 8,
            matching: .any(of: [.images, .videos])
        )
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.data, .content, .item],
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                for url in urls {
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                    do {
                        let data = try Data(contentsOf: url)
                        let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                            ?? "application/octet-stream"
                        viewModel.addPendingAttachment(
                            filename: url.lastPathComponent,
                            mimeType: mime,
                            data: data
                        )
                    } catch {
                        viewModel.actionError = "Could not read \(url.lastPathComponent): \(error.localizedDescription)"
                    }
                }
            case .failure(let error):
                viewModel.actionError = "File picker failed: \(error.localizedDescription)"
            }
        }
        .alert("Rename Chat", isPresented: $showRenameAlert) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let conv = activeConversation {
                    Task { await viewModel.renameConversation(conv, newTitle: renameText) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: selectedPhotoItems) { _, items in
            guard !items.isEmpty else { return }
            Task { await loadPhotos(items) }
        }
        .onOpenURL { url in
            viewModel.handleIncomingURL(url)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.reloadPreferencesFromDefaults()
            }
        }
        .task {
            viewModel.onConversationTurnCompleted = { conv in
                NotificationFeedbackManager.notifyTurnCompleted(conversation: conv)
            }
            viewModel.onConversationStuck = { conv, idleSeconds in
                NotificationFeedbackManager.notifyAgentStuck(conversation: conv, idleSeconds: idleSeconds)
            }
            NotificationFeedbackManager.requestPermissionIfNeeded()
            if viewModel.activeProfile != nil {
                await viewModel.connectAndRefresh()
            }
        }
    }

    @ViewBuilder
    private var mainCanvas: some View {
        VStack(spacing: 0) {
            if !viewModel.isDesktopMode || viewModel.selectedConversationId == nil {
                topBar
            }

            if viewModel.activeProfile == nil {
                onboardingView
            } else if let convId = viewModel.selectedConversationId {
                ChatDetailView(
                    viewModel: viewModel,
                    conversationId: convId,
                    onRequestAttachment: { triggerAttachmentPicker($0) },
                    onOpenModelMenu: {
                        dismissKeyboard()
                        showModelMenu = true
                    }
                )
            } else {
                inlineNewChatHome
            }
        }
        .background(ClaudeTheme.canvas(colorScheme))
    }

    /// Calm, clean borderless top bar with larger 44x44 tap targets and subtle "+" Add Connection on Home.
    private var topBar: some View {
        HStack(spacing: 8) {
            if !viewModel.isDesktopMode {
                Button {
                    dismissKeyboard()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        showSidebarDrawer = true
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 20, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Sidebar")
            }

            Spacer()

            if viewModel.activeProfile != nil {
                Menu {
                    if !viewModel.profiles.isEmpty {
                        Section("Connections") {
                            ForEach(viewModel.profiles) { profile in
                                Button {
                                    viewModel.activateProfile(profile)
                                } label: {
                                    HStack {
                                        Text(profile.name)
                                        if viewModel.activeProfile?.id == profile.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    Button {
                        openAddConnection()
                    } label: {
                        Label("Add New Connection (Scan QR)…", systemImage: "plus.circle")
                    }
                    Button {
                        openManageConnections()
                    } label: {
                        Label("Manage Connections…", systemImage: "desktopcomputer")
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(viewModel.statusIsHealthy ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(topBarTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(ClaudeTheme.userBubble(colorScheme).opacity(0.65))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text("Sauma")
                    .font(.subheadline.weight(.semibold))
            }

            Spacer()

            if viewModel.activeProfile != nil {
                HStack(spacing: 0) {
                    if let conv = activeConversation {
                        Menu {
                            Button {
                                Task { await viewModel.togglePin(conv) }
                            } label: {
                                Label(conv.isPinned ? "Unpin" : "Pin Chat", systemImage: conv.isPinned ? "pin.slash" : "pin")
                            }
                            Button {
                                renameText = conv.displayTitle
                                showRenameAlert = true
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            Button {
                                Task { await viewModel.toggleArchive(conv) }
                            } label: {
                                Label(conv.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox")
                            }
                            Divider()
                            Button {
                                viewModel.openConversation(conv.id)
                            } label: {
                                Label("Reload", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 20, weight: .regular))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            viewModel.openConversation(nil)
                        } label: {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 20, weight: .regular))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Back to Home")
                    } else {
                        // On Home landing page: clean "+" Add New Connection button
                        Button {
                            openAddConnection()
                        } label: {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 21, weight: .regular))
                                .foregroundStyle(.primary)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add New Connection")
                    }
                }
            } else {
                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 20, weight: .regular))
                        .foregroundStyle(.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(ClaudeTheme.canvas(colorScheme))
    }

    private var activeConversation: AGConversation? {
        guard let convId = viewModel.selectedConversationId else { return nil }
        return viewModel.activeSnapshot?.conversation.id == convId
            ? viewModel.activeSnapshot?.conversation
            : viewModel.conversations.first(where: { $0.id == convId })
    }

    private func triggerAttachmentPicker(_ kind: AttachmentPickerKind) {
        dismissKeyboard()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 200_000_000)
            switch kind {
            case .photoLibrary:
                showPhotosPicker = true
            case .camera:
                #if os(iOS)
                showCamera = true
                #else
                showFileImporter = true
                #endif
            case .voiceNote:
                showVoiceRecorder = true
            case .files:
                showFileImporter = true
            }
        }
    }

    private var topBarTitle: String {
        viewModel.activeProfile?.name ?? "Sauma"
    }

    private var onboardingView: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Circle()
                    .fill(ClaudeTheme.accent.opacity(0.14))
                    .frame(width: 74, height: 74)
                Image(systemName: "sparkles")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.accent)
            }
            VStack(spacing: 8) {
                Text("Welcome to Sauma")
                    .font(.title2.bold())
                Text("Control Antigravity, Claude Code, Codex, Gemini CLI, and OpenCode directly from your iPhone over LAN or Tailscale.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }
            VStack(spacing: 12) {
                Button {
                    openAddConnection()
                } label: {
                    Label("Connect Computer (Scan QR)", systemImage: "qrcode.viewfinder")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(ClaudeTheme.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.enterDemoMode()
                } label: {
                    Label("Try Demo Mode", systemImage: "play.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Calm Claude-inspired "Good evening" landing page:
    /// Select Agent -> Project dropdown loads newest-first -> Arrow button jumps straight into latest chat.
    private var inlineNewChatHome: some View {
        let latestMatchingChat = viewModel.latestConversationForCurrentSelection()

        return VStack(spacing: 0) {
            Spacer()

            VStack(spacing: 16) {
                Image(systemName: "sparkles")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(ClaudeTheme.accent)

                Text(ClaudeTheme.timeGreeting)
                    .font(.system(size: 30, weight: .regular, design: .serif))
                    .foregroundStyle(.primary)

                if viewModel.connectionError != nil && viewModel.serverStatus?.lsConnected != true {
                    Button {
                        Task { await viewModel.connectAndRefresh() }
                    } label: {
                        Label("Offline — tap to reconnect", systemImage: "arrow.clockwise")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                if viewModel.isDemoMode {
                    Button {
                        viewModel.exitDemoMode()
                    } label: {
                        Label("Demo Mode — Exit", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(ClaudeTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(ClaudeTheme.accent.opacity(0.12))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                // Agent dropdown (only agents installed/supported on this machine) -> Newest-first Project dropdown -> Arrow button
                HStack(spacing: 8) {
                    Menu {
                        ForEach(viewModel.supportedAgentsOnMachine) { agent in
                            Button {
                                viewModel.selectedAgentId = agent.id
                                viewModel.selectNewestProjectForAgent()
                            } label: {
                                HStack {
                                    Text(agent.name)
                                    if viewModel.selectedAgentId == agent.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                        if viewModel.supportedAgentsOnMachine.isEmpty {
                            Button("Antigravity Desktop") {
                                viewModel.selectedAgentId = "antigravity-desktop"
                                viewModel.selectNewestProjectForAgent()
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "cpu")
                                .font(.caption)
                            Text(viewModel.agentLocationLabel(for: viewModel.selectedAgentId))
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.primary.opacity(0.88))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        isHomeComposerFocused = false
                        dismissKeyboard()
                        projectPickerQuery = ""
                        showProjectPickerSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "folder")
                                .font(.caption)
                            Text(
                                viewModel.projectName(for: viewModel.selectedProjectId)
                                    ?? viewModel.sortedProjectsByRecentActivity.first?.name
                                    ?? "Select Project"
                            )
                                .font(.subheadline.weight(.medium))
                                .lineLimit(1)
                            if viewModel.sortedProjectsByRecentActivity.count > 1 {
                                Text("(\(viewModel.sortedProjectsByRecentActivity.count))")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .foregroundStyle(.primary.opacity(0.88))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 9)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    // Arrow button -> jumps straight to the latest chat in the selected Agent + Project
                    Button {
                        if let latest = latestMatchingChat {
                            viewModel.openConversation(latest.id)
                        } else {
                            isHomeComposerFocused = true
                        }
                    } label: {
                        Image(systemName: "arrow.right")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(latestMatchingChat != nil ? ClaudeTheme.accent : Color.secondary.opacity(0.4))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Continue Latest Chat")
                }
                .padding(.horizontal, 16)

                // Subtle caption showing which chat the arrow opens (also tappable)
                if let latest = latestMatchingChat {
                    Button {
                        viewModel.openConversation(latest.id)
                    } label: {
                        HStack(spacing: 5) {
                            Text("Continue \(latest.displayTitle) · \(latest.relativeTimeText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "arrow.up.right")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                // Quick starter prompts
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        starterChip("Summarize git changes")
                        starterChip("Review plan & next steps")
                        starterChip("Run the test suite")
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.top, 2)
            }

            Spacer()

            if let err = viewModel.actionError, !err.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        viewModel.actionError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
            }

            // Floating Chin Composer (creates a new conversation immediately on Send)
            floatingHomeComposer
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onTapGesture {
            if isHomeComposerFocused {
                isHomeComposerFocused = false
                dismissKeyboard()
            }
        }
    }

    private var projectPickerSheetView: some View {
        let allProjects = viewModel.sortedProjectsByRecentActivity
        let trimmed = projectPickerQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = trimmed.isEmpty
            ? allProjects
            : allProjects.filter { $0.name.lowercased().contains(trimmed) }

        return NavigationStack {
            List {
                ForEach(filtered) { project in
                    let chats = viewModel.conversations(forProject: project, agentId: viewModel.selectedAgentId)
                    let latest = chats.first
                    let isSelected = viewModel.selectedProjectId == project.id
                    Button {
                        viewModel.selectProject(project.id)
                        showProjectPickerSheet = false
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill")
                                .font(.subheadline)
                                .foregroundStyle(isSelected ? ClaudeTheme.accent : .secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(project.name)
                                    .font(.body.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(.primary)
                                if let latest {
                                    Text("\(latest.displayTitle) · \(latest.relativeTimeText)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if !chats.isEmpty {
                                Text("\(chats.count)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            if isSelected {
                                Image(systemName: "checkmark")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(ClaudeTheme.accent)
                            }
                        }
                        .padding(.vertical, 3)
                    }
                }
            }
            .searchable(text: $projectPickerQuery, prompt: "Filter \(allProjects.count) projects…")
            .navigationTitle("\(viewModel.agentDisplayName(for: viewModel.selectedAgentId)) Projects")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { showProjectPickerSheet = false }
                }
            }
        }
    }

    private func starterChip(_ prompt: String) -> some View {
        Button {
            viewModel.draftPrompt = prompt
        } label: {
            Text(prompt)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(ClaudeTheme.surface(colorScheme))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var floatingHomeComposer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !viewModel.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(viewModel.pendingAttachments) { item in
                            HStack(spacing: 5) {
                                Image(systemName: item.isImage ? "photo" : (item.isAudio ? "waveform" : "doc"))
                                    .font(.caption2)
                                Text(item.filename)
                                    .font(.caption2)
                                    .lineLimit(1)
                                Button {
                                    viewModel.removePendingAttachment(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(ClaudeTheme.userBubble(colorScheme))
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            TextField("How can I help you today?", text: $viewModel.draftPrompt, axis: .vertical)
                .lineLimit(2...6)
                .font(.body)
                .focused($isHomeComposerFocused)

            HStack(spacing: 8) {
                Menu {
                    Button {
                        triggerAttachmentPicker(.photoLibrary)
                    } label: {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    #if os(iOS)
                    Button {
                        triggerAttachmentPicker(.camera)
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                    #endif
                    Button {
                        triggerAttachmentPicker(.voiceNote)
                    } label: {
                        Label("Voice Note (16 kHz)", systemImage: "mic")
                    }
                    Button {
                        triggerAttachmentPicker(.files)
                    } label: {
                        Label("Attach File", systemImage: "paperclip")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button { showModelMenu = true } label: {
                    HStack(spacing: 4) {
                        Text(viewModel.selectedModel.shortName)
                            .font(.caption.weight(.medium))
                        if viewModel.selectedEffort != .auto {
                            Text("· \(viewModel.selectedEffort.displayName)")
                                .font(.caption2)
                        }
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(ClaudeTheme.userBubble(colorScheme).opacity(0.7))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                if isHomeComposerFocused {
                    Button {
                        isHomeComposerFocused = false
                        dismissKeyboard()
                    } label: {
                        Image(systemName: "keyboard.chevron.compact.down")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 34)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Hide Keyboard")
                }

                Button {
                    triggerAttachmentPicker(.voiceNote)
                } label: {
                    Image(systemName: "mic")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)

                Button {
                    dismissKeyboard()
                    Task { await startChatFromHome() }
                } label: {
                    if viewModel.isSendingMessage {
                        ProgressView()
                            .frame(width: 34, height: 34)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(canStartHomeChat ? ClaudeTheme.accent : Color.secondary.opacity(0.35))
                            .clipShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canStartHomeChat || viewModel.isSendingMessage)
            }
        }
        .padding(14)
        .background(ClaudeTheme.surface(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.25 : 0.06), radius: 12, x: 0, y: 4)
    }

    private var canStartHomeChat: Bool {
        !viewModel.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !viewModel.pendingAttachments.isEmpty
    }

    private func startChatFromHome() async {
        let prompt = viewModel.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let pending = viewModel.pendingAttachments
        guard !prompt.isEmpty || !pending.isEmpty else { return }

        viewModel.isSendingMessage = true
        defer { viewModel.isSendingMessage = false }

        do {
            let conv = try await viewModel.createNewChat(
                projectId: viewModel.selectedProjectId,
                title: nil,
                model: viewModel.selectedModel,
                prompt: prompt,
                attachments: pending
            )
            viewModel.draftPrompt = ""
            viewModel.pendingAttachments = []
            viewModel.openConversation(conv.id)
        } catch {
            viewModel.actionError = error.localizedDescription
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            do {
                if let data = try await item.loadTransferable(type: Data.self), !data.isEmpty {
                    let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
                    let firstType = item.supportedContentTypes.first
                    let ext = firstType?.preferredFilenameExtension ?? (isVideo ? "mp4" : "jpg")
                    let mime = firstType?.preferredMIMEType ?? (isVideo ? "video/mp4" : "image/jpeg")
                    let filename = "media-\(UUID().uuidString.prefix(8)).\(ext)"
                    viewModel.addPendingAttachment(filename: filename, mimeType: mime, data: data)
                } else {
                    viewModel.actionError = "Selected photo or video could not be loaded."
                }
            } catch {
                viewModel.actionError = "Photo import failed: \(error.localizedDescription)"
            }
        }
        selectedPhotoItems = []
    }
}
