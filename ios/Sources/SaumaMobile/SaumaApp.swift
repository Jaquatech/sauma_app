import SwiftUI
import SaumaCore

#if os(iOS)
@main
public struct SaumaApp: App {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
                .task { WatchRelay.shared.start(viewModel: viewModel) }
        }
    }
}
#else
public struct SaumaRootContainer: View {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some View {
        RootView(viewModel: viewModel)
    }
}
#endif
