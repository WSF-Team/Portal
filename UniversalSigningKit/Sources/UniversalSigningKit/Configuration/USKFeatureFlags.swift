import Foundation

/// Independent feature flags. Every flag defaults to `false`. Portal must not
/// show a feature until its flag is enabled.
public enum USKFeatureFlags {
    public static let universalKey = USKConfiguration.featureFlagKey
    public static let watchKey = "com.Portal.WatchSigningKit.isEnabled"
    public static let tvKey = "com.Portal.TVSigningKit.isEnabled"
    public static let visionKey = "com.Portal.VisionSigningKit.isEnabled"
    public static let deviceConnectKey = "com.Portal.DeviceConnectKit.isEnabled"
    public static let guidedTutorialKey = "com.Portal.GuidedTutorialKit.isEnabled"
    public static let experimentalInstallationKey = "com.Portal.ExperimentalInstallation.isEnabled"

    public static var isUniversalEnabled: Bool { UserDefaults.standard.bool(forKey: universalKey) }
    public static var isWatchEnabled: Bool { UserDefaults.standard.bool(forKey: watchKey) }
    public static var isTVEnabled: Bool { UserDefaults.standard.bool(forKey: tvKey) }
    public static var isVisionEnabled: Bool { UserDefaults.standard.bool(forKey: visionKey) }
    public static var isDeviceConnectEnabled: Bool { UserDefaults.standard.bool(forKey: deviceConnectKey) }
    public static var isGuidedTutorialEnabled: Bool { UserDefaults.standard.bool(forKey: guidedTutorialKey) }
    public static var isExperimentalInstallationEnabled: Bool { UserDefaults.standard.bool(forKey: experimentalInstallationKey) }

    public static func isEnabled(_ key: String) -> Bool {
        UserDefaults.standard.bool(forKey: key)
    }

    public static func set(_ key: String, enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: key)
    }
}
