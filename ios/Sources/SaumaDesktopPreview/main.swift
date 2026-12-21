import SwiftUI
import SaumaMobile

@main
struct SaumaDesktopPreviewApp: App {
    var body: some Scene {
        WindowGroup {
            SaumaRootContainer()
                .frame(minWidth: 420, minHeight: 740)
        }
    }
}
