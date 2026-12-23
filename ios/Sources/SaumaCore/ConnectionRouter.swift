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

    /// First address that answers the ping, or nil if none do.
    public static func firstReachable(_ urls: [String]) async -> String? {
        for url in urls {
            if await SaumaAPIClient.isReachable(baseURL: url) {
                return url
            }
        }
        return nil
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

/// Reports when the phone's network path changes (Wi-Fi to mobile data and back, or a new Wi-Fi).
/// Keep a reference to this object for as long as you want updates.
public final class NetworkWatcher: @unchecked Sendable {
    #if canImport(Network)
    private let monitor = NWPathMonitor()
    private var lastKey: String?
    #endif

    public init(onChange: @escaping @Sendable () -> Void) {
        #if canImport(Network)
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self else { return }
            let key = "\(path.status)-\(path.usesInterfaceType(.cellular))-\(path.usesInterfaceType(.wifi))-\(path.usesInterfaceType(.wiredEthernet))"
            let previous = self.lastKey
            self.lastKey = key
            // The first callback is the starting state, not a change.
            if let previous, previous != key {
                onChange()
            }
        }
        monitor.start(queue: DispatchQueue(label: "sauma.route.watch"))
        #endif
    }

    deinit {
        #if canImport(Network)
        monitor.cancel()
        #endif
    }
}

/// Turns a raw network error into a message that says what to check.
public enum ConnectionErrorText {
    public static func friendly(_ error: Error) -> String {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet:
                return "This phone has no route to the computer. On Wi-Fi, allow Local Network for Sauma in Settings > Privacy & Security > Local Network. Away from home, turn on Tailscale on this phone."
            case .timedOut, .cannotConnectToHost, .cannotFindHost, .networkConnectionLost:
                return "The computer did not answer. Check that it is on, the bridge is running, and Tailscale is on for both devices if you are away from home."
            case .appTransportSecurityRequiresSecureConnection:
                return "iOS blocked this address (plain HTTP). Use the Tailscale name, for example http://your-pc.tailnet-name.ts.net:8787."
            default:
                break
            }
        }
        return error.localizedDescription
    }
}
