import Foundation
import SaumaCore
#if canImport(CoreImage) && canImport(ImageIO)
import CoreImage
import ImageIO
#endif

struct TestFailure: Error, CustomStringConvertible {
    let description: String
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() {
        throw TestFailure(description: message)
    }
}

@main
struct SaumaCoreSelfTest {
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
        }

        await run("pairingParserHandlesSaumaQRTicketAndDirectURI") {
            let qrURI = "sauma://pair?v=1&host=100.88.1.2&port=8787&code=K7M9P2X4&fp=deadbeef01234567&name=STUDIO-MAC"
            let ticket = PairingParser.parseTicket(qrURI)
            try expect(ticket != nil, "Expected QRPairingTicket")
            try expect(ticket?.host == "100.88.1.2", "Unexpected host")
            try expect(ticket?.port == 8787, "Unexpected port")
            try expect(ticket?.code == "K7M9P2X4", "Unexpected code")
            try expect(ticket?.fingerprint == "deadbeef01234567", "Unexpected fingerprint")
            try expect(ticket?.baseURL == "http://100.88.1.2:8787", "Unexpected baseURL")

            let action = HandoffLinkParser.parse(qrURI)
            if case .pairWithCode(let parsedTicket) = action {
                try expect(parsedTicket.name == "STUDIO-MAC", "Unexpected ticket name")
            } else {
                throw TestFailure(description: "Expected pairWithCode action")
            }

            let directURI = "sauma://pair?url=http%3A%2F%2F100.64.1.2%3A8787&token=abc123&name=DEV-PC"
            let fromDirect = PairingParser.parse(directURI)
            try expect(fromDirect?.name == "DEV-PC", "Expected DEV-PC from direct URI")
            try expect(fromDirect?.authToken == "abc123", "Unexpected token from direct URI")

            let chatAction = HandoffLinkParser.parse("sauma://chat/abc-123")
            try expect(chatAction == .openConversation("abc-123"), "Expected openConversation")
        }

        await run("appleCIDetectorDecodesNodeGeneratedQR") {
            #if canImport(CoreImage) && canImport(ImageIO)
            guard let qrPath = ProcessInfo.processInfo.environment["SAUMA_TEST_QR_BMP"],
                  let expectedPayload = ProcessInfo.processInfo.environment["SAUMA_TEST_QR_PAYLOAD"],
                  !qrPath.isEmpty else {
                print("  (skipped: SAUMA_TEST_QR_BMP not set)")
                return
            }
            let url = URL(fileURLWithPath: qrPath)
            guard let ciImage = CIImage(contentsOf: url) else {
                throw TestFailure(description: "Failed to load QR BMP at \(qrPath)")
            }
            let detector = CIDetector(
                ofType: CIDetectorTypeQRCode,
                context: nil,
                options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
            )
            let features = detector?.features(in: ciImage) ?? []
            let decoded = (features.first as? CIQRCodeFeature)?.messageString
            try expect(decoded == expectedPayload, "QR decode mismatch: got '\(decoded ?? "nil")', expected '\(expectedPayload)'")
            print("  CIDetector decoded QR cleanly: \(decoded ?? "")")
            #else
            print("  (skipped: CoreImage unavailable)")
            #endif
        }

        await run("conversationDecodingSupportsAgentIdAndSeq") {
            let json = """
            {
              "conversation": {
                "id": "acp_123456",
                "metadata": { "projectId": "p1", "agentId": "claude-code" },
                "annotations": { "title": "ACP Thread", "pinned": true },
                "state": { "summary": "Live ACP", "runState": "RUN_STATE_RUNNING", "updateTime": "2026-12-21T11:14:33.178559900Z" }
              },
              "messages": [],
              "artifacts": [],
              "seq": 42
            }
            """
            let snap = try JSONDecoder().decode(ConversationSnapshot.self, from: Data(json.utf8))
            try expect(snap.conversation.agentId == "claude-code", "Unexpected agentId")
            try expect(snap.conversation.isPinned == true, "Expected pinned")
            try expect(snap.seq == 42, "Expected seq 42")
        }

        await run("demoModeOfflineFlow") {
            let vm = await MainActor.run { () -> AppViewModel in
                let model = AppViewModel()
                model.enterDemoMode()
                return model
            }
            let (isDemo, agentCount, convCount) = await MainActor.run {
                (vm.isDemoMode, vm.agents.count, vm.conversations.count)
            }
            try expect(isDemo == true, "Expected demo mode active")
            try expect(agentCount >= 4, "Expected >= 4 demo agents")
            try expect(convCount >= 2, "Expected >= 2 demo conversations")
            await MainActor.run { vm.exitDemoMode() }
        }

        await run("saumaVaultSyncBackupAndCompleteWipe") {
            let suiteName = "io.sauma.selftest.\(UUID().uuidString)"
            let isolatedDefaults = UserDefaults(suiteName: suiteName)!
            defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

            let tmpVault = FileManager.default.temporaryDirectory
                .appendingPathComponent("sauma-vault-test-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: tmpVault) }

            let store = ConnectionStore(defaults: isolatedDefaults, vaultDirectory: tmpVault)
            let profile = MachineProfile(
                name: "WHITEBOX",
                baseURL: "http://100.64.1.2:8787",
                authToken: "secret-tok",
                serverFingerprint: "deadbeef01234567"
            )
            store.saveProfiles([profile])
            store.saveActiveProfileID(profile.id)
            isolatedDefaults.set(true, forKey: "sauma.pref.serifResponses")

            let snap = AGHostSettingsSnapshot(
                machineName: "WHITEBOX",
                platform: "win32",
                bridgeVersion: "1.2.0",
                serverFingerprint: "deadbeef01234567",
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
                selectedAgentId: "claude-code",
                profiles: [profile],
                activeProfileId: profile.id,
                cachedHostSettings: snap
            )
            let json = try store.exportBackupJSON(backup)
            let restored = try store.importBackupJSON(json)
            try expect(restored.selectedAgentId == "claude-code", "Backup agentId mismatch")

            store.wipeAllLocalSaumaData(knownProfileIDs: [profile.id])
            try expect(store.loadProfiles().isEmpty, "Profiles must be empty after wipe")
            try expect(store.loadActiveProfileID() == nil, "Active profile ID must be nil after wipe")
            try expect(store.loadHostSettingsSnapshot() == nil, "SaumaVault must be deleted after wipe")
            try expect(isolatedDefaults.object(forKey: "sauma.pref.serifResponses") == nil, "Pref keys must be removed after wipe")
            try expect(isolatedDefaults.object(forKey: "sauma.pref.stuckAlertsEnabled") == nil, "Stuck alert pref must be removed after wipe")
            try expect(isolatedDefaults.object(forKey: "sauma.pref.stuckThresholdSeconds") == nil, "Stuck threshold pref must be removed after wipe")
        }

        await run("stuckThresholdAndActivityFingerprint") {
            try expect(AGStuckThreshold.nearest(to: 0) == .sec90, "Expected default 90s for 0")
            try expect(AGStuckThreshold.nearest(to: 40) == .sec30, "Expected 30s nearest to 40")
            try expect(AGStuckThreshold.nearest(to: 250) == .sec300, "Expected 300s nearest to 250")
            try expect(AGStuckThreshold.formatDuration(45) == "45s", "Unexpected 45s format")
            try expect(AGStuckThreshold.formatDuration(60) == "1m", "Unexpected 60s format")
            try expect(AGStuckThreshold.formatDuration(95) == "1m 35s", "Unexpected 95s format")

            let conv = AGConversation(
                id: "acp_123",
                state: AGConversationState(summary: "Test", runState: "RUN_STATE_RUNNING")
            )
            let snapA = ConversationSnapshot(
                conversation: conv,
                messages: [AGMessage(id: "m1", stepIndex: 0, role: "assistant", text: "hi", isComplete: false)],
                seq: 1
            )
            let snapB = ConversationSnapshot(
                conversation: conv,
                messages: [AGMessage(id: "m1", stepIndex: 0, role: "assistant", text: "hello", isComplete: false)],
                seq: 2
            )
            let fpA = await MainActor.run { AppViewModel.activityFingerprint(for: snapA) }
            let fpB = await MainActor.run { AppViewModel.activityFingerprint(for: snapB) }
            try expect(fpA != fpB, "Expected activity fingerprint to change when text/seq changes")

            let legacyJSON = """
            {"exportedAt":"2026-12-21T12:00:00Z","appVersion":"1.2.1","appearanceMode":"dark","useSerifResponses":false,"isDesktopMode":false,"notificationsEnabled":true,"selectedModel":"default","selectedEffort":"auto","profiles":[]}
            """
            let decoded = try JSONDecoder().decode(LocalSettingsBackup.self, from: Data(legacyJSON.utf8))
            try expect(decoded.stuckAlertsEnabled == nil && decoded.stuckThresholdSeconds == nil, "Legacy backup should decode with nil stuck fields")
        }

        await run("liveBridgeEndToEnd") {
            guard let url = ProcessInfo.processInfo.environment["SAUMA_TEST_BRIDGE_URL"],
                  let token = ProcessInfo.processInfo.environment["SAUMA_TEST_BRIDGE_TOKEN"],
                  !url.isEmpty, !token.isEmpty else {
                print("  (skipped: SAUMA_TEST_BRIDGE_URL / SAUMA_TEST_BRIDGE_TOKEN not set)")
                return
            }

            let client = SaumaAPIClient(baseURL: url, authToken: token)

            let ping = try await client.ping()
            try expect(ping.ok == true && ping.service == "sauma-bridge", "Unexpected ping response")

            let status = try await client.getStatus()
            try expect(status.ok == true, "status.ok must be true")
            print("  Live status: \(status.machineName) (syncEngine=\(status.syncEngine ?? "?"), \(status.projectCount) projects)")

            let (agents, _) = try await client.listAgents()
            try expect(!agents.isEmpty, "Expected non-empty agents list")
            print("  Agents OK: \(agents.map(\.id).joined(separator: ", "))")

            if let pairCode = ProcessInfo.processInfo.environment["SAUMA_TEST_PAIR_CODE"], !pairCode.isEmpty {
                let comps = URLComponents(string: url)!
                let ticket = QRPairingTicket(
                    host: comps.host ?? "127.0.0.1",
                    port: comps.port ?? 8787,
                    code: pairCode,
                    fingerprint: ping.serverFingerprint
                )
                let paired = try await SaumaAPIClient.exchangePairingCode(ticket: ticket, deviceName: "kyoko-selftest")
                try expect(paired.authToken == token, "Exchanged pairing token mismatch")
                print("  QR pairing exchange OK (\(paired.name))")
            }

            let (convs, _) = try await client.listConversations(pageSize: 10)
            if let first = convs.first {
                let events = try await client.getSyncEvents(conversationId: first.id, afterSeq: 0)
                print("  Delta sync OK (latestSeq=\(events.latestSeq), events=\(events.events.count))")
            }
            fflush(stdout)
        }

        print("Summary: \(passed) passed, \(failed) failed")
        if failed > 0 {
            exit(1)
        }
    }
}
