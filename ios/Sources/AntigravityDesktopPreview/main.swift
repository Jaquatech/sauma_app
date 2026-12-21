import SwiftUI
import AntigravityMobile

#if os(macOS)
@main
struct AntigravityDesktopPreviewApp: App {
    var body: some Scene {
        WindowGroup("Antigravity Mobile Preview") {
            AntigravityMobileRootContainer()
                .frame(minWidth: 820, minHeight: 580)
        }
    }
}
#endif
