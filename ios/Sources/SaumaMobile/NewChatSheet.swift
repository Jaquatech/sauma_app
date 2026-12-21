import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SaumaCore

struct NewChatSheet: View {
    @Bindable var viewModel: AppViewModel
    let preselectedProjectId: String?
    let onCreated: (AGConversation) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var selectedProjectId: String?
    @State private var selectedAgentId: String = "antigravity-desktop"
    @State private var selectedModel: AGModelOption = .defaultModel
    @State private var title = ""
    @State private var prompt = ""
    @State private var attachments: [PendingAttachment] = []
    @State private var isCreating = false
    @State private var errorMessage: String?

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showCamera = false
    @State private var showVoiceRecorder = false
    @State private var showModelMenu = false

    init(
        viewModel: AppViewModel,
        preselectedProjectId: String?,
        onCreated: @escaping (AGConversation) -> Void
    ) {
        self.viewModel = viewModel
        self.preselectedProjectId = preselectedProjectId
        self.onCreated = onCreated
        _selectedProjectId = State(initialValue: preselectedProjectId)
        _selectedAgentId = State(initialValue: viewModel.selectedAgentId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Agent, Project & Model") {
                    Picker("Agent", selection: $selectedAgentId) {
                        if viewModel.agents.isEmpty {
                            Text("Antigravity").tag("antigravity-desktop")
                            Text("Claude Code").tag("claude-code")
                            Text("Codex").tag("codex")
                            Text("Gemini CLI").tag("gemini-cli")
                            Text("OpenCode").tag("opencode")
                        } else {
                            ForEach(viewModel.agents) { agent in
                                Text(agent.name).tag(agent.id)
                            }
                        }
                    }

                    Picker("Project", selection: $selectedProjectId) {
                        Text("Default / No Project").tag(String?.none)
                        ForEach(viewModel.projects) { project in
                            Text(project.name).tag(String?.some(project.id))
                        }
                    }

                    Button {
                        showModelMenu = true
                    } label: {
                        HStack {
                            Text("Model & Effort")
                                .foregroundStyle(.primary)
                            Spacer()
                            Text("\(selectedModel.shortName) • \(viewModel.selectedEffort.displayName)")
                                .foregroundStyle(.secondary)
                        }
                    }

                    TextField("Optional Chat Title", text: $title)
                }

                Section("Initial Prompt") {
                    TextEditor(text: $prompt)
                        .frame(minHeight: 120)
                }

                Section("Attachments") {
                    HStack(spacing: 12) {
                        PhotosPicker(
                            selection: $selectedPhotoItems,
                            maxSelectionCount: 8,
                            matching: .any(of: [.images, .videos])
                        ) {
                            Label("Photos", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.bordered)

                        #if os(iOS)
                        Button {
                            showCamera = true
                        } label: {
                            Label("Camera", systemImage: "camera")
                        }
                        .buttonStyle(.bordered)
                        #endif

                        Button {
                            showVoiceRecorder = true
                        } label: {
                            Label("Voice", systemImage: "mic")
                        }
                        .buttonStyle(.bordered)

                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Files", systemImage: "paperclip")
                        }
                        .buttonStyle(.bordered)
                    }

                    if !attachments.isEmpty {
                        ForEach(attachments) { item in
                            HStack {
                                Image(systemName: item.isImage ? "photo" : "doc")
                                    .foregroundStyle(.secondary)
                                VStack(alignment: .leading) {
                                    Text(item.filename)
                                        .font(.subheadline)
                                        .lineLimit(1)
                                    Text(item.formattedSize)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    attachments.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("New Chat")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await create() }
                    } label: {
                        if isCreating {
                            ProgressView()
                        } else {
                            Text("Create").fontWeight(.semibold)
                        }
                    }
                    .disabled(isCreating || (prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && attachments.isEmpty))
                }
            }
            .onChange(of: selectedPhotoItems) { _, items in
                Task { await loadPhotos(items) }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: [.data, .content, .item],
                allowsMultipleSelection: true
            ) { result in
                if case .success(let urls) = result {
                    for url in urls {
                        let accessed = url.startAccessingSecurityScopedResource()
                        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
                        if let data = try? Data(contentsOf: url) {
                            let mime = UTType(filenameExtension: url.pathExtension)?.preferredMIMEType
                                ?? "application/octet-stream"
                            attachments.append(
                                PendingAttachment(filename: url.lastPathComponent, mimeType: mime, data: data)
                            )
                        }
                    }
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showCamera) {
                CameraPickerView { captured in
                    attachments.append(captured)
                }
            }
            #endif
            .sheet(isPresented: $showVoiceRecorder) {
                VoiceNoteRecorderSheet { recorded in
                    attachments.append(recorded)
                }
            }
            .sheet(isPresented: $showModelMenu) {
                TouchModelMenuSheet(
                    selectedModel: $selectedModel,
                    selectedEffort: $viewModel.selectedEffort
                )
                .presentationDetents([.medium, .large])
            }
        }
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
                let ext = isVideo ? "mp4" : "jpg"
                let mime = isVideo ? "video/mp4" : "image/jpeg"
                let filename = "media-\(UUID().uuidString.prefix(8)).\(ext)"
                attachments.append(PendingAttachment(filename: filename, mimeType: mime, data: data))
            }
        }
        selectedPhotoItems = []
    }

    private func create() async {
        isCreating = true
        errorMessage = nil
        defer { isCreating = false }
        do {
            let conv = try await viewModel.createNewChat(
                projectId: selectedProjectId,
                agentId: selectedAgentId,
                title: title,
                model: selectedModel,
                prompt: prompt,
                attachments: attachments
            )
            onCreated(conv)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
