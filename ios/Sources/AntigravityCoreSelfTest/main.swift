import Foundation
import AntigravityCore

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

@main
struct AntigravityCoreSelfTest {
    static func main() async {
        var passed = 0
        var failed = 0

        func run(_ name: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                print("PASS: \(name)")
                passed += 1
            } catch {
                print("FAIL: \(name) — \(error)")
                failed += 1
            }
        }

        await run("markdownBlocksSplitsProseAndCode") {
            let md = """
            Here is an example:

            ```swift
            let x = 42
            print(x)
            ```

            Done!
            """
            let segments = MarkdownBlocks.parse(md)
            try expect(segments.count == 3, "Expected 3 segments, got \(segments.count)")
            if case .prose(_, let p0) = segments[0] {
                try expect(p0.contains("Here is an example"), "Unexpected first prose")
            } else {
                throw TestFailure(description: "Expected prose first")
            }
            if case .code(_, let lang, let code) = segments[1] {
                try expect(lang == "swift", "Expected swift language")
                try expect(code.contains("let x = 42"), "Expected code body")
            } else {
                throw TestFailure(description: "Expected code second")
            }
            if case .prose(_, let p2) = segments[2] {
                try expect(p2 == "Done!", "Expected Done!")
            } else {
                throw TestFailure(description: "Expected prose third")
            }
        }

        await run("pairingParserHandlesURIAndJSON") {
            let uri = "antigravity://pair?url=http%3A%2F%2F100.64.1.2%3A8787&token=abc123&name=DEV-PC"
            let fromURI = PairingParser.parse(uri)
            try expect(fromURI?.name == "DEV-PC", "Expected DEV-PC from URI")
            try expect(fromURI?.baseURL == "http://100.64.1.2:8787", "Unexpected baseURL from URI")
            try expect(fromURI?.authToken == "abc123", "Unexpected token from URI")

            let json = """
            {"machineName":"DEV-PC","authToken":"tok999","lanUrls":[{"url":"http://192.0.2.10:8787","isTailscale":false},{"url":"http://100.88.1.1:8787","isTailscale":true}]}
            """
            let fromJSON = PairingParser.parse(json)
            try expect(fromJSON?.name == "DEV-PC", "Expected DEV-PC from JSON")
            try expect(fromJSON?.baseURL == "http://100.88.1.1:8787", "Expected Tailscale URL preferred")
            try expect(fromJSON?.authToken == "tok999", "Unexpected token from JSON")
        }

        await run("conversationDecodingMatchesLiveSchema") {
            let json = """
            {
              "id": "11111111-2222-3333-4444-555555555555",
              "metadata": { "projectId": "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee" },
              "annotations": { "title": "Antigravity iOS", "pinned": true },
              "state": { "summary": "Native iPhone app", "runState": "RUN_STATE_RUNNING", "updateTime": "2026-12-21T11:14:33.178559900Z" }
            }
            """
            let conv = try JSONDecoder().decode(AGConversation.self, from: Data(json.utf8))
            try expect(conv.displayTitle == "Antigravity iOS", "Unexpected title")
            try expect(conv.isPinned == true, "Expected pinned")
            try expect(conv.isRunning == true, "Expected running")
            try expect(conv.projectId == "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee", "Unexpected projectId")
        }

        await run("liveBridgeEndToEnd") {
            guard let url = ProcessInfo.processInfo.environment["AG_TEST_BRIDGE_URL"],
                  let token = ProcessInfo.processInfo.environment["AG_TEST_BRIDGE_TOKEN"],
                  !url.isEmpty, !token.isEmpty else {
                print("  (skipped: AG_TEST_BRIDGE_URL / AG_TEST_BRIDGE_TOKEN not set)")
                return
            }

            let client = AntigravityAPIClient(baseURL: url, authToken: token)

            let ping = try await client.ping()
            try expect(ping.ok == true, "ping.ok must be true")

            let status = try await client.getStatus()
            try expect(status.ok == true, "status.ok must be true")
            try expect(status.lsConnected == true, "status.lsConnected must be true")
            try expect(status.projectCount >= 1, "Expected >= 1 project")
            print("  Live status: \(status.machineName) LS v\(status.lsVersion ?? "?") (\(status.projectCount) projects)")

            let projects = try await client.listProjects()
            try expect(!projects.isEmpty, "Projects list should not be empty")

            let (convs, _) = try await client.listConversations(pageSize: 10)
            try expect(!convs.isEmpty, "Conversations list should not be empty")
            print("  Loaded \(projects.count) projects, \(convs.count) conversations")

            let payload = Data("Swift integration test attachment from kyoko".utf8)
            let att = try await client.uploadAttachment(
                filename: "kyoko-swift-test.txt",
                mimeType: "text/plain",
                data: payload,
                conversationId: convs[0].id
            )
            try expect(att.filename == "kyoko-swift-test.txt", "Unexpected attachment filename")
            let downloaded = try await client.downloadAttachmentData(id: att.id)
            try expect(downloaded == payload, "Downloaded attachment bytes mismatch")
            print("  Attachment upload/download round-trip OK (\(att.sizeBytes) bytes)")

            let detail = try await client.getConversationDetail(id: convs[0].id)
            try expect(detail.conversation.id == convs[0].id, "Detail ID mismatch")

            var receivedSnapshot: ConversationSnapshot?
            for try await snap in client.streamConversation(id: convs[0].id) {
                receivedSnapshot = snap
                break
            }
            try expect(receivedSnapshot?.conversation.id == convs[0].id, "SSE snapshot ID mismatch")
            print("  SSE snapshot OK (\(receivedSnapshot?.messages.count ?? 0) messages)")

            // Diagnostics telemetry + logs
            let diag = try await client.getDiagnostics()
            try expect(diag.system.lsConnected == true, "Diagnostics lsConnected must be true")
            try expect(!diag.logs.isEmpty, "Diagnostics logs should not be empty")
            print("  Diagnostics OK (\(diag.system.cpuCores) cores, \(diag.logs.count) logs)")

            // Remote Control instances & portable host-settings snapshot
            let instances = try await client.listInstances()
            try expect(!instances.isEmpty, "Expected at least one live LS instance")
            let hostSettings = try await client.getHostSettings()
            try expect(!hostSettings.machineName.isEmpty, "Expected machineName in hostSettings")
            try expect(!hostSettings.projects.isEmpty, "Expected projects in hostSettings")
            print("  Remote Control OK (\(instances.count) instance(s), hostSettings synced)")

            // Workspace files, git diff, and remote exec
            if let proj = projects.first(where: { !$0.folders.isEmpty }) {
                let dir = try await client.listProjectFiles(projectId: proj.id)
                print("  Workspace files OK (\(dir.entries.count) entries in \(proj.name))")

                let diff = try await client.getProjectDiff(projectId: proj.id)
                print("  Git diff OK (isGitRepo=\(diff.isGitRepo), files=\(diff.files.count))")

                let execRes = try await client.execProjectCommand(
                    projectId: proj.id,
                    command: "Write-Output 'kyoko-exec-ok'"
                )
                try expect(execRes.exitCode == 0, "Expected exitCode 0 from exec")
                try expect(execRes.stdout.contains("kyoko-exec-ok"), "Expected kyoko-exec-ok in stdout")
                print("  Remote exec OK (\(execRes.durationMs) ms)")
            }
            fflush(stdout)
        }

        await run("semanticVersionAndGitHubReleaseDecoding") {
            let v1 = SemanticVersion("v1.1.0")!
            let v2 = SemanticVersion("1.2.0")!
            let v10 = SemanticVersion("1.10.0")!
            try expect(v1 == SemanticVersion("1.1.0")!, "v prefix should match")
            try expect(v1 < v2, "1.1.0 < 1.2.0")
            try expect(v2 < v10, "1.2.0 < 1.10.0")

            let releaseJSON = """
            {
              "tag_name": "v1.2.0",
              "name": "Antigravity v1.2.0",
              "body": "Faster streaming & UI polish",
              "html_url": "https://github.com/example/antigravity-iphone/releases/tag/v1.2.0",
              "published_at": "2026-12-22T10:00:00Z",
              "assets": [
                {
                  "name": "AntigravityMobile.ipa",
                  "size": 4500000,
                  "browser_download_url": "https://github.com/example/antigravity-iphone/releases/download/v1.2.0/AntigravityMobile.ipa"
                }
              ]
            }
            """
            let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: Data(releaseJSON.utf8))
            try expect(release.versionString == "1.2.0", "Unexpected versionString")
            try expect(release.ipaAsset?.name == "AntigravityMobile.ipa", "Expected IPA asset")
            try expect(release.sideStoreInstallURL?.scheme == "sidestore", "Expected sidestore scheme")
            try expect(release.altStoreInstallURL?.scheme == "altstore", "Expected altstore scheme")
        }

        await run("handoffLinkParserHandlesRemoteControlURLs") {
            let chatAction = HandoffLinkParser.parse("antigravity://chat/abc-123")
            try expect(chatAction == .openConversation("abc-123"), "Expected openConversation from chat URL")

            let webAction = HandoffLinkParser.parse("https://antigravity.google.com/r/devbox-falcon?p=c%2F11111111-2222-3333-4444-555555555555")
            try expect(webAction == .openConversation("11111111-2222-3333-4444-555555555555"), "Expected openConversation from Remote Control web URL")

            let pairAction = HandoffLinkParser.parse("antigravity://pair?url=http%3A%2F%2F100.64.1.2%3A8787&token=t1&name=DEV-PC")
            if case .pair(let profile) = pairAction {
                try expect(profile.name == "DEV-PC", "Expected DEV-PC pair profile")
            } else {
                throw TestFailure(description: "Expected pair action")
            }
        }

        await run("localVaultSyncBackupAndCompleteWipe") {
            let suiteName = "com.antigravity.selftest.\(UUID().uuidString)"
            let isolatedDefaults = UserDefaults(suiteName: suiteName)!
            defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

            let tmpVault = FileManager.default.temporaryDirectory
                .appendingPathComponent("ag-vault-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpVault) }

            let store = ConnectionStore(defaults: isolatedDefaults, vaultDirectory: tmpVault)
            let profile = MachineProfile(name: "WHITEBOX", baseURL: "http://100.64.1.2:8787", authToken: "secret-tok")
            store.saveProfiles([profile])
            store.saveActiveProfileID(profile.id)
            isolatedDefaults.set(true, forKey: "ag.pref.serifResponses")

            let snap = AGHostSettingsSnapshot(
                machineName: "WHITEBOX",
                platform: "win32",
                bridgeVersion: "1.1.0",
                githubRepo: "example/antigravity-iphone",
                activeInstance: nil,
                instances: [],
                projects: [AGProject(id: "p1", name: "Demo", folders: [])],
                supportedModels: ["default"],
                syncedAt: "2026-12-21T12:00:00Z"
            )
            store.saveHostSettingsSnapshot(snap)
            try expect(store.loadHostSettingsSnapshot()?.machineName == "WHITEBOX", "Vault snapshot should persist")

            let backup = LocalSettingsBackup(
                exportedAt: "2026-12-21T12:00:00Z",
                appVersion: AppVersion.current,
                appearanceMode: .dark,
                useSerifResponses: true,
                isDesktopMode: false,
                notificationsEnabled: true,
                selectedModel: "default",
                selectedEffort: .high,
                githubRepo: "example/antigravity-iphone",
                autoCheckUpdates: true,
                profiles: [profile],
                activeProfileId: profile.id,
                cachedHostSettings: snap
            )
            let json = try store.exportBackupJSON(backup)
            let restored = try store.importBackupJSON(json)
            try expect(restored.useSerifResponses == true && restored.selectedEffort == .high, "Backup round-trip mismatch")

            // Complete wipe
            store.wipeAllLocalAntigravityData(knownProfileIDs: [profile.id])
            try expect(store.loadProfiles().isEmpty, "Profiles must be empty after wipe")
            try expect(store.loadActiveProfileID() == nil, "Active profile ID must be nil after wipe")
            try expect(store.loadHostSettingsSnapshot() == nil, "Host settings vault must be deleted after wipe")
            try expect(isolatedDefaults.object(forKey: "ag.pref.serifResponses") == nil, "Pref keys must be removed after wipe")
        }

        print("Summary: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
