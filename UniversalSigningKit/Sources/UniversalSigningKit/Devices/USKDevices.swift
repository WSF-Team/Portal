import Foundation
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

// MARK: - Device descriptor

public enum USKPairingState: String, Codable, Sendable {
    case paired
    case notPaired
    case unknown
}

public enum USKReachabilityState: String, Codable, Sendable {
    case reachable
    case notReachable
    case unknown
}

public enum USKDeviceAuthorizationStatus: String, Codable, Sendable {
    case authorized
    case notAuthorized
    case unknown
}

public struct USKDeviceDescriptor: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let model: String?
    public let osVersion: String?
    public let isWatch: Bool
    public let deviceIdentifier: String?
    public let pairingState: USKPairingState
    public let reachability: USKReachabilityState
    public let source: String
    public let isManuallyProvided: Bool

    public init(
        id: String,
        name: String,
        model: String? = nil,
        osVersion: String? = nil,
        isWatch: Bool,
        deviceIdentifier: String? = nil,
        pairingState: USKPairingState = .unknown,
        reachability: USKReachabilityState = .unknown,
        source: String,
        isManuallyProvided: Bool = false
    ) {
        self.id = id
        self.name = name
        self.model = model
        self.osVersion = osVersion
        self.isWatch = isWatch
        self.deviceIdentifier = deviceIdentifier
        self.pairingState = pairingState
        self.reachability = reachability
        self.source = source
        self.isManuallyProvided = isManuallyProvided
    }
}

// MARK: - Discovery provider

public protocol USKDeviceDiscoveryProvider: Sendable {
    var id: String { get }
    func discover() async -> [USKDeviceDescriptor]
}

/// Uses only public APIs. WatchConnectivity exposes pairing and reachability
/// state, not a watch UDID, model, or OS version. Missing values stay nil.
public struct USKWatchConnectivityDiscoveryProvider: USKDeviceDiscoveryProvider {
    public let id = "wsk.watchconnectivity"
    public init() {}

    public func discover() async -> [USKDeviceDescriptor] {
        #if canImport(WatchConnectivity)
        guard WCSession.isSupported() else { return [] }
        let session = WCSession.default
        let paired = session.isPaired
        let reachable = session.isReachable
        let descriptor = USKDeviceDescriptor(
            id: "wc.paired-watch",
            name: paired ? "Paired Apple Watch" : "Apple Watch (not paired)",
            model: nil,
            osVersion: nil,
            isWatch: true,
            deviceIdentifier: nil,
            pairingState: paired ? .paired : .notPaired,
            reachability: reachable ? .reachable : .notReachable,
            source: "WatchConnectivity (public API)",
            isManuallyProvided: false
        )
        return [descriptor]
        #else
        return []
        #endif
    }
}

// MARK: - Device manager

public final class USKDeviceManager: @unchecked Sendable {
    private let providers: [USKDeviceDiscoveryProvider]
    private let lock = NSLock()
    private var _manualDevices: [USKDeviceDescriptor] = []

    public init(providers: [USKDeviceDiscoveryProvider] = [USKWatchConnectivityDiscoveryProvider()]) {
        self.providers = providers
    }

    /// Adds a device descriptor that the user supplied manually. The app never
    /// invents a UDID or hardware model.
    @discardableResult
    public func addManualDevice(
        name: String,
        deviceIdentifier: String?,
        model: String? = nil,
        osVersion: String? = nil,
        isWatch: Bool = true
    ) -> USKDeviceDescriptor {
        let descriptor = USKDeviceDescriptor(
            id: "manual.\(UUID().uuidString)",
            name: name,
            model: model,
            osVersion: osVersion,
            isWatch: isWatch,
            deviceIdentifier: deviceIdentifier,
            pairingState: .unknown,
            reachability: .unknown,
            source: "User supplied",
            isManuallyProvided: true
        )
        lock.lock()
        _manualDevices.append(descriptor)
        lock.unlock()
        return descriptor
    }

    public func removeManualDevice(id: String) {
        lock.lock()
        _manualDevices.removeAll { $0.id == id }
        lock.unlock()
    }

    public func manualDevices() -> [USKDeviceDescriptor] {
        lock.lock()
        defer { lock.unlock() }
        return _manualDevices
    }

    public func discoverDevices() async -> [USKDeviceDescriptor] {
        var result: [USKDeviceDescriptor] = []
        for provider in providers {
            result.append(contentsOf: await provider.discover())
        }
        return result + manualDevices()
    }

    public func pairedWatch() async -> USKDeviceDescriptor? {
        await discoverDevices().first { $0.isWatch && $0.pairingState == .paired }
    }

    public func watchDeviceID() async -> String? {
        if let discovered = await discoverDevices().first(where: { $0.isWatch && $0.deviceIdentifier != nil }) {
            return discovered.deviceIdentifier
        }
        return nil
    }
}

// MARK: - Paired device resolver

public enum USKPairedDeviceResolver {
    public struct Resolution: Sendable, Equatable {
        public let watch: USKDeviceDescriptor?
        public let phone: USKDeviceDescriptor?
        public let notes: [String]
    }

    public static func resolve(from devices: [USKDeviceDescriptor]) -> Resolution {
        let watches = devices.filter(\.isWatch)
        let phones = devices.filter { !$0.isWatch }
        var notes: [String] = []
        if watches.isEmpty {
            notes.append("No paired Apple Watch is reported. Pair an Apple Watch with this iPhone first.")
        }
        if let watch = watches.first, watch.deviceIdentifier == nil {
            notes.append("iOS does not expose the paired Watch UDID to third-party apps. Enter the Watch UDID manually to check provisioning authorization.")
        }
        return Resolution(watch: watches.first, phone: phones.first, notes: notes)
    }
}

