import SwiftUI
import PhotosUI
import UniformTypeIdentifiers
import SilmuCore

struct ChatDetailView: View {
    @Bindable var viewModel: AppViewModel
    let conversationId: String
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showFileImporter = false
    @State private var showCamera = false
    @State private var showVoiceRecorder = false
    @State private var showModelMenu = false
    @State private var selectedArtifact: AGArtifact?
    @State private var showRenameAlert = false
    @State private var renameText = ""

    private var snapshot: ConversationSnapshot? {
        viewModel.activeSnapshot?.conversation.id == conversationId ? viewModel.activeSnapshot : nil
    }

    private var conversation: AGConversation? {
        snapshot?.conversation ?? viewModel.conversations.first(where: { $0.id == conversationId })
    }

    var body: some View {
        VStack(spacing: 0) {
            if let artifacts = snapshot?.artifacts, !artifacts.isEmpty {
                artifactsStrip(artifacts)
                Divider()
            }

            if conversation?.isRunning == true {
                runningBanner
            }

            messageTimeline

            Divider()
            if conversation?.isRunning != true, let msgs = snapshot?.messages, !msgs.isEmpty {
                quickSteeringStrip
            }
            composerBar
        }
        .background(ClaudeTheme.canvas(colorScheme))
        .navigationTitle(conversation?.displayTitle ?? "Chat")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    if let conv = conversation {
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
                    }
                    Divider()
                    Button {
                        viewModel.openConversation(conversationId)
                    } label: {
                        Label("Reload", systemImage: "arrow.clockwise")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
        .alert("Rename Chat", isPresented: $showRenameAlert) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let conv = conversation {
                    Task { await viewModel.renameConversation(conv, newTitle: renameText) }
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(item: $selectedArtifact) { artifact in
            ArtifactViewerSheet(
                conversationId: conversationId,
                artifact: artifact,
                apiClient: viewModel.currentClient
            )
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
                        viewModel.addPendingAttachment(
                            filename: url.lastPathComponent,
                            mimeType: mime,
                            data: data
                        )
                    }
                }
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
        .sheet(isPresented: $showVoiceRecorder) {
            VoiceNoteRecorderSheet { recorded in
                viewModel.addPendingAttachment(
                    filename: recorded.filename,
                    mimeType: recorded.mimeType,
                    data: recorded.data
                )
            }
        }
        .sheet(isPresented: $showModelMenu) {
            TouchModelMenuSheet(
                selectedModel: $viewModel.selectedModel,
                selectedEffort: $viewModel.selectedEffort
            )
            .presentationDetents([.medium, .large])
        }
        .onAppear {
            if viewModel.selectedConversationId != conversationId {
                viewModel.openConversation(conversationId)
            }
        }
    }

    private var runningBanner: some View {
        HStack(spacing: 8) {
            ProgressView()
                .scaleEffect(0.8)
            Text("Agent is working on your machine…")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(ClaudeTheme.accent.opacity(0.10))
    }

    private var messageTimeline: some View {
        let messages = snapshot?.messages ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if viewModel.isLoadingDetail && snapshot == nil {
                        ProgressView("Loading chat…")
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    } else if !messages.isEmpty {
                        ForEach(messages) { message in
                            MessageRowView(
                                message: message,
                                apiClient: viewModel.currentClient,
                                useSerifResponses: viewModel.useSerifResponses
                            )
                            .id(message.id)
                        }
                    } else {
                        ContentUnavailableView(
                            "No Messages Yet",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("Send a prompt or attach a file below to start.")
                        )
                        .padding(.top, 40)
                    }
                }
                .padding(14)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: messages.count) { _, _ in
                if let lastID = messages.last?.id {
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo(lastID, anchor: .bottom)
                    }
                }
            }
        }
    }

    private func artifactsStrip(_ artifacts: [AGArtifact]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(artifacts) { artifact in
                    Button {
                        selectedArtifact = artifact
                    } label: {
                        Label(
                            artifact.name,
                            systemImage: artifact.isImage ? "photo" : "doc.text"
                        )
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.quaternary)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }

    private var quickSteeringStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                steeringChip("Proceed with plan")
                steeringChip("Summarize changes")
                steeringChip("/compact")
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
        }
    }

    private func steeringChip(_ text: String) -> some View {
        Button {
            viewModel.draftPrompt = text
        } label: {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(ClaudeTheme.surface(colorScheme))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !viewModel.pendingAttachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(viewModel.pendingAttachments) { item in
                            HStack(spacing: 6) {
                                Image(systemName: item.isImage ? "photo" : (item.isAudio ? "waveform" : "doc"))
                                    .font(.caption)
                                Text(item.filename)
                                    .font(.caption)
                                    .lineLimit(1)
                                Button {
                                    viewModel.removePendingAttachment(item.id)
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(ClaudeTheme.userBubble(colorScheme))
                            .clipShape(Capsule())
                        }
                    }
                }
            }

            TextField("Reply to \(viewModel.agentDisplayName(for: conversation?.agentId))…", text: $viewModel.draftPrompt, axis: .vertical)
                .lineLimit(1...6)
                .font(.body)

            HStack(spacing: 8) {
                Menu {
                    PhotosPicker(
                        selection: $selectedPhotoItems,
                        maxSelectionCount: 8,
                        matching: .any(of: [.images, .videos])
                    ) {
                        Label("Photo Library", systemImage: "photo.on.rectangle")
                    }
                    #if os(iOS)
                    Button {
                        showCamera = true
                    } label: {
                        Label("Take Photo", systemImage: "camera")
                    }
                    #endif
                    Button {
                        showVoiceRecorder = true
                    } label: {
                        Label("Voice Note (16 kHz)", systemImage: "mic")
                    }
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Attach File", systemImage: "doc.badge.plus")
                    }
                } label: {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                        .background(ClaudeTheme.userBubble(colorScheme))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)

                Button {
                    showModelMenu = true
                } label: {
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

                Button {
                    showVoiceRecorder = true
                } label: {
                    Image(systemName: "mic")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)

                Button {
                    Task { await viewModel.sendCurrentMessage() }
                } label: {
                    if viewModel.isSendingMessage {
                        ProgressView()
                            .frame(width: 30, height: 30)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 30, height: 30)
                            .background(canSend ? ClaudeTheme.accent : Color.secondary.opacity(0.35))
                            .clipShape(Circle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(!canSend || viewModel.isSendingMessage)
            }
        }
        .padding(12)
        .background(ClaudeTheme.surface(colorScheme))
        .clipShape(RoundedRectangle(cornerRadius: 22))
        .overlay(
            RoundedRectangle(cornerRadius: 22)
                .stroke(ClaudeTheme.hairline(colorScheme), lineWidth: 1)
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private var canSend: Bool {
        !viewModel.draftPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !viewModel.pendingAttachments.isEmpty
    }

    private func loadPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let isVideo = item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) })
                let ext = isVideo ? "mp4" : "jpg"
                let mime = isVideo ? "video/mp4" : "image/jpeg"
                let filename = "media-\(UUID().uuidString.prefix(8)).\(ext)"
                viewModel.addPendingAttachment(filename: filename, mimeType: mime, data: data)
            }
        }
        selectedPhotoItems = []
    }
}

private struct MessageRowView: View {
    let message: AGMessage
    let apiClient: AntigravityAPIClient?
    let useSerifResponses: Bool
    @Environment(\.colorScheme) private var colorScheme
    @State private var showActivity = false

    var body: some View {
        HStack {
            if message.isUser { Spacer(minLength: 40) }
            VStack(alignment: message.isUser ? .trailing : .leading, spacing: 8) {
                if !message.attachments.isEmpty {
                    ForEach(message.attachments) { att in
                        attachmentCard(att)
                    }
                }

                if !message.isUser && (message.thinking != nil || !message.toolCalls.isEmpty) {
                    DisclosureGroup(
                        isExpanded: $showActivity,
                        content: {
                            VStack(alignment: .leading, spacing: 6) {
                                if let thinking = message.thinking, !thinking.isEmpty {
                                    Text(thinking)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                                ForEach(message.toolCalls) { call in
                                    HStack(spacing: 6) {
                                        Image(systemName: "wrench.and.screwdriver")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                        Text("\(call.name): \(call.summary)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                            }
                            .padding(.top, 4)
                        },
                        label: {
                            let label = message.toolCalls.isEmpty
                                ? "Thinking"
                                : "Activity (\(message.toolCalls.count) tools)"
                            Label(label, systemImage: "sparkles")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    )
                    .padding(10)
                    .background(.quaternary.opacity(0.45))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                }

                if !message.text.isEmpty {
                    if message.isUser {
                        Text(message.text)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(ClaudeTheme.userBubble(colorScheme))
                            .foregroundStyle(.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 18))
                            .textSelection(.enabled)
                    } else {
                        MarkdownContentView(text: message.text, useSerif: useSerifResponses)
                            .padding(.vertical, 4)
                    }
                }
            }
            if !message.isUser { Spacer(minLength: 20) }
        }
    }

    @ViewBuilder
    private func attachmentCard(_ att: AGAttachment) -> some View {
        if att.isImage, let url = apiClient?.attachmentURL(id: att.id) {
            AsyncImage(url: url) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: 220, maxHeight: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                case .failure:
                    fileBadge(att)
                default:
                    ProgressView()
                        .frame(width: 120, height: 80)
                }
            }
        } else {
            fileBadge(att)
        }
    }

    private func fileBadge(_ att: AGAttachment) -> some View {
        let icon = att.isImage ? "photo" : (att.isAudio ? "waveform" : "doc.fill")
        return HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(att.filename)
                    .font(.caption.bold())
                    .lineLimit(1)
                Text(att.formattedSize)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.quaternary)
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }
}

private struct MarkdownContentView: View {
    let text: String
    var useSerif: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(MarkdownBlocks.parse(text)) { segment in
                switch segment {
                case .prose(_, let prose):
                    if let attributed = try? AttributedString(
                        markdown: prose,
                        options: AttributedString.MarkdownParsingOptions(
                            interpretedSyntax: .inlineOnlyPreservingWhitespace
                        )
                    ) {
                        Text(attributed)
                            .font(ClaudeTheme.responseFont(serif: useSerif))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Text(prose)
                            .font(ClaudeTheme.responseFont(serif: useSerif))
                            .lineSpacing(4)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                case .code(_, let language, let code):
                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text(language ?? "code")
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                platformCopyToPasteboard(code)
                            } label: {
                                Label("Copy", systemImage: "doc.on.doc")
                                    .font(.caption2)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.08))

                        ScrollView(.horizontal, showsIndicators: true) {
                            Text(code)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(10)
                        }
                    }
                    .background(.quaternary.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
        }
    }
}

private struct ArtifactViewerSheet: View {
    let conversationId: String
    let artifact: AGArtifact
    let apiClient: AntigravityAPIClient?
    @Environment(\.dismiss) private var dismiss
    @State private var textContent: String?
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Group {
                if artifact.isImage, let url = apiClient?.artifactURL(conversationId: conversationId, name: artifact.name) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image):
                            ScrollView([.horizontal, .vertical]) {
                                image.resizable().scaledToFit().padding()
                            }
                        case .failure:
                            Text("Failed to load image artifact.")
                        default:
                            ProgressView()
                        }
                    }
                } else if let textContent {
                    ScrollView {
                        MarkdownContentView(text: textContent)
                            .padding()
                    }
                } else if let errorText {
                    Text(errorText).foregroundStyle(.red).padding()
                } else {
                    ProgressView("Loading \(artifact.name)…")
                }
            }
            .navigationTitle(artifact.name)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                guard !artifact.isImage, let client = apiClient else { return }
                do {
                    textContent = try await client.downloadArtifactText(
                        conversationId: conversationId,
                        name: artifact.name
                    )
                } catch {
                    errorText = error.localizedDescription
                }
            }
        }
    }
}
