import Foundation
import Network
import UniversalSigningKit
#if canImport(WatchConnectivity)
import WatchConnectivity
#endif

// MARK: - Provider protocols

public struct DCKDiscoveryResult: Sendable {
    public let devices: [DCKDevice]
    public let notes: [String]
    public let errorMessage: String?

    public init(devices: [DCKDevice] = [], notes: [String] = [], errorMessage: String? = nil) {
        self.devices = devices
        self.notes = notes
        self.errorMessage = errorMessage
    }
}

public protocol DCKDiscoveryProvider: Sendable {
    var id: String { get }
    func discover() async -> DCKDiscoveryResult
}

public protocol DCKPairingProvider: Sendable {
    var id: String { get }
    func pair(device: DCKDevice) async -> DCKPairingOutcome
}

public protocol DCKConnectionProvider: Sendable {
    var id: String { get }
    func connect(to device: DCKDevice) async -> DCKConnectionOutcome
}

// MARK: - Bonjour browsing (Network.framework)

/// Browses a specific Bonjour service type. It does not scan addresses.
/// A browsed service is never treated as an installable device by itself.
public final class DCKBonjourBrowser: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.portal.deviceconnectkit.bonjour")

    public init() {}

    /// Shared state for the browser callbacks. All fields are guarded by the
    /// lock, which makes the box safe to capture in the Network handlers.
    private final class BrowseState: @unchecked Sendable {
        let lock = NSLock()
        var names: [String] = []
        var finished = false
        var browser: NWBrowser?

        /// Returns the collected names exactly once.
        func finish() -> [String]? {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return nil
            }
            finished = true
            let names = self.names
            let browser = self.browser
            lock.unlock()
            browser?.cancel()
            return names
        }

        func add(_ newNames: [String]) {
            lock.lock()
            for name in newNames where !names.contains(name) {
                names.append(name)
            }
            lock.unlock()
        }
    }

    public func browse(serviceType: String, timeout: TimeInterval = 5) async -> [String] {
        let state = BrowseState()
        return await withCheckedContinuation { (continuation: CheckedContinuation<[String], Never>) in
            let browser = NWBrowser(for: .bonjour(type: serviceType, domain: nil), using: .tcp)
            state.lock.lock()
            state.browser = browser
            state.lock.unlock()
            let finish: @Sendable () -> Void = {
                if let names = state.finish() {
                    continuation.resume(returning: names)
                }
            }
            browser.browseResultsChangedHandler = { results, _ in
                let found = results.compactMap { result -> String? in
                    if case .service(let name, _, _, _) = result.endpoint { return name }
                    return nil
                }
                state.add(found)
            }
            browser.stateUpdateHandler = { browserState in
                if case .failed = browserState {
                    finish()
                }
            }
            browser.start(queue: self.queue)
            self.queue.asyncAfter(deadline: .now() + timeout) {
                finish()
            }
        }
    }
}

/// Discovers Apple mobile devices that advertise `_apple-mobdev2._tcp` and
/// Apple TV devices that advertise `_airplay._tcp`. Neither service exposes a
/// developer installation session to a third-party iPhone app.
public final class DCKNetworkDiscoveryProvider: DCKDiscoveryProvider, @unchecked Sendable {
    public let id = "dck.bonjour"
    private let browser: DCKBonjourBrowser

    public init(browser: DCKBonjourBrowser = DCKBonjourBrowser()) {
        self.browser = browser
    }

    public func discover() async -> DCKDiscoveryResult {
        async let mobile = browser.browse(serviceType: "_apple-mobdev2._tcp")
        async let airplay = browser.browse(serviceType: "_airplay._tcp")
        let (mobileNames, airplayNames) = await (mobile, airplay)
        var devices: [DCKDevice] = []
        for name in mobileNames {
            devices.append(DCKDevice(
                identifier: DCKDeviceIdentifier(value: name, source: "Bonjour _apple-mobdev2._tcp"),
                name: name,
                platform: .iOS,
                capabilities: .discoveryOnly(platform: .iOS, note: "Bonjour discovery only. Portal cannot open an Apple developer installation session from a sandboxed iPhone app."),
                discoveryMethod: .bonjour
            ))
        }
        for name in airplayNames {
            devices.append(DCKDevice(
                identifier: DCKDeviceIdentifier(value: name, source: "Bonjour _airplay._tcp"),
                name: name,
                platform: .tvOS,
                capabilities: .discoveryOnly(platform: .tvOS, note: "AirPlay discovery only. AirPlay is not an application installation service."),
                discoveryMethod: .bonjour
            ))
        }
        return DCKDiscoveryResult(
            devices: devices,
            notes: [
                "Found \(mobileNames.count) mobile-device service(s) and \(airplayNames.count) AirPlay service(s).",
                "Discovery does not prove pairing or installation capability."
            ]
        )
    }
}

/// Uses WatchConnectivity to read the pairing and reachability state of the
/// already-paired Apple Watch. It cannot pair a Watch or install a watch app.
public struct DCKWatchDiscoveryProvider: DCKDiscoveryProvider {
    public let id = "dck.watchconnectivity"
    public init() {}

    public func discover() async -> DCKDiscoveryResult {
        let descriptors = await USKWatchConnectivityDiscoveryProvider().discover()
        let devices = descriptors.map { descriptor in
            DCKDevice(
                identifier: DCKDeviceIdentifier(value: descriptor.id, source: "WatchConnectivity"),
                name: descriptor.name,
                platform: .watchOS,
                state: descriptor.pairingState == .paired ? .paired : .disconnected,
                pairingStatus: descriptor.pairingState == .paired ? .paired : .notPaired,
                capabilities: DCKDeviceCapabilities(
                    canDiscover: true,
                    canPairFromThisDevice: false,
                    canInstallAppsFromThisDevice: false,
                    requiresMacForInstallation: false,
                    canVerifyLaunch: false,
                    supportedOperations: [.deviceInformation],
                    notes: [
                        "Pairing state comes from WatchConnectivity.",
                        "watchOS does not expose a watch UDID, model or OS version through this API.",
                        "Installing a watch app requires the system Watch app; Portal cannot trigger or verify it."
                    ]
                ),
                discoveryMethod: .watchConnectivity
            )
        }
        return DCKDiscoveryResult(
            devices: devices,
            notes: devices.isEmpty
                ? ["This device has no paired Apple Watch, or WatchConnectivity is not available."]
                : ["WatchConnectivity reported the paired Watch state. No UDID is available."]
        )
    }
}

public struct DCKTVDiscoveryProvider: DCKDiscoveryProvider {
    public let id = "dck.tv"
    private let browser: DCKBonjourBrowser
    public init(browser: DCKBonjourBrowser = DCKBonjourBrowser()) { self.browser = browser }

    public func discover() async -> DCKDiscoveryResult {
        let names = await browser.browse(serviceType: "_airplay._tcp")
        let devices = names.map { name in
            DCKDevice(
                identifier: DCKDeviceIdentifier(value: name, source: "Bonjour _airplay._tcp"),
                name: name,
                platform: .tvOS,
                capabilities: .discoveryOnly(platform: .tvOS, note: "Apple TV found by AirPlay. AirPlay does not provide app installation."),
                discoveryMethod: .bonjour
            )
        }
        return DCKDiscoveryResult(devices: devices, notes: [
            "Only AirPlay advertisement is visible from iOS.",
            "Installing a tvOS app needs Xcode or CoreDevice on a Mac after developer pairing."
        ])
    }
}

public struct DCKVisionDiscoveryProvider: DCKDiscoveryProvider {
    public let id = "dck.vision"
    public init() {}

    public func discover() async -> DCKDiscoveryResult {
        DCKDiscoveryResult(devices: [], notes: [
            "iOS has no public discovery API for a developer connection to Apple Vision Pro.",
            "Pair Apple Vision Pro with Xcode on a Mac."
        ])
    }
}

/// Portal does not implement a custom Apple pairing protocol.
public struct DCKSystemPairingProvider: DCKPairingProvider {
    public let id = "dck.system-pairing"
    public init() {}

    public func pair(device: DCKDevice) async -> DCKPairingOutcome {
        switch device.platform {
        case .watchOS:
            return .unsupported("Apple Watch pairing is managed by the system Watch app. Portal uses the existing pairing.")
        case .iOS, .tvOS, .visionOS:
            return .requiresDesktopTooling("Apple developer pairing for \(device.platform.displayName) uses Xcode/CoreDevice on a Mac. Portal does not implement or bypass it.")
        }
    }
}

/// A sandboxed iOS app cannot open an Apple developer installation session.
public struct DCKSystemConnectionProvider: DCKConnectionProvider {
    public let id = "dck.system-connection"
    public init() {}

    public func connect(to device: DCKDevice) async -> DCKConnectionOutcome {
        switch device.platform {
        case .watchOS:
            if device.pairingStatus == .paired {
                return .connected(capabilities: device.capabilities)
            }
            return .awaitingAuthorization("Pair the Apple Watch in the system Watch app first.")
        case .iOS:
            return .unsupported("Portal can deliver signed iOS apps through its own local OTA server. It cannot open a CoreDevice session from inside a sandboxed app.")
        case .tvOS, .visionOS:
            return .unsupported("A sandboxed iOS app cannot open a \(device.platform.displayName) developer installation session. Export the signed package and install it from a Mac with Xcode or CoreDevice.")
        }
    }
}

// MARK: - Mock providers (tests and labeled demonstrations only)

public struct DCKMockDiscoveryProvider: DCKDiscoveryProvider {
    public let id = "dck.mock.discovery"
    public let scenario: DCKMockScenario

    public init(scenario: DCKMockScenario) {
        self.scenario = scenario
    }

    public static func mockDevice(platform: DCKDevicePlatform = .tvOS, name: String = "Demo Apple TV", state: DCKDeviceState = .discovered, pairingStatus: DCKPairingStatus = .unknown, id: String = "mock-1") -> DCKDevice {
        DCKDevice(
            id: id,
            identifier: DCKDeviceIdentifier(value: id, source: "Mock provider"),
            name: name,
            platform: platform,
            model: platform == .watchOS ? "Demo Watch" : (platform == .tvOS ? "Demo Apple TV 4K" : "Demo Device"),
            osVersion: "27.3 (mock)",
            state: state,
            pairingStatus: pairingStatus,
            capabilities: DCKDeviceCapabilities(
                canDiscover: true,
                canPairFromThisDevice: true,
                canInstallAppsFromThisDevice: state == .installationCapable,
                requiresMacForInstallation: false,
                canVerifyLaunch: false,
                supportedOperations: [.deviceInformation, .applicationTransfer, .applicationInstallation],
                notes: ["Mock device. This is a demonstration, not a real Apple device."]
            ),
            discoveryMethod: .mock,
            isMock: true
        )
    }

    public func discover() async -> DCKDiscoveryResult {
        switch scenario {
        case .noDevices, .connectionTimeout:
            return DCKDiscoveryResult(devices: [], notes: ["Mock scenario: no devices."])
        case .multipleDevices:
            return DCKDiscoveryResult(devices: [
                Self.mockDevice(platform: .tvOS, name: "Living Room Apple TV", id: "mock-tv-1"),
                Self.mockDevice(platform: .tvOS, name: "Bedroom Apple TV", id: "mock-tv-2"),
                Self.mockDevice(platform: .watchOS, name: "Paired Apple Watch (mock)", pairingStatus: .paired, id: "mock-watch-1"),
                Self.mockDevice(platform: .visionOS, name: "Demo Vision Pro", id: "mock-vision-1")
            ], notes: ["Mock scenario: multiple devices."])
        case .authorizationRequired:
            return DCKDiscoveryResult(devices: [Self.mockDevice(state: .awaitingUserAuthorization)], notes: ["Mock scenario: authorization required."])
        case .unsupportedInstallation:
            return DCKDiscoveryResult(devices: [Self.mockDevice(platform: .visionOS, name: "Demo Vision Pro")], notes: ["Mock scenario: installation unsupported."])
        default:
            return DCKDiscoveryResult(devices: [Self.mockDevice(state: .pairing, pairingStatus: .notPaired)], notes: ["Mock scenario: one device."])
        }
    }
}

public struct DCKMockPairingProvider: DCKPairingProvider {
    public let id = "dck.mock.pairing"
    public let scenario: DCKMockScenario

    public init(scenario: DCKMockScenario) { self.scenario = scenario }

    public func pair(device: DCKDevice) async -> DCKPairingOutcome {
        switch scenario {
        case .authorizationRequired:
            return .userConfirmationRequired(instructions: "Mock: confirm pairing on the device.")
        case .incorrectPairingCode:
            return .failed("Mock: the pairing code was not confirmed.")
        case .unsupportedInstallation:
            return .unsupported("Mock: this device does not expose a pairing service.")
        case .connectionTimeout:
            return .failed("Mock: pairing timed out.")
        default:
            return .paired
        }
    }
}

public struct DCKMockConnectionProvider: DCKConnectionProvider {
    public let id = "dck.mock.connection"
    public let scenario: DCKMockScenario

    public init(scenario: DCKMockScenario) { self.scenario = scenario }

    public func connect(to device: DCKDevice) async -> DCKConnectionOutcome {
        switch scenario {
        case .authorizationRequired:
            return .awaitingAuthorization("Mock: authorize this device in Xcode on a Mac.")
        case .connectionTimeout:
            return .failed("Mock: connection timed out.")
        case .deviceDisconnect:
            return .failed("Mock: the device disconnected.")
        case .unsupportedInstallation:
            return .unsupported("Mock: this device cannot install apps from Portal.")
        default:
            var capabilities = device.capabilities
            if scenario == .simulatedInstallSuccess || scenario == .simulatedInstallFailure || scenario == .success || scenario == .multipleDevices {
                capabilities = DCKDeviceCapabilities(
                    canDiscover: true,
                    canPairFromThisDevice: true,
                    canInstallAppsFromThisDevice: true,
                    requiresMacForInstallation: false,
                    canVerifyLaunch: false,
                    supportedOperations: [.deviceInformation, .applicationTransfer, .applicationInstallation, .installationProgress],
                    notes: ["Mock capability. Not a real installation service."]
                )
            }
            return .connected(capabilities: capabilities)
        }
    }
}

/// Mock installation provider. Outcomes are simulated and clearly marked.
public struct USKMockInstallationProvider: USKInstallationProvider {
    public let id = "usk.mock.installation"
    public let displayName = "Mock Installation (demonstration)"
    public let scenario: DCKMockScenario

    public init(scenario: DCKMockScenario = .simulatedInstallSuccess) {
        self.scenario = scenario
    }

    public func capabilities() -> USKInstallationCapabilities {
        USKInstallationCapabilities(
            canInstallIOSCompanionApp: true,
            canInstallWatchAppDirectly: true,
            canVerifyWatchInstallation: false,
            requiresMac: false,
            requiresUserInteractionOnWatch: false,
            requiresDeveloperMode: false,
            notes: ["Simulated installation for UI tests. It does not touch a real device."]
        )
    }

    public func canInstall(_ request: USKInstallationRequest) -> Bool {
        scenario == .simulatedInstallSuccess || scenario == .success
    }

    public func install(_ request: USKInstallationRequest, progress: USKProgressReporter?) async throws -> USKInstallationResult {
        progress?.report(0.5, "Simulating transfer")
        switch scenario {
        case .simulatedInstallFailure:
            progress?.report(1.0, "Simulated failure")
            return USKInstallationResult(
                providerID: id,
                outcome: .failed,
                message: "Simulated installation failure (mock provider).",
                diagnostics: ["mock=true"],
                isWatchInstallationVerified: false
            )
        default:
            progress?.report(1.0, "Simulated transfer complete")
            return USKInstallationResult(
                providerID: id,
                outcome: .installationUnverified,
                message: "Simulated transfer complete (mock provider). Installation is not verified.",
                diagnostics: ["mock=true", "launchVerified=false"],
                isWatchInstallationVerified: false
            )
        }
    }
}
