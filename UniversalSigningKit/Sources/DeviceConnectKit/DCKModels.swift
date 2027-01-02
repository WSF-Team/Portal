import Foundation

public enum DCKDevicePlatform: String, Codable, Sendable, CaseIterable, Identifiable {
    case iOS
    case watchOS
    case tvOS
    case visionOS

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .iOS: return "iPhone / iPad"
        case .watchOS: return "Apple Watch"
        case .tvOS: return "Apple TV"
        case .visionOS: return "Apple Vision Pro"
        }
    }

    public var shortDescription: String {
        switch self {
        case .iOS:
            return "Sign and deliver iOS or iPadOS apps. Portal can serve a signed app through its local OTA server."
        case .watchOS:
            return "Sign watch apps. Installation uses the system Watch app on iPhone; Portal cannot install directly to Apple Watch."
        case .tvOS:
            return "Sign and export tvOS apps. Installation needs a Mac with Xcode or CoreDevice."
        case .visionOS:
            return "Sign and export visionOS apps. Installation needs a Mac with Xcode or CoreDevice."
        }
    }

    /// Whether this platform supports direct installation from a sandboxed
    /// iPhone app in this implementation. False means export + Mac fallback.
    public var supportsInstallationFromIPhone: Bool {
        switch self {
        case .iOS: return true
        case .watchOS, .tvOS, .visionOS: return false
        }
    }
}

public enum DCKDeviceState: String, Codable, Sendable {
    case unknown
    case discovering
    case discovered
    case awaitingUserAuthorization
    case pairing
    case paired
    case connecting
    case connected
    case authenticated
    case installationCapable
    case disconnected
    case unreachable
    case authorizationExpired
    case unsupported
    case failed
}

public enum DCKPairingStatus: String, Codable, Sendable {
    case unknown
    case notPaired
    case paired
    case requiresDesktopTooling
    case unsupported
}

public enum DCKConnectionCapability: String, Codable, Sendable {
    case deviceInformation
    case applicationTransfer
    case applicationInstallation
    case installationProgress
    case launchVerification
}

public enum DCKDiscoveryMethod: String, Codable, Sendable {
    case bonjour
    case watchConnectivity
    case systemPaired
    case mock
    case manual
}

public struct DCKDeviceIdentifier: Codable, Hashable, Sendable {
    /// Public, non-secret identifier such as a Bonjour service name or a
    /// user-supplied device UDID. Portal never stores Apple pairing secrets.
    public let value: String
    public let source: String

    public init(value: String, source: String) {
        self.value = value
        self.source = source
    }
}

public struct DCKDeviceCapabilities: Codable, Sendable, Equatable {
    public let canDiscover: Bool
    public let canPairFromThisDevice: Bool
    public let canInstallAppsFromThisDevice: Bool
    public let requiresMacForInstallation: Bool
    public let canVerifyLaunch: Bool
    public let supportedOperations: [DCKConnectionCapability]
    public let notes: [String]

    public init(
        canDiscover: Bool,
        canPairFromThisDevice: Bool,
        canInstallAppsFromThisDevice: Bool,
        requiresMacForInstallation: Bool,
        canVerifyLaunch: Bool,
        supportedOperations: [DCKConnectionCapability],
        notes: [String] = []
    ) {
        self.canDiscover = canDiscover
        self.canPairFromThisDevice = canPairFromThisDevice
        self.canInstallAppsFromThisDevice = canInstallAppsFromThisDevice
        self.requiresMacForInstallation = requiresMacForInstallation
        self.canVerifyLaunch = canVerifyLaunch
        self.supportedOperations = supportedOperations
        self.notes = notes
    }

    public static func discoveryOnly(platform: DCKDevicePlatform, note: String) -> DCKDeviceCapabilities {
        DCKDeviceCapabilities(
            canDiscover: true,
            canPairFromThisDevice: false,
            canInstallAppsFromThisDevice: false,
            requiresMacForInstallation: platform != .iOS,
            canVerifyLaunch: false,
            supportedOperations: [.deviceInformation],
            notes: [note]
        )
    }
}

public struct DCKDevice: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let identifier: DCKDeviceIdentifier?
    public let name: String
    public let platform: DCKDevicePlatform
    public let model: String?
    public let osVersion: String?
    public var state: DCKDeviceState
    public var pairingStatus: DCKPairingStatus
    public var capabilities: DCKDeviceCapabilities
    public let discoveryMethod: DCKDiscoveryMethod
    public var lastSeen: Date
    public var lastConnected: Date?
    public let isMock: Bool

    public init(
        id: String = UUID().uuidString,
        identifier: DCKDeviceIdentifier? = nil,
        name: String,
        platform: DCKDevicePlatform,
        model: String? = nil,
        osVersion: String? = nil,
        state: DCKDeviceState = .discovered,
        pairingStatus: DCKPairingStatus = .unknown,
        capabilities: DCKDeviceCapabilities,
        discoveryMethod: DCKDiscoveryMethod,
        lastSeen: Date = Date(),
        lastConnected: Date? = nil,
        isMock: Bool = false
    ) {
        self.id = id
        self.identifier = identifier
        self.name = name
        self.platform = platform
        self.model = model
        self.osVersion = osVersion
        self.state = state
        self.pairingStatus = pairingStatus
        self.capabilities = capabilities
        self.discoveryMethod = discoveryMethod
        self.lastSeen = lastSeen
        self.lastConnected = lastConnected
        self.isMock = isMock
    }

    /// True only when the device is known to accept an application install
    /// session from this iPhone. Discovery alone never sets this.
    public var isInstallationCapableFromThisDevice: Bool {
        state == .installationCapable
            && pairingStatus == .paired
            && capabilities.canInstallAppsFromThisDevice
    }
}

public enum DCKConnectionState: Equatable, Sendable {
    case idle
    case discovering
    case discovered(count: Int)
    case awaitingUserAuthorization(deviceID: String, instructions: String)
    case pairing(deviceID: String)
    case connecting(deviceID: String)
    case connected(deviceID: String, capabilities: DCKDeviceCapabilities)
    case limited(deviceID: String, reason: String)
    case unsupported(reason: String)
    case failed(message: String)
}

public enum DCKPairingOutcome: Equatable, Sendable {
    case paired
    case userConfirmationRequired(instructions: String)
    case requiresDesktopTooling(String)
    case unsupported(String)
    case failed(String)
}

public enum DCKConnectionOutcome: Equatable, Sendable {
    case connected(capabilities: DCKDeviceCapabilities)
    case awaitingAuthorization(String)
    case unsupported(String)
    case failed(String)
}

public struct DCKDiagnostic: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let date: Date
    public let category: String
    public let message: String
    public let platform: DCKDevicePlatform?
    public let deviceID: String?
    public let operation: String
    public let suggestion: String?
    public let isRetryable: Bool

    public init(
        id: UUID = UUID(),
        date: Date = Date(),
        category: String,
        message: String,
        platform: DCKDevicePlatform? = nil,
        deviceID: String? = nil,
        operation: String,
        suggestion: String? = nil,
        isRetryable: Bool = false
    ) {
        self.id = id
        self.date = date
        self.category = category
        self.message = message
        self.platform = platform
        self.deviceID = deviceID
        self.operation = operation
        self.suggestion = suggestion
        self.isRetryable = isRetryable
    }

    public var sanitizedReport: String {
        var lines = ["[\(category)] \(message)"]
        if let platform { lines.append("Platform: \(platform.displayName)") }
        if let deviceID { lines.append("Device: \(deviceID)") }
        lines.append("Operation: \(operation)")
        if let suggestion { lines.append("Fix: \(suggestion)") }
        lines.append("Retryable: \(isRetryable)")
        return lines.joined(separator: "\n")
    }
}

/// Deterministic mock scenarios used for tests and simulator demonstrations.
/// Mock providers are never created by `DCKManager.live()`.
public enum DCKMockScenario: String, Codable, Sendable, CaseIterable {
    case success
    case noDevices
    case multipleDevices
    case authorizationRequired
    case incorrectPairingCode
    case connectionTimeout
    case deviceDisconnect
    case unsupportedInstallation
    case simulatedInstallSuccess
    case simulatedInstallFailure
}
