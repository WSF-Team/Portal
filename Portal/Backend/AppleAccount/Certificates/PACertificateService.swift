//
//  PACertificateService.swift
//  Portal
//
//  Authenticated Apple developer service operations for certificates. A
//  backend protocol keeps Apple's network layer replaceable for tests. The
//  actor caches the certificate inventory, deduplicates in-flight reads, and
//  never retries a mutation without confirming the previous result.
//

import Foundation

// MARK: - Backend

protocol PADeveloperBackend: Sendable {
	func listCertificates(teamID: String) async throws -> [PADeveloperCertificate]
	func createCertificate(teamID: String, csrContent: String, machineName: String) async throws -> PADeveloperCertificate
	func revokeCertificate(serialNumber: String, teamID: String) async throws
	func provisioningProfile(
		teamID: String,
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data
	func listTeams() async throws -> [AppleAccountTeam]
}

/// The live backend: `AppleDeveloperService` on the signed-in Apple Account
/// session, with anisette headers and automatic developer token renewal.
struct PALiveDeveloperBackend: PADeveloperBackend {
	func listCertificates(teamID: String) async throws -> [PADeveloperCertificate] {
		do {
			let service = try await _service(teamID: teamID)
			return try await service.listCertificates()
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .list)
		}
	}

	func createCertificate(teamID: String, csrContent: String, machineName: String) async throws -> PADeveloperCertificate {
		do {
			let service = try await _service(teamID: teamID)
			return try await service.requestDevelopmentCertificate(csrContent: csrContent, machineName: machineName)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .create)
		}
	}

	func revokeCertificate(serialNumber: String, teamID: String) async throws {
		do {
			let service = try await _service(teamID: teamID)
			try await service.revokeCertificate(serialNumber: serialNumber)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .revoke)
		}
	}

	func provisioningProfile(
		teamID: String,
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data {
		do {
			let service = try await _service(teamID: teamID)
			return try await service.provisioningProfile(
				name: name,
				bundleID: bundleID,
				certificateSerialNumbers: certificateSerialNumbers,
				deviceUDIDs: deviceUDIDs
			)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .profile)
		}
	}

	func listTeams() async throws -> [AppleAccountTeam] {
		do {
			let service = try await MainActor.run {
				guard let service = AppleAccountSigningManager.shared.developerService() else {
					throw PACertificateError.authenticationExpired("")
				}
				return service
			}
			return try await service.listTeams()
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .teams)
		}
	}

	private func _service(teamID: String) async throws -> AppleDeveloperService {
		try await MainActor.run {
			try PASigningSessionManager.shared.makeDeveloperService(teamID: teamID)
		}
	}
}

// MARK: - Service

actor PACertificateService {
	struct CachedInventory {
		let certificates: [PADeveloperCertificate]
		let refreshedAt: Date
	}

	private let _backend: any PADeveloperBackend
	private let _diagnostics: PACertificateDiagnostics
	private let _cacheLifetime: TimeInterval

	private var _cache: [String: CachedInventory] = [:]
	private var _inFlightList: [String: Task<[PADeveloperCertificate], Error>] = [:]

	init(
		backend: any PADeveloperBackend,
		diagnostics: PACertificateDiagnostics = .shared,
		cacheLifetime: TimeInterval = 30
	) {
		self._backend = backend
		self._diagnostics = diagnostics
		self._cacheLifetime = cacheLifetime
	}

	/// The team's development certificates. Uses a short cache unless
	/// `forceRefresh` is true. Concurrent reads for the same team share one
	/// request. A cancelled caller stops waiting; the shared read finishes and
	/// fills the cache.
	func inventory(
		teamID: String,
		forceRefresh: Bool = false,
		now: Date = Date()
	) async throws -> [PADeveloperCertificate] {
		if !forceRefresh, let cached = _cache[teamID], now.timeIntervalSince(cached.refreshedAt) < _cacheLifetime {
			return cached.certificates
		}

		if let existing = _inFlightList[teamID] {
			return try await existing.value
		}

		let backend = _backend
		let task = Task<[PADeveloperCertificate], Error> {
			do {
				return try await backend.listCertificates(teamID: teamID)
			} catch {
				throw PACertificateErrorHandler.classify(error, operation: .list)
			}
		}
		_inFlightList[teamID] = task
		defer { _inFlightList[teamID] = nil }

		do {
			let certificates = try await task.value
			_cache[teamID] = CachedInventory(certificates: certificates, refreshedAt: Date())
			_diagnostics.recordInventoryRefresh(teamID: teamID, count: certificates.count)
			return certificates
		} catch {
			throw error
		}
	}

	func cachedInventory(teamID: String) -> CachedInventory? {
		_cache[teamID]
	}

	func invalidate(teamID: String) {
		_cache[teamID] = nil
	}

	/// Submits one certificate request. The mutation is sent once. A read-only
	/// inventory refresh runs afterwards to confirm the result.
	func createCertificate(teamID: String, csrContent: String, machineName: String) async throws -> PADeveloperCertificate {
		let certificate: PADeveloperCertificate
		do {
			certificate = try await _backend.createCertificate(teamID: teamID, csrContent: csrContent, machineName: machineName)
		} catch {
			_ = try? await inventory(teamID: teamID, forceRefresh: true)
			throw PACertificateErrorHandler.classify(error, operation: .create)
		}

		invalidate(teamID: teamID)
		// Confirm the new certificate is listed before the caller stores it.
		if let listed = try? await inventory(teamID: teamID, forceRefresh: true),
		   let match = listed.first(where: { Self.matches($0, certificate) }) {
			return match
		}
		return certificate
	}

	/// Sends one revocation request. Confirmation is done by the revocation
	/// manager with a fresh inventory read.
	func revokeCertificate(serialNumber: String, teamID: String) async throws {
		do {
			try await _backend.revokeCertificate(serialNumber: serialNumber, teamID: teamID)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .revoke)
		}
		invalidate(teamID: teamID)
	}

	func provisioningProfile(
		teamID: String,
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data {
		do {
			return try await _backend.provisioningProfile(
				teamID: teamID,
				name: name,
				bundleID: bundleID,
				certificateSerialNumbers: certificateSerialNumbers,
				deviceUDIDs: deviceUDIDs
			)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .profile)
		}
	}

	func listTeams() async throws -> [AppleAccountTeam] {
		do {
			return try await _backend.listTeams()
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .teams)
		}
	}

	static func matches(_ lhs: PADeveloperCertificate, _ rhs: PADeveloperCertificate) -> Bool {
		if !lhs.certificateID.isEmpty, !rhs.certificateID.isEmpty {
			if lhs.certificateID == rhs.certificateID { return true }
		}
		if !lhs.serialNumber.isEmpty, !rhs.serialNumber.isEmpty {
			return lhs.serialNumber.caseInsensitiveCompare(rhs.serialNumber) == .orderedSame
		}
		return false
	}
}
