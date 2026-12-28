//
//  AppleAccountSigningManager.swift
//  Portal
//
//  The Apple Account signing method: signs in with an Apple Account, asks Apple for a
//  development certificate, and makes a provisioning profile for each app that
//  is signed with it. The layers below it live in Portal/Backend/AppleAccount/.
//

import Foundation
import UIKit
import Security

/// The Apple Account this device signs with, what is remembered about it between
/// launches. The password is never stored.
struct AppleAccountInfo: Codable {
	var appleAccount: String
	var teamID: String
	var teamName: String
	var certificateUUID: String?
	var deviceUDID: String?
	var session: AppleAccountAuthSession?

	enum CodingKeys: String, CodingKey {
		// Saved data used the "appleID" key before the rename.
		case appleAccount = "appleID"
		case teamID, teamName, certificateUUID, deviceUDID, session
	}
}

/// Temporary storage for UDID before sign-in
struct PendingUDID: Codable {
	var udid: String
	var timestamp: Date
}

@MainActor
final class AppleAccountSigningManager: ObservableObject {
	static let shared = AppleAccountSigningManager()

	private let _key = "portal.appleAccount.account"
	private let _legacyKey = "portal.appleID.account"
	private let _pendingUDIDKey = "portal.appleAccount.pendingUDID"

	@Published private(set) var account: AppleAccountInfo?
	@Published private(set) var isWorking = false
	@Published private(set) var challenge: AppleAccountTwoFactorChallenge?
	/// The last certificate request's failure, kept so the view can show it
	/// next to the Request Certificate button.
	@Published private(set) var certificateError: String?
	/// The last certificate limit answer, kept for the Certificate Limit Reached
	/// recovery actions.
	@Published private(set) var quotaError: PACertificateError?
	/// UDID entered before sign-in, to be saved when sign-in completes
	@Published private(set) var pendingUDID: String?

	let anisette = AnisetteProvider()

	private lazy var _auth = AppleAccountAuth(anisette: anisette)

	init() {
		// The account record holds the developer token and session keys, so it
		// lives in the keychain. Older builds saved it in UserDefaults; move it.
		var data = PASecretStore.load(service: _key)
		if data == nil, let legacy = PASecretStore.load(service: _legacyKey) {
			data = legacy
			PASecretStore.save(legacy, service: _key)
			PASecretStore.delete(service: _legacyKey)
		}
		if data == nil,
		   let legacyData = UserDefaults.standard.data(forKey: _key) ?? UserDefaults.standard.data(forKey: _legacyKey) {
			data = legacyData
			PASecretStore.save(legacyData, service: _key)
			UserDefaults.standard.removeObject(forKey: _key)
			UserDefaults.standard.removeObject(forKey: _legacyKey)
		}
		if let data,
		   var saved = try? JSONDecoder().decode(AppleAccountInfo.self, from: data) {
			// A session saved before the token could be renewed cannot renew
			// itself. Ask for a fresh sign-in once.
			if let session = saved.session, session.idmsToken == nil || session.sessionKey == nil || session.context == nil {
				saved.session = nil
			}
			account = saved
		}
		
		// Load pending UDID if exists
		if let pendingData = UserDefaults.standard.data(forKey: _pendingUDIDKey),
		   let pending = try? JSONDecoder().decode(PendingUDID.self, from: pendingData) {
			pendingUDID = pending.udid
		}
	}

	// MARK: - State

	var isSignedIn: Bool {
		account?.session != nil
	}

	var teamName: String? {
		account?.teamName
	}

	var appleAccount: String? {
		account?.appleAccount
	}

	/// The certificate Apple gave this Apple Account, if one was made already.
	var certificate: CertificatePair? {
		guard let uuid = account?.certificateUUID else { return nil }
		return Storage.shared.getAllCertificates().first { $0.uuid == uuid }
	}

	private func _save() {
		guard let account else {
			PASecretStore.delete(service: _key)
			PASecretStore.delete(service: _legacyKey)
			return
		}
		if let data = try? JSONEncoder().encode(account) {
			PASecretStore.save(data, service: _key)
		}
	}

	// MARK: - Configuration for certificate management

	/// Sets or clears the local certificate Portal signs with for this account.
	func setCurrentCertificateUUID(_ uuid: String?) {
		guard account?.certificateUUID != uuid else { return }
		account?.certificateUUID = uuid
		_save()
	}

	/// A developer service on the current session, or nil when signed out.
	func developerService() -> AppleDeveloperService? {
		guard let account, let session = account.session else { return nil }
		let service = _makeService(session)
		service.teamID = account.teamID
		return service
	}

	/// Renews the developer token and saves the new session.
	func refreshDeveloperSession() async throws {
		guard var account, let session = account.session else {
			throw AppleAccountError.notSignedIn
		}
		let updated = try await AppleAccountTokenRefresher.refresh(session: session, anisette: anisette)
		account.session = updated
		self.account = account
		_save()
	}

	// MARK: - Sign in

	/// Signs in with an Apple Account. Apple often asks for a two-factor code: the
	/// answer then carries the prompt for it.
	func signIn(appleAccount: String, password: String) async throws -> AppleAccountSignInResult {
		isWorking = true
		defer { isWorking = false }

		let trimmed = appleAccount.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty, !password.isEmpty else {
			throw AppleAccountError.invalidCredentials(nil)
		}

		let result = try await _auth.signIn(appleAccount: trimmed, password: password)

		switch result {
		case .signedIn(let session):
			try await _finishSignIn(session)
			return .signedIn(session)
		case .needsTwoFactor(let prompt):
			challenge = prompt
			return .needsTwoFactor(prompt)
		}
	}

	/// Sends the two-factor code Apple asked for.
	func submit(code: String) async throws {
		isWorking = true
		defer { isWorking = false }

		let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
		guard trimmed.count >= 4 else {
			throw AppleAccountError.apple(.localized("Type the code Apple sent you."))
		}

		let session = try await _auth.submit(code: trimmed)
		try await _finishSignIn(session)
		challenge = nil
	}

	func sendCodeToDevices() async throws {
		challenge = try await _auth.sendCodeToDevices()
	}

	func sendCodeBySMS(numberID: Int) async throws {
		challenge = try await _auth.sendCodeBySMS(numberID: numberID)
	}

	func callNumber(numberID: Int) async throws {
		challenge = try await _auth.callNumber(numberID: numberID)
	}

	func resendCode() async throws {
		challenge = try await _auth.resendCode()
	}

	func cancelSignIn() {
		_auth.cancel()
		challenge = nil
	}

	private func _finishSignIn(_ session: AppleAccountAuthSession) async throws {
		var session = session

		// Apple's developer service lists the teams this Apple Account can sign
		// with. A free Apple Account is on one.
		let service = _makeService(session)
		let teams = try await service.listTeams()
		session.teams = teams

		let remembered = account?.teamID ?? ""
		let team = teams.first { $0.teamID == remembered } ?? teams.first
		guard let team else {
			throw AppleAccountError.developer(.localized("This Apple Account is not on a developer team."))
		}
		session.teamID = team.teamID
		service.teamID = team.teamID

		// Use pending UDID if available, otherwise use existing or automatic
		var deviceUDID = account?.deviceUDID ?? Self.deviceUDID()
		if let pending = pendingUDID, !pending.isEmpty {
			deviceUDID = pending
			// Clear pending UDID after using it
			pendingUDID = nil
			UserDefaults.standard.removeObject(forKey: _pendingUDIDKey)
		}

		account = AppleAccountInfo(
			appleAccount: session.appleAccount,
			teamID: team.teamID,
			teamName: team.name,
			certificateUUID: account?.certificateUUID,
			deviceUDID: deviceUDID,
			session: session
		)
		_save()

		// Right after a sign-in, ask Apple for the first certificate.
		Task { await _autoCreateCertificate() }
	}

	/// The certificate request made automatically after sign-in. A failure is
	/// kept in `certificateError` so the view can offer a retry.
	private func _autoCreateCertificate() async {
		guard certificate == nil, !isWorking else { return }
		do {
			_ = try await createCertificate()
		} catch {
			certificateError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
			if let error = error as? PACertificateError, error.isQuotaError {
				quotaError = error
			}
		}
	}

	/// A developer service that renews the Apple token when it expires and
	/// saves the new session, so later launches keep working.
	private func _makeService(_ session: AppleAccountAuthSession) -> AppleDeveloperService {
		AppleDeveloperService(session: session, anisette: anisette) { [weak self] current in
			guard let self else {
				throw AppleAccountError.developer(.localized(AppleAccountTokenRefresher.expiredMessage))
			}
			let updated = try await AppleAccountTokenRefresher.refresh(session: current, anisette: self.anisette)
			self.account?.session = updated
			self._save()
			return updated
		}
	}

	func selectTeam(_ team: AppleAccountTeam) {
		guard var account, var session = account.session else { return }
		session.teamID = team.teamID
		account.teamID = team.teamID
		account.teamName = team.name
		account.session = session
		self.account = account
		_save()
	}

	func setDeviceUDID(_ udid: String) {
		let trimmedUDID = udid.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmedUDID.isEmpty else { return }
		
		// If signed in, save directly to account
		if var account {
			// A UDID is set once: the provisioning profile is tied to it, so it
			// can't be changed for this device afterwards.
			if let existing = account.deviceUDID, !existing.isEmpty { return }
			account.deviceUDID = trimmedUDID
			self.account = account
			_save()
			pendingUDID = nil
			UserDefaults.standard.removeObject(forKey: _pendingUDIDKey)
			return
		}
		
		// Not signed in yet - save as pending
		pendingUDID = trimmedUDID
		let pending = PendingUDID(udid: trimmedUDID, timestamp: Date())
		if let data = try? JSONEncoder().encode(pending) {
			UserDefaults.standard.set(data, forKey: _pendingUDIDKey)
		}
	}

	func signOut() {
		_auth.cancel()
		account?.session = nil
		account?.certificateUUID = nil
		account = nil
		challenge = nil
		certificateError = nil
		pendingUDID = nil
		quotaError = nil
		anisette.invalidateIdentity()
		// Signing out only forgets the account on this device. Certificates on
		// Apple's servers are not revoked here.
		PASecretStore.delete(service: _key)
		PASecretStore.delete(service: _legacyKey)
		UserDefaults.standard.removeObject(forKey: _pendingUDIDKey)
	}

	// MARK: - Certificate

	/// Returns the signing identity for this Apple Account. Portal reuses a
	/// valid local identity when it can, and asks Apple for a certificate only
	/// when it cannot.
	@discardableResult
	func createCertificate() async throws -> CertificatePair {
		guard account != nil, account?.session != nil else {
			throw AppleAccountError.notSignedIn
		}

		certificateError = nil
		isWorking = true
		defer { isWorking = false }

		do {
			let pair = try await PACertificateManager.shared.ensureCertificate()
			quotaError = nil
			return pair
		} catch let error as PACertificateError {
			certificateError = error.errorDescription
			if error.isQuotaError {
				quotaError = error
			}
			throw error
		} catch {
			certificateError = error.localizedDescription
			throw error
		}
	}

	/// Whether the Automatic Certificates toggle is on. On by default.
	static var automaticCertificatesEnabled: Bool {
		UserDefaults.standard.object(forKey: automaticCertificatesKey) as? Bool ?? true
	}

	static let automaticCertificatesKey = "portal.automaticCertificates"

	/// Runs the automatic renewal check. It evaluates the certificate and the
	/// provisioning profile separately, reuses valid identities, and respects
	/// Apple's certificate limit answers. Runs at launch, when the app returns
	/// to the foreground, and from the background refresh task when the system
	/// allows it.
	func generateNewFreeCertificate() async {
		guard Self.automaticCertificatesEnabled, isSignedIn, !isWorking else { return }

		let outcome = await PACertificateManager.shared.performAutomaticRenewal(trigger: .foreground)
		switch outcome.kind {
		case .quotaBlocked(let error):
			quotaError = error
			certificateError = error.errorDescription
		case .failed(let error):
			certificateError = error.errorDescription
		case .renewed, .profileRefreshed, .upToDate, .skipped:
			quotaError = nil
			certificateError = nil
		}
	}

	// MARK: - Signing

	/// The bundle identifier an app gets when it is signed with this Apple Account.
	/// A free Apple Account's profile covers one App ID, so it is the app's own with
	/// the team's ID added, as SideInstaller, AltStore and SideStore do.
	func signingIdentifier(for bundleID: String) -> String {
		let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
		guard let teamID = account?.teamID, !teamID.isEmpty else { return bundleID }
		guard !bundleID.isEmpty, !bundleID.hasSuffix(".\(teamID)") else { return bundleID }
		return "\(bundleID).\(teamID)"
	}

	/// Makes the provisioning profile for `identifier` and puts it on `cert`,
	/// where the signing code reads it from.
	func provisionProfile(for identifier: String, cert: CertificatePair) async throws {
		guard let account, let session = account.session else {
			throw AppleAccountError.notSignedIn
		}

		let udid = (account.deviceUDID ?? Self.deviceUDID() ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

		isWorking = true
		defer { isWorking = false }

		let service = _makeService(session)
		service.teamID = account.teamID

		let profile = try await service.provisioningProfile(
			name: "Portal",
			bundleID: identifier,
			certificateSerialNumbers: [],
			deviceUDIDs: udid.isEmpty ? [] : [udid]
		)

		guard let destination = Storage.shared.getFile(.provision, from: cert) else {
			throw AppleAccountError.certificate(.localized("The certificate has no provisioning profile to replace."))
		}

		try profile.write(to: destination)

		if let decoded = CertificateReader(destination).decoded {
			cert.expiration = decoded.ExpirationDate
			Storage.shared.saveContext()
		}
	}

	// MARK: - Device

	/// This device's UDID, read from the provisioning profile Portal itself was
	/// installed with.
	static func deviceUDID() -> String? {
		guard
			let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
			let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
			let start = data.range(of: Data("<?xml".utf8)),
			let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.count),
			let plist = try? PropertyListSerialization.propertyList(
				from: data[start.lowerBound..<end.upperBound],
				format: nil
			) as? [String: Any],
			let devices = plist["ProvisionedDevices"] as? [String]
		else {
			return nil
		}

		return devices.first
	}

	private static var machineName: String {
		UIDevice.current.name.isEmpty ? "Portal" : UIDevice.current.name
	}

	/// The App ID the certificate is first made with; signing an app makes its
	/// own.
	private static let bootstrapBundleID = "com.portal.appleid"
}
