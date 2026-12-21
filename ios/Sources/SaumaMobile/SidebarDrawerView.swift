import SwiftUI
import SaumaCore

/// Clean Claude-inspired sidebar drawer (flat, box-free typography):
/// Machine switcher at top (with New Chat icon on right), Agent dropdown pill replacing the old
/// New Chat banner, newest-first Projects list, and calm chat history.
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

    var body: some View {
        VStack(spacing: 0) {
            // Top Machine Switcher + subtle New Chat icon + Close
            HStack(spacing: 8) {
                Menu {
                    if !viewModel.profiles.isEmpty {
                        Section("Machines") {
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
                        Label("Paste Handoff / Pair Link", systemImage: "link")
                    }
                    Button {
                        onOpenMachines()
                        if isCompactOverlay { onClose() }
                    } label: {
                        Label("Manage Machines…", systemImage: "desktopcomputer")
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(viewModel.serverStatus?.lsConnected == true ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(viewModel.activeProfile?.name ?? "Connect Machine")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let status = viewModel.serverStatus {
                                let pCount = viewModel.projectsForSelectedAgent.count
                                Text(status.lsConnected ? "v\(status.lsVersion ?? "?") • \(pCount) projects" : "\(pCount) projects")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else if viewModel.isConnecting {
                                Text("Reconnecting…")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer()

                if isCompactOverlay {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 10)

            if let handoffNotice {
                Text(handoffNotice)
                    .font(.caption2)
                    .foregroundStyle(ClaudeTheme.accent)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            // Agent Selector Pill (replaces the big "+ New Chat" bar; updates project list immediately)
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
                HStack(spacing: 8) {
                    Image(systemName: "cpu")
                        .font(.subheadline)
                        .foregroundStyle(ClaudeTheme.accent)
                    Text(viewModel.agentDisplayName(for: viewModel.selectedAgentId))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(ClaudeTheme.userBubble(colorScheme))
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)

            // Demo Mode Exit Banner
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
                    .padding(.vertical, 8)
                    .background(ClaudeTheme.accent.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }

            // Minimal search bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("Search chats…", text: $viewModel.searchQuery)
                    .font(.subheadline)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(ClaudeTheme.surface(colorScheme).opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
            )
            .padding(.horizontal, 14)
            .padding(.bottom, 8)

            // Scrollable Projects (newest up for selected Agent) + Threads (flat, calm rows)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    let agentProjects = viewModel.sortedProjectsByRecentActivity
                    if !agentProjects.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            sectionHeader("PROJECTS")
                            allProjectsRow
                            ForEach(agentProjects) { project in
                                projectRow(project)
                            }
                        }
                    }

                    if !viewModel.pinnedConversations.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            sectionHeader("STARRED & PINNED")
                            ForEach(viewModel.pinnedConversations) { conv in
                                threadRow(conv)
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        sectionHeader("RECENT CHATS")
                        if viewModel.recentConversations.isEmpty {
                            Text(viewModel.pinnedConversations.isEmpty ? "No chats yet" : "No unpinned chats")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(viewModel.recentConversations) { conv in
                                threadRow(conv)
                            }
                        }
                    }
                }
                .padding(.vertical, 6)
            }
            .refreshable {
                await viewModel.connectAndRefresh()
            }

            Divider()

            // Compact footer
            HStack(spacing: 10) {
                Button {
                    onOpenWorkspace()
                    if isCompactOverlay { onClose() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal")
                            .font(.caption)
                        Text("Workspace")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(ClaudeTheme.surface(colorScheme).opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.activeProfile == nil)

                Spacer()

                Button {
                    onOpenSettings()
                    if isCompactOverlay { onClose() }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.caption)
                        Text("Settings")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8)
                    .background(ClaudeTheme.surface(colorScheme).opacity(0.65))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
                .buttonStyle(.plain)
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

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 2)
    }

    private var allProjectsRow: some View {
        let isSelected = viewModel.selectedProjectId == nil
        return Button {
            viewModel.selectProject(nil)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "tray.full")
                    .font(.caption)
                    .foregroundStyle(isSelected ? ClaudeTheme.accent : .secondary)
                    .frame(width: 16)
                Text("All Projects")
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isSelected ? ClaudeTheme.userBubble(colorScheme) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func projectRow(_ project: AGProject) -> some View {
        let projectChats = viewModel.conversations(forProject: project, agentId: viewModel.selectedAgentId)
        let isSelected = viewModel.selectedProjectId == project.id

        return HStack(spacing: 4) {
            Button {
                viewModel.selectProject(project.id)
                if projectChats.count == 1, let only = projectChats.first {
                    // Single chat in project -> open immediately and close drawer
                    onSelectConversation(only.id)
                    if isCompactOverlay { onClose() }
                } else if projectChats.isEmpty {
                    onSelectNewChat()
                    if isCompactOverlay { onClose() }
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.caption)
                        .foregroundStyle(isSelected ? ClaudeTheme.accent : .secondary)
                        .frame(width: 16)
                    Text(project.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer()
                    if !projectChats.isEmpty {
                        Text("\(projectChats.count)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // For projects with 2+ chats, tapping the arrow jumps straight to the latest chat
            if projectChats.count > 1, let latest = projectChats.first {
                Button {
                    viewModel.selectProject(project.id)
                    onSelectConversation(latest.id)
                    if isCompactOverlay { onClose() }
                } label: {
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(ClaudeTheme.accent.opacity(0.85))
                        .padding(.leading, 4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Continue latest chat in \(project.name)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(isSelected ? ClaudeTheme.userBubble(colorScheme) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 6)
    }

    private func threadRow(_ conv: AGConversation) -> some View {
        let isActive = viewModel.selectedConversationId == conv.id
        return Button {
            onSelectConversation(conv.id)
            if isCompactOverlay { onClose() }
        } label: {
            HStack(spacing: 8) {
                if conv.isRunning {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 7, height: 7)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(conv.displayTitle)
                        .font(.subheadline.weight(isActive ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Text(viewModel.agentDisplayName(for: conv.agentId))
                            .font(.caption2)
                            .foregroundStyle(ClaudeTheme.accent.opacity(0.9))
                        if let pName = viewModel.projectName(for: conv.projectId), viewModel.selectedProjectId == nil {
                            Text("· \(pName)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                Spacer()
                Text(conv.relativeTimeText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(isActive ? ClaudeTheme.userBubble(colorScheme) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 6)
            .contentShape(Rectangle())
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
