//
//  Support.swift
//  PortalCertificateTests
//
//  Test doubles and helpers for the Apple Account certificate subsystem tests.
//  These tests never contact Apple's services and never revoke real
//  certificates.
//

import Foundation
import Security
import XCTest

// MARK: - App stubs

// The certificate subsystem uses these app types. The test target compiles the
// subsystem sources without the app, so small stand-ins with the same shapes
// are provided here.

extension String {
	static func localized(_ name: String, arguments: CVarArg...) -> String {
		if arguments.isEmpty {
			return NSLocalizedString(name, comment: "")
		}
		return String(format: NSLocalizedString(name, comment: ""), arguments: arguments)
	}
}

struct AppleAccountTeam: Codable, Hashable, Identifiable, Sendable {
	var teamID: String
	var name: String
	var type: String?

	var id: String { teamID }
}

struct AppleAccountAuthSession: Codable {
	var teams: [AppleAccountTeam]
	var teamID: String
}

enum AppleAccountError: LocalizedError {
	case notSignedIn
	case cancelled
	case invalidCredentials(String?)
	case twoFactorRequired
	case network(String)
	case anisette(String)
	case apple(String)
	case developer(String)
	case certificate(String)
	case keychain(String)

	var errorDescription: String? {
		switch self {
		case .notSignedIn: return "Sign in with your Apple Account first."
		case .cancelled: return "The sign-in was cancelled."
		case .invalidCredentials(let message): return message ?? "Invalid credentials."
		case .twoFactorRequired: return "Apple needs the two-factor code."
		case .network(let message), .anisette(let message), .apple(let message),
			.developer(let message), .certificate(let message), .keychain(let message):
			return message
		}
	}
}

final class AppleDeveloperService: @unchecked Sendable {
	func listCertificates() async throws -> [PADeveloperCertificate] { [] }
	func requestDevelopmentCertificate(csrContent: String, machineName: String) async throws -> PADeveloperCertificate {
		throw PACertificateError.authenticationExpired("")
	}
	func revokeCertificate(serialNumber: String) async throws {}
	func provisioningProfile(
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data {
		Data()
	}
	func listTeams() async throws -> [AppleAccountTeam] { [] }
}

@MainActor
final class AppleAccountSigningManager {
	static let shared = AppleAccountSigningManager()
	func developerService() -> AppleDeveloperService? { nil }
}

final class PASigningSessionManager: @unchecked Sendable {
	static let shared = PASigningSessionManager()
	func makeDeveloperService(teamID: String) throws -> AppleDeveloperService {
		throw PACertificateError.authenticationExpired("")
	}
}

struct Certificate {
	var ExpirationDate: Date
	var TeamIdentifier: [String]
	var DeveloperCertificates: [Data]?
}

/// Stand-in for the app's provisioning profile reader. Tests pass profile
/// snapshots directly, so no profile file is decoded here.
final class CertificateReader {
	var decoded: Certificate?

	init(_ file: URL?) {
		decoded = nil
	}
}

// MARK: - Fixtures

func assertEqual<T: Equatable>(_ lhs: T, _ rhs: T, file: StaticString = #filePath, line: UInt = #line) {
	XCTAssertEqual(lhs, rhs, file: file, line: line)
}

func assertTrue(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
	XCTAssertTrue(value, file: file, line: line)
}

func assertFalse(_ value: Bool, file: StaticString = #filePath, line: UInt = #line) {
	XCTAssertFalse(value, file: file, line: line)
}

let freeTeam = AppleAccountTeam(teamID: "FREE123456", name: "Personal Team", type: "free")
let paidTeam = AppleAccountTeam(teamID: "PAID123456", name: "Example LLC", type: "company")
let individualTeam = AppleAccountTeam(teamID: "IND123456", name: "Example Person", type: "individual")

func makeDiagnostics() -> PACertificateDiagnostics {
	let suite = "PortalCertificateTests.\(UUID().uuidString)"
	let defaults = UserDefaults(suiteName: suite)!
	defaults.removePersistentDomain(forName: suite)
	return PACertificateDiagnostics(defaults: defaults, key: "diagnostics")
}

func makeIsolatedDefaults() -> UserDefaults {
	let suite = "PortalCertificateTests.\(UUID().uuidString)"
	let defaults = UserDefaults(suiteName: suite)!
	defaults.removePersistentDomain(forName: suite)
	return defaults
}

func makeCert(
	serial: String,
	teamID: String = freeTeam.teamID,
	name: String? = "Portal Development",
	status: String? = "Active",
	expiration: Date? = Date().addingTimeInterval(300 * 24 * 60 * 60),
	certificateData: Data? = nil
) -> PADeveloperCertificate {
	PADeveloperCertificate(
		certificateID: "CERT-\(serial)",
		serialNumber: serial,
		name: name,
		machineName: "Portal Mac",
		status: status,
		statusCode: nil,
		expirationDate: expiration,
		certificateData: certificateData,
		platform: "ios",
		certificateTypeName: "IOS_DEVELOPMENT",
		teamID: teamID
	)
}

func makeIdentity(
	uuid: String = "identity-uuid",
	teamID: String? = freeTeam.teamID,
	serial: String,
	certificateExpiration: Date? = Date().addingTimeInterval(300 * 24 * 60 * 60),
	profileExpiration: Date? = Date().addingTimeInterval(300 * 24 * 60 * 60),
	hasPrivateKey: Bool = true,
	isValidKeyPair: Bool = true,
	isRevoked: Bool = false,
	signedApps: [PASignedAppReference] = []
) -> PALocalSigningIdentity {
	PALocalSigningIdentity(
		certificateUUID: uuid,
		nickname: "Test Identity",
		teamID: teamID,
		profileExpiration: profileExpiration,
		certificateExpiration: certificateExpiration,
		certificateNotBefore: Date().addingTimeInterval(-30 * 24 * 60 * 60),
		certificateSerialNumber: serial,
		publicKeyFingerprint: nil,
		hasPrivateKey: hasPrivateKey,
		isValidKeyPair: isValidKeyPair,
		isRevoked: isRevoked,
		isImported: false,
		signedApps: signedApps,
		keyFilePath: nil
	)
}

// MARK: - Mock backend

/// In-memory developer service. Tests configure the answers; no network call
/// is made.
actor MockDeveloperBackend: PADeveloperBackend {
	private var certificates: [PADeveloperCertificate]
	private var createError: Error?
	private var revokeError: Error?
	private var listError: Error?
	private var profileError: Error?
	private var createResult: PADeveloperCertificate?
	private(set) var profileData = Data("mock-profile".utf8)

	private(set) var createCalls = 0
	private(set) var revokeCalls = 0
	private(set) var listCalls = 0
	private(set) var revokedSerials: [String] = []
	private(set) var profileRequests: [(name: String, bundleID: String, serials: [String])] = []

	init(certificates: [PADeveloperCertificate] = []) {
		self.certificates = certificates
	}

	func setCertificates(_ value: [PADeveloperCertificate]) { certificates = value }
	func setCreateError(_ error: Error?) { createError = error }
	func setRevokeError(_ error: Error?) { revokeError = error }
	func setListError(_ error: Error?) { listError = error }
	func setProfileError(_ error: Error?) { profileError = error }
	func setCreateResult(_ certificate: PADeveloperCertificate?) { createResult = certificate }

	func listCertificates(teamID: String) async throws -> [PADeveloperCertificate] {
		listCalls += 1
		if let listError { throw listError }
		return certificates
	}

	func createCertificate(teamID: String, csrContent: String, machineName: String) async throws -> PADeveloperCertificate {
		createCalls += 1
		if let createError { throw createError }
		let certificate = createResult ?? PADeveloperCertificate(
			certificateID: "CERT-NEW",
			serialNumber: "NEWCERT\(createCalls)",
			name: "Portal Development",
			machineName: machineName,
			status: "Active",
			statusCode: nil,
			expirationDate: Date().addingTimeInterval(365 * 24 * 60 * 60),
			certificateData: nil,
			platform: "ios",
			certificateTypeName: "IOS_DEVELOPMENT",
			teamID: teamID
		)
		if !certificates.contains(where: { $0.serialNumber == certificate.serialNumber }) {
			certificates.append(certificate)
		}
		return certificate
	}

	func revokeCertificate(serialNumber: String, teamID: String) async throws {
		revokeCalls += 1
		revokedSerials.append(serialNumber)
		if let revokeError { throw revokeError }
		if let index = certificates.firstIndex(where: { $0.serialNumber.caseInsensitiveCompare(serialNumber) == .orderedSame }) {
			certificates[index].status = "Revoked"
		}
	}

	func provisioningProfile(
		teamID: String,
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data {
		if let profileError { throw profileError }
		profileRequests.append((name, bundleID, certificateSerialNumbers))
		return profileData
	}

	func listTeams() async throws -> [AppleAccountTeam] {
		[freeTeam, paidTeam]
	}
}

// MARK: - Recorder

actor Recorder {
	private(set) var calls: [String] = []

	func record(_ name: String) {
		calls.append(name)
	}
}

// MARK: - Renewal actions helper

func makeRenewalActions(
	team: AppleAccountTeam?,
	signedIn: Bool = true,
	currentUUID: String?,
	identities: [PALocalSigningIdentity],
	recorder: Recorder,
	createUUID: String = "created-identity",
	adoptUUID: String? = nil,
	refreshProfileError: Error? = nil,
	createError: Error? = nil,
	authorizedRevocation: PALocalSigningIdentity? = nil
) -> PARenewalActions {
	PARenewalActions(
		isSignedIn: { signedIn },
		selectedTeam: { team },
		currentCertificateUUID: { currentUUID },
		loadLocalIdentities: { identities },
		refreshProfile: { _, _ in
			await recorder.record("refreshProfile")
			if let refreshProfileError { throw refreshProfileError }
		},
		createReplacement: { _ in
			await recorder.record("create")
			if let createError { throw createError }
			return createUUID
		},
		revokeAuthorized: { _, _ in
			await recorder.record("revokeAuthorized")
		},
		adopt: { uuid in
			await recorder.record("adopt:\(uuid)")
		},
		authorizedRevocationIdentity: { _, _ in
			authorizedRevocation
		}
	)
}

// MARK: - DER helper for the PKCS#8 test key

enum TestDER {
	static func length(_ count: Int) -> Data {
		if count < 0x80 { return Data([UInt8(count)]) }
		if count <= 0xFF { return Data([0x81, UInt8(count)]) }
		return Data([0x82, UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF)])
	}

	static func tlv(_ tag: UInt8, _ content: Data) -> Data {
		Data([tag]) + length(content.count) + content
	}

	/// Wraps a PKCS#1 RSA key in a PKCS#8 PrivateKeyInfo.
	static func pkcs8(fromPKCS1 pkcs1: Data) -> Data {
		let version = tlv(0x02, Data([0x00]))
		let rsaOID = tlv(0x06, Data([0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01]))
		let algorithm = tlv(0x30, rsaOID + tlv(0x05, Data()))
		let key = tlv(0x04, pkcs1)
		return tlv(0x30, version + algorithm + key)
	}
}
