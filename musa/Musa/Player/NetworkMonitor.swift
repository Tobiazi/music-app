import AVFoundation
import Network
import Observation

enum NetworkKind: String, Codable {
    case wifi, cellular, wired, other, offline

    var title: String {
        switch self {
        case .wifi: "Wi-Fi"
        case .cellular: "Cellular"
        case .wired: "Wired"
        case .other: "Other"
        case .offline: "Offline"
        }
    }
}

/// Tracks the network type with NWPathMonitor, to pick the stream quality.
@MainActor
@Observable
final class NetworkMonitor {
    private(set) var kind: NetworkKind = .other
    /// True on cellular and on personal hotspots.
    private(set) var isExpensive = false
    /// True in Low Data Mode.
    private(set) var isConstrained = false
    /// Goes up on every change of the network path, such as joining Wi-Fi or
    /// turning a VPN like Tailscale on or off, even when `kind` stays the same.
    private(set) var pathChanges = 0

    @ObservationIgnored private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let kind = Self.kind(of: path)
            let expensive = path.isExpensive
            let constrained = path.isConstrained
            Task { @MainActor in
                self?.kind = kind
                self?.isExpensive = expensive
                self?.isConstrained = constrained
                self?.pathChanges += 1
            }
        }
        monitor.start(queue: DispatchQueue(label: "musa.network-monitor"))
    }

    /// Cellular quality applies on cellular and on any expensive path, such as a hotspot.
    var usesCellularQuality: Bool { kind == .cellular || isExpensive }

    nonisolated private static func kind(of path: NWPath) -> NetworkKind {
        guard path.status == .satisfied else { return .offline }
        if path.usesInterfaceType(.wifi) { return .wifi }
        if path.usesInterfaceType(.wiredEthernet) { return .wired }
        if path.usesInterfaceType(.cellular) { return .cellular }
        return .other
    }
}

/// The audio output in use, such as the speaker or AirPods.
struct OutputRoute: Hashable, Codable {
    /// AVAudioSession port type, for example "Speaker" or "BluetoothA2DPOutput".
    let type: String
    /// Port name, for example "AirPods Pro".
    let name: String

    static var current: OutputRoute {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            return OutputRoute(type: "none", name: "None")
        }
        return OutputRoute(type: output.portType.rawValue, name: output.portName)
    }
}
