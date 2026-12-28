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
	/// The team's development certificates, as Apple returns them.
	func listCertificates() async throws -> [PADeveloperCertificate] {
		let teamID = try _resolvedTeamID
		let response: [String: Any]
		do {
			response = try await _send("listAllDevelopmentCerts", body: ["teamId": teamID])
		} catch AppleAccountError.developer(let message) {
			throw PACertificateErrorHandler.classifyMessage(message, operation: .list)
		}

		let raw = (response["certificates"] as? [[String: Any]]) ?? []
		return raw.compactMap { Self._certificate(from: $0, teamID: teamID) }
	}

	/// Asks Apple for a development certificate for `csrContent` (a PEM CSR)
	/// and reads the certificate back out of the team's list.
	func requestDevelopmentCertificate(csrContent: String, machineName: String) async throws -> PADeveloperCertificate {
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
			throw PACertificateErrorHandler.classifyMessage(message, operation: .create)
		}

		guard let request = response["certRequest"] as? [String: Any] else {
			throw PACertificateError.certificateCreationFailed(
				code: nil,
				message: .localized("Apple did not answer with a certificate request.")
			)
		}

		let requestID = (request["certRequestId"] as? String) ?? ""
		let requestSerial = (request["serialNum"] as? String)
			?? (request["serialNumber"] as? String)
			?? (request["serialNumDecimal"] as? String)
			?? ""

		// The certificate shows up in the team's list a moment after the CSR.
		var lastError: Error = PACertificateError.certificateCreationFailed(
			code: nil,
			message: .localized("Apple did not send the new certificate.")
		)
		for attempt in 0..<5 {
			if attempt > 0 {
				try? await Task.sleep(nanoseconds: 2_000_000_000)
			}

			do {
				let certificates = try await listCertificates()
				if let match = certificates.first(where: { candidate in
					(!requestID.isEmpty && candidate.certificateID == requestID)
						|| (!requestSerial.isEmpty && candidate.serialNumber.caseInsensitiveCompare(requestSerial) == .orderedSame)
						|| (!requestID.isEmpty && candidate.serialNumber.caseInsensitiveCompare(requestID) == .orderedSame)
				}) {
					return PADeveloperCertificate(
						certificateID: match.certificateID.isEmpty ? requestID : match.certificateID,
						serialNumber: match.serialNumber.isEmpty
							? ((request["serialNum"] as? String) ?? requestSerial)
							: match.serialNumber,
						name: match.name ?? (request["name"] as? String),
						machineName: match.machineName ?? (request["machineName"] as? String) ?? machineName,
						status: match.status ?? "Active",
						statusCode: match.statusCode,
						expirationDate: match.expirationDate ?? Self._date(request["expirationDate"]),
						certificateData: match.certificateData,
						platform: match.platform ?? (request["csrPlatform"] as? String),
						certificateTypeName: match.certificateTypeName ?? Self._certificateTypeName(request["certificateType"]),
						teamID: teamID
					)
				}
			} catch {
				lastError = error
			}
		}

		throw lastError
	}

	/// Revokes one of the team's development certificates. Apple's platform
	/// endpoint revokes its own kind of certificate; Xcode's cross-platform
	/// certificates are deleted by ID.
	func revokeCertificate(serialNumber: String) async throws {
		let teamID = try _resolvedTeamID
		let serial = serialNumber.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !serial.isEmpty else {
			throw PACertificateError.certificateRevocationFailed(
				code: nil,
				message: .localized("The certificate has no serial number.")
			)
		}

		do {
			_ = try await _send("revokeDevelopmentCert", body: [
				"teamId": teamID,
				"serialNumber": serial
			])
			return
		} catch AppleAccountError.developer(let message) {
			let mapped = PACertificateErrorHandler.classifyMessage(message, operation: .revoke)
			let wrongPlatform = mapped.sanitizedCode == "7252"
				|| message.lowercased().contains("no 'ios' certificate")
			guard wrongPlatform else { throw mapped }

			let certificates = try await listCertificates()
			guard
				let certificate = certificates.first(where: {
					$0.serialNumber.caseInsensitiveCompare(serial) == .orderedSame
				}),
				!certificate.certificateID.isEmpty
			else {
				throw mapped
			}
			try await _deleteCertificate(id: certificate.certificateID)
		}
	}

	/// Deletes a certificate of any type by its `certificateId`, through the
	/// developer services JSON:API endpoint used by AltSign and isideload.
	private func _deleteCertificate(id: String) async throws {
		let teamID = try _resolvedTeamID
		guard
			var components = URLComponents(string: "https://developerservices2.apple.com/services/v1/certificates/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)")
		else {
			throw PACertificateError.certificateRevocationFailed(code: nil, message: .localized("The certificate could not be revoked."))
		}
		components.queryItems = [URLQueryItem(name: "teamId", value: teamID)]
		guard let url = components.url else {
			throw PACertificateError.certificateRevocationFailed(code: nil, message: .localized("The certificate could not be revoked."))
		}

		var request = URLRequest(url: url)
		request.httpMethod = "DELETE"
		try await _applyHeaders(to: &request)
		request.setValue("application/vnd.api+json", forHTTPHeaderField: "Content-Type")
		request.setValue("application/vnd.api+json", forHTTPHeaderField: "Accept")

		let (data, http) = try await AppleAccountHTTP.data(for: request)
		if http.statusCode == 401 || http.statusCode == 1100 {
			throw PACertificateError.authenticationExpired("")
		}
		guard (200..<300).contains(http.statusCode) else {
			if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
			   let errors = object["errors"] as? [[String: Any]],
			   let first = errors.first {
				let code = (first["code"] as? String) ?? (first["status"] as? String)
				let detail = (first["detail"] as? String) ?? (first["title"] as? String) ?? ""
				if code == "7252" || (first["status"] as? String) == "404" {
					throw PACertificateError.certificateRevoked(serialNumber: "")
				}
				throw PACertificateError.certificateRevocationFailed(
					code: code,
					message: detail.isEmpty
						? .localized("Apple could not revoke the certificate.")
						: .localized("Apple could not revoke the certificate. %@", arguments: PACertificateErrorHandler.sanitize(detail))
				)
			}
			throw PACertificateError.certificateRevocationFailed(
				code: "HTTP \(http.statusCode)",
				message: .localized("Apple could not revoke the certificate (HTTP \(http.statusCode)).")
			)
		}
	}

	private static func _certificate(from dictionary: [String: Any], teamID: String) -> PADeveloperCertificate? {
		let serial = (dictionary["serialNumber"] as? String) ?? ""
		let id = (dictionary["certificateId"] as? String) ?? ""
		guard !serial.isEmpty || !id.isEmpty else { return nil }

		return PADeveloperCertificate(
			certificateID: id,
			serialNumber: serial,
			name: dictionary["name"] as? String,
			machineName: dictionary["machineName"] as? String,
			status: dictionary["status"] as? String,
			statusCode: _integer(dictionary["statusCode"]),
			expirationDate: _date(dictionary["expirationDate"]),
			certificateData: _certificateData(dictionary),
			platform: (dictionary["certificatePlatform"] as? String) ?? (dictionary["platform"] as? String),
			certificateTypeName: _certificateTypeName(dictionary["certificateType"]),
			teamID: teamID
		)
	}

	private static func _certificateTypeName(_ value: Any?) -> String? {
		if let string = value as? String, !string.isEmpty { return string }
		if let dictionary = value as? [String: Any] {
			if let name = dictionary["name"] as? String, !name.isEmpty { return name }
			if let display = dictionary["certificateTypeDisplayId"] as? String, !display.isEmpty { return display }
		}
		return nil
	}

	private static func _date(_ value: Any?) -> Date? {
		if let date = value as? Date { return date }
		if let number = value as? NSNumber {
			let raw = number.doubleValue
			if raw > 100_000_000_000 { return Date(timeIntervalSince1970: raw / 1000) }
			if raw > 1_000_000_000 { return Date(timeIntervalSince1970: raw) }
			return nil
		}
		if let string = value as? String {
			if let raw = Double(string) {
				return _date(NSNumber(value: raw))
			}
			let formatter = ISO8601DateFormatter()
			return formatter.date(from: string)
		}
		return nil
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
			let certificates: [PADeveloperCertificate]
			do {
				certificates = try await listCertificates()
			} catch {
				throw PACertificateErrorHandler.classify(error, operation: .profile)
			}
			let serialNumbers = certificates.map { $0.serialNumber.uppercased() }
			let wanted = certificateSerialNumbers.map { $0.uppercased() }
			let found = serialNumbers.contains { serial in
				wanted.contains { $0 == serial || $0.hasSuffix(serial) || serial.hasSuffix($0) }
			}
			guard found else {
				throw PACertificateError.provisioningProfileFailed(
					code: nil,
					message: .localized("The certificate is not on this Apple Account's team yet. Wait a moment and try again.")
				)
			}
		}

		let appIDID: String
		do {
			appIDID = try await _appIDID(for: bundleID, name: name.isEmpty ? bundleID : name)
		} catch {
			throw PACertificateErrorHandler.classify(error, operation: .profile)
		}

		let teamID = try _resolvedTeamID
		let response: [String: Any]
		do {
			response = try await _send("downloadTeamProvisioningProfile", body: [
				"teamId": teamID,
				"appIdId": appIDID
			])
		} catch AppleAccountError.developer(let message) {
			throw PACertificateErrorHandler.classifyMessage(message, operation: .profile)
		}

		guard let profile = response["provisioningProfile"] as? [String: Any] else {
			throw PACertificateError.provisioningProfileFailed(
				code: nil,
				message: .localized("Apple did not send a provisioning profile.")
			)
		}

		if let data = profile["encodedProfile"] as? Data {
			return data
		}
		if let base64 = profile["encodedProfile"] as? String, let data = Data(base64Encoded: base64) {
			return data
		}

		throw PACertificateError.provisioningProfileFailed(
			code: nil,
			message: .localized("The provisioning profile Apple sent could not be read.")
		)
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
