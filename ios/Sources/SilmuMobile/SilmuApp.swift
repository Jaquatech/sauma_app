import SwiftUI
import SilmuCore

#if os(iOS)
@main
public struct SilmuApp: App {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some Scene {
        WindowGroup {
            RootView(viewModel: viewModel)
        }
    }
}
#else
public struct SilmuRootContainer: View {
    @State private var viewModel = AppViewModel()

    public init() {}

    public var body: some View {
        RootView(viewModel: viewModel)
    }
}
#endif
