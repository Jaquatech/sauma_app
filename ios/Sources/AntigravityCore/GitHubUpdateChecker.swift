import Foundation

public struct SemanticVersion: Comparable, Sendable, Equatable {
    public let major: Int
    public let minor: Int
    public let patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    public init?(_ raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("v") || cleaned.hasPrefix("V") {
            cleaned.removeFirst()
        }
        // Strip prerelease / build metadata
        if let dashIdx = cleaned.firstIndex(of: "-") {
            cleaned = String(cleaned[..<dashIdx])
        }
        if let plusIdx = cleaned.firstIndex(of: "+") {
            cleaned = String(cleaned[..<plusIdx])
        }
        let parts = cleaned.split(separator: ".")
        guard !parts.isEmpty,
              let maj = Int(parts[0]) else {
            return nil
        }
        let min = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
        let pat = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0
        self.major = maj
        self.minor = min
        self.patch = pat
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        return lhs.patch < rhs.patch
    }
}

public struct GitHubReleaseAsset: Codable, Sendable, Equatable {
    public let name: String
    public let size: Int
    public let browserDownloadURL: String

    enum CodingKeys: String, CodingKey {
        case name
        case size
        case browserDownloadURL = "browser_download_url"
    }
}

public struct GitHubReleaseInfo: Codable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: String
    public let publishedAt: String?
    public let assets: [GitHubReleaseAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case assets
    }

    public var versionString: String {
        tagName.hasPrefix("v") || tagName.hasPrefix("V") ? String(tagName.dropFirst()) : tagName
    }

    public var ipaAsset: GitHubReleaseAsset? {
        assets.first { $0.name.lowercased().hasSuffix(".ipa") }
    }

    public var sideStoreInstallURL: URL? {
        guard let ipaURL = ipaAsset?.browserDownloadURL,
              let encoded = ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "sidestore://install?url=\(encoded)")
    }

    public var altStoreInstallURL: URL? {
        guard let ipaURL = ipaAsset?.browserDownloadURL,
              let encoded = ipaURL.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return nil
        }
        return URL(string: "altstore://install?url=\(encoded)")
    }

    public var releasePageURL: URL? {
        URL(string: htmlURL)
    }
}

public struct UpdateCheckResult: Sendable, Equatable {
    public let currentVersion: String
    public let latestVersion: String
    public let isUpdateAvailable: Bool
    public let release: GitHubReleaseInfo
}

public enum GitHubUpdateError: LocalizedError, Sendable {
    case invalidRepoSlug(String)
    case httpStatus(Int)

    public var errorDescription: String? {
        switch self {
        case .invalidRepoSlug(let raw):
            return "Invalid GitHub repository '\(raw)'. Expected format: owner/repo"
        case .httpStatus(let code):
            return code == 404
                ? "No GitHub Releases found for this repository yet."
                : "GitHub API returned HTTP \(code)."
        }
    }
}

public enum GitHubUpdateChecker {
    public static func cleanRepoSlug(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("https://github.com/") {
            s = String(s.dropFirst("https://github.com/".count))
        }
        if s.hasSuffix(".git") {
            s = String(s.dropLast(4))
        }
        while s.hasSuffix("/") { s.removeLast() }
        let parts = s.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            return nil
        }
        return "\(parts[0])/\(parts[1])"
    }

    public static func altStoreSourceURL(for repoSlug: String, branch: String = "main") -> URL? {
        guard let clean = cleanRepoSlug(repoSlug) else { return nil }
        return URL(string: "https://raw.githubusercontent.com/\(clean)/\(branch)/altstore-source.json")
    }

    public static func checkForUpdates(
        repoSlug: String,
        currentVersion: String = AppVersion.current,
        session: URLSession = .shared
    ) async throws -> UpdateCheckResult {
        guard let clean = cleanRepoSlug(repoSlug) else {
            throw GitHubUpdateError.invalidRepoSlug(repoSlug)
        }
        guard let url = URL(string: "https://api.github.com/repos/\(clean)/releases/latest") else {
            throw GitHubUpdateError.invalidRepoSlug(repoSlug)
        }

        var req = URLRequest(url: url)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("AntigravityMobile/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 15

        let (data, response) = try await session.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw GitHubUpdateError.httpStatus(http.statusCode)
        }

        let release = try JSONDecoder().decode(GitHubReleaseInfo.self, from: data)
        let currentSem = SemanticVersion(currentVersion) ?? SemanticVersion(0, 0, 0)
        let latestSem = SemanticVersion(release.tagName) ?? SemanticVersion(0, 0, 0)

        return UpdateCheckResult(
            currentVersion: currentVersion,
            latestVersion: release.versionString,
            isUpdateAvailable: latestSem > currentSem,
            release: release
        )
    }
}
