import Foundation
#if canImport(Network)
import Network
#endif

/// Which address a saved computer should be reached on.
public enum RoutePreference: String, Codable, Sendable, CaseIterable {
    /// Local network first, Tailscale as fallback. On cellular, Tailscale only.
    case auto
    /// Local network address only.
    case local
    /// Tailscale address only.
    case tailscale
}

/// Chooses which saved address to try, based on the route preference and the current network.
public enum ConnectionRouter {
    public static func candidates(for profile: MachineProfile, onCellular: Bool) -> [String] {
        let local = profile.baseURL
        let tailnet = profile.tailscaleURL
        let ordered: [String]
        switch profile.routePreference ?? .auto {
        case .local:
            ordered = [local]
        case .tailscale:
            ordered = tailnet.map { [$0] } ?? []
        case .auto:
            // A LAN address never works on cellular, so skip straight to Tailscale.
            ordered = onCellular ? (tailnet.map { [$0] } ?? []) : [local] + (tailnet.map { [$0] } ?? [])
        }
        var seen = Set<String>()
        return ordered.filter { seen.insert($0).inserted }
    }

    /// True when the phone's current route is cellular (not Wi-Fi or Ethernet).
    public static func isOnCellular() async -> Bool {
        #if canImport(Network)
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                monitor.cancel()
                let cellular = path.usesInterfaceType(.cellular)
                let wifiOrWired = path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet)
                continuation.resume(returning: cellular && !wifiOrWired)
            }
            monitor.start(queue: DispatchQueue(label: "sauma.route.path"))
        }
        #else
        return false
        #endif
    }
}
