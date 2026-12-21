import SwiftUI
import SilmuMobile

@main
struct SilmuDesktopPreviewApp: App {
    var body: some Scene {
        WindowGroup {
            SilmuRootContainer()
                .frame(minWidth: 420, minHeight: 740)
        }
    }
}
