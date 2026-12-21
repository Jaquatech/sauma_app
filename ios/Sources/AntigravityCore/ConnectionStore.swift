import Foundation
#if canImport(Security)
import Security
#endif

public enum HandoffAction: Sendable, Equatable {
    case pair(MachineProfile)
    case openConversation(String)
}

public enum HandoffLinkParser {
    /// Parses `antigravity://pair?...`, `antigravity://chat/<id>`, or Remote Control web URLs
    /// like `https://antigravity.google.com/r/<instance>?p=c%2F<conversation-id>`.
    public static func parse(_ raw: String) -> HandoffAction? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if let profile = PairingParser.parse(trimmed) {
            return .pair(profile)
        }

        guard let components = URLComponents(string: trimmed) else { return nil }
        let scheme = components.scheme?.lowercased() ?? ""

        if scheme == "antigravity" {
            let host = components.host?.lowercased() ?? ""
            if host == "chat" || host == "conversation" {
                let pathId = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                if !pathId.isEmpty {
                    return .openConversation(pathId)
                }
                if let qId = components.queryItems?.first(where: { $0.name == "id" || $0.name == "conversationId" })?.value,
                   !qId.isEmpty {
                    return .openConversation(qId)
                }
            }
        }

        // Antigravity Remote Control handoff URL: https://antigravity.google.com/r/<id>?p=c%2F<convId>
        if (scheme == "https" || scheme == "http"),
           let host = components.host?.lowercased(),
           host.contains("antigravity.google.com") {
            if let pVal = components.queryItems?.first(where: { $0.name == "p" })?.value {
                let decoded = pVal.removingPercentEncoding ?? pVal
                if decoded.hasPrefix("c/") {
                    let convId = String(decoded.dropFirst(2))
                    if !convId.isEmpty {
                        return .openConversation(convId)
                    }
                }
            }
        }

        return nil
    }
}

public enum PairingParser {
    private struct PairingJSON: Decodable {
        let machineName: String?
        let authToken: String?
        let pairingUri: String?
        let lanUrls: [LANURL]?

        struct LANURL: Decodable {
            let url: String
            let isTailscale: Bool?
        }
    }

    /// Parses either `antigravity://pair?url=...&token=...&name=...` or the JSON returned by `/api/pairing`.
    public static func parse(_ raw: String) -> MachineProfile? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.lowercased().hasPrefix("antigravity://pair"),
           let components = URLComponents(string: trimmed),
           let items = components.queryItems {
            let map = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
            guard let url = map["url"], !url.isEmpty,
                  let token = map["token"], !token.isEmpty else {
                return nil
            }
            let name = (map["name"]?.isEmpty == false) ? map["name"]! : "Antigravity Host"
            return MachineProfile(name: name, baseURL: url, authToken: token)
        }

        if trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(PairingJSON.self, from: data) {
            if let uri = decoded.pairingUri, let profile = parse(uri) {
                return profile
            }
            guard let token = decoded.authToken, !token.isEmpty else { return nil }
            let preferredURL = decoded.lanUrls?.first(where: { $0.isTailscale == true })?.url
                ?? decoded.lanUrls?.first?.url
            guard let url = preferredURL, !url.isEmpty else { return nil }
            return MachineProfile(
                name: decoded.machineName ?? "Antigravity Host",
                baseURL: url,
                authToken: token
            )
        }

        return nil
    }
}

public final class ConnectionStore: @unchecked Sendable {
    private let defaults: UserDefaults
    private let vaultDirectory: URL
    private let profilesKey = "antigravity.machine.profiles.v1"
    private let activeIDKey = "antigravity.machine.activeID.v1"
    private let keychainService = "com.antigravity.mobile.tokens"

    private static let knownPrefKeys: [String] = [
        "antigravity.machine.profiles.v1",
        "antigravity.machine.activeID.v1",
        "ag.pref.appearance",
        "ag.pref.desktopMode",
        "ag.pref.notifications",
        "ag.pref.serifResponses",
        "ag.pref.githubRepo",
        "ag.pref.autoCheckUpdates",
        "ag.pref.defaultModel",
        "ag.pref.defaultEffort",
    ]

    public init(defaults: UserDefaults = .standard, vaultDirectory: URL? = nil) {
        self.defaults = defaults
        if let vaultDirectory {
            self.vaultDirectory = vaultDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.vaultDirectory = appSupport.appendingPathComponent("AntigravityLocalVault", isDirectory: true)
        }
    }

    private var hostSettingsURL: URL {
        vaultDirectory.appendingPathComponent("host-settings.json")
    }

    public func loadProfiles() -> [MachineProfile] {
        guard let data = defaults.data(forKey: profilesKey),
              let saved = try? JSONDecoder().decode([MachineProfile].self, from: data) else {
            return []
        }
        return saved.map { profile in
            var copy = profile
            if let kcToken = readKeychainToken(for: profile.id), !kcToken.isEmpty {
                copy.authToken = kcToken
            }
            return copy
        }
    }

    public func saveProfiles(_ profiles: [MachineProfile]) {
        let stripped = profiles.map { profile -> MachineProfile in
            let storedInKC = saveKeychainToken(profile.authToken, for: profile.id)
            var copy = profile
            if storedInKC {
                copy.authToken = ""
            }
            return copy
        }
        if let data = try? JSONEncoder().encode(stripped) {
            defaults.set(data, forKey: profilesKey)
        }
    }

    public func loadActiveProfileID() -> UUID? {
        guard let str = defaults.string(forKey: activeIDKey) else { return nil }
        return UUID(uuidString: str)
    }

    public func saveActiveProfileID(_ id: UUID?) {
        if let id {
            defaults.set(id.uuidString, forKey: activeIDKey)
        } else {
            defaults.removeObject(forKey: activeIDKey)
        }
    }

    public func saveHostSettingsSnapshot(_ snapshot: AGHostSettingsSnapshot) {
        do {
            try FileManager.default.createDirectory(at: vaultDirectory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: hostSettingsURL, options: .atomic)
        } catch {
            // Non-fatal: app stays functional using live network data
        }
    }

    public func loadHostSettingsSnapshot() -> AGHostSettingsSnapshot? {
        guard let data = try? Data(contentsOf: hostSettingsURL) else { return nil }
        return try? JSONDecoder().decode(AGHostSettingsSnapshot.self, from: data)
    }

    public func exportBackupJSON(_ backup: LocalSettingsBackup) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(backup)
        return String(decoding: data, as: UTF8.self)
    }

    public func importBackupJSON(_ json: String) throws -> LocalSettingsBackup {
        let data = Data(json.utf8)
        return try JSONDecoder().decode(LocalSettingsBackup.self, from: data)
    }

    public func storageSummary(
        profilesCount: Int,
        cachedProjectsCount: Int,
        lastSyncedAt: String?
    ) -> LocalStorageSummary {
        var totalSize: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: vaultDirectory,
            includingPropertiesForKeys: [.fileSizeKey]
        ) {
            for case let fileURL as URL in enumerator {
                if let size = try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                    totalSize += Int64(size)
                }
            }
        }
        return LocalStorageSummary(
            savedMachinesCount: profilesCount,
            cachedProjectsCount: cachedProjectsCount,
            vaultSizeBytes: totalSize,
            lastSyncedAt: lastSyncedAt
        )
    }

    /// Completely wipes all locally stored Antigravity settings, tokens, vault files, and caches from this device.
    public func wipeAllLocalAntigravityData(knownProfileIDs: [UUID]) {
        for id in knownProfileIDs {
            deleteToken(for: id)
        }
        deleteAllKeychainTokens()

        for key in Self.knownPrefKeys {
            defaults.removeObject(forKey: key)
        }
        for key in defaults.dictionaryRepresentation().keys
        where key.hasPrefix("antigravity.") || key.hasPrefix("ag.pref.") {
            defaults.removeObject(forKey: key)
        }
        defaults.synchronize()

        if FileManager.default.fileExists(atPath: vaultDirectory.path) {
            try? FileManager.default.removeItem(at: vaultDirectory)
        }

        // Remove any temporary voice recordings
        let tmpDir = FileManager.default.temporaryDirectory
        if let items = try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
            for item in items where item.lastPathComponent.hasPrefix("voice-") && item.pathExtension == "m4a" {
                try? FileManager.default.removeItem(at: item)
            }
        }

        URLCache.shared.removeAllCachedResponses()
    }

    public func deleteToken(for id: UUID) {
        #if canImport(Security) && os(iOS)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }

    private func deleteAllKeychainTokens() {
        #if canImport(Security) && os(iOS)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
        ]
        SecItemDelete(query as CFDictionary)
        #endif
    }

    private func saveKeychainToken(_ token: String, for id: UUID) -> Bool {
        #if canImport(Security) && os(iOS)
        guard let data = token.data(using: .utf8) else { return false }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id.uuidString,
        ]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        #else
        return false
        #endif
    }

    private func readKeychainToken(for id: UUID) -> String? {
        #if canImport(Security) && os(iOS)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: id.uuidString,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
        #else
        return nil
        #endif
    }
}
