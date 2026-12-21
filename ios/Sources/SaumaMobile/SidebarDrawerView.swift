import SwiftUI
import SaumaCore

/// Clean Claude-inspired sidebar drawer (flat, box-free typography):
/// Machine switcher at top -> Agent selector -> single unified newest-first Projects list
/// (tap any project to jump straight into its latest chat, with "Show more" when > 8 projects).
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
    @State private var handoffNotice: String?
    @State private var showAllProjects = false

    private let initialProjectLimit = 8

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
            // Top Machine Switcher + Close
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

            // Agent Selector Pill (only installed agents on this machine; updates project list immediately)
            Menu {
                ForEach(viewModel.supportedAgentsOnMachine) { agent in
                    Button {
                        viewModel.selectedAgentId = agent.id
                        viewModel.selectNewestProjectForAgent()
                        showAllProjects = false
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
                TextField("Search projects…", text: $viewModel.searchQuery)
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

            // Single unified newest-first Projects list (no "All Projects", no duplicate pinned/recent sections)
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sectionHeader("PROJECTS")

                    let isSearching = !viewModel.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    let visibleProjects = (showAllProjects || isSearching)
                        ? filteredProjects
                        : Array(filteredProjects.prefix(initialProjectLimit))

                    if visibleProjects.isEmpty {
                        Text("No projects found")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    } else {
                        ForEach(visibleProjects) { project in
                            projectRow(project)
                        }

                        if !isSearching && filteredProjects.count > initialProjectLimit {
                            Button {
                                withAnimation(.easeInOut(duration: 0.18)) {
                                    showAllProjects.toggle()
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: showAllProjects ? "chevron.up" : "ellipsis")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 16)
                                    Text(
                                        showAllProjects
                                            ? "Show less"
                                            : "More (\(filteredProjects.count - initialProjectLimit))…"
                                    )
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    Spacer()
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .padding(.horizontal, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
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
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.bottom, 2)
    }

    private func projectRow(_ project: AGProject) -> some View {
        let projectChats = viewModel.conversations(forProject: project, agentId: viewModel.selectedAgentId)
        let latestChat = projectChats.first
        let isActiveProject = projectChats.contains(where: { $0.id == viewModel.selectedConversationId })
            || (viewModel.selectedConversationId == nil && viewModel.selectedProjectId == project.id)

        return HStack(spacing: 6) {
            Button {
                viewModel.selectProject(project.id)
                if let latestChat {
                    onSelectConversation(latestChat.id)
                    if isCompactOverlay { onClose() }
                } else {
                    onSelectNewChat()
                    if isCompactOverlay { onClose() }
                }
            } label: {
                HStack(spacing: 8) {
                    if latestChat?.isRunning == true {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                            .frame(width: 16)
                    } else {
                        Image(systemName: "folder")
                            .font(.caption)
                            .foregroundStyle(isActiveProject ? ClaudeTheme.accent : .secondary)
                            .frame(width: 16)
                    }

                    Text(project.name)
                        .font(.subheadline.weight(isActiveProject ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    if let latestChat {
                        Text(latestChat.relativeTimeText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // When a project has 2+ chats, a compact badge menu lets you pick an older session if needed
            if projectChats.count > 1 {
                Menu {
                    ForEach(projectChats) { conv in
                        Button {
                            viewModel.selectProject(project.id)
                            onSelectConversation(conv.id)
                            if isCompactOverlay { onClose() }
                        } label: {
                            HStack {
                                Text("\(conv.displayTitle) · \(conv.relativeTimeText)")
                                if viewModel.selectedConversationId == conv.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 2) {
                        Text("\(projectChats.count)")
                            .font(.caption2.weight(.medium))
                        Image(systemName: "chevron.down")
                            .font(.system(size: 7, weight: .bold))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(ClaudeTheme.surface(colorScheme))
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(isActiveProject ? ClaudeTheme.userBubble(colorScheme) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .padding(.horizontal, 6)
    }
}
