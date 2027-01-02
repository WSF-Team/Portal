import Foundation
import Network
import SwiftUI
import UniversalSigningKit

// MARK: - Authorization validation

public enum DCKAuthorizationVerdict: Equatable, Sendable {
    case installationCapable
    case limited(reason: String)
    case notAuthorized(reason: String)
}

public struct DCKDeviceAuthorizationValidator: Sendable {
    public init() {}

    /// A device counts as installation capable only when it is paired, the
    /// session is connected/authenticated, and the provider reports install
    /// capability. Discovery alone never passes this check.
    public func verdict(for device: DCKDevice) -> DCKAuthorizationVerdict {
        if device.state == .authorizationExpired || device.pairingStatus == .requiresDesktopTooling || device.pairingStatus == .unsupported {
            return .notAuthorized(reason: "This device is not authorized for developer installation from Portal.")
        }
        if device.pairingStatus != .paired {
            return .notAuthorized(reason: "The device is not paired for developer installation.")
        }
        if !device.capabilities.canInstallAppsFromThisDevice {
            return .limited(reason: "The device is paired, but this connection does not expose an installation service.")
        }
        if device.state != .installationCapable {
            return .limited(reason: "Connect to the device before installing.")
        }
        return .installationCapable
    }

    public func isAuthorizedForInstallation(_ device: DCKDevice) -> Bool {
        verdict(for: device) == .installationCapable
    }
}

// MARK: - Transport, authentication, recovery

public struct DCKSecureTransport: Sendable {
    /// TLS certificate verification must stay enabled. Portal never disables it
    /// and never implements its own pairing protocol for Apple services.
    public let tlsVerificationEnabled = true
    public let customPairingProtocol = false
    public let notes = [
        "All Portal network links use system TLS verification.",
        "Portal does not implement a custom pairing or authentication protocol for Apple devices."
    ]

    public init() {}
}

public final class DCKAuthenticationManager: @unchecked Sendable {
    private let pairingProvider: DCKPairingProvider
    private let sessionLifetime: TimeInterval
    private var authenticatedAt: [String: Date] = [:]
    private let lock = NSLock()

    public init(pairingProvider: DCKPairingProvider, sessionLifetime: TimeInterval = 12 * 3600) {
        self.pairingProvider = pairingProvider
        self.sessionLifetime = sessionLifetime
    }

    public func authenticate(device: DCKDevice) async -> DCKPairingOutcome {
        let outcome = await pairingProvider.pair(device: device)
        if outcome == .paired {
            lock.withLock { authenticatedAt[device.id] = Date() }
        }
        return outcome
    }

    public func isSessionExpired(deviceID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let start = authenticatedAt[deviceID] else { return false }
        return Date().timeIntervalSince(start) > sessionLifetime
    }

    public func expire(deviceID: String) {
        lock.lock()
        authenticatedAt.removeValue(forKey: deviceID)
        lock.unlock()
    }
}

public final class DCKConnectionRecoveryEngine: @unchecked Sendable {
    public let maximumAttempts: Int
    public init(maximumAttempts: Int = 2) { self.maximumAttempts = maximumAttempts }

    public func shouldRetry(attempt: Int, error: String) -> Bool {
        attempt < maximumAttempts
    }
}

// MARK: - Network monitor

@MainActor
public final class DCKReachabilityMonitor: ObservableObject {
    @Published public private(set) var isConnected = false
    @Published public private(set) var isExpensive = false
    @Published public private(set) var interfaceDescription = "Checking network…"
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.portal.deviceconnectkit.path")

    public init() {}

    public func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            let description: String
            if path.usesInterfaceType(.wifi) {
                description = "Wi‑Fi"
            } else if path.usesInterfaceType(.wiredEthernet) {
                description = "Ethernet"
            } else if path.usesInterfaceType(.cellular) {
                description = "Cellular"
            } else {
                description = path.status == .satisfied ? "Connected" : "Offline"
            }
            Task { @MainActor in
                self?.isConnected = path.status == .satisfied
                self?.isExpensive = path.isExpensive
                self?.interfaceDescription = description
            }
        }
        monitor.start(queue: queue)
    }

    public func stop() {
        monitor.cancel()
    }

    deinit {
        monitor.cancel()
    }
}

// MARK: - Diagnostics store

public final class DCKDiagnostics: @unchecked Sendable {
    private var entries: [DCKDiagnostic] = []
    private let lock = NSLock()

    public init() {}

    public func record(_ diagnostic: DCKDiagnostic) {
        lock.lock()
        entries.append(diagnostic)
        if entries.count > 200 { entries.removeFirst(entries.count - 200) }
        lock.unlock()
    }

    public func all() -> [DCKDiagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return entries
    }

    public func exportSanitized() -> String {
        all().map(\.sanitizedReport).joined(separator: "\n\n")
    }
}

// MARK: - Manager

/// Drives device discovery, pairing state and connection state. The production
/// factory uses only public system APIs. Mock providers are injected only by
/// tests and labeled demonstrations.
@MainActor
public final class DCKManager: ObservableObject {
    @Published public private(set) var devices: [DCKDevice] = []
    @Published public private(set) var connectionState: DCKConnectionState = .idle
    @Published public private(set) var isDiscovering = false
    @Published public var selectedPlatform: DCKDevicePlatform = .watchOS
    @Published public private(set) var discoveryNotes: [String] = []
    @Published public private(set) var diagnosticLog: [DCKDiagnostic] = []
    @Published public private(set) var lastPairingOutcome: DCKPairingOutcome?
    @Published public private(set) var isNetworkConnected = true

    public let registry: DCKDeviceRegistry
    public let trustedStore: DCKTrustedDeviceStore
    public let diagnostics = DCKDiagnostics()
    public let validator = DCKDeviceAuthorizationValidator()
    public let secureTransport = DCKSecureTransport()
    public let usingMockProviders: Bool

    private let discoveryProviders: [DCKDiscoveryProvider]
    private let pairingProvider: DCKPairingProvider
    private let connectionProvider: DCKConnectionProvider
    private let authenticationManager: DCKAuthenticationManager
    private let recoveryEngine: DCKConnectionRecoveryEngine
    private let reachability = DCKReachabilityMonitor()

    /// Production manager. It never installs mock providers.
    public static func live() -> DCKManager {
        DCKManager(
            registry: DCKUserDefaultsDeviceRegistry(),
            providers: [DCKWatchDiscoveryProvider(), DCKTVDiscoveryProvider(), DCKVisionDiscoveryProvider()],
            pairingProvider: DCKSystemPairingProvider(),
            connectionProvider: DCKSystemConnectionProvider()
        )
    }

    /// Testing/demonstration manager with deterministic mock providers.
    public static func mock(scenario: DCKMockScenario, registry: DCKDeviceRegistry = DCKMockDeviceRegistry()) -> DCKManager {
        DCKManager(
            registry: registry,
            providers: [DCKMockDiscoveryProvider(scenario: scenario)],
            pairingProvider: DCKMockPairingProvider(scenario: scenario),
            connectionProvider: DCKMockConnectionProvider(scenario: scenario),
            usingMockProviders: true
        )
    }

    public init(
        registry: DCKDeviceRegistry,
        providers: [DCKDiscoveryProvider],
        pairingProvider: DCKPairingProvider,
        connectionProvider: DCKConnectionProvider,
        usingMockProviders: Bool = false
    ) {
        self.registry = registry
        self.trustedStore = DCKTrustedDeviceStore(registry: registry)
        self.discoveryProviders = providers
        self.pairingProvider = pairingProvider
        self.connectionProvider = connectionProvider
        self.authenticationManager = DCKAuthenticationManager(pairingProvider: pairingProvider)
        self.recoveryEngine = DCKConnectionRecoveryEngine()
        self.usingMockProviders = usingMockProviders
        self.devices = registry.all()
        self.reachability.start()
    }

    public func stopMonitoring() {
        reachability.stop()
    }

    public func devices(for platform: DCKDevicePlatform) -> [DCKDevice] {
        devices.filter { $0.platform == platform }
    }

    public func installedOrDiscoveredDevices() -> [DCKDevice] {
        devices.sorted { ($0.lastConnected ?? $0.lastSeen) > ($1.lastConnected ?? $1.lastSeen) }
    }

    public func startDiscovery(for platform: DCKDevicePlatform) async {
        selectedPlatform = platform
        isDiscovering = true
        connectionState = .discovering
        discoveryNotes = []
        var found: [DCKDevice] = []
        for provider in discoveryProviders {
            let result = await provider.discover()
            discoveryNotes.append(contentsOf: result.notes)
            if let error = result.errorMessage {
                record(DCKDiagnostic(category: "deviceDiscoveryFailure", message: error, platform: platform, operation: "Discover devices", suggestion: "Check the local network and permissions.", isRetryable: true))
            }
            for var device in result.devices where device.platform == platform {
                if device.pairingStatus == .paired && device.state == .discovered {
                    device.state = .paired
                }
                found.append(device)
                registry.upsert(device)
            }
        }
        // Merge new findings with stored devices of this platform.
        var merged = devices
        for device in found {
            if let index = merged.firstIndex(where: { $0.id == device.id }) {
                merged[index] = device
            } else {
                merged.append(device)
            }
        }
        devices = merged
        isDiscovering = false
        connectionState = .discovered(count: found.count)
        if found.isEmpty {
            record(DCKDiagnostic(
                category: "deviceDiscoveryFailure",
                message: "No \(platform.displayName) was found.",
                platform: platform,
                operation: "Discover devices",
                suggestion: platform == .visionOS
                    ? "Apple Vision Pro has no public discovery API from iPhone. Pair it with Xcode on a Mac."
                    : "Keep both devices on the same network and allow Local Network access.",
                isRetryable: true
            ))
        }
    }

    public func cancelDiscovery() {
        isDiscovering = false
        if case .discovering = connectionState {
            connectionState = .idle
        }
    }

    @discardableResult
    public func pair(_ device: DCKDevice) async -> DCKPairingOutcome {
        var working = device
        working.state = .pairing
        update(working)
        connectionState = .pairing(deviceID: device.id)
        let outcome = await authenticationManager.authenticate(device: device)
        lastPairingOutcome = outcome
        switch outcome {
        case .paired:
            working = trustedStore.markPaired(working)
            working.pairingStatus = .paired
            update(working)
            connectionState = .connected(deviceID: device.id, capabilities: working.capabilities)
        case .userConfirmationRequired(let instructions):
            working.state = .awaitingUserAuthorization
            update(working)
            connectionState = .awaitingUserAuthorization(deviceID: device.id, instructions: instructions)
        case .requiresDesktopTooling(let message):
            working.state = .unsupported
            working.pairingStatus = .requiresDesktopTooling
            update(working)
            connectionState = .limited(deviceID: device.id, reason: message)
            record(DCKDiagnostic(category: "pairingAuthorizationRequired", message: message, platform: device.platform, deviceID: device.id, operation: "Pair device", suggestion: "Pair the device with Xcode or CoreDevice on a Mac.", isRetryable: false))
        case .unsupported(let message):
            working.state = .unsupported
            working.pairingStatus = .unsupported
            update(working)
            connectionState = .unsupported(reason: message)
            record(DCKDiagnostic(category: "pairingFailed", message: message, platform: device.platform, deviceID: device.id, operation: "Pair device", suggestion: "Use the system pairing flow for this platform.", isRetryable: false))
        case .failed(let message):
            working.state = .failed
            update(working)
            connectionState = .failed(message: message)
            record(DCKDiagnostic(category: "pairingFailed", message: message, platform: device.platform, deviceID: device.id, operation: "Pair device", suggestion: "Try again and confirm on the device.", isRetryable: true))
        }
        return outcome
    }

    @discardableResult
    public func connect(_ device: DCKDevice) async -> DCKConnectionOutcome {
        var working = device
        working.state = .connecting
        update(working)
        connectionState = .connecting(deviceID: device.id)
        let outcome = await connectionProvider.connect(to: device)
        switch outcome {
        case .connected(let capabilities):
            working.capabilities = capabilities
            working = trustedStore.markConnected(working)
            if working.pairingStatus == .paired && working.capabilities.canInstallAppsFromThisDevice {
                working.state = .installationCapable
            }
            let verdict = validator.verdict(for: working)
            update(working)
            connectionState = .connected(deviceID: device.id, capabilities: capabilities)
            record(DCKDiagnostic(category: "connectionEstablished", message: "Connected to \(device.name).", platform: device.platform, deviceID: device.id, operation: "Connect device"))
        case .awaitingAuthorization(let message):
            working.state = .awaitingUserAuthorization
            update(working)
            connectionState = .awaitingUserAuthorization(deviceID: device.id, instructions: message)
            record(DCKDiagnostic(category: "pairingAuthorizationRequired", message: message, platform: device.platform, deviceID: device.id, operation: "Connect device", suggestion: "Confirm authorization on the device or in Xcode on a Mac.", isRetryable: true))
        case .unsupported(let message):
            working.state = .unsupported
            update(working)
            connectionState = .unsupported(reason: message)
            record(DCKDiagnostic(category: "installationProviderUnavailable", message: message, platform: device.platform, deviceID: device.id, operation: "Connect device", suggestion: "Export the signed app and install it from a Mac.", isRetryable: false))
        case .failed(let message):
            working.state = .failed
            update(working)
            connectionState = .failed(message: message)
            record(DCKDiagnostic(category: "connectionTimeout", message: message, platform: device.platform, deviceID: device.id, operation: "Connect device", suggestion: "Check the network and try again.", isRetryable: true))
        }
        return outcome
    }

    public func disconnect(deviceID: String) {
        guard var device = devices.first(where: { $0.id == deviceID }) else { return }
        device.state = .disconnected
        update(device)
        if case .connected(let id, _) = connectionState, id == deviceID {
            connectionState = .idle
        }
    }

    public func reconnect(deviceID: String) async {
        guard let device = devices.first(where: { $0.id == deviceID }) else { return }
        disconnect(deviceID: deviceID)
        if authenticationManager.isSessionExpired(deviceID: deviceID) {
            var expired = device
            expired.state = .authorizationExpired
            update(expired)
            connectionState = .failed(message: "The authorization session expired. Pair the device again.")
            return
        }
        _ = await connect(device)
    }

    public func forget(deviceID: String) {
        trustedStore.forget(deviceID: deviceID)
        authenticationManager.expire(deviceID: deviceID)
        devices.removeAll { $0.id == deviceID }
        connectionState = .idle
    }

    public func forgetAll() {
        trustedStore.forgetAll()
        devices.removeAll()
        connectionState = .idle
    }

    public func verdict(for device: DCKDevice) -> DCKAuthorizationVerdict {
        validator.verdict(for: device)
    }

    public func exportDiagnostics() -> String {
        diagnostics.exportSanitized()
    }

    private func update(_ device: DCKDevice) {
        if let index = devices.firstIndex(where: { $0.id == device.id }) {
            devices[index] = device
        } else {
            devices.append(device)
        }
        registry.upsert(device)
    }

    private func record(_ diagnostic: DCKDiagnostic) {
        diagnostics.record(diagnostic)
        diagnosticLog.append(diagnostic)
    }
}
