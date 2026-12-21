import SwiftUI
import AntigravityCore

#if os(iOS)
@main
public struct AntigravityMobileApp: App {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
        }
    }
}
#else
public struct AntigravityMobileRootContainer: View {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some View {
        RootView(viewModel: viewModel)
    }
}
#endif
