import Foundation
@testable import SaumaCore

#if canImport(Testing)
import Testing

@Test func markdownBlocksSplitsProseAndCode() {
    let md = """
    Here is an example:

    ```swift
    let x = 42
    print(x)
    ```

    Done!
    """
    let segments = MarkdownBlocks.parse(md)
    #expect(segments.count == 3)
}

@Test func pairingParserHandlesURIAndJSON() {
    let uri = "antigravity://pair?url=http%3A%2F%2F100.64.1.2%3A8787&token=abc123&name=WHITEBOX"
    let fromURI = PairingParser.parse(uri)
    #expect(fromURI?.name == "WHITEBOX")
    #expect(fromURI?.baseURL == "http://100.64.1.2:8787")
    #expect(fromURI?.authToken == "abc123")
}

@Test func stuckThresholdHelpersAndLegacyBackup() throws {
    #expect(AGStuckThreshold.nearest(to: 0) == .sec90)
    #expect(AGStuckThreshold.nearest(to: 40) == .sec30)
    #expect(AGStuckThreshold.nearest(to: 250) == .sec300)
    #expect(AGStuckThreshold.formatDuration(45) == "45s")
    #expect(AGStuckThreshold.formatDuration(60) == "1m")
    #expect(AGStuckThreshold.formatDuration(95) == "1m 35s")

    let legacyJSON = """
    {"exportedAt":"2026-12-21T12:00:00Z","appVersion":"1.2.1","appearanceMode":"dark","useSerifResponses":false,"isDesktopMode":false,"notificationsEnabled":true,"selectedModel":"default","selectedEffort":"auto","profiles":[]}
    """
    let decoded = try JSONDecoder().decode(LocalSettingsBackup.self, from: Data(legacyJSON.utf8))
    #expect(decoded.stuckAlertsEnabled == nil)
    #expect(decoded.stuckThresholdSeconds == nil)
}
#endif
