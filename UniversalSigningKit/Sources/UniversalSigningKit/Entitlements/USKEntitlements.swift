import Foundation

// MARK: - Entitlement value

public enum USKEntitlementValue: Codable, Sendable, Equatable {
    case string(String)
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case data(Data)
    case array([USKEntitlementValue])
    case dictionary([String: USKEntitlementValue])

    public init(any value: Any) {
        switch value {
        case let v as String: self = .string(v)
        case let v as Bool: self = .bool(v)
        case let v as Int: self = .integer(v)
        case let v as Double: self = .double(v)
        case let v as Data: self = .data(v)
        case let v as [Any]: self = .array(v.map { USKEntitlementValue(any: $0) })
        case let v as [String: Any]: self = .dictionary(v.mapValues { USKEntitlementValue(any: $0) })
        default: self = .string(String(describing: value))
        }
    }

    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    public var arrayValue: [USKEntitlementValue]? {
        if case .array(let value) = self { return value }
        return nil
    }

    public var anyValue: Any {
        switch self {
        case .string(let v): return v
        case .bool(let v): return v
        case .integer(let v): return v
        case .double(let v): return v
        case .data(let v): return v
        case .array(let v): return v.map(\.anyValue)
        case .dictionary(let v): return v.mapValues(\.anyValue)
        }
    }

    public var canonicalDescription: String {
        switch self {
        case .string(let v): return "s:\(v)"
        case .bool(let v): return "b:\(v)"
        case .integer(let v): return "i:\(v)"
        case .double(let v): return "d:\(v)"
        case .data(let v): return "x:\(v.base64EncodedString())"
        case .array(let v): return "a:[\(v.map(\.canonicalDescription).joined(separator: ","))]"
        case .dictionary(let v):
            return "d:{\(v.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value.canonicalDescription)" }.joined(separator: ","))}"
        }
    }
}

public typealias USKEntitlementDictionary = [String: USKEntitlementValue]

// MARK: - Parser

public enum USKEntitlementParser {
    public static func parse(plistData: Data) throws -> USKEntitlementDictionary {
        let object: Any
        do {
            object = try PropertyListSerialization.propertyList(from: plistData, options: [], format: nil)
        } catch {
            throw USKError(
                .entitlementMismatch,
                "The entitlements property list could not be read.",
                diagnosticDetail: error.localizedDescription,
                failedOperation: "Parse entitlements"
            )
        }
        guard let dictionary = object as? [String: Any] else {
            throw USKError(.entitlementMismatch, "The entitlements property list is not a dictionary.", failedOperation: "Parse entitlements")
        }
        return dictionary.mapValues { USKEntitlementValue(any: $0) }
    }

    public static func parse(dictionary: [String: Any]) -> USKEntitlementDictionary {
        dictionary.mapValues { USKEntitlementValue(any: $0) }
    }

    public static func plistData(from entitlements: USKEntitlementDictionary) throws -> Data {
        let raw = entitlements.mapValues(\.anyValue)
        return try PropertyListSerialization.data(fromPropertyList: raw, format: .xml, options: 0)
    }
}

// MARK: - Normalizer

public enum USKEntitlementNormalizer {
    /// Normalizes profile or binary entitlements for a target bundle and team.
    /// It never invents authorization: it only substitutes wildcards and team
    /// prefixes that the profile already grants.
    public static func normalize(
        _ entitlements: USKEntitlementDictionary,
        bundleIdentifier: String,
        teamIdentifier: String
    ) -> USKEntitlementDictionary {
        var result = entitlements
        let applicationID = "\(teamIdentifier).\(bundleIdentifier)"
        result["application-identifier"] = .string(applicationID)

        if let prefix = entitlements["com.apple.application-identifier"] {
            if case .string = prefix {
                result["com.apple.application-identifier"] = .string(applicationID)
            }
        }

        if let groups = entitlements["keychain-access-groups"]?.arrayValue {
            result["keychain-access-groups"] = .array(groups.map { value in
                guard let raw = value.stringValue else { return value }
                let parts = raw.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2 {
                    let suffix = parts[1] == "*" ? bundleIdentifier : String(parts[1])
                    return .string("\(teamIdentifier).\(suffix)")
                }
                if raw == "*" { return .string(applicationID) }
                return value
            })
        }

        if let domains = entitlements["com.apple.developer.associated-domains"]?.arrayValue {
            result["com.apple.developer.associated-domains"] = .array(domains.map { value in
                guard let raw = value.stringValue, raw.hasPrefix("applinks:*") else { return value }
                return .string("applinks:\(bundleIdentifier)")
            })
        }
        return result
    }
}

// MARK: - Validation / resolution

public struct USKEntitlementResolution: Sendable, Equatable {
    public let bundleIdentifier: String
    public let finalEntitlements: USKEntitlementDictionary
    public let authorized: [String]
    public let removed: [String]
    public let conflicts: [String]
    public let warnings: [String]
}

public enum USKEntitlementValidator {
    /// Returns the keys the profile authorizes for the bundle.
    public static func authorizedKeys(
        profileEntitlements: USKEntitlementDictionary,
        bundleIdentifier: String,
        teamIdentifier: String
    ) -> USKEntitlementDictionary {
        USKEntitlementNormalizer.normalize(profileEntitlements, bundleIdentifier: bundleIdentifier, teamIdentifier: teamIdentifier)
    }

    public static func validate(
        requested: USKEntitlementDictionary,
        authorized: USKEntitlementDictionary
    ) -> (authorized: [String], unauthorized: [String]) {
        var ok: [String] = []
        var bad: [String] = []
        for (key, value) in requested {
            guard let allowed = authorized[key] else {
                bad.append(key)
                continue
            }
            if _valueCompatible(requested: value, authorized: allowed) {
                ok.append(key)
            } else {
                bad.append(key)
            }
        }
        return (ok.sorted(), bad.sorted())
    }

    private static func _valueCompatible(requested: USKEntitlementValue, authorized: USKEntitlementValue) -> Bool {
        if requested == authorized { return true }
        switch (requested, authorized) {
        case (.array(let r), .array(let a)):
            // Every requested element must be covered by an authorized element
            // (authorized side may contain a wildcard string).
            return r.allSatisfy { item in
                a.contains { auth in
                    if item == auth { return true }
                    if case .string(let s) = item, case .string("*") = auth { return true }
                    return false
                }
            }
        case (.dictionary(let r), .dictionary(let a)):
            return r.allSatisfy { key, value in
                guard let auth = a[key] else { return false }
                return _valueCompatible(requested: value, authorized: auth)
            }
        default:
            return false
        }
    }
}

public enum USKEntitlementResolver {
    /// Merges the application's requested entitlements with the selected
    /// profile. Profile entitlements are the only source of authorization.
    public static func resolve(
        bundleIdentifier: String,
        teamIdentifier: String,
        profile: USKProvisioningProfile,
        requested: USKEntitlementDictionary
    ) throws -> USKEntitlementResolution {
        let profileEntitlements = profile.entitlements
        guard !profileEntitlements.isEmpty else {
            throw USKError(.invalidProvisioningProfile, "The provisioning profile has no entitlements.")
        }
        // Never substitute a different bundle identifier: reject first.
        guard profile.matchesBundleIdentifier(bundleIdentifier),
              let rawAppID = profileEntitlements["application-identifier"]?.stringValue,
              rawAppID == "\(teamIdentifier).\(bundleIdentifier)" || profile.isWildcard || rawAppID.hasSuffix(".\(bundleIdentifier)") || rawAppID == "*" else {
            throw USKError(
                .bundleIdentifierMismatch,
                "The provisioning profile does not authorize this bundle identifier.",
                diagnosticDetail: "Bundle \(bundleIdentifier), profile application-identifier \(profileEntitlements["application-identifier"]?.stringValue ?? "missing")",
                affectedBundle: bundleIdentifier,
                failedOperation: "Resolve entitlements"
            )
        }
        let authorized = USKEntitlementValidator.authorizedKeys(
            profileEntitlements: profileEntitlements,
            bundleIdentifier: bundleIdentifier,
            teamIdentifier: teamIdentifier
        )
        guard authorized["application-identifier"]?.stringValue == "\(teamIdentifier).\(bundleIdentifier)" else {
            throw USKError(
                .bundleIdentifierMismatch,
                "The provisioning profile does not authorize this bundle identifier.",
                diagnosticDetail: "Bundle \(bundleIdentifier), profile application-identifier \(authorized["application-identifier"]?.stringValue ?? "missing")",
                affectedBundle: bundleIdentifier,
                failedOperation: "Resolve entitlements"
            )
        }

        // Start from what the profile grants, then keep requested entitlements
        // that the profile authorizes.
        var final = authorized
        var removed: [String] = []
        var conflicts: [String] = []
        var warnings: [String] = []
        for (key, value) in requested where key != "application-identifier" && key != "com.apple.application-identifier" {
            guard let allowed = authorized[key] else {
                removed.append(key)
                if key == "get-task-allow" && value.boolValue == true {
                    conflicts.append(key)
                }
                continue
            }
            if USKEntitlementValidator.validate(requested: [key: value], authorized: [key: allowed]).unauthorized.isEmpty {
                final[key] = value
            } else {
                removed.append(key)
                conflicts.append(key)
            }
        }
        if final["get-task-allow"]?.boolValue == true && profile.isDistributionLike {
            warnings.append("The profile does not allow development signing (get-task-allow).")
        }
        return USKEntitlementResolution(
            bundleIdentifier: bundleIdentifier,
            finalEntitlements: final,
            authorized: final.keys.sorted(),
            removed: removed.sorted(),
            conflicts: conflicts.sorted(),
            warnings: warnings
        )
    }
}

public struct USKCapabilityCompatibilityEngine {
    public struct CapabilityIssue: Sendable, Equatable {
        public let key: String
        public let explanation: String
    }

    public init() {}

    public func issues(resolution: USKEntitlementResolution) -> [CapabilityIssue] {
        resolution.removed.map { key in
            let explanation: String
            switch key {
            case "com.apple.developer.networking.networkextension":
                explanation = "Network extensions need a matching profile capability."
            case "com.apple.developer.associated-domains":
                explanation = "Associated domains need to be enabled for the App ID."
            case "aps-environment":
                explanation = "Push notifications need a profile that authorizes APNs."
            case "com.apple.developer.healthkit":
                explanation = "HealthKit needs a profile with the HealthKit capability."
            case "com.apple.developer.workout":
                explanation = "Workout access needs a profile with the Workout capability."
            case "get-task-allow":
                explanation = "Debugger attachment is not authorized by this profile."
            default:
                explanation = "This capability is not authorized by the selected provisioning profile."
            }
            return CapabilityIssue(key: key, explanation: explanation)
        }
    }
}
