import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SaumaCore

public struct RootView: View {
    @Bindable var viewModel: AppViewModel
    @Environment(\.colorScheme) private var colorScheme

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

    private var availableAgents: [AGAgentInfo] {
        if !viewModel.agents.isEmpty {
            return viewModel.agents
        }
        return [
            AGAgentInfo(id: "antigravity-desktop", name: "Antigravity Desktop", protocolType: "antigravity-ls", installed: true),
            AGAgentInfo(id: "claude-code", name: "Claude Code", protocolType: "acp", installed: true),
            AGAgentInfo(id: "codex", name: "Codex", protocolType: "acp", installed: false, availableViaNpx: true),
            AGAgentInfo(id: "gemini-cli", name: "Gemini CLI", protocolType: "acp", installed: false, availableViaNpx: true),
            AGAgentInfo(id: "opencode", name: "OpenCode", protocolType: "acp", installed: false, availableViaNpx: true),
        ]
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
                        .frame(width: 296)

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
                Color.black.opacity(0.36)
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
                .frame(width: 320)
                .shadow(color: .black.opacity(0.22), radius: 20, x: 4, y: 0)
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
        .task {
            viewModel.onConversationTurnCompleted = { conv in
                NotificationFeedbackManager.notifyTurnCompleted(conversation: conv)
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
                projectsContinueHub
            }
        }
        .background(ClaudeTheme.canvas(colorScheme))
    }

    /// Larger 42pt thumb-friendly top bar with quick Connection switcher and "+" Add Connection.
    private var topBar: some View {
        HStack(spacing: 10) {
            if !viewModel.isDesktopMode {
                Button {
                    dismissKeyboard()
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.88)) {
                        showSidebarDrawer = true
                    }
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .background(ClaudeTheme.userBubble(colorScheme).opacity(0.85))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open Side Panel")
            }

            Spacer(minLength: 4)

            if viewModel.activeProfile != nil {
                Menu {
                    if viewModel.selectedConversationId != nil {
                        Button {
                            viewModel.openConversation(nil)
                        } label: {
                            Label("All Projects & Agents", systemImage: "folder")
                        }
                        Divider()
                    }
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
                    HStack(spacing: 7) {
                        Circle()
                            .fill(viewModel.serverStatus?.lsConnected == true ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(topBarTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .frame(height: 42)
                    .background(ClaudeTheme.userBubble(colorScheme).opacity(0.85))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Text("Sauma")
                    .font(.headline)
            }

            Spacer(minLength: 4)

            if viewModel.activeProfile != nil {
                HStack(spacing: 8) {
                    if let conv = activeConversation {
                        Menu {
                            Button {
                                viewModel.openConversation(nil)
                            } label: {
                                Label("Switch Project / Agent", systemImage: "folder")
                            }
                            Button {
                                Task { await viewModel.togglePin(conv) }
                            } label: {
                                Label(conv.isPinned ? "Unpin Chat" : "Pin Chat", systemImage: conv.isPinned ? "pin.slash" : "pin")
                            }
                            Button {
                                renameText = conv.displayTitle
                                showRenameAlert = true
                            } label: {
                                Label("Rename Chat", systemImage: "pencil")
                            }
                            Button {
                                Task { await viewModel.toggleArchive(conv) }
                            } label: {
                                Label(conv.isArchived ? "Unarchive Chat" : "Archive Chat", systemImage: "archivebox")
                            }
                            Divider()
                            Button {
                                viewModel.openConversation(conv.id)
                            } label: {
                                Label("Reload Chat", systemImage: "arrow.clockwise")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(.primary)
                                .frame(width: 42, height: 42)
                                .background(ClaudeTheme.userBubble(colorScheme).opacity(0.85))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Chat Options")
                    }

                    // Big "+" Add Connection button (with option for New Chat if currently inside a conversation)
                    if viewModel.selectedConversationId == nil {
                        Button {
                            openAddConnection()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 42, height: 42)
                                .background(ClaudeTheme.accent)
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add New Connection")
                    } else {
                        Menu {
                            Button {
                                openAddConnection()
                            } label: {
                                Label("Add New Connection (Scan QR)…", systemImage: "qrcode.viewfinder")
                            }
                            Button {
                                viewModel.openConversation(nil)
                            } label: {
                                Label("Projects & New Chat", systemImage: "plus.bubble")
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(.primary)
                                .frame(width: 42, height: 42)
                                .background(ClaudeTheme.userBubble(colorScheme).opacity(0.85))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add Connection or New Chat")
                    }
                }
            } else {
                Button {
                    showSettingsSheet = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 42, height: 42)
                        .background(ClaudeTheme.userBubble(colorScheme).opacity(0.85))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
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
        if let convId = viewModel.selectedConversationId,
           let conv = viewModel.conversations.first(where: { $0.id == convId }) {
            return conv.displayTitle
        }
        return viewModel.activeProfile?.name ?? "Sauma"
    }

    private var onboardingView: some View {
        VStack(spacing: 22) {
            Spacer()
            ZStack {
                Circle()
                    .fill(ClaudeTheme.accent.opacity(0.14))
                    .frame(width: 78, height: 78)
                Image(systemName: "sparkles")
                    .font(.system(size: 34, weight: .semibold))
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
                    Label("Add Connection (Scan QR)", systemImage: "qrcode.viewfinder")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 26)
                        .padding(.vertical, 14)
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
                        .padding(.horizontal, 24)
                        .padding(.vertical, 12)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// Main Hub: Select Connection -> Select Agent -> Tap Project to Continue Chatting.
    private var projectsContinueHub: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if viewModel.connectionError != nil && viewModel.serverStatus?.lsConnected != true {
                        Button {
                            Task { await viewModel.connectAndRefresh() }
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "arrow.clockwise")
                                Text("Offline — tap to reconnect to \(viewModel.activeProfile?.name ?? "computer")")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }

                    if viewModel.isDemoMode {
                        Button {
                            viewModel.exitDemoMode()
                        } label: {
                            HStack {
                                Label("Demo Mode Active — Tap to Exit", systemImage: "xmark.circle.fill")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                            }
                            .foregroundStyle(ClaudeTheme.accent)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(ClaudeTheme.accent.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 14))
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 16)
                    }

                    // 1. Agent Selector
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("AGENT")
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                openAddConnection()
                            } label: {
                                Label("Add Connection", systemImage: "plus.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(ClaudeTheme.accent)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 16)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(availableAgents) { agent in
                                    let isSelected = viewModel.selectedAgentId == agent.id
                                    Button {
                                        viewModel.selectedAgentId = agent.id
                                    } label: {
                                        HStack(spacing: 7) {
                                            Circle()
                                                .fill(agent.installed ? Color.green : Color.secondary.opacity(0.45))
                                                .frame(width: 8, height: 8)
                                            Text(agent.name)
                                                .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                        }
                                        .foregroundStyle(isSelected ? Color.white : Color.primary)
                                        .padding(.horizontal, 15)
                                        .padding(.vertical, 10)
                                        .background(isSelected ? ClaudeTheme.accent : ClaudeTheme.surface(colorScheme))
                                        .clipShape(Capsule())
                                        .overlay(
                                            Capsule()
                                                .stroke(isSelected ? ClaudeTheme.accent : ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    // 2. Projects List — Tap to Continue Latest Chat
                    let orderedProjects = viewModel.sortedProjectsByRecentActivity
                    if !orderedProjects.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("PROJECTS — TAP TO CONTINUE CHATTING")
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)

                            ForEach(orderedProjects) { project in
                                homeProjectCard(project)
                            }
                        }
                    }

                    // 3. Unassigned / General Chats (if any)
                    let otherChats = viewModel.projects.isEmpty
                        ? viewModel.conversations.filter {
                            (!viewModel.includeArchived ? !$0.isArchived : true)
                                && $0.agentId == viewModel.selectedAgentId
                        }
                        : viewModel.unassignedConversations(agentId: viewModel.selectedAgentId)

                    if !otherChats.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(viewModel.projects.isEmpty ? "RECENT CHATS" : "OTHER CHATS")
                                .font(.system(size: 11, weight: .semibold))
                                .tracking(0.8)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 16)

                            ForEach(otherChats) { conv in
                                Button {
                                    viewModel.openConversation(conv.id)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "bubble.left.and.bubble.right.fill")
                                            .font(.subheadline)
                                            .foregroundStyle(ClaudeTheme.accent)
                                            .frame(width: 38, height: 38)
                                            .background(ClaudeTheme.userBubble(colorScheme))
                                            .clipShape(RoundedRectangle(cornerRadius: 10))
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(conv.displayTitle)
                                                .font(.body.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text("\(viewModel.agentDisplayName(for: conv.agentId)) · \(conv.relativeTimeText)")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(14)
                                    .background(ClaudeTheme.surface(colorScheme))
                                    .clipShape(RoundedRectangle(cornerRadius: 16))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 16)
                                            .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                                .padding(.horizontal, 16)
                            }
                        }
                    }
                }
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            .refreshable {
                await viewModel.connectAndRefresh()
            }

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

            // Bottom 2-row composer (if starting a fresh chat in the selected Project + Agent)
            floatingHomeComposer
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func homeProjectCard(_ project: AGProject) -> some View {
        let projectChats = viewModel.conversations(forProject: project, agentId: viewModel.selectedAgentId)
        let latestChat = projectChats.first
        let isSelectedForNewChat = viewModel.selectedProjectId == project.id

        HStack(spacing: 12) {
            Button {
                viewModel.selectProject(project.id)
                if let latestChat {
                    viewModel.openConversation(latestChat.id)
                }
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(isSelectedForNewChat ? ClaudeTheme.accent.opacity(0.18) : ClaudeTheme.userBubble(colorScheme))
                            .frame(width: 44, height: 44)
                        Image(systemName: "folder.fill")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(isSelectedForNewChat ? ClaudeTheme.accent : .primary)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(project.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if latestChat?.isRunning == true {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 8, height: 8)
                            }
                        }

                        if let latestChat {
                            Text("\(latestChat.displayTitle) · \(latestChat.relativeTimeText)")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("No \(viewModel.agentDisplayName(for: viewModel.selectedAgentId)) chat yet — type below to start")
                                .font(.caption)
                                .foregroundStyle(isSelectedForNewChat ? ClaudeTheme.accent : .secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if projectChats.count > 1 {
                Menu {
                    Section("Continue Chat in \(project.name)") {
                        ForEach(projectChats) { conv in
                            Button {
                                viewModel.selectProject(project.id)
                                viewModel.openConversation(conv.id)
                            } label: {
                                Text("\(conv.displayTitle) (\(conv.relativeTimeText))")
                            }
                        }
                    }
                    Divider()
                    Button {
                        viewModel.selectProject(project.id)
                    } label: {
                        Label("Select for New Chat Below", systemImage: "plus.bubble")
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text("\(projectChats.count)")
                            .font(.caption.weight(.bold))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(ClaudeTheme.userBubble(colorScheme))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    viewModel.selectProject(project.id)
                    if let latestChat {
                        viewModel.openConversation(latestChat.id)
                    }
                } label: {
                    Image(systemName: latestChat != nil ? "arrow.right.circle.fill" : "plus.circle")
                        .font(.system(size: 22))
                        .foregroundStyle(latestChat != nil ? ClaudeTheme.accent : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(ClaudeTheme.surface(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isSelectedForNewChat ? ClaudeTheme.accent : ClaudeTheme.hairline(colorScheme), lineWidth: isSelectedForNewChat ? 1.5 : 1)
        )
        .padding(.horizontal, 16)
    }

    private var homeComposerPlaceholder: String {
        let agentName = viewModel.agentDisplayName(for: viewModel.selectedAgentId)
        if let pName = viewModel.projectName(for: viewModel.selectedProjectId) {
            return "New \(agentName) chat in \(pName)…"
        }
        return "Start a new \(agentName) chat…"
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

            TextField(homeComposerPlaceholder, text: $viewModel.draftPrompt, axis: .vertical)
                .lineLimit(2...6)
                .font(.body)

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

                Menu {
                    Button("All Projects / No Folder") {
                        viewModel.selectProject(nil)
                    }
                    ForEach(viewModel.projects) { project in
                        Button(project.name) {
                            viewModel.selectProject(project.id)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "folder")
                            .font(.caption2)
                        Text(viewModel.projectName(for: viewModel.selectedProjectId) ?? "Select Project")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(ClaudeTheme.userBubble(colorScheme).opacity(0.7))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Button { showModelMenu = true } label: {
                    HStack(spacing: 4) {
                        Text(viewModel.selectedModel.shortName)
                            .font(.caption.weight(.medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(ClaudeTheme.userBubble(colorScheme).opacity(0.7))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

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
