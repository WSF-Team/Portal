//
//  PACertificateStore.swift
//  Portal
//
//  Holds inspected local signing identities and builds the combined
//  certificate records the interface shows. Apple's list is the source for
//  certificate status and dates; local files are the source for private key
//  availability and signed applications.
//

import Foundation

actor PACertificateStore {
	private var _identities: [PALocalSigningIdentity] = []

	init(identities: [PALocalSigningIdentity] = []) {
		self._identities = identities
	}

	func setIdentities(_ identities: [PALocalSigningIdentity]) {
		_identities = identities
	}

	func identities() -> [PALocalSigningIdentity] {
		_identities
	}

	/// Inspects the local certificate snapshots (reads key files and
	/// profiles) off the main thread and keeps the result.
	@discardableResult
	func reload(from snapshots: [PALocalCertificateSnapshot]) -> [PALocalSigningIdentity] {
		let loaded = PACertificateIdentityResolver.loadIdentities(from: snapshots)
		_identities = loaded
		return loaded
	}

	/// The local identity that belongs to `certificate`, including the team
	/// check. Returns nil when Portal has no matching private key.
	func identity(for certificate: PADeveloperCertificate) -> PALocalSigningIdentity? {
		_match(certificate, in: _identities)
	}

	func identity(uuid: String) -> PALocalSigningIdentity? {
		_identities.first { $0.certificateUUID == uuid }
	}

	private func _match(_ certificate: PADeveloperCertificate, in identities: [PALocalSigningIdentity]) -> PALocalSigningIdentity? {
		let certificateFingerprint = certificate.certificateData.flatMap {
			PACertificateIdentityResolver.publicKeyFingerprint(certificateData: $0)
		}

		let candidates = identities.filter { identity in
			// A key that belongs to another team is not a match.
			if let teamID = identity.teamID, !teamID.isEmpty, teamID != certificate.teamID {
				return false
			}
			if let certificateFingerprint, let fingerprint = identity.publicKeyFingerprint {
				return certificateFingerprint == fingerprint
			}
			if !certificate.serialNumber.isEmpty,
			   let serial = identity.certificateSerialNumber,
			   !serial.isEmpty {
				return certificate.serialNumber.caseInsensitiveCompare(serial) == .orderedSame
			}
			return false
		}

		return candidates.sorted { lhs, rhs in
			if lhs.isUsable != rhs.isUsable { return lhs.isUsable }
			if lhs.signedApps.count != rhs.signedApps.count { return lhs.signedApps.count > rhs.signedApps.count }
			return lhs.certificateUUID < rhs.certificateUUID
		}.first
	}

	// MARK: - Records

	func makeRecords(
		inventory: [PADeveloperCertificate],
		teamID: String,
		teamName: String?,
		currentCertificateUUID: String?,
		now: Date = Date()
	) -> [PACertificateRecord] {
		inventory.map { certificate in
			let identity = _match(certificate, in: _identities)

			let decoded = certificate.certificateData.flatMap {
				PACertificateIdentityResolver.certificateValidity(certificateData: $0)
			}
			let creationDate = decoded?.notBefore
			let expirationDate = certificate.expirationDate ?? decoded?.notAfter
			let serverRevoked = certificate.isServerRevoked
			let localRevoked = identity?.isRevoked == true
			let revoked = serverRevoked || localRevoked
			let expired = !revoked && (expirationDate.map { $0 <= now } ?? false)
			let renewalRequired = !revoked && !expired && (expirationDate.map { $0 <= now.addingTimeInterval(PACertificateIdentityResolver.renewalWindow) } ?? false)

			var statuses: Set<PACertificateStatus> = []
			if revoked {
				statuses.insert(.revoked)
			} else if expired {
				statuses.insert(.expired)
			} else {
				statuses.insert(.active)
				if renewalRequired {
					statuses.insert(.renewalRequired)
				}
			}

			let hasUsableKey = identity?.isUsable == true && identity?.teamID == teamID
			if !hasUsableKey {
				statuses.insert(.privateKeyUnavailable)
			}

			let isCurrent = currentCertificateUUID != nil
				&& identity?.certificateUUID == currentCertificateUUID
				&& hasUsableKey
				&& !revoked
				&& !expired
			if isCurrent {
				statuses.insert(.inUse)
			}

			return PACertificateRecord(
				certificate: certificate,
				teamName: teamName,
				localIdentity: identity,
				statuses: statuses,
				creationDate: creationDate,
				expirationDate: expirationDate,
				signedApps: identity?.signedApps ?? []
			)
		}
	}

	// MARK: - Reuse

	/// Chooses an existing signing identity that can be reused for `teamID`.
	/// `minimumRemainingValidity` lets renewal require more life than a normal
	/// signing operation does.
	func resolution(
		inventory: [PADeveloperCertificate],
		teamID: String,
		teamName: String?,
		currentCertificateUUID: String?,
		minimumRemainingValidity: TimeInterval = 0,
		now: Date = Date()
	) -> PAIdentityResolution {
		let records = makeRecords(
			inventory: inventory,
			teamID: teamID,
			teamName: teamName,
			currentCertificateUUID: currentCertificateUUID,
			now: now
		)
		let threshold = now.addingTimeInterval(minimumRemainingValidity)

		let reusable = records.filter { record in
			guard
				let identity = record.localIdentity,
				identity.isUsable,
				identity.teamID == teamID,
				record.certificate.isDevelopmentCompatible,
				!record.statuses.contains(.revoked),
				!record.statuses.contains(.expired),
				let expiration = record.expirationDate,
				expiration > threshold
			else {
				return false
			}
			return true
		}.sorted { lhs, rhs in
			let lhsCurrent = lhs.localIdentity?.certificateUUID == currentCertificateUUID
			let rhsCurrent = rhs.localIdentity?.certificateUUID == currentCertificateUUID
			if lhsCurrent != rhsCurrent { return lhsCurrent }
			if lhs.signedApps.count != rhs.signedApps.count { return lhs.signedApps.count > rhs.signedApps.count }
			return (lhs.expirationDate ?? .distantFuture) > (rhs.expirationDate ?? .distantFuture)
		}

		if let first = reusable.first, let identity = first.localIdentity {
			return .reusable(certificate: first.certificate, identity: identity)
		}

		if let withoutKey = records.first(where: { record in
			guard
				record.certificate.isDevelopmentCompatible,
				!record.statuses.contains(.revoked),
				!record.statuses.contains(.expired)
			else {
				return false
			}
			return !record.hasLocalPrivateKey
		}) {
			return .certificateWithoutPrivateKey(withoutKey.certificate)
		}

		return .none
	}
}
