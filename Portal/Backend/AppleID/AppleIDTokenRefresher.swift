//
//  AppleIDTokenRefresher.swift
//  Portal
//
//  Renews the Xcode developer token (`com.apple.gs.xcode.auth`) from the
//  account data saved at sign-in, without a new password prompt. Apple ties
//  the token to the anisette machine that signed in, so the same identity is
//  used.
//

import Foundation

enum AppleIDTokenRefresher {
	static let app = "com.apple.gs.xcode.auth"

	private static let serviceURL = URL(string: "https://gsa.apple.com/grandslams/GsService2")!
	static let expiredMessage = "Your Apple session has expired. Sign out, then sign in again with your Apple ID."

	/// Asks Apple for a new developer token and returns the session with it.
	/// The caller saves the returned session.
	static func refresh(session: AppleIDAuthSession, anisette: AnisetteProvider) async throws -> AppleIDAuthSession {
		guard
			let authToken = session.idmsToken, !authToken.isEmpty,
			let sessionKey = session.sessionKey,
			let context = session.context,
			!session.adsid.isEmpty
		else {
			throw AppleIDError.developer(expiredMessage)
		}

		let anisetteData = try await anisette.headers(using: session.anisetteIdentity)
		let checksum = AppleIDAuth.hmac(sessionKey, "apptokens" + session.adsid + app)

		let body: [String: Any] = [
			"Header": ["Version": "1.0.1"],
			"Request": [
				"app": [app],
				"c": context,
				"checksum": checksum,
				"cpd": AppleIDAuth.clientProvidedData(from: anisetteData),
				"o": "apptokens",
				"t": authToken,
				"u": session.adsid
			]
		]

		var request = AppleIDHTTP.post(
			serviceURL,
			body: try AppleIDPlist.data(body),
			contentType: "text/x-xml-plist",
			headers: [
				"X-Xcode-Version": "14.2 (14C18)",
				"X-Apple-App-Info": app
			]
		)
		anisetteData.apply(to: &request)

		let answer = try await AppleIDHTTP.plist(for: request)
		let response = answer["Response"] as? [String: Any] ?? [:]
		let status = (answer["Status"] as? [String: Any])
			?? (response["Status"] as? [String: Any])
			?? [:]
		if let code = AppleIDAuth.int(status["ec"]), code != 0 {
			let message = status["em"] as? String ?? "Apple did not renew the session (error \(code))."
			throw AppleIDError.developer(message)
		}

		guard let encrypted = AppleIDAuth.data(response["et"]) else {
			throw AppleIDError.developer(expiredMessage)
		}

		let decrypted = try AppleIDAuth.decryptGCM(encrypted, key: sessionKey)
		let tokenPlist = try AppleIDPlist.object(from: decrypted)

		guard
			let apps = tokenPlist["t"] as? [String: Any],
			let appEntry = apps[app] as? [String: Any],
			let token = appEntry["token"] as? String
		else {
			throw AppleIDError.developer(expiredMessage)
		}

		var updated = session
		updated.token = token
		updated.tokenExpiry = AppleIDAuth.expiryDate(from: AppleIDAuth.int(appEntry["expiry"]))
			?? AppleIDAuth.int(appEntry["duration"]).flatMap {
				$0 > 0 ? Date().addingTimeInterval(TimeInterval($0)) : nil
			}
		return updated
	}
}
