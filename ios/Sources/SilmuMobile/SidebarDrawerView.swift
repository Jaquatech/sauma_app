import SwiftUI
import SilmuCore

/// Clean Claude-inspired sidebar drawer with Remote Control machine & instance switcher,
/// project filtering, update pill, and calm typography-led chat history.
struct SidebarDrawerView: View {
    @Bindable var viewModel: AppViewModel
    let isCompactOverlay: Bool
    let onSelectNewChat: () -> Void
    let onSelectConversation: (String) -> Void
    let onOpenMachines: () -> Void
    let onOpenWorkspace: () -> Void
    let onOpenSettings: () -> Void
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var renameTarget: AGConversation?
    @State private var renameText = ""
    @State private var handoffNotice: String?

    var body: some View {
        VStack(spacing: 0) {
            // Top Machine & Remote Control Instance Switcher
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
                        if let pasted = platformPasteboardString(),
                           viewModel.handleHandoffText(pasted) {
                            handoffNotice = "Loaded handoff link"
                        } else {
                            handoffNotice = "No handoff/pairing link in clipboard"
                        }
                    } label: {
                        Label("Paste Handoff / Pair Link", systemImage: "link")
                    }
                    Button(action: onOpenMachines) {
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
                                Text(status.lsConnected ? "v\(status.lsVersion ?? "?") • \(status.projectCount) projects" : "LS offline")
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
                }
                .buttonStyle(.plain)

                Spacer()

                if isCompactOverlay {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)

            if let handoffNotice {
                Text(handoffNotice)
                    .font(.caption2)
                    .foregroundStyle(ClaudeTheme.accent)
                    .padding(.horizontal, 14)
                    .padding(.bottom, 6)
            }

            // Primary "+ New Chat" pill
            Button {
                onSelectNewChat()
                if isCompactOverlay { onClose() }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                    Text("New Chat")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(ClaudeTheme.accent)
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

            // Scrollable Projects + Threads
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !viewModel.projects.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            sectionHeader("PROJECTS")
                            projectRow(title: "All Projects", projectId: nil, count: nil)
                            ForEach(viewModel.projects) { project in
                                projectRow(
                                    title: project.name,
                                    projectId: project.id,
                                    count: project.folders.isEmpty ? nil : project.folders.count
                                )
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
                            Text("No chats yet")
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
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
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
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

    private func projectRow(title: String, projectId: String?, count: Int?) -> some View {
        let isSelected = viewModel.selectedProjectId == projectId
        return Button {
            viewModel.selectProject(projectId)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: projectId == nil ? "tray.full" : "folder")
                    .font(.caption)
                    .foregroundStyle(isSelected ? ClaudeTheme.accent : .secondary)
                    .frame(width: 16)
                Text(title)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                if let count {
                    Text("\(count)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(isSelected ? ClaudeTheme.userBubble(colorScheme) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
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
