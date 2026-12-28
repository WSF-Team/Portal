//
//  PACertificateIdentityImportExport.swift
//  Portal
//
//  Validates an imported .p12 signing identity and exports a Portal-managed
//  identity as a password-protected .p12. Account passwords and session tokens
//  are never part of an export.
//

import Foundation
import Security

struct PAValidatedIdentity: Sendable {
	var certificateSerialNumber: String
	var publicKeyFingerprint: String
	var expirationDate: Date?
	var commonName: String?
	var teamID: String
	var teamName: String
}

struct PAImportedIdentity: Sendable {
	var validation: PAValidatedIdentity
	var provisioningProfileData: Data
	var team: AppleAccountTeam
}

actor PACertificateIdentityImportExport {
	private let _service: PACertificateService
	private let _diagnostics: PACertificateDiagnostics

	init(service: PACertificateService, diagnostics: PACertificateDiagnostics = .shared) {
		self._service = service
		self._diagnostics = diagnostics
	}

	/// Checks integrity, private key presence, key/certificate compatibility,
	/// expiration, team association, and signing compatibility. Apple's
	/// certificate list for the selected team is used to confirm the team.
	func validate(
		data: Data,
		password: String,
		team: AppleAccountTeam,
		now: Date = Date()
	) async throws -> (validation: PAValidatedIdentity, matched: PADeveloperCertificate) {
		guard !data.isEmpty else {
			throw PACertificateError.importFailed(.localized("The selected .p12 file is empty."))
		}

		var items: CFArray?
		var options: [String: Any] = [kSecImportExportPassphrase as String: password]
		#if targetEnvironment(macCatalyst)
		if #available(macCatalyst 18.0, *) {
			options[kSecImportToMemoryOnly as String] = true
		}
		#endif
		let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
		switch status {
		case errSecSuccess:
			break
		case errSecAuthFailed, errSecPkcs12VerifyFailure:
			throw PACertificateError.importFailed(.localized("The password is not correct for this .p12 file."))
		case errSecDecode:
			throw PACertificateError.importFailed(.localized("This file is not a valid .p12 file."))
		default:
			throw PACertificateError.importFailed(.localized("Portal could not read this .p12 file (error \(status))."))
		}

		guard
			let first = (items as? [[String: Any]])?.first,
			let identityRef = first[kSecImportItemIdentity as String]
		else {
			throw PACertificateError.importFailed(.localized("The .p12 file does not contain a certificate with its private key."))
		}

		let identity = identityRef as! SecIdentity

		var privateKey: SecKey?
		guard SecIdentityCopyPrivateKey(identity, &privateKey) == errSecSuccess, let privateKey else {
			throw PACertificateError.importFailed(.localized("The .p12 file does not contain a private key."))
		}
		guard PACertificateIdentityResolver.isSigningCompatible(key: privateKey) else {
			throw PACertificateError.importFailed(.localized("Portal's signer supports RSA development certificates only. This private key is not supported."))
		}

		var certificateRef: SecCertificate?
		guard SecIdentityCopyCertificate(identity, &certificateRef) == errSecSuccess, let certificateRef else {
			throw PACertificateError.importFailed(.localized("The .p12 file does not contain a certificate."))
		}
		let certificateDER = SecCertificateCopyData(certificateRef) as Data
		let commonName = SecCertificateCopySubjectSummary(certificateRef) as String?

		let validity = PACertificateIdentityResolver.certificateValidity(certificateData: certificateDER)
		if let notAfter = validity?.notAfter, notAfter <= now {
			throw PACertificateError.importFailed(.localized("This certificate has expired. Import a valid certificate or create one for the selected team."))
		}

		guard PACertificateIdentityResolver.verifyKeyPair(privateKey: privateKey, certificateDER: certificateDER) else {
			throw PACertificateError.invalidSigningIdentity(.localized("The private key does not belong to the certificate in this .p12 file."))
		}

		guard let fingerprint = PACertificateIdentityResolver.publicKeyFingerprint(certificateData: certificateDER) else {
			throw PACertificateError.invalidSigningIdentity(.localized("Portal could not read the certificate's public key."))
		}
		let serial = PACertificateIdentityResolver.certificateSerialNumber(certificateData: certificateDER) ?? ""

		// Team association: Apple's list for the selected team is authoritative.
		let inventory: [PADeveloperCertificate]
		do {
			inventory = try await _service.inventory(teamID: team.teamID, forceRefresh: true)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .list)
		}

		guard let matched = inventory.first(where: { candidate in
			if let data = candidate.certificateData,
			   let candidateFingerprint = PACertificateIdentityResolver.publicKeyFingerprint(certificateData: data) {
				return candidateFingerprint == fingerprint
			}
			return !candidate.serialNumber.isEmpty
				&& !serial.isEmpty
				&& candidate.serialNumber.caseInsensitiveCompare(serial) == .orderedSame
		}) else {
			throw PACertificateError.invalidSigningIdentity(
				.localized("This certificate does not belong to the selected developer team (%@). Only a development certificate listed for that team can be imported.", arguments: team.name)
			)
		}

		if matched.isServerRevoked {
			throw PACertificateError.certificateRevoked(serialNumber: matched.serialNumber)
		}

		let validation = PAValidatedIdentity(
			certificateSerialNumber: matched.serialNumber.isEmpty ? serial : matched.serialNumber,
			publicKeyFingerprint: fingerprint,
			expirationDate: matched.expirationDate ?? validity?.notAfter,
			commonName: commonName,
			teamID: team.teamID,
			teamName: team.name
		)
		_diagnostics.recordCreation(outcome: "validated import", code: nil, detail: "team \(team.teamID)")
		return (validation, matched)
	}

	/// Validates the .p12 and fetches the provisioning profile that covers the
	/// certificate for this device.
	func prepareImport(
		data: Data,
		password: String,
		team: AppleAccountTeam,
		deviceUDID: String,
		now: Date = Date()
	) async throws -> PAImportedIdentity {
		let (validation, _) = try await validate(data: data, password: password, team: team, now: now)
		let udid = deviceUDID.trimmingCharacters(in: .whitespacesAndNewlines)
		let profile: Data
		do {
			profile = try await _service.provisioningProfile(
				teamID: team.teamID,
				name: "Portal",
				bundleID: "com.portal.appleid",
				certificateSerialNumbers: [validation.certificateSerialNumber],
				deviceUDIDs: udid.isEmpty ? [] : [udid]
			)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .profile)
		}
		return PAImportedIdentity(validation: validation, provisioningProfileData: profile, team: team)
	}

	/// Exports a local signing identity as a password-protected .p12.
	func exportPKCS12(
		certificate: PADeveloperCertificate,
		keyFileURL: URL,
		keyPassword: String,
		exportPassword: String
	) throws -> Data {
		guard exportPassword.count >= 8 else {
			throw PACertificateError.exportFailed(.localized("Choose an export password with at least 8 characters."))
		}
		guard let certificateDER = certificate.certificateData, !certificateDER.isEmpty else {
			throw PACertificateError.exportFailed(.localized("Apple did not send the certificate data for this certificate, so Portal cannot export it."))
		}

		let material = PACertificateIdentityResolver.inspect(keyFileURL: keyFileURL, password: keyPassword)
		guard material.hasPrivateKey, let privateKey = material.privateKey else {
			throw PACertificateError.missingPrivateKey(certificateName: certificate.displayName)
		}
		guard PACertificateIdentityResolver.isSigningCompatible(key: privateKey) else {
			throw PACertificateError.exportFailed(.localized("Portal's signer supports RSA identities only."))
		}
		guard PACertificateIdentityResolver.verifyKeyPair(privateKey: privateKey, certificateDER: certificateDER) else {
			throw PACertificateError.invalidSigningIdentity(.localized("The stored private key does not match this certificate."))
		}

		var error: Unmanaged<CFError>?
		guard let pkcs1 = SecKeyCopyExternalRepresentation(privateKey, &error) as Data? else {
			throw PACertificateError.exportFailed(.localized("Portal could not read the private key for export."))
		}

		do {
			return try PAPKCS12Writer.makePKCS12(
				certificateDER: certificateDER,
				privateKeyPKCS1: pkcs1,
				password: exportPassword,
				friendlyName: certificate.displayName
			)
		} catch {
			throw PACertificateError.exportFailed(error.localizedDescription)
		}
	}
}
