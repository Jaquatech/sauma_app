import Foundation
@testable import AntigravityCore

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
#endif
