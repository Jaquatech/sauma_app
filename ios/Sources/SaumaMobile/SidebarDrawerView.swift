import SwiftUI
import SaumaCore

/// Thumb-friendly sidebar drawer built around:
/// Connection (+ Add) -> Agent -> Projects -> Tap Project to Continue Chatting.
struct SidebarDrawerView: View {
    @Bindable var viewModel: AppViewModel
    let isCompactOverlay: Bool
    let onSelectNewChat: () -> Void
    let onSelectConversation: (String) -> Void
    let onOpenMachines: () -> Void
    let onAddConnection: () -> Void
    let onOpenWorkspace: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var renameTarget: AGConversation?
    @State private var renameText = ""
    @State private var handoffNotice: String?
    @State private var expandedProjectIds: Set<String> = []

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

    private var filteredProjects: [AGProject] {
        let q = viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let ordered = viewModel.sortedProjectsByRecentActivity
        guard !q.isEmpty else { return ordered }
        return ordered.filter { proj in
            if proj.name.lowercased().contains(q) { return true }
            return viewModel.conversations(forProject: proj, agentId: viewModel.selectedAgentId).contains {
                $0.displayTitle.lowercased().contains(q) || $0.summaryPreview.lowercased().contains(q)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Top Connection Switcher + Big "+" Add Connection + Close Button
            HStack(spacing: 8) {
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

                    if viewModel.instances.count > 1 {
                        Section("Active Instances") {
                            ForEach(viewModel.instances) { inst in
                                Button {
                                    Task { await viewModel.switchLSInstance(inst) }
                                } label: {
                                    HStack {
                                        Text("\(inst.address) (v\(inst.lsVersion ?? "?"))")
                                        if inst.isActive {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    Divider()
                    Button {
                        onAddConnection()
                        if isCompactOverlay { onClose() }
                    } label: {
                        Label("Add New Connection (Scan QR)…", systemImage: "plus.circle")
                    }
                    Button {
                        if let pasted = platformPasteboardString(),
                           viewModel.handleHandoffText(pasted) {
                            handoffNotice = "Loaded pairing link"
                        } else {
                            handoffNotice = "No pairing link in clipboard"
                        }
                    } label: {
                        Label("Paste Pairing Link", systemImage: "link")
                    }
                    Button {
                        onOpenMachines()
                        if isCompactOverlay { onClose() }
                    } label: {
                        Label("Manage Connections…", systemImage: "desktopcomputer")
                    }
                } label: {
                    HStack(spacing: 9) {
                        Circle()
                            .fill(viewModel.serverStatus?.lsConnected == true ? Color.green : Color.orange)
                            .frame(width: 9, height: 9)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.activeProfile?.name ?? "Select Connection")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let status = viewModel.serverStatus {
                                Text(status.lsConnected ? "\(projectsCountLabel(status.projectCount))" : "ACP bridge ready")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if viewModel.isConnecting {
                                Text("Reconnecting…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(ClaudeTheme.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                // Big "+" Add Connection button
                Button {
                    onAddConnection()
                    if isCompactOverlay { onClose() }
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(ClaudeTheme.accent)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add New Connection")

                if isCompactOverlay {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .frame(width: 42, height: 42)
                            .background(ClaudeTheme.surface(colorScheme))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close Sidebar")
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            if let handoffNotice {
                Text(handoffNotice)
                    .font(.caption)
                    .foregroundStyle(ClaudeTheme.accent)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            if viewModel.isDemoMode {
                Button {
                    viewModel.exitDemoMode()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                            .foregroundStyle(ClaudeTheme.accent)
                        Text("Demo Mode — tap to exit")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                        Image(systemName: "xmark")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(ClaudeTheme.accent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            // 2. Agent Selector Strip ("Select Agent -> Shows Projects")
            VStack(alignment: .leading, spacing: 6) {
                sectionHeader("AGENT")
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(availableAgents) { agent in
                            let isSelected = viewModel.selectedAgentId == agent.id
                            Button {
                                viewModel.selectedAgentId = agent.id
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(agent.installed ? Color.green : Color.secondary.opacity(0.45))
                                        .frame(width: 7, height: 7)
                                    Text(agent.name)
                                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                                }
                                .foregroundStyle(isSelected ? Color.white : Color.primary)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 9)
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
                    .padding(.horizontal, 14)
                }
            }
            .padding(.bottom, 10)

            // Search bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Filter projects or chats…", text: $viewModel.searchQuery)
                    .font(.subheadline)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(ClaudeTheme.surface(colorScheme).opacity(0.8))
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // 3. Projects -> Tap a Project to Continue Chatting
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if !filteredProjects.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionHeader("PROJECTS — TAP TO CONTINUE")
                            ForEach(filteredProjects) { project in
                                projectCardRow(project)
                            }
                        }
                    }

                    let otherChats = viewModel.projects.isEmpty
                        ? viewModel.conversations.filter {
                            (!viewModel.includeArchived ? !$0.isArchived : true)
                                && $0.agentId == viewModel.selectedAgentId
                        }
                        : viewModel.unassignedConversations(agentId: viewModel.selectedAgentId)

                    if !otherChats.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            sectionHeader(viewModel.projects.isEmpty ? "CHATS" : "OTHER CHATS")
                            ForEach(otherChats) { conv in
                                threadRow(conv, indented: false)
                            }
                        }
                    } else if filteredProjects.isEmpty {
                        Text("No projects or chats yet for \(viewModel.agentDisplayName(for: viewModel.selectedAgentId)).")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                    }
                }
                .padding(.vertical, 6)
            }
            .refreshable {
                await viewModel.connectAndRefresh()
            }

            Divider()

            // Footer controls (bigger tap targets, secondary "+ New Chat")
            HStack(spacing: 8) {
                Button {
                    onOpenWorkspace()
                    if isCompactOverlay { onClose() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal")
                            .font(.subheadline)
                        Text("Files")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(ClaudeTheme.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.activeProfile == nil)

                Button {
                    onSelectNewChat()
                    if isCompactOverlay { onClose() }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                        Text("New Chat")
                            .font(.subheadline.weight(.medium))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(ClaudeTheme.surface(colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)

                Spacer()

                Button {
                    onOpenSettings()
                    if isCompactOverlay { onClose() }
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: 40, height: 40)
                        .background(ClaudeTheme.surface(colorScheme))
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(ClaudeTheme.sidebar(colorScheme))
        .alert("Rename Chat", isPresented: Binding(
            get: { renameTarget != nil },
            set: { if !$0 { renameTarget = nil } }
        )) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let target = renameTarget {
                    Task { await viewModel.renameConversation(target, newTitle: renameText) }
                }
                renameTarget = nil
            }
            Button("Cancel", role: .cancel) { renameTarget = nil }
        }
    }

    private func projectsCountLabel(_ count: Int) -> String {
        count == 1 ? "1 project" : "\(count) projects"
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
    }

    @ViewBuilder
    private func projectCardRow(_ project: AGProject) -> some View {
        let projectChats = viewModel.conversations(forProject: project, agentId: viewModel.selectedAgentId)
        let latestChat = projectChats.first
        let isCurrentChatInProject = projectChats.contains(where: { $0.id == viewModel.selectedConversationId })
        let isExpanded = expandedProjectIds.contains(project.id)

        VStack(alignment: .leading, spacing: 4) {
            Button {
                viewModel.selectProject(project.id)
                if projectChats.count == 1, let only = projectChats.first {
                    onSelectConversation(only.id)
                    if isCompactOverlay { onClose() }
                } else if projectChats.count > 1 {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        if isExpanded {
                            expandedProjectIds.remove(project.id)
                        } else {
                            expandedProjectIds.insert(project.id)
                        }
                    }
                } else {
                    // No chat yet for this agent in this project -> open composer scoped to project + agent
                    onSelectNewChat()
                    if isCompactOverlay { onClose() }
                }
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10)
                            .fill(isCurrentChatInProject ? ClaudeTheme.accent.opacity(0.18) : ClaudeTheme.userBubble(colorScheme))
                            .frame(width: 38, height: 38)
                        Image(systemName: "folder.fill")
                            .font(.subheadline)
                            .foregroundStyle(isCurrentChatInProject ? ClaudeTheme.accent : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(project.name)
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if latestChat?.isRunning == true {
                                Circle()
                                    .fill(Color.green)
                                    .frame(width: 7, height: 7)
                            }
                        }

                        if let latestChat {
                            Text("\(latestChat.displayTitle) · \(latestChat.relativeTimeText)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        } else {
                            Text("Start \(viewModel.agentDisplayName(for: viewModel.selectedAgentId)) chat")
                                .font(.caption)
                                .foregroundStyle(ClaudeTheme.accent)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    if projectChats.count > 1 {
                        Text("\(projectChats.count)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(ClaudeTheme.userBubble(colorScheme))
                            .clipShape(Capsule())
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(isCurrentChatInProject ? ClaudeTheme.userBubble(colorScheme) : ClaudeTheme.surface(colorScheme).opacity(0.65))
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(isCurrentChatInProject ? ClaudeTheme.accent.opacity(0.55) : ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 12)

            if isExpanded && projectChats.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(projectChats) { conv in
                        threadRow(conv, indented: true)
                    }
                    Button {
                        viewModel.selectProject(project.id)
                        onSelectNewChat()
                        if isCompactOverlay { onClose() }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "plus.circle")
                                .font(.caption)
                            Text("New chat in \(project.name)")
                                .font(.caption.weight(.medium))
                            Spacer()
                        }
                        .foregroundStyle(ClaudeTheme.accent)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                    }
                    .buttonStyle(.plain)
                    .padding(.leading, 22)
                }
                .padding(.top, 2)
            }
        }
    }

    private func threadRow(_ conv: AGConversation, indented: Bool) -> some View {
        let isActive = viewModel.selectedConversationId == conv.id
        return Button {
            onSelectConversation(conv.id)
            if isCompactOverlay { onClose() }
        } label: {
            HStack(spacing: 9) {
                if conv.isRunning {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 8, height: 8)
                } else {
                    Image(systemName: "bubble.left.fill")
                        .font(.caption2)
                        .foregroundStyle(isActive ? ClaudeTheme.accent : .secondary)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(conv.displayTitle)
                        .font(.subheadline.weight(isActive ? .semibold : .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(viewModel.agentDisplayName(for: conv.agentId)) · \(conv.relativeTimeText)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(isActive ? ClaudeTheme.userBubble(colorScheme) : ClaudeTheme.surface(colorScheme).opacity(0.4))
            .clipShape(RoundedRectangle(cornerRadius: 11))
            .padding(.leading, indented ? 28 : 12)
            .padding(.trailing, 12)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                Task { await viewModel.togglePin(conv) }
            } label: {
                Label(conv.isPinned ? "Unpin" : "Pin", systemImage: "pin")
            }
            Button {
                renameTarget = conv
                renameText = conv.displayTitle
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            Button {
                Task { await viewModel.toggleArchive(conv) }
            } label: {
                Label(conv.isArchived ? "Unarchive" : "Archive", systemImage: "archivebox")
            }
            Divider()
            Button(role: .destructive) {
                Task { await viewModel.deleteConversation(conv) }
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }
}
