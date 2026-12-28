//
//  PACertificateModels.swift
//  Portal
//
//  Value types for the Apple Account certificate management subsystem. Nothing
//  here holds private keys, passwords, or session tokens.
//

import Foundation

// MARK: - Status

/// Status shown for a development certificate. A status is only used when it
/// comes from reliable local or Apple-side data.
enum PACertificateStatus: String, Codable, CaseIterable, Hashable, Sendable {
	case active = "Active"
	case expired = "Expired"
	case revoked = "Revoked"
	case inUse = "Currently in Use"
	case privateKeyUnavailable = "Private Key Unavailable"
	case renewalRequired = "Renewal Required"

	var title: String {
		String.localized(rawValue)
	}

	var systemImage: String {
		switch self {
		case .active: return "checkmark.seal.fill"
		case .expired: return "clock.badge.exclamationmark"
		case .revoked: return "xmark.octagon.fill"
		case .inUse: return "checkmark.circle.fill"
		case .privateKeyUnavailable: return "key.slash"
		case .renewalRequired: return "arrow.triangle.2.circlepath"
		}
	}

	/// Order used when several statuses apply to one certificate.
	var sortOrder: Int {
		switch self {
		case .revoked: return 0
		case .expired: return 1
		case .inUse: return 2
		case .privateKeyUnavailable: return 3
		case .renewalRequired: return 4
		case .active: return 5
		}
	}
}

// MARK: - Account type and capabilities

/// The kind of Apple developer team, as Apple reports it.
enum PACertificateAccountType: Codable, Hashable, Sendable {
	case free
	case individual
	case organization
	case unknown(String?)

	var displayName: String {
		switch self {
		case .free:
			return String.localized("Free (Personal Team)")
		case .individual:
			return String.localized("Paid (Individual)")
		case .organization:
			return String.localized("Paid (Organization)")
		case .unknown(let raw):
			return raw?.isEmpty == false ? raw! : String.localized("Unknown")
		}
	}

	var isPersonalTeam: Bool {
		if case .free = self { return true }
		return false
	}

	static func resolve(team: AppleAccountTeam) -> PACertificateAccountType {
		let raw = team.type ?? ""
		switch raw.lowercased() {
		case "free", "personal", "personal team", "person_team":
			return .free
		case "individual":
			return .individual
		case "company", "organization", "org":
			return .organization
		default:
			return .unknown(team.type)
		}
	}
}

/// What Portal can do for a team through Apple's authenticated developer
/// services. Free Personal Teams follow the same developer services API, but
/// Apple's website and some account features are not available to them.
struct PACertificateCapabilities: Codable, Hashable, Sendable {
	var accountType: PACertificateAccountType
	var canListCertificates: Bool
	var canCreateDevelopmentCertificate: Bool
	var canRevokeDevelopmentCertificate: Bool
	var canManageProvisioningProfiles: Bool
	var canRegisterDevices: Bool
	var canUseDeveloperWebsite: Bool
	var limitationNote: String?

	static func make(for team: AppleAccountTeam) -> PACertificateCapabilities {
		let type = PACertificateAccountType.resolve(team: team)
		return PACertificateCapabilities(
			accountType: type,
			canListCertificates: true,
			canCreateDevelopmentCertificate: true,
			canRevokeDevelopmentCertificate: true,
			canManageProvisioningProfiles: true,
			canRegisterDevices: true,
			canUseDeveloperWebsite: !type.isPersonalTeam,
			limitationNote: type.isPersonalTeam
				? String.localized("A Personal Team is managed here through Apple's developer services. Apple's developer website is not available for free accounts. Apple decides the certificate limit and Portal shows Apple's answer.")
				: nil
		)
	}
}

// MARK: - Server certificate

/// A development certificate as Apple's `listAllDevelopmentCerts` returns it.
struct PADeveloperCertificate: Codable, Hashable, Identifiable, Sendable {
	var certificateID: String
	var serialNumber: String
	var name: String?
	var machineName: String?
	/// Apple's status string, for example "Active".
	var status: String?
	var statusCode: Int?
	var expirationDate: Date?
	/// DER encoded X.509 certificate, when Apple sends it.
	var certificateData: Data?
	var platform: String?
	var certificateTypeName: String?
	var teamID: String

	var id: String {
		certificateID.isEmpty ? serialNumber : certificateID
	}

	var displayName: String {
		if let name, !name.isEmpty { return name }
		if let machineName, !machineName.isEmpty { return machineName }
		if !serialNumber.isEmpty { return serialNumber }
		return String.localized("Development Certificate")
	}

	/// Whether Apple's own answer marks the certificate as revoked.
	var isServerRevoked: Bool {
		let status = (status ?? "").lowercased()
		return status.contains("revoked") || status.contains("invalid")
	}

	/// Whether the certificate can sign iOS development builds. Certificates
	/// without a type or platform are kept, since Apple does not always fill
	/// those fields.
	var isDevelopmentCompatible: Bool {
		let platform = (platform ?? "").lowercased()
		if !platform.isEmpty, platform != "ios", !platform.contains("ios") {
			return false
		}
		let type = (certificateTypeName ?? "").lowercased()
		if type.contains("distribution") || type.contains("push") || type.contains("pass") {
			return false
		}
		return true
	}

	var certificateTypeDisplayName: String {
		if let type = certificateTypeName, !type.isEmpty {
			return type.replacingOccurrences(of: "_", with: " ").capitalized
		}
		if let platform, !platform.isEmpty, platform.lowercased() != "ios" {
			return "\(platform.uppercased()) Development"
		}
		return String.localized("iOS Development")
	}
}

// MARK: - Local identity

struct PASignedAppReference: Codable, Hashable, Sendable {
	var uuid: String
	var name: String
	var identifier: String
}

/// A plain snapshot of a stored `CertificatePair`, made on the main thread.
struct PALocalCertificateSnapshot: Sendable {
	var uuid: String
	var nickname: String?
	var password: String?
	var keyFileURL: URL?
	var profileURL: URL?
	var profileExpiration: Date?
	var teamID: String?
	var isRevoked: Bool
	var isImported: Bool
	var signedApps: [PASignedAppReference]
}

/// A signing identity Portal has on this device, inspected off the main thread.
/// The fingerprint is a SHA-256 of the public key; it is not secret.
struct PALocalSigningIdentity: Sendable, Hashable {
	var certificateUUID: String
	var nickname: String?
	var teamID: String?
	var profileExpiration: Date?
	var certificateExpiration: Date?
	var certificateNotBefore: Date?
	var certificateSerialNumber: String?
	var publicKeyFingerprint: String?
	var hasPrivateKey: Bool
	var isValidKeyPair: Bool
	var isRevoked: Bool
	var isImported: Bool
	var signedApps: [PASignedAppReference]
	var keyFilePath: String?

	/// Whether this identity can sign, and can be reused, if the team matches.
	var isUsable: Bool {
		hasPrivateKey && isValidKeyPair && !isRevoked
	}
}

// MARK: - Combined record for the interface

/// A server certificate combined with what Portal knows about it locally.
struct PACertificateRecord: Identifiable, Hashable, Sendable {
	var certificate: PADeveloperCertificate
	var teamName: String?
	var localIdentity: PALocalSigningIdentity?
	var statuses: Set<PACertificateStatus>
	/// Certificate creation date, from the X.509 certificate when available.
	var creationDate: Date?
	var expirationDate: Date?
	var signedApps: [PASignedAppReference]

	var id: String { certificate.id }

	var hasLocalPrivateKey: Bool {
		guard let identity = localIdentity else { return false }
		return identity.isUsable
	}

	var isCurrentlyUsed: Bool {
		statuses.contains(.inUse)
	}

	var statusList: [PACertificateStatus] {
		statuses.sorted { $0.sortOrder < $1.sortOrder }
	}

	func remainingValidity(now: Date = Date()) -> TimeInterval? {
		guard let expirationDate else { return nil }
		return expirationDate.timeIntervalSince(now)
	}
}

// MARK: - Reuse resolution

enum PAIdentityResolution: Sendable {
	/// An existing certificate and its private key can sign for this team.
	case reusable(certificate: PADeveloperCertificate, identity: PALocalSigningIdentity)
	/// A valid certificate exists on Apple's side, but Portal has no usable
	/// private key for it.
	case certificateWithoutPrivateKey(PADeveloperCertificate)
	/// No valid certificate is listed for the team.
	case none

	var reusableRecord: (certificate: PADeveloperCertificate, identity: PALocalSigningIdentity)? {
		if case .reusable(let certificate, let identity) = self {
			return (certificate, identity)
		}
		return nil
	}
}
