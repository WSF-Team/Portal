import Foundation

// MARK: - Configuration

public struct USKConfiguration: Sendable, Codable {
    public static let featureFlagKey = "com.Portal.UniversalSigningKit.isEnabled"

    public var maximumConcurrentOperations: Int
    public var maximumArchiveSize: UInt64
    public var requireVerifiedWatchInstallation: Bool
    public var keepTemporaryWorkspaces: Bool

    public init(
        maximumConcurrentOperations: Int = 2,
        maximumArchiveSize: UInt64 = 4 * 1024 * 1024 * 1024,
        requireVerifiedWatchInstallation: Bool = true,
        keepTemporaryWorkspaces: Bool = false
    ) {
        self.maximumConcurrentOperations = maximumConcurrentOperations
        self.maximumArchiveSize = maximumArchiveSize
        self.requireVerifiedWatchInstallation = requireVerifiedWatchInstallation
        self.keepTemporaryWorkspaces = keepTemporaryWorkspaces
    }

    /// The feature must stay disabled for production users until the required
    /// validation gates pass. The flag defaults to false.
    public static var isEnabled: Bool {
        UserDefaults.standard.bool(forKey: featureFlagKey)
    }

    public static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: featureFlagKey)
    }
}

