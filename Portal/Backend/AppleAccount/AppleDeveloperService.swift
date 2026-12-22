//
//  AppleDeveloperService.swift
//  Portal
//
//  Talks to Apple's developer portal, the way Xcode does: the QH65B2 plist
//  endpoints under developerservices2.apple.com. A signed-in Apple Account can list
//  its teams, register this device, add the App ID of an app, ask for a
//  development certificate for a CSR and download the provisioning profile
//  that covers them.
//

import Foundation

struct AppleAccountCertificate {
	var serialNumber: String
	var name: String?
	var certificateData: Data
}

final class AppleDeveloperService {
	private var _session: AppleAccountAuthSession
	private let _anisette: AnisetteProvider
	/// Renews the developer token when Apple says the session expired.
	private let _refresh: (@MainActor (AppleAccountAuthSession) async throws -> AppleAccountAuthSession)?

	/// The team that signs. Falls back to the first team the account is on.
	var teamID: String

	private static let _sessionExpired = "Apple session expired."
	private static let _expiredMessage = "Your Apple session has expired. Sign out, then sign in again with your Apple Account."

	init(
		session: AppleAccountAuthSession,
		anisette: AnisetteProvider,
		refresh: (@MainActor (AppleAccountAuthSession) async throws -> AppleAccountAuthSession)? = nil
	) {
		self._session = session
		self._anisette = anisette
		self._refresh = refresh
		self.teamID = session.teamID
	}

	private var _resolvedTeamID: String {
		get throws {
			let team = teamID
			guard !team.isEmpty else {
				throw AppleAccountError.developer(.localized("Choose the Apple Account team to sign with."))
			}
			return team
		}
	}
}

// MARK: - Teams

extension AppleDeveloperService {
	/// The teams the account is on, as Apple lists them.
	func listTeams() async throws -> [AppleAccountTeam] {
		let response = try await _send("listTeams", deviceType: "")
		guard let teams = response["teams"] as? [[String: Any]] else {
			throw AppleAccountError.developer(.localized("Apple did not send a list of teams for this Apple Account."))
		}

		return teams.compactMap { team in
			guard let id = team["teamId"] as? String else { return nil }
			return AppleAccountTeam(
				teamID: id,
				name: (team["name"] as? String) ?? id,
				type: team["type"] as? String
			)
		}
	}
}

// MARK: - Devices

extension AppleDeveloperService {
	/// Registers this device with the team, if it isn't registered already.
	/// Apple refuses a profile for a device the team doesn't know (error 8220).
	func registerDevice(name: String, udid: String) async throws {
		let udid = udid.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !udid.isEmpty else {
			throw AppleAccountError.developer(.localized("This device's UDID could not be found."))
		}

		let registered = try await _devices()
		if registered.contains(where: { ($0["deviceNumber"] as? String)?.caseInsensitiveCompare(udid) == .orderedSame }) {
			return
		}

		let teamID = try _resolvedTeamID
		do {
			_ = try await _send("addDevice", body: [
				"teamId": teamID,
				"name": name.isEmpty ? "Portal" : name,
				"deviceNumber": udid
			])
		} catch AppleAccountError.developer(let message) {
			// 7401: the device limit of a free account is reached.
			if message.contains("7401") || message.lowercased().contains("maximum number of devices") {
				throw AppleAccountError.developer(.localized("This Apple Account already has the maximum number of devices. Remove one on the Apple Developer website first."))
			}
			throw AppleAccountError.developer(message)
		}
	}

	private func _devices() async throws -> [[String: Any]] {
		let teamID = try _resolvedTeamID
		let response = try await _send("listDevices", body: ["teamId": teamID])
		return (response["devices"] as? [[String: Any]]) ?? []
	}
}

// MARK: - App IDs

extension AppleDeveloperService {
	/// Adds the App ID for `bundleID`, unless the team has it already. Apple
	/// gives a free Apple Account ten of them.
	func ensureAppID(bundleID: String, name: String) async throws {
		_ = try await _appIDID(for: bundleID, name: name)
	}

	private func _appIDID(for bundleID: String, name: String) async throws -> String {
		let identifier = _appIdentifier(for: bundleID)

		if let existing = try await _appIDs().first(where: {
			($0["identifier"] as? String)?.caseInsensitiveCompare(identifier) == .orderedSame
		}), let id = existing["appIdId"] as? String {
			return id
		}

		let teamID = try _resolvedTeamID
		do {
			let response = try await _send("addAppId", body: [
				"teamId": teamID,
				"identifier": identifier,
				"name": Self._normalizedAppName(name.isEmpty ? bundleID : name)
			])
			guard let appID = response["appId"] as? [String: Any], let id = appID["appIdId"] as? String else {
				throw AppleAccountError.developer(.localized("Apple did not answer with the new App ID."))
			}
			return id
		} catch AppleAccountError.developer(let message) {
			if message.contains("8140") || message.lowercased().contains("maximum number of app ids") {
				throw AppleAccountError.developer(.localized("This Apple Account already has the maximum number of App IDs. Delete one on the Apple Developer website first."))
			}
			throw AppleAccountError.developer(message)
		}
	}

	private func _appIDs() async throws -> [[String: Any]] {
		let teamID = try _resolvedTeamID
		let response = try await _send("listAppIds", body: ["teamId": teamID])
		return (response["appIds"] as? [[String: Any]]) ?? []
	}

	/// A free account's profile covers one App ID, so an app signs with its
	/// bundle ID suffixed by the team's, as SideInstaller, AltStore and
	/// SideStore do.
	private func _appIdentifier(for bundleID: String) -> String {
		let bundleID = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
		let team = (try? _resolvedTeamID) ?? teamID
		guard !team.isEmpty, !bundleID.hasSuffix(".\(team)") else { return bundleID }
		return "\(bundleID).\(team)"
	}

	/// Apple refuses anything but letters and digits in an App ID's name.
	private static func _normalizedAppName(_ name: String) -> String {
		let normalized = name.filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
		return normalized.isEmpty ? "App" : normalized
	}
}

// MARK: - Certificates

extension AppleDeveloperService {
	/// Asks Apple for a development certificate for `csrContent` (a PEM CSR)
	/// and reads the certificate back out of the team's list.
	func requestDevelopmentCertificate(csrContent: String, machineName: String) async throws -> AppleAccountCertificate {
		let teamID = try _resolvedTeamID
		let response: [String: Any]
		do {
			response = try await _send("submitDevelopmentCSR", body: [
				"teamId": teamID,
				"csrContent": csrContent,
				"machineName": machineName,
				"machineId": UUID().uuidString.uppercased()
			])
		} catch AppleAccountError.developer(let message) {
			// 7460: a free Apple Account has two certificates at most.
			if message.contains("7460") || message.lowercased().contains("maximum number of certificates") {
				throw AppleAccountError.developer(.localized("This Apple Account already has the maximum number of certificates. Revoke one on the Apple Developer website first, then try again."))
			}
			// 7801 and friends: Apple refuses the CSR itself.
			if message.lowercased().contains("csr") {
				throw AppleAccountError.developer(.localized("Apple refused the certificate request. Try again in a moment."))
			}
			throw AppleAccountError.developer(message)
		}

		guard
			let request = response["certRequest"] as? [String: Any],
			let requestID = request["certRequestId"] as? String
		else {
			throw AppleAccountError.developer(.localized("Apple did not answer with a certificate request."))
		}

		// The certificate shows up in the team's list a moment after the CSR.
		var lastError: Error = AppleAccountError.developer(.localized("Apple did not send the new certificate."))
		for attempt in 0..<5 {
			if attempt > 0 {
				try? await Task.sleep(nanoseconds: 2_000_000_000)
			}

			do {
				let certificates = try await _certificates()
				if let match = certificates.first(where: {
					($0["certificateId"] as? String) == requestID
				}), let data = Self._certificateData(match) {
					return AppleAccountCertificate(
						serialNumber: (match["serialNumber"] as? String) ?? "",
						name: (match["name"] as? String) ?? (match["machineName"] as? String),
						certificateData: data
					)
				}
			} catch {
				lastError = error
			}
		}

		throw lastError
	}

	/// Revokes one of the team's development certificates.
	func revokeCertificate(serialNumber: String) async throws {
		let teamID = try _resolvedTeamID
		do {
			_ = try await _send("revokeDevelopmentCert", body: [
				"teamId": teamID,
				"serialNumber": serialNumber
			])
		} catch {
			// The platform endpoint only revokes its own kind of certificate;
			// Xcode's cross-platform ones are deleted by ID.
			guard
				let certificate = try await _certificates().first(where: {
					($0["serialNumber"] as? String)?.caseInsensitiveCompare(serialNumber) == .orderedSame
				}),
				let id = certificate["certificateId"] as? String
			else {
				throw error
			}
			try await _deleteCertificate(id: id)
		}
	}

	private func _deleteCertificate(id: String) async throws {
		let teamID = try _resolvedTeamID
		let url = URL(string: "https://developerservices2.apple.com/services/QH65B2/ios/deleteDevelopmentCert.action?clientId=XABBG36SBA")!
		var request = URLRequest(url: url)
		request.httpMethod = "POST"
		request.httpBody = try JSONSerialization.data(withJSONObject: [
			"teamId": teamID,
			"certificateId": id
		])
		request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
		request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
		try await _applyHeaders(to: &request)

		let (data, http) = try await AppleAccountHTTP.data(for: request)
		guard (200..<300).contains(http.statusCode) else {
			throw AppleAccountError.developer(.localized("Apple could not revoke the certificate (HTTP \(http.statusCode))."))
		}

		let response = try AppleAccountPlist.object(from: data)
		if let code = Self._integer(response["resultCode"]), code != 0 {
			let result = (response["resultString"] as? String) ?? ""
			let userMessage = (response["userString"] as? String) ?? result
			throw AppleAccountError.developer(Self._message(userMessage, code: code))
		}
	}

	private func _certificates() async throws -> [[String: Any]] {
		let teamID = try _resolvedTeamID
		let response = try await _send("listAllDevelopmentCerts", body: ["teamId": teamID])
		return (response["certificates"] as? [[String: Any]]) ?? []
	}

	private static func _certificateData(_ certificate: [String: Any]) -> Data? {
		if let data = certificate["certContent"] as? Data {
			return data
		}
		if let base64 = certificate["certContent"] as? String {
			return Data(base64Encoded: base64)
		}
		return nil
	}
}

// MARK: - Provisioning profiles

extension AppleDeveloperService {
	/// Registers `deviceUDIDs` with the team, makes sure the App ID for
	/// `bundleID` exists, and downloads the team's profile for it. The profile
	/// covers the team's certificates and its registered devices.
	func provisioningProfile(
		name: String,
		bundleID: String,
		certificateSerialNumbers: [String],
		deviceUDIDs: [String]
	) async throws -> Data {
		for udid in deviceUDIDs where !udid.isEmpty {
			try await registerDevice(name: name.isEmpty ? "Portal" : name, udid: udid)
		}

		if !certificateSerialNumbers.isEmpty {
			let serialNumbers = try await _certificates().compactMap { $0["serialNumber"] as? String }
			let wanted = certificateSerialNumbers.map { $0.uppercased() }
			let found = serialNumbers.contains { serial in
				wanted.contains { $0 == serial.uppercased() || $0.hasSuffix(serial.uppercased()) || serial.uppercased().hasSuffix($0) }
			}
			guard found else {
				throw AppleAccountError.developer(.localized("The certificate is not on this Apple Account's team yet. Wait a moment and try again."))
			}
		}

		let appIDID = try await _appIDID(for: bundleID, name: name.isEmpty ? bundleID : name)

		let teamID = try _resolvedTeamID
		let response = try await _send("downloadTeamProvisioningProfile", body: [
			"teamId": teamID,
			"appIdId": appIDID
		])

		guard let profile = response["provisioningProfile"] as? [String: Any] else {
			throw AppleAccountError.developer(.localized("Apple did not send a provisioning profile."))
		}

		if let data = profile["encodedProfile"] as? Data {
			return data
		}
		if let base64 = profile["encodedProfile"] as? String, let data = Data(base64Encoded: base64) {
			return data
		}

		throw AppleAccountError.developer(.localized("The provisioning profile Apple sent could not be read."))
	}
}

// MARK: - Requests

extension AppleDeveloperService {
	private static let _baseURL = "https://developerservices2.apple.com/services/QH65B2/"

	private func _endpoint(_ name: String, deviceType: String) -> URL {
		// An empty device type asks the cross-platform endpoint, as listTeams
		// needs.
		let segment = deviceType.isEmpty ? "" : "\(deviceType)/"
		return URL(string: "\(Self._baseURL)\(segment)\(name).action?clientId=XABBG36SBA")!
	}

	private func _send(
		_ name: String,
		body: [String: Any]? = nil,
		deviceType: String = "ios"
	) async throws -> [String: Any] {
		// Renew a token that is about to run out before Apple refuses it.
		if let expiry = _session.tokenExpiry, expiry.timeIntervalSinceNow < 600 {
			try? await _renewSession()
		}

		do {
			return try await _performSend(name, body: body, deviceType: deviceType)
		} catch AppleAccountError.developer(let message) where message == Self._sessionExpired {
			try await _renewSession()
			return try await _performSend(name, body: body, deviceType: deviceType)
		}
	}

	private func _renewSession() async throws {
		guard let refresh = _refresh else {
			throw AppleAccountError.developer(.localized(Self._expiredMessage))
		}
		do {
			_session = try await refresh(_session)
		} catch {
			let detail = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
			throw AppleAccountError.developer("\(Self._expiredMessage) (\(detail))")
		}
	}

	private func _performSend(
		_ name: String,
		body: [String: Any]?,
		deviceType: String
	) async throws -> [String: Any] {
		var payload: [String: Any] = [
			"clientId": "XABBG36SBA",
			"protocolVersion": "QH65B2",
			"requestId": UUID().uuidString.uppercased(),
			"userLocale": ["en_US"]
		]
		for (key, value) in body ?? [:] {
			payload[key] = value
		}

		let data = try AppleAccountPlist.data(payload)
		var request = AppleAccountHTTP.post(
			_endpoint(name, deviceType: deviceType),
			body: data,
			contentType: "text/x-xml-plist",
			headers: [:]
		)
		try await _applyHeaders(to: &request)

		let (responseData, http) = try await AppleAccountHTTP.data(for: request)
		guard (200..<300).contains(http.statusCode) else {
			if http.statusCode == 401 {
				throw AppleAccountError.developer(Self._sessionExpired)
			}
			throw AppleAccountError.developer(.localized("Apple's developer service answered HTTP \(http.statusCode)."))
		}

		let response = try AppleAccountPlist.object(from: responseData)

		if let code = Self._integer(response["resultCode"]), code != 0 {
			// 1100: Apple no longer takes the developer token.
			if code == 1100 {
				throw AppleAccountError.developer(Self._sessionExpired)
			}
			let result = (response["resultString"] as? String) ?? ""
			let userMessage = (response["userString"] as? String) ?? result
			throw AppleAccountError.developer(Self._message(userMessage, code: code))
		}

		return response
	}

	/// The anisette headers Apple's developer service expects, plus the token
	/// of the developer session and the account it belongs to.
	private func _applyHeaders(to request: inout URLRequest) async throws {
		let headers = try await _anisette.headers(using: _session.anisetteIdentity)
		headers.apply(to: &request)
		request.setValue("14.2 (14C18)", forHTTPHeaderField: "X-Xcode-Version")
		request.setValue("com.apple.gs.xcode.auth", forHTTPHeaderField: "X-Apple-App-Info")
		request.setValue(_session.token, forHTTPHeaderField: "X-Apple-GS-Token")
		request.setValue(_session.adsid, forHTTPHeaderField: "X-Apple-I-Identity-Id")
		request.setValue("text/x-xml-plist", forHTTPHeaderField: "Content-Type")
		request.setValue("text/x-xml-plist", forHTTPHeaderField: "Accept")
	}

	private static func _integer(_ value: Any?) -> Int? {
		if let value = value as? Int { return value }
		if let value = value as? String { return Int(value) }
		return nil
	}

	private static func _message(_ message: String, code: Int) -> String {
		let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else {
			return .localized("Apple refused the request (error \(code)).")
		}
		return "\(trimmed) (\(code))"
	}
}
