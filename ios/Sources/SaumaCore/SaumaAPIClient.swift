import Foundation

public enum BridgeAPIError: LocalizedError, Sendable {
    case invalidURL(String)
    case httpError(statusCode: Int, message: String)
    case unauthorized
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid server URL: \(url)"
        case .httpError(let code, let message):
            return "Server error (\(code)): \(message)"
        case .unauthorized:
            return "Unauthorized — check your pairing token."
        case .decodingError(let detail):
            return "Failed to decode server response: \(detail)"
        }
    }
}

private struct ErrorEnvelope: Decodable {
    let error: String?
}

private struct ProjectsResponse: Decodable {
    let projects: [AGProject]
}

private struct AgentsResponse: Decodable {
    let agents: [AGAgentInfo]
    let defaultAgentId: String?
}

private struct ConversationsResponse: Decodable {
    let conversations: [AGConversation]
    let nextPageToken: String?
}

private struct SingleConversationResponse: Decodable {
    let conversation: AGConversation
}

private struct InstancesResponse: Decodable {
    let instances: [AGLSInstance]
}

private struct SingleInstanceResponse: Decodable {
    let instance: AGLSInstance
}

private struct AttachmentResponse: Decodable {
    let attachment: AGAttachment
}

private struct OKResponse: Decodable {
    let ok: Bool
}

private struct PairExchangeResponse: Decodable {
    let ok: Bool
    let machineName: String
    let authToken: String
    let serverFingerprint: String?
    let port: Int?
}

public actor SaumaAPIClient {
    public let baseURL: String
    public let authToken: String
    private let session: URLSession
    private let decoder: JSONDecoder

    public init(baseURL: String, authToken: String, session: URLSession = .shared) {
        self.baseURL = MachineProfile.normalizeBaseURL(baseURL)
        self.authToken = authToken
        self.session = session
        self.decoder = JSONDecoder()
    }

    /// Quick reachability check for one address, using the unauthenticated ping endpoint.
    public static func isReachable(baseURL: String, timeout: TimeInterval = 3, session: URLSession = .shared) async -> Bool {
        guard let url = URL(string: MachineProfile.normalizeBaseURL(baseURL) + "/api/ping") else { return false }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeout
        do {
            let (_, response) = try await session.data(for: req)
            guard let http = response as? HTTPURLResponse else { return false }
            return (200...299).contains(http.statusCode)
        } catch {
            return false
        }
    }

    public static func exchangePairingCode(
        ticket: QRPairingTicket,
        deviceName: String = "Sauma iPhone",
        session: URLSession = .shared
    ) async throws -> MachineProfile {
        // Try the primary host, then each fallback. A reply from the bridge (even an error such as
        // a wrong code) is final; only network-level failures move on to the next host.
        var firstError: Error?
        for host in [ticket.host] + ticket.alternateHosts {
            let candidate = QRPairingTicket(
                host: host,
                port: ticket.port,
                code: ticket.code,
                fingerprint: ticket.fingerprint,
                name: ticket.name,
                useTLS: ticket.useTLS
            )
            do {
                let paired = try await exchangeOnce(ticket: candidate, deviceName: deviceName, session: session)
                return withRoutes(paired, ticket: ticket)
            } catch let err as BridgeAPIError {
                throw err
            } catch {
                if firstError == nil { firstError = error }
            }
        }
        throw firstError ?? BridgeAPIError.invalidURL(ticket.baseURL)
    }

    /// Keeps the LAN address as the base URL and records the Tailscale address for away-from-home use.
    private static func withRoutes(_ profile: MachineProfile, ticket: QRPairingTicket) -> MachineProfile {
        let scheme = ticket.useTLS ? "https" : "http"
        func isTailnet(_ host: String) -> Bool {
            host.hasSuffix(".ts.net") || host.hasPrefix("100.")
        }
        let tailnetHost = ([ticket.host] + ticket.alternateHosts).first(where: isTailnet)
        var routed = profile
        routed.baseURL = MachineProfile.normalizeBaseURL(ticket.baseURL)
        routed.tailscaleURL = tailnetHost.map { "\(scheme)://\($0):\(ticket.port)" }
        return routed
    }

    private static func exchangeOnce(
        ticket: QRPairingTicket,
        deviceName: String,
        session: URLSession
    ) async throws -> MachineProfile {
        let baseURL = MachineProfile.normalizeBaseURL(ticket.baseURL)
        guard let url = URL(string: "\(baseURL)/api/pair/exchange") else {
            throw BridgeAPIError.invalidURL("\(baseURL)/api/pair/exchange")
        }
        struct Payload: Encodable {
            let code: String
            let expectedFp: String?
            let deviceName: String
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(
            Payload(code: ticket.code, expectedFp: ticket.fingerprint, deviceName: deviceName)
        )
        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            let msg = (try? JSONDecoder().decode(ErrorEnvelope.self, from: data))?.error
                ?? String(decoding: data, as: UTF8.self)
            throw BridgeAPIError.httpError(statusCode: http.statusCode, message: msg)
        }
        let res = try JSONDecoder().decode(PairExchangeResponse.self, from: data)
        return MachineProfile(
            name: res.machineName.isEmpty ? ticket.name : res.machineName,
            baseURL: baseURL,
            authToken: res.authToken,
            serverFingerprint: res.serverFingerprint ?? ticket.fingerprint,
            lastConnectedAt: Date()
        )
    }

    public func ping() async throws -> ServerPing {
        let req = try makeRequest(path: "/api/ping", method: "GET", authenticated: false)
        return try await perform(req, as: ServerPing.self)
    }

    public func getStatus() async throws -> ServerStatus {
        let req = try makeRequest(path: "/api/status", method: "GET")
        return try await perform(req, as: ServerStatus.self)
    }

    public func listAgents() async throws -> ([AGAgentInfo], String?) {
        let req = try makeRequest(path: "/api/agents", method: "GET")
        let res = try await perform(req, as: AgentsResponse.self)
        return (res.agents, res.defaultAgentId)
    }

    public func getDiagnostics() async throws -> AGDiagnosticsResponse {
        let req = try makeRequest(path: "/api/diagnostics", method: "GET")
        return try await perform(req, as: AGDiagnosticsResponse.self)
    }

    public func listInstances() async throws -> [AGLSInstance] {
        let req = try makeRequest(path: "/api/instances", method: "GET")
        let res = try await perform(req, as: InstancesResponse.self)
        return res.instances
    }

    public func selectInstance(httpPort: Int? = nil, address: String? = nil) async throws -> AGLSInstance {
        struct Payload: Encodable {
            let httpPort: Int?
            let address: String?
        }
        let req = try makeJSONRequest(
            path: "/api/instances/select",
            method: "POST",
            body: Payload(httpPort: httpPort, address: address)
        )
        let res = try await perform(req, as: SingleInstanceResponse.self)
        return res.instance
    }

    public func getHostSettings() async throws -> AGHostSettingsSnapshot {
        let req = try makeRequest(path: "/api/host-settings", method: "GET")
        return try await perform(req, as: AGHostSettingsSnapshot.self)
    }

    public func listProjectFiles(
        projectId: String,
        path: String = "",
        folderIndex: Int = 0
    ) async throws -> AGWorkspaceDirectoryResponse {
        let safeID = projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectId
        let query = [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "folderIndex", value: String(folderIndex)),
        ]
        let req = try makeRequest(path: "/api/projects/\(safeID)/files", method: "GET", queryItems: query)
        return try await perform(req, as: AGWorkspaceDirectoryResponse.self)
    }

    public func readProjectFile(
        projectId: String,
        path: String,
        folderIndex: Int = 0
    ) async throws -> AGWorkspaceFilePreview {
        let safeID = projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectId
        let query = [
            URLQueryItem(name: "path", value: path),
            URLQueryItem(name: "folderIndex", value: String(folderIndex)),
        ]
        let req = try makeRequest(path: "/api/projects/\(safeID)/file", method: "GET", queryItems: query)
        return try await perform(req, as: AGWorkspaceFilePreview.self)
    }

    public func getProjectDiff(
        projectId: String,
        folderIndex: Int = 0
    ) async throws -> AGGitDiffResponse {
        let safeID = projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectId
        let query = [URLQueryItem(name: "folderIndex", value: String(folderIndex))]
        let req = try makeRequest(path: "/api/projects/\(safeID)/diff", method: "GET", queryItems: query)
        return try await perform(req, as: AGGitDiffResponse.self)
    }

    public func execProjectCommand(
        projectId: String,
        command: String,
        folderIndex: Int = 0,
        timeoutMs: Int = 30000
    ) async throws -> AGCommandExecutionResult {
        struct Payload: Encodable {
            let command: String
            let folderIndex: Int
            let timeoutMs: Int
        }
        let safeID = projectId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? projectId
        let req = try makeJSONRequest(
            path: "/api/projects/\(safeID)/exec",
            method: "POST",
            body: Payload(command: command, folderIndex: folderIndex, timeoutMs: timeoutMs)
        )
        return try await perform(req, as: AGCommandExecutionResult.self)
    }

    public func listProjects(includeSidecars: Bool = false) async throws -> [AGProject] {
        let query = includeSidecars ? [URLQueryItem(name: "includeSidecars", value: "true")] : []
        let req = try makeRequest(path: "/api/projects", method: "GET", queryItems: query)
        let res = try await perform(req, as: ProjectsResponse.self)
        return res.projects
    }

    public func listConversations(
        projectId: String? = nil,
        includeArchived: Bool = false,
        pageSize: Int = 50,
        pageToken: String? = nil
    ) async throws -> ([AGConversation], String?) {
        var items = [
            URLQueryItem(name: "pageSize", value: String(pageSize)),
            URLQueryItem(name: "includeArchived", value: includeArchived ? "true" : "false"),
        ]
        if let projectId, !projectId.isEmpty {
            items.append(URLQueryItem(name: "projectId", value: projectId))
        }
        if let pageToken, !pageToken.isEmpty {
            items.append(URLQueryItem(name: "pageToken", value: pageToken))
        }
        let req = try makeRequest(path: "/api/conversations", method: "GET", queryItems: items)
        let res = try await perform(req, as: ConversationsResponse.self)
        return (res.conversations, res.nextPageToken)
    }

    public func createConversation(
        projectId: String?,
        agentId: String? = nil,
        title: String?,
        model: String?,
        prompt: String?,
        attachmentIds: [String] = []
    ) async throws -> AGConversation {
        struct Payload: Encodable {
            let projectId: String?
            let agentId: String?
            let title: String?
            let model: String?
            let prompt: String?
            let attachmentIds: [String]
        }
        let req = try makeJSONRequest(
            path: "/api/conversations",
            method: "POST",
            body: Payload(
                projectId: projectId?.isEmpty == false ? projectId : nil,
                agentId: agentId?.isEmpty == false ? agentId : nil,
                title: title?.isEmpty == false ? title : nil,
                model: (model != nil && model != "default") ? model : nil,
                prompt: prompt?.isEmpty == false ? prompt : nil,
                attachmentIds: attachmentIds
            )
        )
        let res = try await perform(req, as: SingleConversationResponse.self)
        return res.conversation
    }

    public func getConversationDetail(id: String) async throws -> ConversationSnapshot {
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/conversations/\(safeID)", method: "GET")
        return try await perform(req, as: ConversationSnapshot.self)
    }

    public func getSyncEvents(conversationId: String, afterSeq: Int = 0) async throws -> SyncEventsResponse {
        let safeID = conversationId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? conversationId
        let req = try makeRequest(
            path: "/api/conversations/\(safeID)/events",
            method: "GET",
            queryItems: [URLQueryItem(name: "afterSeq", value: String(afterSeq))]
        )
        return try await perform(req, as: SyncEventsResponse.self)
    }

    public func updateConversation(
        id: String,
        title: String? = nil,
        pinned: Bool? = nil,
        starred: Bool? = nil,
        archived: Bool? = nil
    ) async throws -> AGConversation {
        struct Payload: Encodable {
            let title: String?
            let pinned: Bool?
            let starred: Bool?
            let archived: Bool?
        }
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeJSONRequest(
            path: "/api/conversations/\(safeID)",
            method: "PATCH",
            body: Payload(title: title, pinned: pinned, starred: starred, archived: archived)
        )
        let res = try await perform(req, as: SingleConversationResponse.self)
        return res.conversation
    }

    public func deleteConversation(id: String) async throws {
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/conversations/\(safeID)", method: "DELETE")
        _ = try await perform(req, as: OKResponse.self)
    }

    public func cancelConversation(id: String) async throws -> CancelConversationResponse {
        struct EmptyPayload: Encodable {}
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeJSONRequest(
            path: "/api/conversations/\(safeID)/cancel",
            method: "POST",
            body: EmptyPayload()
        )
        return try await perform(req, as: CancelConversationResponse.self)
    }

    public func sendMessage(
        conversationId: String,
        prompt: String,
        model: String? = nil,
        attachmentIds: [String] = []
    ) async throws {
        struct Payload: Encodable {
            let prompt: String
            let model: String?
            let attachmentIds: [String]
        }
        let safeID = conversationId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? conversationId
        let req = try makeJSONRequest(
            path: "/api/conversations/\(safeID)/messages",
            method: "POST",
            body: Payload(
                prompt: prompt,
                model: (model != nil && model != "default") ? model : nil,
                attachmentIds: attachmentIds
            )
        )
        _ = try await perform(req, as: OKResponse.self)
    }

    public func uploadAttachment(
        filename: String,
        mimeType: String,
        data: Data,
        conversationId: String? = nil
    ) async throws -> AGAttachment {
        var req = try makeRequest(path: "/api/attachments/raw", method: "POST")
        req.setValue(mimeType, forHTTPHeaderField: "Content-Type")
        let encodedName = filename.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? filename
        req.setValue(encodedName, forHTTPHeaderField: "X-Filename")
        if let conversationId, !conversationId.isEmpty {
            req.setValue(conversationId, forHTTPHeaderField: "X-Conversation-Id")
        }
        req.httpBody = data
        req.timeoutInterval = 120
        let res = try await perform(req, as: AttachmentResponse.self)
        return res.attachment
    }

    public func downloadAttachmentData(id: String) async throws -> Data {
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/attachments/\(safeID)", method: "GET")
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
        return data
    }

    public func downloadArtifactText(conversationId: String, name: String) async throws -> String {
        let safeID = conversationId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? conversationId
        let safeName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        let req = try makeRequest(path: "/api/conversations/\(safeID)/artifacts/\(safeName)", method: "GET")
        let (data, response) = try await session.data(for: req)
        try validate(response: response, data: data)
        return String(decoding: data, as: UTF8.self)
    }

    public nonisolated func attachmentURL(id: String) -> URL? {
        guard var comps = URLComponents(string: "\(baseURL)/api/attachments/\(id)") else { return nil }
        comps.queryItems = [URLQueryItem(name: "token", value: authToken)]
        return comps.url
    }

    public nonisolated func artifactURL(conversationId: String, name: String) -> URL? {
        let safeName = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
        guard var comps = URLComponents(string: "\(baseURL)/api/conversations/\(conversationId)/artifacts/\(safeName)") else {
            return nil
        }
        comps.queryItems = [URLQueryItem(name: "token", value: authToken)]
        return comps.url
    }

    /// Streams live ConversationSnapshot events via Server-Sent Events (SSE) with monotonic `afterSeq` tracking.
    public nonisolated func streamConversation(
        id: String,
        initialSeq: Int = 0
    ) -> AsyncThrowingStream<ConversationSnapshot, Error> {
        let baseURL = self.baseURL
        let authToken = self.authToken
        let safeID = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id

        return AsyncThrowingStream { continuation in
            let task = Task {
                var retryDelayNanos: UInt64 = 1_000_000_000
                var lastSeq = initialSeq
                let localDecoder = JSONDecoder()

                while !Task.isCancelled {
                    guard let url = URL(string: "\(baseURL)/api/conversations/\(safeID)/stream?afterSeq=\(lastSeq)") else {
                        continuation.finish(throwing: BridgeAPIError.invalidURL(baseURL))
                        return
                    }
                    var req = URLRequest(url: url)
                    req.httpMethod = "GET"
                    req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
                    req.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    req.timeoutInterval = 3600

                    do {
                        let (bytes, response) = try await URLSession.shared.bytes(for: req)
                        if let http = response as? HTTPURLResponse {
                            if http.statusCode == 401 {
                                continuation.finish(throwing: BridgeAPIError.unauthorized)
                                return
                            }
                            if !(200...299).contains(http.statusCode) {
                                throw BridgeAPIError.httpError(
                                    statusCode: http.statusCode,
                                    message: "SSE stream rejected"
                                )
                            }
                        }

                        retryDelayNanos = 1_000_000_000
                        var currentEvent = ""
                        var dataBuffer: [String] = []
                        var lineBytes: [UInt8] = []

                        for try await byte in bytes {
                            if Task.isCancelled { break }
                            if byte == 0x0A { // '\n'
                                if lineBytes.last == 0x0D { lineBytes.removeLast() }
                                let line = String(decoding: lineBytes, as: UTF8.self)
                                lineBytes.removeAll(keepingCapacity: true)

                                if line.isEmpty {
                                    if currentEvent == "snapshot", !dataBuffer.isEmpty {
                                        let payload = dataBuffer.joined(separator: "\n")
                                        if let data = payload.data(using: .utf8),
                                           let snapshot = try? localDecoder.decode(ConversationSnapshot.self, from: data) {
                                            if let s = snapshot.seq, s > lastSeq {
                                                lastSeq = s
                                            }
                                            continuation.yield(snapshot)
                                        }
                                    }
                                    currentEvent = ""
                                    dataBuffer.removeAll(keepingCapacity: true)
                                } else if line.hasPrefix("event:") {
                                    currentEvent = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                                } else if line.hasPrefix("data:") {
                                    let part = String(line.dropFirst(5))
                                    dataBuffer.append(part.hasPrefix(" ") ? String(part.dropFirst()) : part)
                                }
                            } else {
                                lineBytes.append(byte)
                            }
                        }
                    } catch {
                        if Task.isCancelled { break }
                    }

                    try? await Task.sleep(nanoseconds: retryDelayNanos)
                    retryDelayNanos = min(retryDelayNanos * 2, 10_000_000_000)
                }

                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func makeRequest(
        path: String,
        method: String,
        queryItems: [URLQueryItem] = [],
        authenticated: Bool = true
    ) throws -> URLRequest {
        guard var components = URLComponents(string: baseURL + path) else {
            throw BridgeAPIError.invalidURL(baseURL + path)
        }
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }
        guard let url = components.url else {
            throw BridgeAPIError.invalidURL(baseURL + path)
        }
        var req = URLRequest(url: url)
        req.httpMethod = method
        // Conversations can wait on a running agent, so they get more time than other calls.
        let isConversation = path.hasPrefix("/api/conversations")
        req.timeoutInterval = isConversation ? 90 : 30
        if authenticated && !authToken.isEmpty {
            req.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private func makeJSONRequest<T: Encodable>(path: String, method: String, body: T) throws -> URLRequest {
        var req = try makeRequest(path: path, method: method)
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(body)
        return req
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        if http.statusCode == 401 {
            throw BridgeAPIError.unauthorized
        }
        if !(200...299).contains(http.statusCode) {
            let serverMsg = (try? decoder.decode(ErrorEnvelope.self, from: data))?.error
                ?? String(decoding: data, as: UTF8.self)
            throw BridgeAPIError.httpError(statusCode: http.statusCode, message: serverMsg)
        }
    }

    private func perform<T: Decodable>(_ request: URLRequest, as type: T.Type) async throws -> T {
        let (data, response) = try await session.data(for: request)
        try validate(response: response, data: data)
        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw BridgeAPIError.decodingError(error.localizedDescription)
        }
    }
}

public typealias AntigravityAPIClient = SaumaAPIClient
