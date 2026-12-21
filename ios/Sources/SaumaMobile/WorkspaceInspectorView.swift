import SwiftUI
import SaumaCore

/// 3-tab Mobile IDE Workspace Inspector (Files, Git Diff, Terminal) inspired by antigravity-android.
struct WorkspaceInspectorView: View {
    @Bindable var viewModel: AppViewModel
    var initialProjectId: String?

    enum Tab: String, CaseIterable, Identifiable {
        case files = "Files"
        case diff = "Diff"
        case terminal = "Terminal"
        var id: String { rawValue }
    }

    @State private var activeTab: Tab = .files
    @State private var activeProjectId: String?
    @State private var currentPath = ""
    @State private var dirResponse: AGWorkspaceDirectoryResponse?
    @State private var filePreview: AGWorkspaceFilePreview?
    @State private var diffResponse: AGGitDiffResponse?
    @State private var commandText = ""
    @State private var commandResults: [AGCommandExecutionResult] = []
    @State private var isBusy = false
    @State private var errorText: String?

    var body: some View {
        VStack(spacing: 0) {
            if !viewModel.projects.isEmpty {
                HStack {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                    Picker("Project", selection: $activeProjectId) {
                        ForEach(viewModel.projects) { project in
                            Text(project.name).tag(String?.some(project.id))
                        }
                    }
                    .labelsHidden()
                    Spacer()
                    Button {
                        Task { await reloadActiveTab() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
            }

            Picker("Workspace Tool", selection: $activeTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 12)
            .padding(.bottom, 8)

            Divider()

            if let errorText {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(errorText)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.orange.opacity(0.08))
            }

            Group {
                if activeProjectId == nil {
                    ContentUnavailableView(
                        "No Project Selected",
                        systemImage: "folder.badge.questionmark",
                        description: Text("Connect to a machine with at least one project.")
                    )
                } else {
                    switch activeTab {
                    case .files:
                        filesTab
                    case .diff:
                        diffTab
                    case .terminal:
                        terminalTab
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .sheet(item: Binding(
            get: { filePreview.map(IdentifiedFilePreview.init) },
            set: { if $0 == nil { filePreview = nil } }
        )) { wrapped in
            FilePreviewSheet(preview: wrapped.preview)
        }
        .onAppear {
            if activeProjectId == nil {
                activeProjectId = initialProjectId ?? viewModel.selectedProjectId ?? viewModel.projects.first?.id
            }
            Task { await reloadActiveTab() }
        }
        .onChange(of: activeProjectId) { _, _ in
            currentPath = ""
            dirResponse = nil
            diffResponse = nil
            commandResults = []
            Task { await reloadActiveTab() }
        }
        .onChange(of: activeTab) { _, _ in
            Task { await reloadActiveTab() }
        }
    }

    private var filesTab: some View {
        List {
            if !currentPath.isEmpty {
                Button {
                    let parts = currentPath.split(separator: "/").dropLast()
                    currentPath = parts.joined(separator: "/")
                    Task { await loadFiles() }
                } label: {
                    Label(".. (Up)", systemImage: "arrow.turn.left.up")
                        .font(.subheadline)
                }
            }

            if let entries = dirResponse?.entries {
                if entries.isEmpty {
                    Text("Empty directory")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                } else {
                    ForEach(entries) { entry in
                        Button {
                            if entry.isDirectory {
                                currentPath = entry.relativePath
                                Task { await loadFiles() }
                            } else {
                                Task { await openFile(entry.relativePath) }
                            }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: entry.isDirectory ? "folder.fill" : "doc.text")
                                    .foregroundStyle(entry.isDirectory ? Color.accentColor : Color.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(.subheadline)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(entry.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if entry.isDirectory {
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            } else if isBusy {
                ProgressView("Loading filesâ€¦")
            }
        }
        #if os(iOS)
        .listStyle(.plain)
        #endif
    }

    private var diffTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let diff = diffResponse {
                    if !diff.isGitRepo {
                        ContentUnavailableView(
                            "Not a Git Repository",
                            systemImage: "arrow.triangle.branch",
                            description: Text("Initialize Git in this project folder to inspect live diffs.")
                        )
                        .padding(.top, 40)
                    } else {
                        HStack(spacing: 10) {
                            if let branch = diff.branch {
                                Label(branch, systemImage: "arrow.triangle.branch")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.quaternary)
                                    .clipShape(Capsule())
                            }
                            Text("+\(diff.totalAdded)")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.green)
                            Text("-\(diff.totalRemoved)")
                                .font(.caption.monospaced().bold())
                                .foregroundStyle(.red)
                            Spacer()
                        }

                        if diff.files.isEmpty {
                            Text("Working tree clean â€” no uncommitted changes.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .padding(.top, 12)
                        } else {
                            ForEach(diff.files) { f in
                                HStack {
                                    Text(f.status)
                                        .font(.caption2.monospaced().bold())
                                        .frame(width: 24)
                                        .foregroundStyle(Color.accentColor)
                                    Text(f.path)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                    Spacer()
                                    Text("+\(f.added) -\(f.removed)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if !diff.rawDiff.isEmpty {
                                ScrollView(.horizontal, showsIndicators: true) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        ForEach(Array(diff.rawDiff.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                                            Text(line.isEmpty ? " " : line)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(diffColor(for: line))
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                    }
                                    .padding(10)
                                }
                                .background(Color.black.opacity(0.06))
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                        }
                    }
                } else if isBusy {
                    ProgressView("Checking git diffâ€¦")
                        .frame(maxWidth: .infinity)
                        .padding(.top, 40)
                }
            }
            .padding(12)
        }
    }

    private var terminalTab: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    quickCmdChip("git status")
                    quickCmdChip("git log -n 5 --oneline")
                    quickCmdChip("ls")
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
            }

            HStack(spacing: 8) {
                TextField("Run command in projectâ€¦", text: $commandText)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    #endif
                    .font(.caption.monospaced())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(.quaternary.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .onSubmit {
                        Task { await runCommand(commandText) }
                    }

                Button {
                    Task { await runCommand(commandText) }
                } label: {
                    if isBusy {
                        ProgressView()
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "play.fill")
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isBusy || commandText.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(commandResults) { result in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text("$ \(result.command)")
                                    .font(.caption.monospaced().bold())
                                    .lineLimit(2)
                                Spacer()
                                Text("exit \(result.exitCode)")
                                    .font(.caption2.monospaced().bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(result.exitCode == 0 ? Color.green.opacity(0.2) : Color.red.opacity(0.2))
                                    .foregroundStyle(result.exitCode == 0 ? .green : .red)
                                    .clipShape(Capsule())
                            }
                            if !result.stdout.isEmpty {
                                Text(result.stdout)
                                    .font(.caption2.monospaced())
                                    .textSelection(.enabled)
                            }
                            if !result.stderr.isEmpty {
                                Text(result.stderr)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.red)
                                    .textSelection(.enabled)
                            }
                            Text("\(result.durationMs) ms")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.06))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                }
                .padding(12)
            }
        }
    }

    private func quickCmdChip(_ cmd: String) -> some View {
        Button {
            commandText = cmd
            Task { await runCommand(cmd) }
        } label: {
            Text(cmd)
                .font(.caption2.monospaced())
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.quaternary)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
    }

    private func diffColor(for line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red }
        if line.hasPrefix("@@") { return .cyan }
        if line.hasPrefix("diff ") || line.hasPrefix("index ") { return .secondary }
        return .primary
    }

    private func reloadActiveTab() async {
        guard activeProjectId != nil else { return }
        switch activeTab {
        case .files: await loadFiles()
        case .diff: await loadDiff()
        case .terminal: break
        }
    }

    private func loadFiles() async {
        guard let projectId = activeProjectId, let client = viewModel.currentClient else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            dirResponse = try await client.listProjectFiles(projectId: projectId, path: currentPath)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func openFile(_ relPath: String) async {
        guard let projectId = activeProjectId, let client = viewModel.currentClient else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            filePreview = try await client.readProjectFile(projectId: projectId, path: relPath)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func loadDiff() async {
        guard let projectId = activeProjectId, let client = viewModel.currentClient else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            diffResponse = try await client.getProjectDiff(projectId: projectId)
        } catch {
            errorText = error.localizedDescription
        }
    }

    private func runCommand(_ cmd: String) async {
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let projectId = activeProjectId, let client = viewModel.currentClient else { return }
        isBusy = true
        errorText = nil
        defer { isBusy = false }
        do {
            let result = try await client.execProjectCommand(projectId: projectId, command: trimmed)
            commandResults.insert(result, at: 0)
            commandText = ""
        } catch {
            errorText = error.localizedDescription
        }
    }
}

private struct IdentifiedFilePreview: Identifiable {
    var id: String { preview.relativePath }
    let preview: AGWorkspaceFilePreview
}

private struct FilePreviewSheet: View {
    let preview: AGWorkspaceFilePreview
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if preview.isBinary {
                    ContentUnavailableView(
                        "Binary File",
                        systemImage: "doc.zipper",
                        description: Text("Preview unavailable (\(preview.sizeBytes) bytes).")
                    )
                } else {
                    ScrollView([.vertical, .horizontal]) {
                        Text(preview.content)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .padding(14)
                    }
                }
            }
            .navigationTitle(preview.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if !preview.isBinary {
                        Button {
                            platformCopyToPasteboard(preview.content)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
