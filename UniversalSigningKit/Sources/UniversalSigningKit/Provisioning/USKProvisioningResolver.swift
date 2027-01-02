import Foundation

// MARK: - Resolver and manager

public final class USKProvisioningResolver: @unchecked Sendable {
    public init() {}

    public func resolve(
        bundleIdentifier: String,
        platform: USKPlatform,
        certificate: USKCertificateIdentity,
        profiles: [USKProvisioningProfile],
        requiredDeviceIDs: [String] = [],
        date: Date = Date()
    ) throws -> USKProfileMatch {
        try USKProfileMatchingEngine.match(
            bundleIdentifier: bundleIdentifier,
            platform: platform,
            certificate: certificate,
            profiles: profiles,
            requiredDeviceIDs: requiredDeviceIDs,
            date: date
        )
    }

    /// Resolves profiles for several bundles (for example an iOS companion and
    /// its embedded watch app) with one load of profiles.
    public func resolveAll(
        bundles: [(bundleIdentifier: String, platform: USKPlatform, requiredDeviceIDs: [String])],
        certificate: USKCertificateIdentity,
        profiles: [USKProvisioningProfile],
        date: Date = Date()
    ) throws -> [String: USKProfileMatch] {
        var result: [String: USKProfileMatch] = [:]
        for bundle in bundles {
            result[bundle.bundleIdentifier] = try resolve(
                bundleIdentifier: bundle.bundleIdentifier,
                platform: bundle.platform,
                certificate: certificate,
                profiles: profiles,
                requiredDeviceIDs: bundle.requiredDeviceIDs,
                date: date
            )
        }
        return result
    }
}

public final class USKProvisioningManager: @unchecked Sendable {
    private let lock = NSLock()
    private var _profiles: [USKProvisioningProfile] = []
    public let resolver: USKProvisioningResolver

    public init(resolver: USKProvisioningResolver = USKProvisioningResolver()) {
        self.resolver = resolver
    }

    @discardableResult
    public func importProfile(data: Data) throws -> USKProvisioningProfile {
        let profile = try USKProvisioningParser.parse(data: data)
        try USKProvisioningValidator.validate(profile)
        lock.lock()
        _profiles.removeAll { $0.uuid == profile.uuid }
        _profiles.append(profile)
        lock.unlock()
        return profile
    }

    @discardableResult
    public func importProfile(url: URL) throws -> USKProvisioningProfile {
        try importProfile(data: try Data(contentsOf: url))
    }

    public func profiles() -> [USKProvisioningProfile] {
        lock.lock()
        defer { lock.unlock() }
        return _profiles
    }

    public func removeProfile(uuid: String) {
        lock.lock()
        _profiles.removeAll { $0.uuid == uuid }
        lock.unlock()
    }

    public func removeAll() {
        lock.lock()
        _profiles.removeAll()
        lock.unlock()
    }

    public func summaries() -> [USKProvisioningSummary] {
        profiles().map { profile in
            USKProvisioningSummary(
                uuid: profile.uuid,
                name: profile.name,
                applicationIdentifier: profile.applicationIdentifier,
                teamIdentifier: profile.teamIdentifiers.first,
                expirationDate: profile.expirationDate,
                isExpired: profile.isExpired,
                isWildcard: profile.isWildcard,
                deviceCount: profile.provisionedDevices?.count,
                provisionsAllDevices: profile.provisionsAllDevices
            )
        }
    }
}

public struct USKProvisioningSummary: Codable, Hashable, Sendable, Identifiable {
    public var id: String { uuid }
    public let uuid: String
    public let name: String?
    public let applicationIdentifier: String?
    public let teamIdentifier: String?
    public let expirationDate: Date
    public let isExpired: Bool
    public let isWildcard: Bool
    public let deviceCount: Int?
    public let provisionsAllDevices: Bool
}
